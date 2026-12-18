import CoreGraphics
import Foundation
import PinyinLensCore

extension MonitoringController {
    func invalidateCandidate(
        immediate: Bool = false,
        reason: CandidateEndReason = .contextChanged,
        committedText: String? = nil
    ) {
        // A committed session may hand its anchored word to the
        // committed-word queue; capture the anchor before the session state
        // is cleared.
        let committedWordAnchor =
            reason == .committed ? committedWordAnchorRect() : nil
        // The session's host process owns the committed-word cards.
        // Capture it (and the notification flags) before the reset clears
        // the session state.
        let endingHostProcessIdentifier = candidateHostProcessIdentifier
        let hadActiveSession = candidateSessionActive
        let hadCommittedCards =
            committedCardsHostProcessIdentifier != nil

        // A committed end must enqueue the committed word BEFORE the
        // `.candidateEnded` event reaches the upper layer: the HUD clears
        // its live candidates on the end event, and an empty card queue at
        // that moment would trigger a spurious hide() that drops the card
        // state. Queueing first (while the session's publication cache and
        // the captured anchor are still intact) guarantees the card is
        // already registered when the end event arrives.
        if reason == .committed {
            startCommittedWordTranslationIfNeeded(
                text: committedText,
                anchorRect: committedWordAnchor,
                geometry: committedWordPresentationGeometry(),
                hostProcessIdentifier: endingHostProcessIdentifier
            )
        }

        typingTracker.reset()
        candidateMissDebouncer.reset()
        compositionTransitions.reset()
        selectedCandidateIndex = nil
        selectedCandidateIndexIsExact = false
        latestCandidateHighlight = nil
        latestInputCaretRect = nil
        latestInputFieldRect = nil
        latestCandidateSurfaceFrame = nil
        latestCandidateLayoutOrientation = .unknown
        lastPublishedLayout = nil
        insertionOffer = nil
        insertionHostProcessIdentifier = nil
        candidateHostProcessIdentifier = nil
        sessionStartTextBeforeCaret = nil
        sessionStartCaretLocation = nil
        cancelDictionaryPrefetch()
        handledRevision = nil
        dwellDetectedAt = nil
        translationStartedAt = nil
        candidateChangedAtNanoseconds = nil
        dwellConfirmedAtNanoseconds = nil
        cancelTranslationTask()
        // Notify the upper layer only when a candidate session actually
        // ended, or when committed cards must be cleared by a real
        // context change. Idle polling without either stays silent.
        if emitCandidateEnded(
            reason: reason,
            immediate: immediate,
            hadActiveSession: hadActiveSession,
            hadCommittedCards: hadCommittedCards
        ) {
            // Refined end-of-session decision log: never contains user
            // text, only the classification and whether a word was found.
            monitoringLogger.info(
                "candidate end reason=\(Self.endReasonLabel(reason), privacy: .public) has_word=\(committedText != nil, privacy: .public)"
            )
        }
        switch reason {
        case .committed:
            // The word was already queued before the session state was
            // cleared and before `.candidateEnded` was emitted.
            break
        case .cancelled:
            // Esc/deletion ends this session, but words already committed
            // and queued keep translating to completion.
            break
        case .contextChanged:
            // App switch, monitoring stop, or configuration change
            // invalidates every in-flight committed-word translation.
            committedCardsHostProcessIdentifier = nil
            cancelAllCommittedWordTranslations()
        }
        // The end classification consumed the last observed selection; never
        // let a stale word leak into the next session's decisions.
        lastObservedSelectedText = nil
    }

    /// Log label for the session-end decision (no user content).
    static func endReasonLabel(
        _ reason: CandidateEndReason
    ) -> String {
        switch reason {
        case .committed:
            "committed"
        case .cancelled:
            "cancelled"
        case .contextChanged:
            "contextChanged"
        }
    }

    /// Anchor for committed-word cards: prefer the last candidate highlight,
    /// fall back to the input caret rect.
    func committedWordAnchorRect() -> CGRect? {
        if let highlight = latestCandidateHighlight {
            return highlight.cgRect
        }
        return latestInputCaretRect
    }

