import CoreGraphics
import Dispatch
import Foundation
import PinyinLensCore
import OSLog

let monitoringLogger = Logger(
    subsystem: "com.local.pinyinlens",
    category: "Monitoring"
)

public actor MonitoringController {
    let inputSource: any InputSourceReading
    let focus: any FocusReading
    public nonisolated let focusQueryGate: FocusQueryGate
    let candidateReaders: any CandidateReaderRouting
    let hostAccessibilityActivator: any HostAccessibilityActivating
    let accessibilityIsTrusted: @Sendable () -> Bool
    let secureInputIsEnabled: @Sendable () -> Bool
    let translationTextInserter: any TranslationTextInserting
    let ownProcessIdentifier: pid_t
    let router: SmartRouter
    let stream: AsyncStream<MonitoringEvent>
    let continuation: AsyncStream<MonitoringEvent>.Continuation
    let translationMemo: TranslationMemo
    var task: Task<Void, Never>?
    var translationTask: Task<Void, Never>?
    var mode: TranslationMode = .dictionaryFirst
    var translationTarget: TranslationTarget = .english
    var translationScope: CandidateTranslationScope = .selected
    var showsPartsOfSpeech = true
    var maximumTranslationCount = 4
    var candidateDwellNanoseconds: UInt64 = 100_000_000
    var translationConfigurationToken = "target=en"
    var typingTracker = TypingActivityTracker()
    var handledRevision: UInt64?
    var dwellDetectedAt: ContinuousClock.Instant?
    var translationStartedAt: ContinuousClock.Instant?
    var candidateChangedAtNanoseconds: UInt64?
    var dwellConfirmedAtNanoseconds: UInt64?
    var translationAttempts: UInt64 = 0
    var cancelledTranslationAttempts: UInt64 = 0
    var lastPermissionCheck: UInt64 = 0
    var lastStatus = ""
    var cachedInputSource: ActiveInputSource?
    var lastInputSourceCheck: UInt64 = 0
    var lastReportedInputMethod: InputMethodIdentity?
    var candidateSessionActive = false
    var candidateHostProcessIdentifier: pid_t?
    var latestInputCaretRect: CGRect?
    var latestInputFieldRect: CGRect?
    var latestCandidateSurfaceFrame: CGRect?
    var latestCandidateLayoutOrientation: CandidateLayoutOrientation = .unknown
    var lastPublishedLayout: CandidateLayoutSnapshot?
    var selectedCandidateIndex: Int?
    var selectedCandidateIndexIsExact = false
    var latestCandidateHighlight: CandidateRegion?
    var insertionOffer: TranslationChoiceOffer?
    var insertionHostProcessIdentifier: pid_t?
    var dictionaryPrefetchRevision: UInt64?
    var dictionaryPrefetchTasks: [Int: Task<TranslationResult?, Never>] = [:]
    var cachedPrefetchResults: [Int: TranslationResult] = [:]
    var candidateMissDebouncer = CandidateMissDebouncer()
    var compositionTransitions = CompositionTransitionTracker()
    var hostAccessibilityAttempts: [HostProcessSession: HostAccessibilityAttempt] = [:]

    // MARK: Committed-word translation queue (fast typing commit catch-up)

    /// Last highlighted candidate text observed in the active session.
    var lastObservedSelectedText: String?
    /// Selected candidate text that produced a translation in the current
    /// session. Reset when a new session starts.
    var sessionPublishedSelectedText: String?
    /// Revision at which that translation was published; nil when none.
    var sessionPublishedRevision: UInt64?
    /// Translation of the most recently published selected candidate. A
    /// commit of the same word resolves instantly from it without a new
    /// request.
    var latestPublishedTranslation: TranslationResult?
    var enablesCommittedWordTranslation = true

    /// Host process that owns the committed-word cards currently on
    /// screen. Idle polling (no active candidate session) treats a
    /// missing candidate bar as the normal state and must never
    /// invalidate the cards while focus stays in this host; only a host
    /// switch, permission loss, secure input, or monitoring stop may
    /// clear them via `.contextChanged`.
    var committedCardsHostProcessIdentifier: pid_t?

    /// Confirmation window for the async commit-lag recheck. Some input
    /// methods (Sogou, Electron, browsers) close the candidate bar before
    /// the text field receives the committed word; `resolveCommittedWordEnd`
    /// waits this long and re-reads the focus snapshot once before
    /// declaring a cancellation. Tests inject a smaller value.
    var committedTextRecheckDelayNanoseconds: UInt64 = 35_000_000

    /// Injects the async commit-lag recheck window (tests use a much
    /// smaller value to stay fast).
    func setCommittedTextRecheckDelay(_ nanoseconds: UInt64) {
        committedTextRecheckDelayNanoseconds = nanoseconds
    }

    /// Pre-caret text reference captured when the candidate session started;
    /// the committed-word diff at session end compares against it.
    var sessionStartTextBeforeCaret: String?
    var sessionStartCaretLocation: Int?
    /// Latest pre-caret observation. Used as the diff reference when the
    /// session-start read failed (the newest reference before commit).
    var lastTextBeforeCaret: String?
    var lastCaretLocation: Int?

    /// Latest committed-diff baseline text within the current host app,
    /// maintained alongside `sessionStartTextBeforeCaret` for mid-session
    /// commit detection while fast typing. It works as the diff fallback
    /// when the session-start read failed, and it advances every time a
    /// word is proven committed on screen so no word is ever queued twice.
    /// Valid only while the focus host stays the same; the host switch
    /// that invalidates it is tracked separately.
    var committedDiffBaselineText: String?
    /// Host process that owns `committedDiffBaselineText`. A focus-host
    /// switch resets the baseline because the new host's document is
    /// unrelated to the previous one.
    var committedDiffBaselineHostIdentifier: pid_t?

    /// One queued committed-word translation.
    struct CommittedWordEntry {
        let id: UUID
        let sourceText: String
        let anchorRect: CGRect?
        let geometry: CommittedWordPresentationGeometry
        var task: Task<Void, Never>?
    }
    /// In-flight committed-word translation tasks keyed by entry id. Tasks
    /// never cancel each other: only `.contextChanged` (app switch,
    /// monitoring stop, configuration change) cancels them all.
    var committedTranslationTasks: [UUID: CommittedWordEntry] = [:]
    /// Entry ids in commit order (oldest first) for bounded eviction.
    var committedTranslationOrder: [UUID] = []

    /// Upper bound for non-selected background pre-translation. `nil` keeps
    /// the unlimited historical behavior; serial engines (for example Apple
    /// system translation) should set a small limit such as 2 so queued
    /// background work cannot block the next word's selected translation.
    var backgroundCandidateLimit: Int?

    /// Maximum number of committed-word translations that may run at the
    /// same time. Beyond this the oldest queued entry is evicted.
    static let committedWordMaximumConcurrent = 6

    /// Grace period for a single committed-word translation.
    static let committedWordTimeout: Duration = .milliseconds(4_000)

    public init(router: SmartRouter) {
        self.init(router: router, rimeCandidateStore: nil)
    }

    public init(
        router: SmartRouter,
        rimeCandidateStore: RimeCandidateSnapshotStore?
    ) {
        self.init(
            router: router,
            inputSource: InputSourceMonitor(),
            focus: FocusMonitor(),
            candidateReaders:
                CandidateReaderConfiguration.standard(
                    rimeCandidateStore: rimeCandidateStore
                ),
            hostAccessibilityActivator:
                AXHostAccessibilityActivator(),
            accessibilityIsTrusted: {
                FocusMonitor.isAccessibilityTrusted()
            },
            secureInputIsEnabled: {
                FocusMonitor.isSecureInputEnabled()
            },
            translationTextInserter: SystemTranslationTextInserter(),
            translationMemo: TranslationMemo()
        )
    }

    init(
        router: SmartRouter,
        inputSource: any InputSourceReading,
        focus: any FocusReading,
        candidateReaders: any CandidateReaderRouting,
        hostAccessibilityActivator:
            any HostAccessibilityActivating =
            DisabledHostAccessibilityActivator(),
        accessibilityIsTrusted: @escaping @Sendable () -> Bool,
        secureInputIsEnabled: @escaping @Sendable () -> Bool,
        translationTextInserter: any TranslationTextInserting =
            SystemTranslationTextInserter(),
        ownProcessIdentifier: pid_t =
            ProcessInfo.processInfo.processIdentifier,
        focusQueryGate: FocusQueryGate = FocusQueryGate(),
        translationMemo: TranslationMemo? = nil
    ) {
        self.inputSource = inputSource
        self.focus = focus
        self.focusQueryGate = focusQueryGate
        self.candidateReaders = candidateReaders
        self.hostAccessibilityActivator =
            hostAccessibilityActivator
        self.accessibilityIsTrusted = accessibilityIsTrusted
        self.secureInputIsEnabled = secureInputIsEnabled
        self.translationTextInserter = translationTextInserter
        self.ownProcessIdentifier = ownProcessIdentifier
        self.router = router
        // Injectable init defaults to an isolated, disk-disabled memo so test
        // runs never touch the user's persistent translation cache. The
        // production init passes a disk-enabled memo explicitly.
        self.translationMemo =
            translationMemo ?? TranslationMemo(diskCacheURL: nil)
        let pair = AsyncStream.makeStream(of: MonitoringEvent.self)
        self.stream = pair.stream
        self.continuation = pair.continuation
    }

    public var events: AsyncStream<MonitoringEvent> {
        stream
    }

    public func setMode(_ mode: TranslationMode) {
        guard self.mode != mode else { return }
        self.mode = mode
        invalidateCandidate(immediate: true)
    }

    public func setTranslationTarget(
        _ target: TranslationTarget
    ) {
        guard translationTarget != target else { return }
        translationTarget = target
        invalidateCandidate(immediate: true)
    }

    /// Dwell bounds match the UI slider (50–300 ms shown, with headroom down
    /// to 30 ms) so a 50 ms setting is never silently clamped to 80 ms.
    public static let candidateDwellDurationRange = 0.03...0.3

    public func setCandidateDwellDuration(_ seconds: Double) {
        guard seconds.isFinite else { return }
        let clamped = min(
            max(seconds, Self.candidateDwellDurationRange.lowerBound),
            Self.candidateDwellDurationRange.upperBound
        )
        candidateDwellNanoseconds = UInt64(clamped * 1_000_000_000)
    }

    var configuredCandidateDwellNanoseconds: UInt64 {
        candidateDwellNanoseconds
    }

    /// Enables or disables fast-typing committed-word translation (the
    /// on-screen word catch-up queue). Enabled by default. Disabling also
    /// cancels every in-flight committed-word translation.
    public func setCommittedWordTranslationEnabled(_ enabled: Bool) {
        guard enablesCommittedWordTranslation != enabled else { return }
        enablesCommittedWordTranslation = enabled
        if !enabled {
            cancelAllCommittedWordTranslations()
        }
    }

    /// Backward-compatible alias for
    /// `setCommittedWordTranslationEnabled(_:)`.
    public func setTailCompletionEnabled(_ enabled: Bool) {
        setCommittedWordTranslationEnabled(enabled)
    }

    var configuredTailCompletionEnabled: Bool {
        enablesCommittedWordTranslation
    }

    /// Limits how many non-selected candidates are pre-translated in the
    /// background. Use a small value (for example 2) for serial engines such
    /// as Apple system translation; `nil` restores unlimited behavior.
    public func setBackgroundCandidateLimit(_ limit: Int?) {
        let clamped = limit.map { max(0, $0) }
        guard backgroundCandidateLimit != clamped else { return }
        backgroundCandidateLimit = clamped
    }

    var configuredBackgroundCandidateLimit: Int? {
        backgroundCandidateLimit
    }

    public func setTranslationScope(
        _ scope: CandidateTranslationScope
    ) {
        guard translationScope != scope else { return }
        translationScope = scope
        invalidateCandidate(immediate: true)
    }

    public func setMaximumTranslationCount(_ count: Int) {
        let clamped = min(
            max(
                count,
                CandidateTranslationPipeline
                    .maximumTranslationCountRange.lowerBound
            ),
            CandidateTranslationPipeline
                .maximumTranslationCountRange.upperBound
        )
        guard maximumTranslationCount != clamped else { return }
        maximumTranslationCount = clamped
        invalidateCandidate(immediate: true)
    }

    var configuredMaximumTranslationCount: Int {
        maximumTranslationCount
    }

    public func setShowsPartsOfSpeech(_ enabled: Bool) {
        guard showsPartsOfSpeech != enabled else { return }
        showsPartsOfSpeech = enabled
        invalidateCandidate(immediate: true)
    }

    var configuredShowsPartsOfSpeech: Bool {
        showsPartsOfSpeech
    }

    public func setTranslationConfigurationToken(_ token: String) async {
        guard token != translationConfigurationToken else { return }
        translationConfigurationToken = token
        invalidateCandidate(immediate: true)
        await translationMemo.clear()
    }

}
