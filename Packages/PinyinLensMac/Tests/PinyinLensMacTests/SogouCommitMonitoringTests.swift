import CoreGraphics
import Foundation
import PinyinLensCore
import os
import XCTest

@testable import PinyinLensMac

// MARK: - Fakes
//
// These fakes reproduce the Sogou-style commit shape: the candidate bar
// disappears with a *non-immediate* miss reason (`.unavailable`) while
// the host app keeps focus, and the text field receives the committed
// word with a short delay.

/// Focus fake that serves a scripted sequence of pre-caret texts. Every
/// `snapshot()` call consumes the next scripted entry; the last entry
/// repeats forever. This makes the async commit-lag recheck in
/// `resolveCommittedWordEnd` fully deterministic: the first diff read and
/// the re-read see different document states without any wall-clock
/// races.
private final class SogouCommitFocus: FocusReading, @unchecked Sendable {
    private struct State {
        var compositionState: TextCompositionState
        var processIdentifier: pid_t?
        var textScript: [String?]
        var callIndex = 0
    }

    private let lock: OSAllocatedUnfairLock<State>

    init(
        compositionState: TextCompositionState = .composing,
        processIdentifier: pid_t? = 4242,
        textScript: [String?]
    ) {
        lock = OSAllocatedUnfairLock(
            initialState: State(
                compositionState: compositionState,
                processIdentifier: processIdentifier,
                textScript: textScript
            )
        )
    }

    func snapshot() -> FocusSnapshot? {
        lock.withLock { state in
            let index = min(
                state.callIndex,
                state.textScript.count - 1
            )
            let text = state.textScript[index]
            state.callIndex += 1
            return FocusSnapshot(
                caretRect: CGRect(
                    x: 120,
                    y: 160,
                    width: 2,
                    height: 20
                ),
                elementFrame: CGRect(
                    x: 100,
                    y: 100,
                    width: 800,
                    height: 120
                ),
                compositionState: state.compositionState,
                isEditableTextInput: true,
                processIdentifier: state.processIdentifier,
                textBeforeCaret: text
            )
        }
    }

    func update(
        compositionState: TextCompositionState,
        processIdentifier: pid_t?
    ) {
        lock.withLock {
            $0.compositionState = compositionState
            $0.processIdentifier = processIdentifier
        }
    }
}

private final class SogouCommitCandidates: AXCandidateReading,
    @unchecked Sendable
{
    private struct State {
        var text: String
        var visibleTexts: [String]
        var selectedIndex: Int
        var missing: Bool
        var missReason: AXCandidateReadMissReason
    }

    private let lock = OSAllocatedUnfairLock<State>(
        initialState: State(
            text: "学",
            visibleTexts: ["学", "穴"],
            selectedIndex: 0,
            missing: false,
            // Sogou closes its candidate window after a space commit and
            // the reader reports a plain "no candidates" miss — not the
            // definitive `.candidateEnded` signal.
            missReason: .unavailable
        )
    )

    var missReason: AXCandidateReadMissReason {
        lock.withLock { $0.missReason }
    }

    func setMissing(_ missing: Bool) {
        lock.withLock { $0.missing = missing }
    }

    func setRow(
        _ visibleTexts: [String],
        selectedIndex: Int
    ) {
        lock.withLock {
            $0.visibleTexts = visibleTexts
            $0.selectedIndex = selectedIndex
            $0.text = visibleTexts[selectedIndex]
        }
    }

    func snapshot(
        processIdentifier: pid_t?,
        includeVisibleCandidates: Bool,
        includeVisibleTexts: Bool
    ) -> AXCandidateSnapshot? {
        lock.withLock {
            guard !$0.missing else { return nil }
            return AXCandidateSnapshot(
                text: $0.text,
                visibleTexts: $0.visibleTexts,
                frame: CGRect(
                    x: 120,
                    y: 120,
                    width: 48,
                    height: 28
                ),
                candidateWindowFrame: CGRect(
                    x: 80,
                    y: 116,
                    width: 700,
                    height: 36
                ),
                candidateListFrame: nil,
                selectedIndex: $0.selectedIndex,
                selectionIsExact: true
            )
        }
    }
}

private struct SogouCommitRouter: CandidateReaderRouting {
    let candidates: SogouCommitCandidates

    func reader(
        for source: ActiveInputSource,
        allowProfileDiscovery: Bool
    ) -> any AXCandidateReading {
        candidates
    }

    func allowsProcessFallback(
        for source: ActiveInputSource
    ) -> Bool {
        false
    }
}