    /// Captures the live input caret and candidate geometry alongside the
    /// committed word anchor, before `invalidateCandidate` clears the
    /// session state. A committed card that opens the HUD without a live
    /// preview can then use the real input line to avoid covering it.
    func committedWordPresentationGeometry(
        fallbackCaretRect: CGRect? = nil
    ) -> CommittedWordPresentationGeometry {
        CommittedWordPresentationGeometry(
            inputCaretRect: latestInputCaretRect ?? fallbackCaretRect,
            inputFieldRect: latestInputFieldRect,
            candidateSurfaceRect: latestCandidateSurfaceFrame,
            candidateLayoutOrientation: latestCandidateLayoutOrientation
        )
    }

    /// Captures the pre-caret reference for the committed-word diff at
    /// candidate-session start. Only the current tick's readable snapshot
    /// is captured; a failed read leaves the reference `nil` so the session
    /// end degrades to the observed candidate instead of diffing against
    /// stale text from an earlier session or document state.
    func capturePreCaretSessionStartReference(
        textBeforeCaret: String?,
        caretLocation: Int?
    ) {
        guard sessionStartTextBeforeCaret == nil else { return }
        guard let textBeforeCaret else { return }
        sessionStartTextBeforeCaret = textBeforeCaret
        sessionStartCaretLocation = caretLocation
    }

    /// Handles a candidate-read or focus-read miss while polling.
    ///
    /// - No active candidate session: a missing candidate bar is the
    ///   normal idle state (the user is just sitting in the same text
    ///   field after a commit). Committed cards are never invalidated
    ///   here; only a host switch — focus moved to another process — may
    ///   clear them with `.contextChanged`.
    /// - Active candidate session: when the same tick's pre-caret text
    ///   already proves a newly committed Chinese word (fast typing:
    ///   Sogou closes the bar on space and the next word starts within
    ///   the debounce window), the session ends immediately as
    ///   `.committed` with that word instead of waiting for the second
    ///   miss. Otherwise misses accumulate, then the end is classified
    ///   from the evidence (committed-word diff, host identity) instead
    ///   of hard-coding `.contextChanged`, so a same-host miss resolves
    ///   to `.committed` (space commit) or `.cancelled` (Esc) without
    ///   killing committed cards.
    ///
    /// - Parameter textBeforeCaret: the same tick's readable
    ///   "text before caret" snapshot, used as direct commit evidence.
    ///   `nil` when no fresh read is available.
    func observeCandidateMiss(
        status: String,
        pollInterval: UInt64,
        missReason: AXCandidateReadMissReason? = nil,
        hostProcessIdentifier: pid_t? = nil,
        textBeforeCaret: String? = nil,
        caretLocation: Int? = nil
    ) async -> UInt64 {
        emitStatus(status)
        guard candidateSessionActive else {
            if let committedCardsHostProcessIdentifier,
                let hostProcessIdentifier,
                committedCardsHostProcessIdentifier
                    != hostProcessIdentifier
            {
                // The focus host changed while committed cards were on
                // screen: clear them.
                invalidateCandidate(
                    immediate: true,
                    reason: .contextChanged
                )
            } else {
                // Idle in the same (or an unprovable) host: nothing to
                // end, and the committed cards keep their countdowns.
                candidateMissDebouncer.reset()
            }
            return pollInterval
        }
        // An active session lost its candidate evidence. Fast typing:
        // when this tick's pre-caret text already proves a new Chinese
        // word landed, classify the end as `.committed` on the spot —
        // never wait for the second 60 ms miss when the text box itself
        // confirms the commit. Only when the text shows no new word yet
        // does the miss debounce keep accumulating.
        if let committedWord = midSessionCommittedWordProof(
            textBeforeCaret: textBeforeCaret,
            caretLocation: caretLocation,
            hostProcessIdentifier: hostProcessIdentifier
        ) {
            // The proof text already contains the committed word: make
            // it the new baseline so the next session (whose session-start
            // read may fail) never diffs against pre-commit text.
            committedDiffBaselineText = textBeforeCaret
            committedDiffBaselineHostIdentifier =
                hostProcessIdentifier ?? candidateHostProcessIdentifier
            invalidateCandidate(
                immediate: false,
                reason: .committed,
                committedText: committedWord
            )
            return CandidatePollingPolicy.stableInterval
        }
        // An active session lost its candidate evidence. Accumulate
        // misses, then classify the end from the evidence.
        guard candidateMissDebouncer.observeMiss() else {
            return pollInterval
        }
        let end = await candidateReadMissEnd(
            missReason: missReason ?? .unavailable,
            hostProcessIdentifier: hostProcessIdentifier
        )
        invalidateCandidate(
            immediate: end.reason == .committed ? false : true,
            reason: end.reason,
            committedText: end.committedText
        )
        return CandidatePollingPolicy.stableInterval
    }

