import CoreGraphics
import Foundation
import PinyinLensCore
import os
import XCTest

@testable import PinyinLensMac

// MARK: - Fakes

/// Focus fake with configurable pre-caret text so the committed-word diff
/// can be exercised end to end.
private final class QueueFocus: FocusReading, @unchecked Sendable {
    private let state = OSAllocatedUnfairLock<FocusSnapshot>(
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
        textBeforeCaret: String? = nil,
        caretLocation: Int? = nil,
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
                processIdentifier: processIdentifier,
                caretLocation: caretLocation,
                textBeforeCaret: textBeforeCaret
            )
        }
    }
}

private final class QueueCandidates: AXCandidateReading,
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
            text: "东",
            visibleTexts: ["东", "冬"],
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

private struct QueueCandidateRouter: CandidateReaderRouting {
    let candidates: QueueCandidates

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

private struct QueueInputSource: InputSourceReading {
    @MainActor
    func currentInputSource() -> ActiveInputSource {
        ActiveInputSource(
            id: "com.apple.inputmethod.SCIM.ITABC",
            kind: .applePinyin
        )
    }
}

private struct EmptyQueueDictionary: DictionaryEngine {
    func lookup(
        _ request: TranslationRequest
    ) async throws -> TranslationResult? {
        nil
    }
}

private final class QueueTranslationEngine: TranslationEngine,
    @unchecked Sendable
{
    private let delays = OSAllocatedUnfairLock<[String: Duration]>(
        initialState: [:]
    )
    private let defaultDelay: Duration
    private let requested = OSAllocatedUnfairLock<[String]>(
        initialState: []
    )
    private let nilResults = OSAllocatedUnfairLock<Set<String>>(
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
        if nilResults.withLock({ $0.contains(text) }) {
            return nil
        }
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
        case "东": "east"
        case "南": "south"
        case "西": "west"
        case "北": "north"
        case "中": "center"
        case "学习": "study"
        default: "word"
        }
    }

    func setDelay(_ delay: Duration, for text: String) {
        delays.withLock { $0[text] = delay }
    }

    func fail(_ text: String) {
        nilResults.withLock { $0.insert(text) }
    }

    var requestedTexts: [String] {
        requested.withLock { $0 }
    }
}

private final class QueueEventRecorder: Sendable {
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
}

private enum QueueTestWaitError: Error {
    case timedOut
}

private func waitUntilQueueTest(
    timeout: TimeInterval = 3,
    _ condition: @escaping @Sendable () -> Bool
) async throws {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if condition() { return }
        try await Task.sleep(for: .milliseconds(10))
    }
    XCTFail("timed out waiting for condition")
    throw QueueTestWaitError.timedOut
}

private func makeQueueController(
    focus: QueueFocus,
    candidates: QueueCandidates,
    engine: QueueTranslationEngine
) -> MonitoringController {
    MonitoringController(
        router: SmartRouter(
            dictionary: EmptyQueueDictionary(),
            translation: engine
        ),
        inputSource: QueueInputSource(),
        focus: focus,
        candidateReaders: QueueCandidateRouter(candidates: candidates),
        accessibilityIsTrusted: { true },
        secureInputIsEnabled: { false }
    )
}

/// Drives one full candidate session and commits the observed candidate.
private func commitOneWord(
    controller: MonitoringController,
    focus: QueueFocus,
    candidates: QueueCandidates,
    row: [String],
    textBeforeCaretBefore: String? = nil,
    caretLocationBefore: Int? = nil,
    textBeforeCaretAfter: String? = nil,
    caretLocationAfter: Int? = nil
) async {
    candidates.setRow(row, selectedIndex: 0)
    focus.update(
        compositionState: .composing,
        textBeforeCaret: textBeforeCaretBefore,
        caretLocation: caretLocationBefore
    )
    _ = await controller.tick()
    focus.update(
        compositionState: .inactive,
        textBeforeCaret: textBeforeCaretAfter,
        caretLocation: caretLocationAfter
    )
    _ = await controller.tick()
}

// MARK: - Tests

final class CommittedWordQueueMonitoringTests: XCTestCase {
    // MARK: Concurrency

