import CoreGraphics
import Foundation
import PinyinLensCore

public struct CandidateRegion: Sendable, Equatable {
    public let x: Double
    public let y: Double
    public let width: Double
    public let height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    public var cgRect: CGRect {
        CGRect(x: x, y: y, width: width, height: height)
    }
}

struct CandidateMissDebouncer: Sendable {
    private let threshold: Int
    private var consecutiveMisses = 0

    init(threshold: Int = 2) {
        self.threshold = max(1, threshold)
    }

    mutating func observeCandidate() {
        consecutiveMisses = 0
    }

    mutating func observeMiss() -> Bool {
        consecutiveMisses += 1
        return consecutiveMisses >= threshold
    }

    mutating func reset() {
        consecutiveMisses = 0
    }
}

/// Edges of an IME composition lifecycle observed between two polls.
struct CompositionTransition: Sendable, Equatable {
    /// Any non-composing state moved into `.composing`: a new candidate
    /// session (or composition round) began.
    let started: Bool
    /// `.composing` moved back to `.inactive`: the composition ended.
    let ended: Bool
}

struct CompositionTransitionTracker: Sendable {
    private var previousState: TextCompositionState = .unknown

    mutating func observe(
        _ state: TextCompositionState
    ) -> CompositionTransition {
        let transition = CompositionTransition(
            started: previousState != .composing && state == .composing,
            ended: previousState == .composing && state == .inactive
        )
        previousState = state
        return transition
    }

    mutating func reset() {
        previousState = .unknown
    }
}

struct CandidatePollingPolicy: Sendable {
    /// Fast polling while candidates are actively changing so rapid typing
    /// detects the stable candidate with minimal delay.
    static let activeInterval: UInt64 = 25_000_000
    /// Idle (dwelling or between sessions) polling stays low-power.
    static let stableInterval: UInt64 = 80_000_000
    static let minimumPreDwellInterval: UInt64 = 10_000_000

    static func interval(
        isDwelling: Bool,
        nanosecondsUntilDwell: UInt64?
    ) -> UInt64 {
        guard !isDwelling else {
            return stableInterval
        }
        guard let nanosecondsUntilDwell else {
            return activeInterval
        }
        return min(
            activeInterval,
            max(
                minimumPreDwellInterval,
                nanosecondsUntilDwell
            )
        )
    }
}

/// Why a candidate session ended.
///
/// - `committed`: the candidate bar closed normally (or composition went from
///   `.composing` back to `.inactive`) while staying in the same host app with
///   a previously valid selected candidate — the word was accepted on screen.
/// - `cancelled`: the user explicitly cleared the pinyin or cancelled without
///   committing anything.
/// - `contextChanged`: focus/app switch, permission loss, secure input,
///   monitoring stop, or any other environment change ended the session.
public enum CandidateEndReason: Sendable, Equatable {
    case committed
    case cancelled
    case contextChanged
}

/// Input and candidate geometry captured when a word commits. The HUD uses
/// it when a committed card opens a panel that has no live preview, so the
/// card is placed relative to the real input line instead of the candidate
/// anchor alone.
public struct CommittedWordPresentationGeometry:
    Sendable, Equatable
{
    public let inputCaretRect: CGRect?
    public let inputFieldRect: CGRect?
    public let candidateSurfaceRect: CGRect?
    public let candidateLayoutOrientation: CandidateLayoutOrientation

    public init(
        inputCaretRect: CGRect? = nil,
        inputFieldRect: CGRect? = nil,
        candidateSurfaceRect: CGRect? = nil,
        candidateLayoutOrientation: CandidateLayoutOrientation = .unknown
    ) {
        self.inputCaretRect = inputCaretRect
        self.inputFieldRect = inputFieldRect
        self.candidateSurfaceRect = candidateSurfaceRect
        self.candidateLayoutOrientation = candidateLayoutOrientation
    }
}

public enum MonitoringEvent: Sendable {
    case status(String)
    case inputSourceChanged(InputMethodIdentity)
    case candidateChanged(revision: UInt64)
    case selectionChanged(index: Int, revision: UInt64)
    case layoutChanged(
        CandidateRegion,
        inputCaretRect: CGRect?,
        inputFieldRect: CGRect?,
        candidateSurfaceRect: CGRect?,
        candidateLayoutOrientation: CandidateLayoutOrientation
    )
    case candidateEnded(reason: CandidateEndReason, immediate: Bool)
    /// A word was committed on screen and its translation was queued. The
    /// HUD should show a placeholder card for `id` until
    /// `committedWordTranslated` or `committedWordFailed` arrives.
    case committedWordPending(
        id: UUID,
        sourceText: String,
        anchorRect: CGRect?,
        geometry: CommittedWordPresentationGeometry
    )
    /// The queued translation for a committed word finished. The HUD fills
    /// the placeholder card with `id` using `translation`.
    case committedWordTranslated(
        id: UUID,
        sourceText: String,
        translation: String,
        anchorRect: CGRect?,
        geometry: CommittedWordPresentationGeometry
    )
    /// The queued translation for a committed word failed or timed out. The
    /// HUD should remove the placeholder card with `id`.
    case committedWordFailed(id: UUID, sourceText: String)
    case results(
        [CandidateTranslationPresentation],
        CandidateRegion,
        inputCaretRect: CGRect?,
        inputFieldRect: CGRect?,
        candidateSurfaceRect: CGRect?,
        candidateLayoutOrientation: CandidateLayoutOrientation,
        revision: UInt64,
        isProgressive: Bool,
        isTailCompletion: Bool,
        sourceText: String?
    )
    case insertionOffer(TranslationChoiceOffer)
}

struct CandidateTrackingIdentity: Sendable, Equatable {
    let text: String
    let frame: CGRect

    static func make(
        scope: CandidateTranslationScope,
        selectedText: String,
        selectedFrame: CGRect,
        rowTexts: [String],
        rowFrame: CGRect
    ) -> CandidateTrackingIdentity {
        switch scope {
        case .selected:
            return CandidateTrackingIdentity(
                text: selectedText,
                frame: selectedFrame
            )
        case .row:
            return CandidateTrackingIdentity(
                text: rowTexts.joined(separator: "\u{1F}"),
                frame: rowFrame
            )
        }
    }
}

public struct CandidateTranslationOptionPresentation:
    Sendable, Equatable
{
    public let text: String
    public let partsOfSpeech: [PartOfSpeech]

    public init(text: String, partsOfSpeech: [PartOfSpeech]) {
        self.text = text
        self.partsOfSpeech =
            PartOfSpeech.singleEnglishWordKey(text) != nil
            ? PartOfSpeech.normalized(partsOfSpeech)
            : []
    }
}

public struct CandidateTranslationPresentation: Sendable, Equatable {
    public let index: Int
    public let candidateText: String
    public let translation: String?
    public let insertionOptions: [String]
    public let displayOptions: [CandidateTranslationOptionPresentation]
    public let isSelected: Bool

    public var hasTranslation: Bool {
        translation != nil
    }

    public init(
        index: Int,
        candidateText: String,
        translation: String?,
        insertionOptions: [String] = [],
        displayOptions: [CandidateTranslationOptionPresentation] = [],
        isSelected: Bool
    ) {
        self.index = index
        self.candidateText = candidateText
        self.translation = translation
        self.insertionOptions = insertionOptions
        self.displayOptions = displayOptions
        self.isSelected = isSelected
    }
}
