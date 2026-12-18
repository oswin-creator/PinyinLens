import CoreGraphics
import Foundation
import PinyinLensCore
import PinyinLensMac
import PinyinLensUI
import OSLog

private let hudLatencyLogger = Logger(
    subsystem: "com.local.pinyinlens",
    category: "HUD"
)

@MainActor
final class HUDEventCoordinator {
    private let hud: HUDController
    private let model: MainWindowModel
    private var displayedRevision: UInt64?
    private var candidateChangedAt: ContinuousClock.Instant?

    init(hud: HUDController, model: MainWindowModel) {
        self.hud = hud
        self.model = model
    }

    func candidateChanged() {
        candidateChangedAt = .now
        hud.beginUpdate()
    }

    func updateSelection(index: Int, revision: UInt64) {
        guard model.displayPreferences.translationScope == .row else {
            return
        }
        guard displayedRevision == revision else { return }
        hud.updateSelection(itemID: index)
    }

    func layoutChanged(
        highlight: CandidateRegion,
        inputCaretRect: CGRect?,
        inputFieldRect: CGRect?,
        candidateSurfaceRect: CGRect?,
        candidateLayoutOrientation:
            CandidateLayoutOrientation
    ) {
        // A previous word can still be visible before this candidate's
        // translation arrives. Forward its new position immediately.
        hud.updateLayout(
            screenRect: highlight.cgRect,
            inputCaretRect: inputCaretRect,
            inputFieldRect: inputFieldRect,
            candidateSurfaceRect: candidateSurfaceRect,
            candidateLayoutOrientation:
                candidateLayoutOrientation
        )
    }

    func candidateEnded(reason: CandidateEndReason, immediate: Bool) {
        // The monitoring tracker resets its revision counter when a session
        // ends, so a follow-up result for the committed word carries a fresh
        // (possibly lower) revision. Forget the previous revision guard here
        // so it can never be blocked by stale state.
        clear()
        let preferences = model.displayPreferences
        switch reason {
        case .committed:
            if preferences.enablesCommittedWordTranslation,
                preferences.postCommitLingerDuration > 0
            {
                // The committed word rides the independent card queue via
                // `committedWordPending` / `committedWordTranslated`. Only
                // clear the live preview here; cards already counting down
                // must never be hidden or cleared.
                hud.clearLiveCandidates(animated: false)
            } else if preferences.postCommitLingerDuration > 0 {
                // Fallback without the card queue: keep the last live
                // translation visible for the configured linger duration
                // instead of hiding immediately. A newer result replaces the
                // content in place and re-arms the linger.
                hud.beginLinger(
                    duration: preferences.postCommitLingerDuration
                )
            } else {
                // Linger disabled: nothing is kept after the commit.
                hud.hideAll(animated: !immediate)
            }
        case .cancelled:
            // Esc / deletion clears only the current uncommitted preview;
            // previously committed cards keep their own countdowns.
            hud.clearLiveCandidates(animated: true)
        case .contextChanged:
            // App switch, focus loss, or monitoring stop: clear every card
            // and live preview at once and hide the panel.
            hud.hideAll(animated: !immediate)
        }
    }

    // MARK: - Committed-word card queue

    func committedWordPending(
        id: UUID,
        sourceText: String,
        anchorRect: CGRect?,
        geometry: CommittedWordPresentationGeometry
    ) {
        let preferences = model.displayPreferences
        guard preferences.postCommitLingerDuration > 0 else {
            // Linger disabled: committed words leave no card behind.
            return
        }
        hud.upsertCommittedCard(
            id: id,
            sourceText: sourceText,
            translation: nil,
            anchorRect: anchorRect,
            inputCaretRect: geometry.inputCaretRect,
            inputFieldRect: geometry.inputFieldRect,
            candidateSurfaceRect: geometry.candidateSurfaceRect,
            candidateLayoutOrientation:
                geometry.candidateLayoutOrientation,
            lingerDuration: max(
                0.5,
                preferences.postCommitLingerDuration
            ),
            keepMultiple: preferences.keepsCommittedWordCards
        )
    }