    func testThreeCommittedWordsTranslateConcurrently() async throws {
        let focus = QueueFocus()
        let candidates = QueueCandidates()
        let engine = QueueTranslationEngine(
            defaultDelay: .milliseconds(200)
        )
        let controller = makeQueueController(
            focus: focus,
            candidates: candidates,
            engine: engine
        )
        let recorder = QueueEventRecorder()
        let events = await controller.events
        let collector = Task {
            for await event in events {
                recorder.record(event)
            }
        }
        defer { collector.cancel() }

        // Commit word A, then B, then C — all before the first translation
        // finishes. None of them may cancel another. The document grows
        // with every commit, so each session diffs against the previous
        // commit's result.
        await commitOneWord(
            controller: controller,
            focus: focus,
            candidates: candidates,
            row: ["东", "冬"],
            textBeforeCaretBefore: "今天",
            caretLocationBefore: 2,
            textBeforeCaretAfter: "今天东",
            caretLocationAfter: 3
        )
        await commitOneWord(
            controller: controller,
            focus: focus,
            candidates: candidates,
            row: ["南", "男"],
            textBeforeCaretBefore: "今天东",
            caretLocationBefore: 3,
            textBeforeCaretAfter: "今天东南",
            caretLocationAfter: 4
        )
        await commitOneWord(
            controller: controller,
            focus: focus,
            candidates: candidates,
            row: ["西", "吸"],
            textBeforeCaretBefore: "今天东南",
            caretLocationBefore: 4,
            textBeforeCaretAfter: "今天东南西",
            caretLocationAfter: 5
        )

        try await waitUntilQueueTest(timeout: 5) {
            recorder.translatedCommittedWords().count == 3
        }
        let pending = recorder.pendingCommittedWords()
        let translated = recorder.translatedCommittedWords()
        let failed = recorder.failedCommittedWords()
        XCTAssertEqual(pending.count, 3)
        XCTAssertEqual(failed.count, 0)
        XCTAssertEqual(
            Set(pending.map(\.id)),
            Set(translated.map(\.id)),
            "Every placeholder card must be filled by its own id"
        )
        XCTAssertEqual(
            Set(translated.map(\.sourceText)),
            ["东", "南", "西"]
        )
        let translationsByWord = Dictionary(
            uniqueKeysWithValues: translated.map {
                ($0.sourceText, $0.translation)
            }
        )
        XCTAssertEqual(translationsByWord["东"], "east")
        XCTAssertEqual(translationsByWord["南"], "south")
        XCTAssertEqual(translationsByWord["西"], "west")
        XCTAssertEqual(
            Set(engine.requestedTexts),
            ["东", "南", "西"],
            "Each committed word is requested exactly once"
        )
        XCTAssertEqual(recorder.endedEvents().count, 3)
        XCTAssertTrue(
            recorder.endedEvents().allSatisfy { $0.reason == .committed }
        )
    }

    func testQueueEvictsOldestBeyondMaximumConcurrent() async throws {
        let focus = QueueFocus()
        let candidates = QueueCandidates()
        let engine = QueueTranslationEngine(
            defaultDelay: .milliseconds(300)
        )
        let controller = makeQueueController(
            focus: focus,
            candidates: candidates,
            engine: engine
        )
        let recorder = QueueEventRecorder()
        let events = await controller.events
        let collector = Task {
            for await event in events {
                recorder.record(event)
            }
        }
        defer { collector.cancel() }

        // Commit five words rapidly: the oldest entry must be cancelled and
        // removed once more than four are in flight.
        for row in [["东", "冬"], ["南", "男"], ["西", "吸"], ["北", "贝"], ["中", "种"]] {
            await commitOneWord(
                controller: controller,
                focus: focus,
                candidates: candidates,
                row: row
            )
        }

        try await waitUntilQueueTest(timeout: 5) {
            recorder.translatedCommittedWords().count == 4
        }
        XCTAssertEqual(recorder.pendingCommittedWords().count, 5)
        let failed = recorder.failedCommittedWords()
        XCTAssertEqual(failed.count, 1)
        XCTAssertEqual(
            failed.first?.sourceText,
            "东",
            "The oldest in-flight committed word must be evicted"
        )
        let translated = recorder.translatedCommittedWords()
        XCTAssertEqual(
            Set(translated.map(\.sourceText)),
            ["南", "西", "北", "中"]
        )
        XCTAssertFalse(
            translated.contains { $0.id == failed.first?.id },
            "An evicted entry must never publish a translation"
        )
    }

    // MARK: Cancellation semantics