    /// Proves — from the pre-caret text alone — that the active candidate
    /// session committed a new Chinese word on screen.
    ///
    /// Used to end a session immediately on the first candidate miss
    /// (fast typing) instead of waiting for the full miss debounce:
    /// Sogou closes the candidate window on a space commit, and a fast
    /// typist's next word may reopen it before the debounce fires. The
    /// committed-word diff (session-start baseline, or the maintained
    /// committed-diff baseline when that read failed) with no candidate
    /// fallback is the only evidence — a degraded candidate guess never
    /// ends a session early. Returns `nil` when the host switched
    /// underneath the session, no text evidence is available, or the
    /// diff shows no newly committed Chinese word.
    func midSessionCommittedWordProof(
        textBeforeCaret: String?,
        caretLocation: Int?,
        hostProcessIdentifier: pid_t?
    ) -> String? {
        guard candidateSessionActive else { return nil }
        if let candidateHostProcessIdentifier,
            let hostProcessIdentifier,
            candidateHostProcessIdentifier != hostProcessIdentifier
        {
            return nil
        }
        let baseline =
            sessionStartTextBeforeCaret ?? committedDiffBaselineText
        guard let textBeforeCaret, let baseline else { return nil }
        return CommittedTextExtractor.extractCommittedText(
            before: baseline,
            beforeLocation: sessionStartCaretLocation,
            after: textBeforeCaret,
            afterLocation: caretLocation,
            fallbackCandidate: nil
        )
    }

    // MARK: Committed-word translation queue

    /// Queues the translation of a word that was just committed on screen.
    ///
    /// Fast paths first: when the word equals the candidate just translated
    /// in this session, the cached result is published immediately with zero
    /// delay and no new request. Otherwise a placeholder card is announced
    /// and an independent translation task starts. Tasks never cancel each
    /// other; only `.contextChanged` (or disabling) cancels them all. When
    /// more than `committedWordMaximumConcurrent` words are in flight, the
    /// oldest entry is cancelled and removed.
    func startCommittedWordTranslationIfNeeded(
        text: String?,
        anchorRect: CGRect?,
        geometry: CommittedWordPresentationGeometry,
        hostProcessIdentifier: pid_t? = nil
    ) {
        guard enablesCommittedWordTranslation else { return }
        guard
            let word = text?
                .trimmingCharacters(in: .whitespacesAndNewlines),
            !word.isEmpty
        else { return }
        // Committed cards belong to this host process: idle polling must
        // never cancel them while focus stays in the same host.
        if let hostProcessIdentifier {
            committedCardsHostProcessIdentifier = hostProcessIdentifier
        }
        let entryID = UUID()
        // Fast path: the word just translated in this session is exactly the
        // committed word — publish it immediately without a new request.
        if sessionPublishedSelectedText == word,
            let latest = latestPublishedTranslation,
            !latest.text
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .isEmpty
        {
            monitoringLogger.debug(
                "committed word resolved from cache word_length=\(word.count, privacy: .public)"
            )
            continuation.yield(
                .committedWordTranslated(
                    id: entryID,
                    sourceText: word,
                    translation: latest.text,
                    anchorRect: anchorRect,
                    geometry: geometry
                )
            )
            return
        }
        continuation.yield(
            .committedWordPending(
                id: entryID,
                sourceText: word,
                anchorRect: anchorRect,
                geometry: geometry
            )
        )
        let mode = mode
        let translationTarget = translationTarget
        let router = router
        let memo = translationMemo
        let configurationToken = translationConfigurationToken
        let task = Task.detached(
            priority: .userInitiated
        ) { [weak self] in
            let result =
                await Self.translateCommittedWord(
                    word,
                    mode: mode,
                    target: translationTarget,
                    configurationToken: configurationToken,
                    router: router,
                    memo: memo
                )
            guard !Task.isCancelled else { return }
            await self?.finishCommittedWordTranslation(
                id: entryID,
                result: result
            )
        }
        committedTranslationTasks[entryID] = CommittedWordEntry(
            id: entryID,
            sourceText: word,
            anchorRect: anchorRect,
            geometry: geometry,
            task: task
        )
        committedTranslationOrder.append(entryID)
        // Bound the queue: cancel and remove the oldest entries when more
        // than the maximum number of words are in flight.
        while committedTranslationOrder.count
            > Self.committedWordMaximumConcurrent
        {
            guard let oldest = committedTranslationOrder.first else { break }
            committedTranslationOrder.removeFirst()
            if let evicted = committedTranslationTasks.removeValue(
                forKey: oldest
            ) {
                evicted.task?.cancel()
                continuation.yield(
                    .committedWordFailed(
                        id: evicted.id,
                        sourceText: evicted.sourceText
                    )
                )
            }
        }
        let inFlightCount = committedTranslationTasks.count
        monitoringLogger.debug(
            "committed word queued word_length=\(word.count, privacy: .public) in_flight=\(inFlightCount, privacy: .public)"
        )
    }