private struct SogouCommitInputSource: InputSourceReading {
    @MainActor
    func currentInputSource() -> ActiveInputSource {
        // Sogou is best-effort: a non-Apple input method.
        ActiveInputSource(
            id: "com.sogou.inputmethod.sogou.pinyin",
            kind: .otherInputMethod
        )
    }
}

private struct EmptySogouDictionary: DictionaryEngine {
    func lookup(
        _ request: TranslationRequest
    ) async throws -> TranslationResult? {
        nil
    }
}

private final class SogouCommitTranslationEngine: TranslationEngine,
    @unchecked Sendable
{
    private let defaultDelay: Duration
    private let requested = OSAllocatedUnfairLock<[String]>(
        initialState: []
    )

    init(defaultDelay: Duration = .zero) {
        self.defaultDelay = defaultDelay
    }

    func supports(
        _ direction: TranslationDirection
    ) async -> Bool {
        true
    }

    func translate(
        _ request: TranslationRequest
    ) async throws -> TranslationResult? {
        let text = request.candidate.text
        requested.withLock { $0.append(text) }
        if defaultDelay > .zero {
            try await Task.sleep(for: defaultDelay)
        }
        try Task.checkCancellation()
        // Translations must survive TranslationTextPolicy (Han output is
        // rejected for non-Han targets), so fake results stay ASCII.
        return TranslationResult(text: Self.asciiTranslation(for: text))
    }

    private static func asciiTranslation(for text: String) -> String {
        switch text {
        case "学习": "study"
        case "你好": "hello"
        default: "word"
        }
    }

    var requestedTexts: [String] {
        requested.withLock { $0 }
    }
}

private final class SogouCommitEventRecorder: Sendable {
    private let lock = OSAllocatedUnfairLock<[MonitoringEvent]>(
        initialState: []
    )

    func record(_ event: MonitoringEvent) {
        lock.withLock { $0.append(event) }
    }

    var events: [MonitoringEvent] {
        lock.withLock { $0 }
    }

    func endedEvents() -> [(
        reason: CandidateEndReason,
        immediate: Bool
    )] {
        events.compactMap { event in
            guard case .candidateEnded(let reason, let immediate)
                = event
            else { return nil }
            return (reason, immediate)
        }
    }

    func committedWordEvents() -> [MonitoringEvent] {
        events.filter { event in
            switch event {
            case .committedWordPending, .committedWordTranslated,
                 .committedWordFailed:
                true
            default:
                false
            }
        }
    }

    func pendingCommittedWords() -> [(
        id: UUID,
        sourceText: String
    )] {
        events.compactMap { event in
            guard case .committedWordPending(
                let id,
                let sourceText,
                _,
                _
            ) = event
            else { return nil }
            return (id, sourceText)
        }
    }

    func translatedCommittedWords() -> [(
        id: UUID,
        sourceText: String,
        translation: String
    )] {
        events.compactMap { event in
            guard case .committedWordTranslated(
                let id,
                let sourceText,
                let translation,
                _,
                _
            ) = event
            else { return nil }
            return (id, sourceText, translation)
        }
    }

    func failedCommittedWords() -> [(id: UUID, sourceText: String)] {
        events.compactMap { event in
            guard case .committedWordFailed(let id, let sourceText) = event
            else { return nil }
            return (id, sourceText)
        }
    }
}

private enum SogouCommitTestWaitError: Error {
    case timedOut
}

private func waitUntilSogouCommitTest(
    timeout: TimeInterval = 3,
    _ condition: @escaping @Sendable () -> Bool
) async throws {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if condition() { return }
        try await Task.sleep(for: .milliseconds(10))
    }
    XCTFail("timed out waiting for condition")
    throw SogouCommitTestWaitError.timedOut
}

private func makeSogouCommitController(
    focus: SogouCommitFocus,
    candidates: SogouCommitCandidates,
    engine: SogouCommitTranslationEngine,
    recheckDelayNanoseconds: UInt64? = nil
) async -> MonitoringController {
    let controller = MonitoringController(
        router: SmartRouter(
            dictionary: EmptySogouDictionary(),
            translation: engine
        ),
        inputSource: SogouCommitInputSource(),
        focus: focus,
        candidateReaders: SogouCommitRouter(candidates: candidates),
        accessibilityIsTrusted: { true },
        secureInputIsEnabled: { false }
    )
    if let recheckDelayNanoseconds {
        await controller.setCommittedTextRecheckDelay(
            recheckDelayNanoseconds
        )
    }
    return controller
}