    func testContextChangedCancelsAllCommittedWordTranslations()
        async throws
    {
        let focus = QueueFocus()
        let candidates = QueueCandidates()
        let engine = QueueTranslationEngine(
            defaultDelay: .milliseconds(300)
        )
        let controller = makeQueueController(
            focus: focus,
            candidates: candidates,
            engine: engine
        )
        let recorder = QueueEventRecorder()
        let events = await controller.events
        let collector = Task {
            for await event in events {
                recorder.record(event)
            }
        }
        defer { collector.cancel() }

        // Commit word A; its translation stays in flight.
        await commitOneWord(
            controller: controller,
            focus: focus,
            candidates: candidates,
            row: ["东", "冬"]
        )
        try await Task.sleep(for: .milliseconds(50))
        // Start typing word B so a session is active when the app switches.
        candidates.setRow(["南", "男"], selectedIndex: 0)
        focus.update(compositionState: .composing)
        _ = await controller.tick()
        // Switch applications: new host process, candidate bar gone.
        focus.update(
            compositionState: .composing,
            processIdentifier: 9999
        )
        candidates.setMissing(true)
        candidates.setMissReason(.candidateEnded)
        _ = await controller.tick()

        try await waitUntilQueueTest {
            !recorder.endedEvents().isEmpty
        }
        XCTAssertEqual(recorder.endedEvents().last?.reason, .contextChanged)
        // The in-flight committed word must never publish after the switch.
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(
            recorder.pendingCommittedWords().count,
            1,
            "The placeholder was announced before the switch"
        )
        XCTAssertTrue(
            recorder.translatedCommittedWords().isEmpty,
            "contextChanged must cancel every in-flight committed word"
        )
        XCTAssertTrue(recorder.failedCommittedWords().isEmpty)
    }

    func testDisablingCancelsInFlightCommittedWords() async throws {
        let focus = QueueFocus()
        let candidates = QueueCandidates()
        let engine = QueueTranslationEngine(
            defaultDelay: .milliseconds(300)
        )
        let controller = makeQueueController(
            focus: focus,
            candidates: candidates,
            engine: engine
        )
        let recorder = QueueEventRecorder()
        let events = await controller.events
        let collector = Task {
            for await event in events {
                recorder.record(event)
            }
        }
        defer { collector.cancel() }

        await commitOneWord(
            controller: controller,
            focus: focus,
            candidates: candidates,
            row: ["东", "冬"]
        )
        try await waitUntilQueueTest {
            !recorder.pendingCommittedWords().isEmpty
        }
        await controller.setCommittedWordTranslationEnabled(false)
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertTrue(recorder.translatedCommittedWords().isEmpty)
    }

    func testTailCompletionAliasControlsCommittedWordTranslation()
        async
    {
        let controller = makeQueueController(
            focus: QueueFocus(),
            candidates: QueueCandidates(),
            engine: QueueTranslationEngine()
        )
        await controller.setTailCompletionEnabled(false)
        var enabled = await controller.configuredTailCompletionEnabled
        XCTAssertFalse(enabled)
        await controller.setCommittedWordTranslationEnabled(true)
        enabled = await controller.configuredTailCompletionEnabled
        XCTAssertTrue(enabled)
        await controller.setCommittedWordTranslationEnabled(false)
        enabled = await controller.configuredTailCompletionEnabled
        XCTAssertFalse(enabled)
    }

    // MARK: Cache fast paths

    func testCommittedWordMemoHitDoesNotRequestAgain() async throws {
        let focus = QueueFocus()
        let candidates = QueueCandidates()
        let engine = QueueTranslationEngine()
        let controller = makeQueueController(
            focus: focus,
            candidates: candidates,
            engine: engine
        )
        // Pre-seed the memo with the exact key the committed-word worker
        // uses (default mode/token/target).
        let key = TranslationMemoKey(
            text: "东",
            direction: TranslationDirection(target: .english),
            mode: .dictionaryFirst,
            configuration: "target=en",
            includesAlternatives: false
        )
        _ = try await controller.translationMemo.resolve(for: key) {
            TranslationResult(text: "memo-hit")
        }
        let recorder = QueueEventRecorder()
        let events = await controller.events
        let collector = Task {
            for await event in events {
                recorder.record(event)
            }
        }
        defer { collector.cancel() }

        await commitOneWord(
            controller: controller,
            focus: focus,
            candidates: candidates,
            row: ["东", "冬"]
        )

        try await waitUntilQueueTest {
            !recorder.translatedCommittedWords().isEmpty
        }
        let translated = recorder.translatedCommittedWords().first
        XCTAssertEqual(translated?.sourceText, "东")
        XCTAssertEqual(translated?.translation, "memo-hit")
        XCTAssertTrue(
            engine.requestedTexts.isEmpty,
            "A memo hit must never reach the translation engine"
        )
    }

    // MARK: Diff-based correction and cancellation