    /// Publishes the outcome of one committed-word translation task and
    /// removes its entry. Entries that were evicted or cancelled by
    /// `.contextChanged` are already gone and emit nothing.
    func finishCommittedWordTranslation(
        id: UUID,
        result: TranslationResult?
    ) {
        guard let entry = committedTranslationTasks.removeValue(forKey: id)
        else {
            return
        }
        committedTranslationOrder.removeAll { $0 == id }
        guard
            let result,
            !result.text
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .isEmpty
        else {
            monitoringLogger.debug(
                "committed word translation failed word_length=\(entry.sourceText.count, privacy: .public)"
            )
            continuation.yield(
                .committedWordFailed(id: id, sourceText: entry.sourceText)
            )
            return
        }
        monitoringLogger.debug(
            "committed word translated word_length=\(entry.sourceText.count, privacy: .public)"
        )
        continuation.yield(
            .committedWordTranslated(
                id: id,
                sourceText: entry.sourceText,
                translation: result.text,
                anchorRect: entry.anchorRect,
                geometry: entry.geometry
            )
        )
    }

    /// Cancels every in-flight committed-word translation. Only used for
    /// `.contextChanged` ends (app switch, monitoring stop, configuration
    /// change) and for disabling the feature.
    func cancelAllCommittedWordTranslations() {
        for entry in committedTranslationTasks.values {
            entry.task?.cancel()
        }
        committedTranslationTasks.removeAll()
        committedTranslationOrder.removeAll()
    }

    static func elapsedMilliseconds(
        from start: UInt64,
        to end: UInt64
    ) -> Double {
        guard end >= start else { return 0 }
        return Double(end - start) / 1_000_000
    }

    static func elapsedMilliseconds(
        from start: UInt64?,
        to end: UInt64
    ) -> Double {
        guard let start else { return 0 }
        return elapsedMilliseconds(from: start, to: end)
    }

    static func dwellLatencyMilliseconds(
        from candidateChangedAt: UInt64?,
        to dwellConfirmedAt: UInt64?
    ) -> Double {
        guard let candidateChangedAt,
            let dwellConfirmedAt
        else {
            return 0
        }
        return elapsedMilliseconds(
            from: candidateChangedAt,
            to: dwellConfirmedAt
        )
    }

    func cancelTranslationTask() {
        guard let translationTask else { return }
        translationTask.cancel()
        self.translationTask = nil
        cancelledTranslationAttempts &+= 1
    }

    func publishInsertionOffer(
        from presentations: [CandidateTranslationPresentation],
        revision: UInt64
    ) {
        guard insertionHostProcessIdentifier != nil else {
            insertionOffer = nil
            return
        }

        let choices: [String]
        switch translationScope {
        case .selected:
            guard
                let selected = presentations.first(where: \.isSelected),
                let translation = selected.translation
            else {
                insertionOffer = nil
                return
            }
            let options =
                selected.insertionOptions.isEmpty
                ? [translation]
                : selected.insertionOptions
            choices = Array(options.prefix(maximumTranslationCount))
        case .row:
            let ordered =
                presentations
                .sorted { $0.index < $1.index }
                .prefix(maximumTranslationCount)
            guard
                !ordered.isEmpty,
                ordered.allSatisfy(\.hasTranslation)
            else {
                insertionOffer = nil
                return
            }
            choices = ordered.compactMap(\.translation)
        }
        guard !choices.isEmpty else {
            insertionOffer = nil
            return
        }
        let offer = TranslationChoiceOffer(
            revision: revision,
            choices: choices
        )
        insertionOffer = offer
        continuation.yield(.insertionOffer(offer))
    }