    func committedWordTranslated(
        id: UUID,
        sourceText: String,
        translation: String,
        anchorRect: CGRect?,
        geometry: CommittedWordPresentationGeometry
    ) {
        let preferences = model.displayPreferences
        guard preferences.postCommitLingerDuration > 0 else {
            return
        }
        hud.upsertCommittedCard(
            id: id,
            sourceText: sourceText,
            translation: translation,
            anchorRect: anchorRect,
            inputCaretRect: geometry.inputCaretRect,
            inputFieldRect: geometry.inputFieldRect,
            candidateSurfaceRect: geometry.candidateSurfaceRect,
            candidateLayoutOrientation:
                geometry.candidateLayoutOrientation,
            lingerDuration: preferences.postCommitLingerDuration,
            keepMultiple: preferences.keepsCommittedWordCards
        )
    }

    func committedWordFailed(id: UUID, sourceText: String) {
        // The placeholder must not stay on screen without a translation.
        hud.removeCommittedCard(id: id)
    }

    func show(
        translations: [CandidateTranslationPresentation],
        highlight: CandidateRegion,
        inputCaretRect: CGRect?,
        inputFieldRect: CGRect?,
        candidateSurfaceRect: CGRect?,
        candidateLayoutOrientation:
            CandidateLayoutOrientation,
        revision: UInt64,
        isProgressive: Bool,
        isTailCompletion: Bool,
        sourceText: String?
    ) {
        // The monitoring stream is the authority for whether these results
        // are current. Re-checking the observable UI switch here can drop
        // valid results while a language-switch state event is still in flight.
        // Progressive row results share one revision. Reject only results
        // older than the revision already on screen. Tail-completion results
        // arrive after the commit cleared the guard, so their fresh revision
        // always passes.
        if let displayedRevision, revision < displayedRevision {
            return
        }
        displayedRevision = revision
        model.statusText = ""
        let scope = model.displayPreferences.translationScope
        let elements = CandidateHUDElementMapper.elements(
            from: translations,
            scope: scope
        )
        guard !elements.isEmpty else {
            // Nothing was translated (for example an online engine
            // answered HTTP 429): never leave an empty `1 …`
            // placeholder capsule on screen. Committed cards keep
            // their own lifecycle.
            hud.clearLiveCandidates(animated: false)
            return
        }
        let items = elements.map { element in
            HUDItem(
                id: element.id,
                number: element.number,
                text: element.text,
                partsOfSpeech: element.partsOfSpeech,
                isSelected: element.isSelected
            )
        }
        hud.show(
            items: items,
            near: highlight.cgRect,
            inputCaretRect: inputCaretRect,
            inputFieldRect: inputFieldRect,
            candidateSurfaceRect: candidateSurfaceRect,
            candidateLayoutOrientation:
                candidateLayoutOrientation,
            layoutStyle:
                scope == .row
                ? .candidateRow
                : .selectedTranslations,
            position: model.displayPreferences.position,
            spacing: model.displayPreferences.candidateSpacing,
            opacity: model.displayPreferences.hudOpacity,
            appearance: model.displayPreferences.hudAppearance,
            revision: revision,
            hidesOnAutomaticFlip:
                model.displayPreferences.hidesHUDOnAutomaticFlip,
            anchoredSourceText: isTailCompletion ? sourceText : nil
        )
        // Tail completion: the word was already committed on screen and this
        // translation is catching up. Keep it visible for the configured
        // linger duration so it fades out smoothly instead of staying on
        // screen forever.
        if isTailCompletion,
            model.displayPreferences.postCommitLingerDuration > 0
        {
            hud.beginLinger(
                duration: model.displayPreferences.postCommitLingerDuration
            )
        }
        let phase: String
        if isTailCompletion {
            phase = "tail_visible"
        } else if scope == .row,
            items.count > 1,
            !isProgressive
        {
            phase = "row_visible"
        } else {
            phase = "selected_visible"
        }
        let eventToVisible =
            candidateChangedAt.map {
                $0.duration(to: .now).inMilliseconds
            } ?? 0
        hudLatencyLogger.debug(
            "perf latency phase=\(phase, privacy: .public) revision=\(revision, privacy: .public) visible_items=\(items.count, privacy: .public) event_to_visible_ms=\(eventToVisible, privacy: .public)"
        )
    }

    func clear() {
        displayedRevision = nil
        candidateChangedAt = nil
    }

    /// Full teardown used when monitoring stops: clears every committed card
    /// and live preview so no card can linger after the session ends.
    func hideAll(animated: Bool) {
        clear()
        hud.hideAll(animated: animated)
    }
}