    func testCommittedWordDiffCorrectsHalfObservedCandidate()
        async throws
    {
        let focus = QueueFocus()
        let candidates = QueueCandidates()
        let engine = QueueTranslationEngine()
        let controller = makeQueueController(
            focus: focus,
            candidates: candidates,
            engine: engine
        )
        let recorder = QueueEventRecorder()
        let events = await controller.events
        let collector = Task {
            for await event in events {
                recorder.record(event)
            }
        }
        defer { collector.cancel() }

        // Polling samples only the first half "学" of the composition.
        candidates.setRow(["学", "穴"], selectedIndex: 0)
        focus.update(
            compositionState: .composing,
            textBeforeCaret: "今天",
            caretLocation: 2
        )
        _ = await controller.tick()
        // The user commits the full word "学习".
        focus.update(
            compositionState: .inactive,
            textBeforeCaret: "今天学习",
            caretLocation: 4
        )
        _ = await controller.tick()

        try await waitUntilQueueTest {
            !recorder.translatedCommittedWords().isEmpty
        }
        let translated = recorder.translatedCommittedWords().first
        XCTAssertEqual(
            translated?.sourceText,
            "学习",
            "The on-screen diff must correct the half-observed candidate"
        )
        XCTAssertEqual(translated?.translation, "study")
        XCTAssertFalse(engine.requestedTexts.contains("学"))
        XCTAssertTrue(engine.requestedTexts.contains("学习"))
    }

    func testEscCancellationWithReadableTextEmitsCancelledWithoutQueue()
        async throws
    {
        let focus = QueueFocus()
        let candidates = QueueCandidates()
        let engine = QueueTranslationEngine()
        let controller = makeQueueController(
            focus: focus,
            candidates: candidates,
            engine: engine
        )
        let recorder = QueueEventRecorder()
        let events = await controller.events
        let collector = Task {
            for await event in events {
                recorder.record(event)
            }
        }
        defer { collector.cancel() }

        candidates.setRow(["你好", "拟好"], selectedIndex: 0)
        focus.update(
            compositionState: .composing,
            textBeforeCaret: "今天",
            caretLocation: 2
        )
        _ = await controller.tick()
        // Esc: composition ends but the text before the caret is unchanged.
        focus.update(
            compositionState: .inactive,
            textBeforeCaret: "今天",
            caretLocation: 2
        )
        _ = await controller.tick()

        try await waitUntilQueueTest {
            !recorder.endedEvents().isEmpty
        }
        let ended = recorder.endedEvents().first
        XCTAssertEqual(ended?.reason, .cancelled)
        XCTAssertEqual(ended?.immediate, true)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertTrue(
            recorder.committedWordEvents().isEmpty,
            "A confirmed Esc cancellation must not queue any word"
        )
        XCTAssertTrue(engine.requestedTexts.isEmpty)
    }

    func testHostWithoutTextReadsFallsBackToLastCandidate()
        async throws
    {
        let focus = QueueFocus()
        let candidates = QueueCandidates()
        let engine = QueueTranslationEngine()
        let controller = makeQueueController(
            focus: focus,
            candidates: candidates,
            engine: engine
        )
        let recorder = QueueEventRecorder()
        let events = await controller.events
        let collector = Task {
            for await event in events {
                recorder.record(event)
            }
        }
        defer { collector.cancel() }

        // The host never exposes pre-caret text: degrade to the last
        // highlighted candidate.
        await commitOneWord(
            controller: controller,
            focus: focus,
            candidates: candidates,
            row: ["你好", "拟好"]
        )

        try await waitUntilQueueTest {
            !recorder.translatedCommittedWords().isEmpty
        }
        let translated = recorder.translatedCommittedWords().first
        XCTAssertEqual(translated?.sourceText, "你好")
        XCTAssertEqual(translated?.translation, "hello")
    }

    // MARK: Failure handling

    func testCommittedWordTranslationFailureEmitsFailed() async throws {
        let focus = QueueFocus()
        let candidates = QueueCandidates()
        let engine = QueueTranslationEngine()
        engine.fail("东")
        let controller = makeQueueController(
            focus: focus,
            candidates: candidates,
            engine: engine
        )
        let recorder = QueueEventRecorder()
        let events = await controller.events
        let collector = Task {
            for await event in events {
                recorder.record(event)
            }
        }
        defer { collector.cancel() }

        await commitOneWord(
            controller: controller,
            focus: focus,
            candidates: candidates,
            row: ["东", "冬"]
        )

        try await waitUntilQueueTest {
            !recorder.failedCommittedWords().isEmpty
        }
        let failed = recorder.failedCommittedWords().first
        XCTAssertEqual(failed?.sourceText, "东")
        XCTAssertTrue(recorder.translatedCommittedWords().isEmpty)
        let pending = recorder.pendingCommittedWords()
        XCTAssertEqual(pending.count, 1)
        XCTAssertEqual(pending.first?.id, failed?.id)
    }
}