/// Collects events until the returned task is cancelled.
private func startSogouCommitEventCollection(
    _ controller: MonitoringController,
    recorder: SogouCommitEventRecorder
) -> Task<Void, Never> {
    Task {
        let events = await controller.events
        for await event in events {
            recorder.record(event)
        }
    }
}

// MARK: - Tests

final class SogouCommitMonitoringTests: XCTestCase {
    // MARK: Scenario 1 — Sogou space commit via a non-immediate miss

    /// Candidate active → candidate window closes with a non-immediate
    /// miss (`.unavailable`) inside the *same* host app → the text field
    /// receives the word. The session must end as `.committed`, publish
    /// `committedWordTranslated`, and never emit `.contextChanged`.
    func testSogouSpaceCommitWithNonImmediateMissEndsAsCommitted()
        async throws
    {
        let focus = SogouCommitFocus(
            textScript: [
                // tick 1 focusGate
                "今天",
                // tick 2 focusGate (miss 1)
                "今天",
                // tick 3 focusGate (miss 2 → end classification)
                "今天",
                // first diff read: the word has not landed yet
                "今天",
                // recheck read: the word landed
                "今天学习",
            ]
        )
        let candidates = SogouCommitCandidates()
        let engine = SogouCommitTranslationEngine()
        let controller = await makeSogouCommitController(
            focus: focus,
            candidates: candidates,
            engine: engine,
            recheckDelayNanoseconds: 30_000_000
        )
        let recorder = SogouCommitEventRecorder()
        let collector = startSogouCommitEventCollection(
            controller,
            recorder: recorder
        )
        defer { collector.cancel() }

        // The user types "xue" and the half-observed candidate "学" is
        // highlighted.
        _ = await controller.tick()
        // Space: the candidate window closes with a plain miss while the
        // text box still looks unchanged.
        candidates.setMissing(true)
        _ = await controller.tick()
        _ = await controller.tick()

        try await waitUntilSogouCommitTest {
            !recorder.translatedCommittedWords().isEmpty
        }

        let ended = recorder.endedEvents()
        XCTAssertEqual(ended.count, 1)
        XCTAssertEqual(ended.first?.reason, .committed)
        XCTAssertEqual(ended.first?.immediate, false)
        XCTAssertFalse(
            ended.contains { $0.reason == .contextChanged },
            "A same-host candidate miss must never end as contextChanged"
        )

        let pending = recorder.pendingCommittedWords()
        XCTAssertEqual(pending.count, 1)
        XCTAssertEqual(pending.first?.sourceText, "学习")
        let translated = recorder.translatedCommittedWords()
        XCTAssertEqual(translated.count, 1)
        XCTAssertEqual(translated.first?.id, pending.first?.id)
        XCTAssertEqual(
            translated.first?.sourceText,
            "学习",
            "The recheck diff must recover the full committed word, "
                + "not the half-observed candidate"
        )
        XCTAssertEqual(translated.first?.translation, "study")
        XCTAssertTrue(recorder.failedCommittedWords().isEmpty)
    }

    // MARK: Scenario 2 — idle polling after a commit keeps the cards

    /// After a successful commit the session is idle but committed cards
    /// are counting down. Repeated candidate-less polling in the same
    /// host must never emit `.candidateEnded(.contextChanged)` and never
    /// cancel the in-flight committed-word translation.
    func testIdlePollingAfterCommitNeverEmitsContextChanged()
        async throws
    {
        let focus = SogouCommitFocus(
            // The host exposes no readable text: the commit resolves via
            // the observed-candidate fallback.
            textScript: [nil]
        )
        let candidates = SogouCommitCandidates()
        let engine = SogouCommitTranslationEngine(
            defaultDelay: .milliseconds(150)
        )
        let controller = await makeSogouCommitController(
            focus: focus,
            candidates: candidates,
            engine: engine
        )
        let recorder = SogouCommitEventRecorder()
        let collector = startSogouCommitEventCollection(
            controller,
            recorder: recorder
        )
        defer { collector.cancel() }

        _ = await controller.tick()
        candidates.setMissing(true)
        // Miss 1 + miss 2 → committed end, card queued, translation
        // still in flight.
        _ = await controller.tick()
        _ = await controller.tick()

        // Idle polling: five consecutive candidate-less ticks in the
        // same host app while the card translation lags.
        for _ in 0..<5 {
            _ = await controller.tick()
        }

        // The in-flight translation must complete: idle polling never
        // cancels it.
        try await waitUntilSogouCommitTest {
            recorder.translatedCommittedWords().count == 1
        }
        // Give any (wrongly) scheduled follow-up events a chance to
        // arrive, then assert silence.
        try await Task.sleep(for: .milliseconds(120))

        let ended = recorder.endedEvents()
        XCTAssertEqual(
            ended.count,
            1,
            "Only the committed end may be emitted during idle polling"
        )
        XCTAssertEqual(ended.first?.reason, .committed)
        XCTAssertFalse(
            ended.contains { $0.reason == .contextChanged },
            "Idle polling in the same host must never emit "
                + ".candidateEnded(.contextChanged)"
        )
        XCTAssertEqual(recorder.pendingCommittedWords().count, 1)
        XCTAssertEqual(recorder.translatedCommittedWords().count, 1)
        XCTAssertTrue(
            recorder.failedCommittedWords().isEmpty,
            "Idle polling must never cancel the committed-word task"
        )
    }

