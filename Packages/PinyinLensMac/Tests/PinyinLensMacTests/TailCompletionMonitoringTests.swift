import CoreGraphics
import Foundation
import PinyinLensCore
import os
import XCTest

@testable import PinyinLensMac

// MARK: - Fakes

private final class TailFocus: FocusReading, @unchecked Sendable {
    private let state = OSAllocatedUnfairLock<FocusSnapshot?>(
        initialState: FocusSnapshot(
            caretRect: CGRect(x: 120, y: 160, width: 2, height: 20),
            elementFrame: CGRect(
                x: 100,
                y: 100,
                width: 800,
                height: 120
            ),
            compositionState: .composing,
            isEditableTextInput: true,
            processIdentifier: 4242
        )
    )

    func snapshot() -> FocusSnapshot? {
        state.withLock { $0 }
    }

    func update(
        compositionState: TextCompositionState,
        processIdentifier: pid_t? = 4242
    ) {
        state.withLock {
            $0 = FocusSnapshot(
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
                compositionState: compositionState,
                isEditableTextInput: true,
                processIdentifier: processIdentifier
            )
        }
    }
}

private final class TailCandidates: AXCandidateReading,
    @unchecked Sendable
{
    private struct State {
        var text: String
        var visibleTexts: [String]
        var selectedIndex: Int
        var missing: Bool
    }

    private let state = OSAllocatedUnfairLock<State>(
        initialState: State(
            text: "你好",
            visibleTexts: ["你好", "拟好"],
            selectedIndex: 0,
            missing: false
        )
    )
    private let reason = OSAllocatedUnfairLock<
        AXCandidateReadMissReason
    >(initialState: .unavailable)

    var missReason: AXCandidateReadMissReason {
        reason.withLock { $0 }
    }

    func setMissReason(_ value: AXCandidateReadMissReason) {
        reason.withLock { $0 = value }
    }

    func setMissing(_ missing: Bool) {
        state.withLock { $0.missing = missing }
    }

    func setRow(
        _ visibleTexts: [String],
        selectedIndex: Int
    ) {
        state.withLock {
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
        state.withLock {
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

private struct TailCandidateRouter: CandidateReaderRouting {
    let candidates: TailCandidates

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

private struct TailInputSource: InputSourceReading {
    @MainActor
    func currentInputSource() -> ActiveInputSource {
        ActiveInputSource(
            id: "com.apple.inputmethod.SCIM.ITABC",
            kind: .applePinyin
        )
    }
}

private struct EmptyTailDictionary: DictionaryEngine {
    func lookup(
        _ request: TranslationRequest
    ) async throws -> TranslationResult? {
        nil
    }
}

private final class TailTranslationEngine: TranslationEngine,
    @unchecked Sendable
{
    private let delays = OSAllocatedUnfairLock<[String: Duration]>(
        initialState: [:]
    )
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
        let delay = delays.withLock { $0[text] } ?? defaultDelay
        if delay > .zero {
            try await Task.sleep(for: delay)
        }
        try Task.checkCancellation()
        // Translations must survive TranslationTextPolicy (Han output is
        // rejected for non-Han targets), so fake results stay ASCII.
        return TranslationResult(text: Self.asciiTranslation(for: text))
    }

    private static func asciiTranslation(for text: String) -> String {
        switch text {
        case "你好": "hello"
        case "世界": "world"
        case "一": "one"
        case "二": "two"
        case "三": "three"
        case "四": "four"
        case "五": "five"
        default: "word"
        }
    }

    func setDelay(_ delay: Duration, for text: String) {
        delays.withLock { $0[text] = delay }
    }

    var requestedTexts: [String] {
        requested.withLock { $0 }
    }
}

private final class MutableTailTrust: @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock(initialState: true)

    var isTrusted: Bool {
        lock.withLock { $0 }
    }

    func set(_ value: Bool) {
        lock.withLock { $0 = value }
    }
}

private final class MonitoringEventRecorder: Sendable {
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

    func tailEvents() -> [(
        presentations: [CandidateTranslationPresentation],
        sourceText: String?
    )] {
        events.compactMap { event in
            guard case .results(
                let presentations,
                _,
                _,
                _,
                _,
                _,
                _,
                _,
                let isTailCompletion,
                let sourceText
            ) = event, isTailCompletion
            else { return nil }
            return (presentations, sourceText)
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
        sourceText: String,
        anchorRect: CGRect?
    )] {
        events.compactMap { event in
            guard case .committedWordPending(
                let id,
                let sourceText,
                let anchorRect,
                _
            ) = event
            else { return nil }
            return (id, sourceText, anchorRect)
        }
    }

    func translatedCommittedWords() -> [(
        id: UUID,
        sourceText: String,
        translation: String,
        anchorRect: CGRect?
    )] {
        events.compactMap { event in
            guard case .committedWordTranslated(
                let id,
                let sourceText,
                let translation,
                let anchorRect,
                _
            ) = event
            else { return nil }
            return (id, sourceText, translation, anchorRect)
        }
    }

    func failedCommittedWords() -> [(id: UUID, sourceText: String)] {
        events.compactMap { event in
            guard case .committedWordFailed(let id, let sourceText) = event
            else { return nil }
            return (id, sourceText)
        }
    }

    func normalResults() -> [
        [CandidateTranslationPresentation]
    ] {
        events.compactMap { event in
            guard case .results(
                let presentations,
                _,
                _,
                _,
                _,
                _,
                _,
                _,
                let isTailCompletion,
                _
            ) = event, !isTailCompletion
            else { return nil }
            return presentations
        }
    }
}

private enum TailTestWaitError: Error {
    case timedOut
}

private func waitUntilTailTest(
    timeout: TimeInterval = 3,
    _ condition: @escaping @Sendable () -> Bool
) async throws {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if condition() { return }
        try await Task.sleep(for: .milliseconds(10))
    }
    XCTFail("timed out waiting for condition")
    throw TailTestWaitError.timedOut
}

private func makeTailController(
    focus: TailFocus,
    candidates: TailCandidates,
    engine: TailTranslationEngine,
    accessibilityIsTrusted: @escaping @Sendable () -> Bool = { true }
) -> MonitoringController {
    MonitoringController(
        router: SmartRouter(
            dictionary: EmptyTailDictionary(),
            translation: engine
        ),
        inputSource: TailInputSource(),
        focus: focus,
        candidateReaders: TailCandidateRouter(candidates: candidates),
        accessibilityIsTrusted: accessibilityIsTrusted,
        secureInputIsEnabled: { false }
    )
}

// MARK: - Tests

final class TailCompletionMonitoringTests: XCTestCase {
    // MARK: Dwell boundary

    func testCandidateDwellDurationAllowsThirtyMilliseconds() async {
        let controller = makeTailController(
            focus: TailFocus(),
            candidates: TailCandidates(),
            engine: TailTranslationEngine()
        )

        XCTAssertEqual(
            MonitoringController.candidateDwellDurationRange,
            0.03...0.3
        )

        await controller.setCandidateDwellDuration(0.01)
        let belowFloor =
            await controller.configuredCandidateDwellNanoseconds
        XCTAssertEqual(belowFloor, 30_000_000)

        await controller.setCandidateDwellDuration(0.03)
        let floor =
            await controller.configuredCandidateDwellNanoseconds
        XCTAssertEqual(floor, 30_000_000)

        await controller.setCandidateDwellDuration(0.05)
        let fiftyMilliseconds =
            await controller.configuredCandidateDwellNanoseconds
        XCTAssertEqual(
            fiftyMilliseconds,
            50_000_000,
            "A 50 ms setting must no longer be clamped to 80 ms"
        )

        await controller.setCandidateDwellDuration(0.5)
        let aboveCeiling =
            await controller.configuredCandidateDwellNanoseconds
        XCTAssertEqual(aboveCeiling, 300_000_000)
    }

    // MARK: End-reason classification

    func testCompositionReturnToInactiveWithSelectionIsCommitted()
        async throws
    {
        let focus = TailFocus()
        let candidates = TailCandidates()
        let controller = makeTailController(
            focus: focus,
            candidates: candidates,
            engine: TailTranslationEngine()
        )
        let recorder = MonitoringEventRecorder()
        let events = await controller.events
        let collector = Task {
            for await event in events {
                recorder.record(event)
            }
        }
        defer { collector.cancel() }

        _ = await controller.tick()
        focus.update(compositionState: .inactive)
        _ = await controller.tick()

        try await waitUntilTailTest {
            !recorder.endedEvents().isEmpty
        }
        let ended = recorder.endedEvents()
        XCTAssertEqual(ended.count, 1)
        XCTAssertEqual(ended.first?.reason, .committed)
        XCTAssertEqual(ended.first?.immediate, false)
    }

    func testCandidateBarCloseWithSelectionIsCommitted()
        async throws
    {
        let focus = TailFocus()
        let candidates = TailCandidates()
        let controller = makeTailController(
            focus: focus,
            candidates: candidates,
            engine: TailTranslationEngine()
        )
        let recorder = MonitoringEventRecorder()
        let events = await controller.events
        let collector = Task {
            for await event in events {
                recorder.record(event)
            }
        }
        defer { collector.cancel() }

        _ = await controller.tick()
        candidates.setMissing(true)
        candidates.setMissReason(.candidateEnded)
        _ = await controller.tick()

        try await waitUntilTailTest {
            !recorder.endedEvents().isEmpty
        }
        let ended = recorder.endedEvents()
        XCTAssertEqual(ended.count, 1)
        XCTAssertEqual(ended.first?.reason, .committed)
        XCTAssertEqual(ended.first?.immediate, false)
    }

    func testCompositionEndWithoutSelectionIsCancelled()
        async throws
    {
        let focus = TailFocus()
        let candidates = TailCandidates()
        let controller = makeTailController(
            focus: focus,
            candidates: candidates,
            engine: TailTranslationEngine()
        )
        let recorder = MonitoringEventRecorder()
        let events = await controller.events
        let collector = Task {
            for await event in events {
                recorder.record(event)
            }
        }
        defer { collector.cancel() }

        candidates.setMissing(true)
        _ = await controller.tick()
        focus.update(compositionState: .inactive)
        _ = await controller.tick()

        try await waitUntilTailTest {
            !recorder.endedEvents().isEmpty
        }
        let ended = recorder.endedEvents()
        XCTAssertEqual(ended.count, 1)
        XCTAssertEqual(ended.first?.reason, .cancelled)
        XCTAssertEqual(ended.first?.immediate, true)
    }

    func testHostProcessSwitchEndsAsContextChanged() async throws {
        let focus = TailFocus()
        let candidates = TailCandidates()
        let controller = makeTailController(
            focus: focus,
            candidates: candidates,
            engine: TailTranslationEngine()
        )
        let recorder = MonitoringEventRecorder()
        let events = await controller.events
        let collector = Task {
            for await event in events {
                recorder.record(event)
            }
        }
        defer { collector.cancel() }

        _ = await controller.tick()
        // The user switches to another application: focus moves to a new
        // process and the old candidate bar is gone.
        focus.update(
            compositionState: .composing,
            processIdentifier: 9999
        )
        candidates.setMissing(true)
        _ = await controller.tick()
        _ = await controller.tick()

        try await waitUntilTailTest {
            !recorder.endedEvents().isEmpty
        }
        let ended = recorder.endedEvents()
        XCTAssertEqual(ended.count, 1)
        XCTAssertEqual(ended.first?.reason, .contextChanged)
        XCTAssertEqual(ended.first?.immediate, true)
    }

    func testSecureInputEndsAsContextChanged() async throws {
        let focus = TailFocus()
        let candidates = TailCandidates()
        let secureInput = OSAllocatedUnfairLock(initialState: false)
        let controller = MonitoringController(
            router: SmartRouter(
                dictionary: EmptyTailDictionary(),
                translation: TailTranslationEngine()
            ),
            inputSource: TailInputSource(),
            focus: focus,
            candidateReaders: TailCandidateRouter(
                candidates: candidates
            ),
            accessibilityIsTrusted: { true },
            secureInputIsEnabled: {
                secureInput.withLock { $0 }
            }
        )
        let recorder = MonitoringEventRecorder()
        let events = await controller.events
        let collector = Task {
            for await event in events {
                recorder.record(event)
            }
        }
        defer { collector.cancel() }

        _ = await controller.tick()
        secureInput.withLock { $0 = true }
        _ = await controller.tick()

        try await waitUntilTailTest {
            !recorder.endedEvents().isEmpty
        }
        let ended = recorder.endedEvents()
        XCTAssertEqual(ended.count, 1)
        XCTAssertEqual(ended.first?.reason, .contextChanged)
        XCTAssertEqual(ended.first?.immediate, true)
    }

    func testPermissionLossEndsAsContextChanged() async throws {
        let trust = MutableTailTrust()
        let controller = makeTailController(
            focus: TailFocus(),
            candidates: TailCandidates(),
            engine: TailTranslationEngine(),
            accessibilityIsTrusted: { trust.isTrusted }
        )
        let recorder = MonitoringEventRecorder()
        let events = await controller.events
        let collector = Task {
            for await event in events {
                recorder.record(event)
            }
        }
        defer { collector.cancel() }

        _ = await controller.tick()
        trust.set(false)
        // Permission checks are throttled to once per second.
        try await Task.sleep(for: .milliseconds(1_050))
        _ = await controller.tick()

        try await waitUntilTailTest {
            !recorder.endedEvents().isEmpty
        }
        let ended = recorder.endedEvents()
        XCTAssertEqual(ended.count, 1)
        XCTAssertEqual(ended.first?.reason, .contextChanged)
        XCTAssertEqual(ended.first?.immediate, true)
    }

    // MARK: Committed-word queue (fast typing commit catch-up)

    func testCommittedWordWithoutTranslationGetsCommittedWordCard()
        async throws
    {
        let focus = TailFocus()
        let candidates = TailCandidates()
        let engine = TailTranslationEngine(
            defaultDelay: .milliseconds(120)
        )
        let controller = makeTailController(
            focus: focus,
            candidates: candidates,
            engine: engine
        )
        await controller.setCandidateDwellDuration(0.3)
        let recorder = MonitoringEventRecorder()
        let events = await controller.events
        let collector = Task {
            for await event in events {
                recorder.record(event)
            }
        }
        defer { collector.cancel() }

        _ = await controller.tick()
        let layoutHighlight = recorder.events.compactMap {
            event -> CandidateRegion? in
            guard case .layoutChanged(let highlight, _, _, _, _)
                = event
            else { return nil }
            return highlight
        }.last
        // The user hits space before the dwell elapses: commit wins.
        focus.update(compositionState: .inactive)
        _ = await controller.tick()

        try await waitUntilTailTest {
            !recorder.translatedCommittedWords().isEmpty
        }
        let ended = recorder.endedEvents()
        XCTAssertEqual(ended.count, 1)
        XCTAssertEqual(ended.first?.reason, .committed)
        XCTAssertEqual(ended.first?.immediate, false)

        let pending = recorder.pendingCommittedWords()
        XCTAssertEqual(pending.count, 1)
        XCTAssertEqual(pending.first?.sourceText, "你好")
        let translated = recorder.translatedCommittedWords()
        XCTAssertEqual(translated.count, 1)
        XCTAssertEqual(translated.first?.id, pending.first?.id)
        XCTAssertEqual(translated.first?.sourceText, "你好")
        XCTAssertEqual(translated.first?.translation, "hello")
        // The committed-word card re-anchors at the last published
        // candidate highlight.
        if let layoutHighlight {
            XCTAssertEqual(
                translated.first?.anchorRect,
                layoutHighlight.cgRect
            )
        }
    }

    func testCommittedWordsDoNotCancelEachOther() async throws {
        let focus = TailFocus()
        let candidates = TailCandidates()
        let engine = TailTranslationEngine()
        engine.setDelay(.milliseconds(600), for: "你好")
        let controller = makeTailController(
            focus: focus,
            candidates: candidates,
            engine: engine
        )
        let recorder = MonitoringEventRecorder()
        let events = await controller.events
        let collector = Task {
            for await event in events {
                recorder.record(event)
            }
        }
        defer { collector.cancel() }

        // Commit word 1 before any translation exists.
        _ = await controller.tick()
        focus.update(compositionState: .inactive)
        _ = await controller.tick()
        // Immediately type and commit word 2: the in-flight translation of
        // word 1 must keep running (no Last-Wins cancellation anymore).
        focus.update(compositionState: .composing)
        candidates.setRow(["世界", "世纪"], selectedIndex: 0)
        _ = await controller.tick()
        focus.update(compositionState: .inactive)
        _ = await controller.tick()

        try await waitUntilTailTest(timeout: 5) {
            recorder.translatedCommittedWords().count >= 2
        }
        let translated = recorder.translatedCommittedWords()
        XCTAssertEqual(translated.count, 2)
        XCTAssertEqual(
            Set(translated.map(\.sourceText)),
            ["你好", "世界"]
        )
        XCTAssertEqual(
            Set(translated.map(\.id)).count,
            2,
            "Each committed word must carry its own entry id"
        )
        XCTAssertTrue(recorder.failedCommittedWords().isEmpty)
        XCTAssertEqual(
            translated.first(where: { $0.sourceText == "你好" })?
                .translation,
            "hello"
        )
        XCTAssertEqual(
            translated.first(where: { $0.sourceText == "世界" })?
                .translation,
            "world"
        )
    }

    func testNewWordTranslationDoesNotCancelCommittedWordTask()
        async throws
    {
        let focus = TailFocus()
        let candidates = TailCandidates()
        let engine = TailTranslationEngine()
        engine.setDelay(.milliseconds(500), for: "你好")
        let controller = makeTailController(
            focus: focus,
            candidates: candidates,
            engine: engine
        )
        await controller.setCandidateDwellDuration(0.05)
        let recorder = MonitoringEventRecorder()
        let events = await controller.events
        let collector = Task {
            for await event in events {
                recorder.record(event)
            }
        }
        defer { collector.cancel() }

        // Commit word 1 before any translation exists; its committed-word
        // translation lags.
        _ = await controller.tick()
        focus.update(compositionState: .inactive)
        _ = await controller.tick()
        // Word 2 is typed and completes its own translation quickly.
        focus.update(compositionState: .composing)
        candidates.setRow(["世界", "世纪"], selectedIndex: 0)
        _ = await controller.tick()
        try await Task.sleep(for: .milliseconds(90))
        _ = await controller.tick()

        try await waitUntilTailTest {
            !recorder.normalResults().isEmpty
        }
        // The lagging committed-word task must still publish into its own
        // card; a newer word's translation never supersedes it.
        try await waitUntilTailTest(timeout: 5) {
            recorder.translatedCommittedWords().count == 1
        }
        let translated = recorder.translatedCommittedWords().first
        XCTAssertEqual(translated?.sourceText, "你好")
        XCTAssertEqual(translated?.translation, "hello")
        XCTAssertEqual(
            recorder.normalResults().last?.first?.candidateText,
            "世界"
        )
    }

    func testCommittedWordTranslationCanBeDisabled() async throws {
        let focus = TailFocus()
        let candidates = TailCandidates()
        let engine = TailTranslationEngine(
            defaultDelay: .milliseconds(80)
        )
        let controller = makeTailController(
            focus: focus,
            candidates: candidates,
            engine: engine
        )
        await controller.setTailCompletionEnabled(false)
        let enabled = await controller.configuredTailCompletionEnabled
        XCTAssertFalse(enabled)
        let recorder = MonitoringEventRecorder()
        let events = await controller.events
        let collector = Task {
            for await event in events {
                recorder.record(event)
            }
        }
        defer { collector.cancel() }

        _ = await controller.tick()
        focus.update(compositionState: .inactive)
        _ = await controller.tick()

        // The commit still ends the session, but no committed-word card or
        // translation runs.
        try await waitUntilTailTest {
            !recorder.endedEvents().isEmpty
        }
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertTrue(
            recorder.committedWordEvents().isEmpty,
            "A disabled committed-word queue must stay silent"
        )
        XCTAssertEqual(recorder.endedEvents().count, 1)
        XCTAssertEqual(recorder.endedEvents().first?.reason, .committed)
    }

    func testCommittedWordAlreadyTranslatedPublishesImmediately()
        async throws
    {
        let focus = TailFocus()
        let candidates = TailCandidates()
        let controller = makeTailController(
            focus: focus,
            candidates: candidates,
            engine: TailTranslationEngine()
        )
        await controller.setCandidateDwellDuration(0.05)
        let recorder = MonitoringEventRecorder()
        let events = await controller.events
        let collector = Task {
            for await event in events {
                recorder.record(event)
            }
        }
        defer { collector.cancel() }

        // Let the dwell complete and the translation publish.
        _ = await controller.tick()
        try await Task.sleep(for: .milliseconds(90))
        _ = await controller.tick()
        try await waitUntilTailTest {
            !recorder.normalResults().isEmpty
        }
        // Now commit: the word already has a translation, so the queue
        // resolves it instantly from the just-published result.
        focus.update(compositionState: .inactive)
        _ = await controller.tick()

        try await waitUntilTailTest {
            !recorder.translatedCommittedWords().isEmpty
        }
        let translated = recorder.translatedCommittedWords().first
        XCTAssertEqual(translated?.sourceText, "你好")
        XCTAssertEqual(translated?.translation, "hello")
        XCTAssertTrue(
            recorder.pendingCommittedWords().isEmpty,
            "A cache hit must not announce a placeholder card"
        )
        XCTAssertEqual(recorder.endedEvents().first?.reason, .committed)
        XCTAssertEqual(
            recorder.endedEvents().first?.immediate,
            false
        )
    }

    // MARK: Background pre-translation limit

    func testBackgroundIndicesPrefersNearestCandidates() {
        XCTAssertEqual(
            CandidateTranslationPipeline.backgroundIndices(
                candidateCount: 9,
                selectedIndex: 4,
                limit: 2
            ),
            [3, 5]
        )
        XCTAssertEqual(
            CandidateTranslationPipeline.backgroundIndices(
                candidateCount: 5,
                selectedIndex: 0,
                limit: 2
            ),
            [1, 2]
        )
        XCTAssertEqual(
            CandidateTranslationPipeline.backgroundIndices(
                candidateCount: 5,
                selectedIndex: 2,
                limit: nil
            ),
            [0, 1, 3, 4]
        )
        XCTAssertEqual(
            CandidateTranslationPipeline.backgroundIndices(
                candidateCount: 5,
                selectedIndex: 2,
                limit: 0
            ),
            []
        )
        XCTAssertEqual(
            CandidateTranslationPipeline.backgroundIndices(
                candidateCount: 1,
                selectedIndex: 0,
                limit: 2
            ),
            []
        )
    }

    func testPipelineLimitsBackgroundTranslation() async {
        let engine = TailTranslationEngine()
        let candidates = [
            Candidate(text: "一"),
            Candidate(text: "二"),
            Candidate(text: "三"),
            Candidate(text: "四"),
            Candidate(text: "五"),
        ]
        let presentations =
            await CandidateTranslationPipeline.translate(
                candidates,
                selectedIndex: 2,
                mode: .modelFirst,
                target: .japanese,
                configurationToken: "background-limit-test",
                router: SmartRouter(
                    dictionary: EmptyTailDictionary(),
                    translation: engine
                ),
                memo: TranslationMemo(diskCacheURL: nil),
                backgroundCandidateLimit: 2
            )

        XCTAssertEqual(
            Set(engine.requestedTexts),
            ["三", "二", "四"],
            "Only the selected candidate plus the two nearest may be translated"
        )
        XCTAssertEqual(presentations[2].translation, "three")
        XCTAssertEqual(presentations[1].translation, "two")
        XCTAssertEqual(presentations[3].translation, "four")
        XCTAssertNil(presentations[0].translation)
        XCTAssertNil(presentations[4].translation)
    }

    func testControllerForwardsBackgroundCandidateLimit()
        async throws
    {
        let candidates = TailCandidates()
        candidates.setRow(
            ["一", "二", "三", "四", "五"],
            selectedIndex: 1
        )
        let engine = TailTranslationEngine()
        let controller = makeTailController(
            focus: TailFocus(),
            candidates: candidates,
            engine: engine
        )
        await controller.setBackgroundCandidateLimit(2)
        let configured =
            await controller.configuredBackgroundCandidateLimit
        XCTAssertEqual(configured, 2)
        await controller.setTranslationScope(.row)
        await controller.setCandidateDwellDuration(0.05)
        let recorder = MonitoringEventRecorder()
        let events = await controller.events
        let collector = Task {
            for await event in events {
                recorder.record(event)
            }
        }
        defer { collector.cancel() }

        _ = await controller.tick()
        try await Task.sleep(for: .milliseconds(90))
        _ = await controller.tick()

        try await waitUntilTailTest {
            !recorder.normalResults().isEmpty
        }
        // Row scope translates the first 4 candidates; the selected index 1
        // plus at most 2 nearest background candidates are requested.
        XCTAssertEqual(
            Set(engine.requestedTexts),
            ["二", "一", "三"]
        )
    }

}