    func emitStatus(_ status: String) {
        guard status != lastStatus else { return }
        lastStatus = status
        monitoringLogger.info("status=\(status, privacy: .public)")
        continuation.yield(.status(status))
    }

    func emitCandidateChanged(revision: UInt64) {
        if !candidateSessionActive {
            // New session: forget the previous session's publication so the
            // committed-word queue can tell "this word was already
            // translated", and capture the pre-caret reference for the
            // committed-word diff. `lastTextBeforeCaret` was refreshed from
            // the current tick's focus snapshot earlier in this tick.
            sessionPublishedSelectedText = nil
            sessionPublishedRevision = nil
            latestPublishedTranslation = nil
            capturePreCaretSessionStartReference(
                textBeforeCaret: lastTextBeforeCaret,
                caretLocation: lastCaretLocation
            )
        }
        candidateSessionActive = true
        if candidateHostProcessIdentifier == nil {
            candidateHostProcessIdentifier =
                insertionHostProcessIdentifier
        }
        continuation.yield(.candidateChanged(revision: revision))
    }

    /// Records that the selected candidate produced a translation. The
    /// translation is kept as the newest evidence so a commit of the same
    /// word resolves instantly. Queued committed-word tasks are never
    /// cancelled here: a new word's translation must not stop an
    /// on-screen word's catch-up.
    func recordPublishedTranslation(
        _ translations: [CandidateTranslationPresentation],
        revision: UInt64
    ) {
        guard translations.contains(where: \.hasTranslation) else {
            return
        }
        let selected = translations.first(where: \.isSelected)
            ?? translations.first(where: {
                $0.index == (selectedCandidateIndex ?? 0)
            })
        guard let selected, let translation = selected.translation else {
            return
        }
        sessionPublishedSelectedText = selected.candidateText
        sessionPublishedRevision = revision
        latestPublishedTranslation = TranslationResult(text: translation)
    }

    func publishLayoutIfNeeded(
        highlight: CandidateRegion,
        inputCaretRect: CGRect?,
        inputFieldRect: CGRect?,
        candidateSurfaceRect: CGRect?,
        candidateLayoutOrientation: CandidateLayoutOrientation
    ) {
        guard candidateSessionActive else { return }
        let next = CandidateLayoutSnapshot(
            highlight: highlight,
            inputCaretRect: inputCaretRect,
            inputFieldRect: inputFieldRect,
            candidateSurfaceRect: candidateSurfaceRect,
            candidateLayoutOrientation:
                candidateLayoutOrientation
        )
        if let lastPublishedLayout,
            next.approximatelyEquals(
                lastPublishedLayout,
                tolerance: 2
            )
        {
            return
        }
        lastPublishedLayout = next
        continuation.yield(
            .layoutChanged(
                highlight,
                inputCaretRect: inputCaretRect,
                inputFieldRect: inputFieldRect,
                candidateSurfaceRect: candidateSurfaceRect,
                candidateLayoutOrientation:
                    candidateLayoutOrientation
            )
        )
    }

    /// Sends `.candidateEnded` to the upper layer exactly when it is
    /// actionable: a candidate session actually ended, or committed cards
    /// must be cleared by a real context change (host switch, permission
    /// loss, monitoring stop). Idle polling without a session and without
    /// cards stays silent — it must never spam `.contextChanged` at the
    /// HUD. Returns whether the event was emitted.
    @discardableResult
    func emitCandidateEnded(
        reason: CandidateEndReason,
        immediate: Bool,
        hadActiveSession: Bool,
        hadCommittedCards: Bool
    ) -> Bool {
        guard hadActiveSession
            || (hadCommittedCards && reason == .contextChanged)
        else { return false }
        candidateSessionActive = false
        continuation.yield(
            .candidateEnded(reason: reason, immediate: immediate)
        )
        return true
    }
}