    // MARK: Scenario 3 — a real host switch still clears the cards

    /// After a commit, focus moving to another host process must emit
    /// `.candidateEnded(.contextChanged)` and cancel the in-flight
    /// committed-word translation. Repeated idle polling in the new host
    /// must not spam further end events.
    func testHostSwitchAfterCommitEndsAsContextChangedAndCancels()
        async throws
    {
        let focus = SogouCommitFocus(
            textScript: [nil]
        )
        let candidates = SogouCommitCandidates()
        let engine = SogouCommitTranslationEngine(
            defaultDelay: .milliseconds(300)
        )
        let controller = await makeSogouCommitController(
            focus: focus,
            candidates: candidates,
            engine: engine
        )
        let recorder = SogouCommitEventRecorder()
        let collector = startSogouCommitEventCollection(
            controller,
            recorder: recorder
        )
        defer { collector.cancel() }

        _ = await controller.tick()
        candidates.setMissing(true)
        // Committed end: the card is announced and its translation
        // stays in flight.
        _ = await controller.tick()
        _ = await controller.tick()
        try await waitUntilSogouCommitTest {
            recorder.pendingCommittedWords().count == 1
        }

        // The user switches to another application: focus moves to a
        // new host process.
        focus.update(
            compositionState: .inactive,
            processIdentifier: 9999
        )
        _ = await controller.tick()

        try await waitUntilSogouCommitTest {
            recorder.endedEvents().count >= 2
        }
        let endedAfterSwitch = recorder.endedEvents()
        XCTAssertEqual(endedAfterSwitch.count, 2)
        XCTAssertEqual(endedAfterSwitch.last?.reason, .contextChanged)
        XCTAssertEqual(endedAfterSwitch.last?.immediate, true)

        // More idle polling in the new host must stay silent.
        _ = await controller.tick()
        _ = await controller.tick()

        // The in-flight committed word must never publish after the
        // switch, and a cancelled entry emits no failure either.
        try await Task.sleep(for: .milliseconds(500))
        let ended = recorder.endedEvents()
        XCTAssertEqual(
            ended.filter { $0.reason == .contextChanged }.count,
            1,
            "Idle polling after the switch must not re-emit "
                + ".candidateEnded(.contextChanged)"
        )
        XCTAssertTrue(
            recorder.translatedCommittedWords().isEmpty,
            "contextChanged must cancel every in-flight committed word"
        )
        XCTAssertTrue(recorder.failedCommittedWords().isEmpty)
    }

    // MARK: Scenario 4 — async commit-lag recheck

    /// The candidate window closes and the text box still looks
    /// unchanged, but a Chinese candidate was observed: after the short
    /// confirmation window the re-read finds the committed word →
    /// `.committed` with the extracted word.
    func testAsyncCommitLagRecheckRecoversCommittedWord()
        async throws
    {
        let focus = SogouCommitFocus(
            textScript: [
                // tick 1 focusGate
                "今天",
                // tick 2 focusGate (miss 1)
                "今天",
                // tick 3 focusGate (miss 2)
                "今天",
                // first diff read: unchanged (commit still in flight)
                "今天",
                // recheck read: the word landed late
                "今天学习",
            ]
        )
        let candidates = SogouCommitCandidates()
        let engine = SogouCommitTranslationEngine()
        let controller = await makeSogouCommitController(
            focus: focus,
            candidates: candidates,
            engine: engine,
            recheckDelayNanoseconds: 30_000_000
        )
        let recorder = SogouCommitEventRecorder()
        let collector = startSogouCommitEventCollection(
            controller,
            recorder: recorder
        )
        defer { collector.cancel() }

        _ = await controller.tick()
        candidates.setMissing(true)
        _ = await controller.tick()
        _ = await controller.tick()

        try await waitUntilSogouCommitTest {
            !recorder.translatedCommittedWords().isEmpty
        }
        let translated = recorder.translatedCommittedWords().first
        XCTAssertEqual(translated?.sourceText, "学习")
        XCTAssertEqual(translated?.translation, "study")
        XCTAssertEqual(recorder.endedEvents().first?.reason, .committed)
        XCTAssertFalse(
            recorder.endedEvents().contains {
                $0.reason == .contextChanged
            }
        )
    }

    /// When marked pinyin disappears in an Electron/browser two-step commit
    /// (`"今天xuexi"` -> `"今天"` before `insertText` reaches AX), fall back
    /// to the observed highlighted candidate instead of dropping the word.
    func testMarkedPinyinClearedFallsBackToCandidateInsteadOfDropping()
        async throws
    {
        let focus = SogouCommitFocus(
            textScript: ["今天xuexi", "今天", "今天"]
        )
        let candidates = SogouCommitCandidates()
        let engine = SogouCommitTranslationEngine()
        let controller = await makeSogouCommitController(
            focus: focus,
            candidates: candidates,
            engine: engine,
            recheckDelayNanoseconds: 30_000_000
        )
        let recorder = SogouCommitEventRecorder()
        let collector = startSogouCommitEventCollection(
            controller,
            recorder: recorder
        )
        defer { collector.cancel() }

        _ = await controller.tick()
        candidates.setMissing(true)
        _ = await controller.tick()
        _ = await controller.tick()

        try await waitUntilSogouCommitTest {
            !recorder.translatedCommittedWords().isEmpty
        }

        let ended = recorder.endedEvents()
        XCTAssertEqual(ended.count, 1)
        XCTAssertEqual(ended.first?.reason, .committed)
        XCTAssertEqual(recorder.translatedCommittedWords().first?.sourceText, "学")
    }

    /// When a lagging Electron/browser AX tree still reports unchanged text
    /// after the recheck window (without shrinking), fall back to the
    /// observed highlighted candidate instead of dropping the commit.
    func testAsyncCommitLagRecheckUnchangedFallsBackToCandidate()
        async throws
    {
        let focus = SogouCommitFocus(
            textScript: ["今天"]
        )
        let candidates = SogouCommitCandidates()
        let engine = SogouCommitTranslationEngine()
        let controller = await makeSogouCommitController(
            focus: focus,
            candidates: candidates,
            engine: engine,
            recheckDelayNanoseconds: 30_000_000
        )
        let recorder = SogouCommitEventRecorder()
        let collector = startSogouCommitEventCollection(
            controller,
            recorder: recorder
        )
        defer { collector.cancel() }

        _ = await controller.tick()
        candidates.setMissing(true)
        _ = await controller.tick()
        _ = await controller.tick()

        try await waitUntilSogouCommitTest {
            !recorder.translatedCommittedWords().isEmpty
        }
        XCTAssertEqual(recorder.endedEvents().first?.reason, .committed)
        XCTAssertEqual(recorder.translatedCommittedWords().first?.sourceText, "学")
    }

    /// Committing a preedit word by pressing punctuation (e.g. "？" / "，")
    /// produces a punctuation-only AX diff; it must fall back to the observed
    /// highlighted candidate instead of being dropped as `.cancelled`.
    func testPunctuationCommitAfterPreeditFallsBackToCandidate()
        async throws
    {
        let focus = SogouCommitFocus(
            textScript: ["你再检查一下", "你再检查一下？", "你再检查一下？"]
        )
        let candidates = SogouCommitCandidates()
        candidates.setRow(["一下", "一夏"], selectedIndex: 0)
        let engine = SogouCommitTranslationEngine()
        let controller = await makeSogouCommitController(
            focus: focus,
            candidates: candidates,
            engine: engine,
            recheckDelayNanoseconds: 0
        )
        let recorder = SogouCommitEventRecorder()
        let collector = startSogouCommitEventCollection(
            controller,
            recorder: recorder
        )
        defer { collector.cancel() }

        _ = await controller.tick()
        candidates.setMissing(true)
        _ = await controller.tick()
        _ = await controller.tick()

        try await waitUntilSogouCommitTest {
            !recorder.translatedCommittedWords().isEmpty
        }

        XCTAssertEqual(recorder.endedEvents().first?.reason, .committed)
        XCTAssertEqual(
            recorder.translatedCommittedWords().first?.sourceText,
            "一下"
        )
    }
}
