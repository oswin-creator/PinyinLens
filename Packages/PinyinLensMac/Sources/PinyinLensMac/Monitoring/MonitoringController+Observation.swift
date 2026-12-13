import CoreGraphics
import Dispatch
import Foundation
import PinyinLensCore

extension MonitoringController {
    func tick() async -> UInt64 {
        switch permissionGate() {
        case .poll(let interval):
            return interval
        case .ready:
            break
        }

        let activeInputSource: ActiveInputSource
        switch await activeInputSourceGate() {
        case .poll(let interval):
            return interval
        case .ready(let source):
            activeInputSource = source
        }

        let focusSnapshot: FocusSnapshot
        switch await focusGate(for: activeInputSource) {
        case .poll(let interval):
            return interval
        case .ready(let snapshot):
            focusSnapshot = snapshot
        }
        if let inputCaretRect = focusSnapshot.caretRect {
            latestInputCaretRect = inputCaretRect
        }
        let inputFieldRect =
            focusSnapshot.isEditableTextInput
            ? focusSnapshot.elementFrame.flatMap {
                $0.width > 0 && $0.height > 0 ? $0 : nil
            }
            : nil
        if let inputFieldRect {
            latestInputFieldRect = inputFieldRect
        }

        let observationStartedAt = ContinuousClock.now
        let observation: CandidateObservation
        switch await candidateObservationGate(
            source: activeInputSource,
            focus: focusSnapshot
        ) {
        case .poll(let interval):
            return interval
        case .ready(let value):
            observation = value
        }

        return await processCandidateObservation(
            observation: observation,
            focus: focusSnapshot,
            inputCaretRect: focusSnapshot.caretRect,
            inputFieldRect: inputFieldRect,
            observationStartedAt: observationStartedAt
        )
    }

    func permissionGate() -> TickGate<Void> {
        let timestamp = DispatchTime.now().uptimeNanoseconds
        let shouldCheck =
            lastPermissionCheck == 0
            || timestamp >= lastPermissionCheck
                && timestamp - lastPermissionCheck >= 1_000_000_000
        guard shouldCheck else { return .ready(()) }
        lastPermissionCheck = timestamp
        guard accessibilityIsTrusted() else {
            invalidateCandidate(immediate: true)
            emitStatus("需要辅助功能权限")
            return .poll(1_000_000_000)
        }
        return .ready(())
    }

    func activeInputSourceGate() async -> TickGate<ActiveInputSource> {
        let source = await currentInputSource()
        reportInputSourceIfNeeded(source.identity)
        guard source.kind != .keyboardLayout else {
            invalidateCandidate(immediate: true)
            emitStatus("等待中文输入")
            return .poll(250_000_000)
        }
        guard !secureInputIsEnabled() else {
            invalidateCandidate(immediate: true)
            emitStatus("安全输入场景已跳过")
            return .poll(500_000_000)
        }
        return .ready(source)
    }

    func focusGate(
        for source: ActiveInputSource
    ) async -> TickGate<FocusSnapshot> {
        guard !focusQueryGate.isTrackingMenu else {
            invalidateCandidate(immediate: true)
            return .poll(CandidatePollingPolicy.stableInterval)
        }
        guard
            focus.focusedApplicationProcessIdentifier()
                != ownProcessIdentifier
        else {
            invalidateCandidate(immediate: true)
            emitStatus("已跳过 PinyinLens 自身窗口")
            return .poll(250_000_000)
        }
        let gate = focusQueryGate
        let shouldAbortFocusQuery: @Sendable () -> Bool = {
            gate.isTrackingMenu
        }
        guard
            let snapshot = FocusResolutionPolicy.resolve(
                direct: focus.snapshot(
                    shouldAbort: shouldAbortFocusQuery
                ),
                allowsProcessFallback:
                    candidateReaders.allowsProcessFallback(for: source),
                fallback: {
                    focus.processFallbackSnapshot(
                        shouldAbort: shouldAbortFocusQuery
                    )
                }
            )
        else {
            // The focus host cannot be proven here; pass the newest known
            // host so idle polling can still detect a card-host switch.
            return await .poll(
                observeCandidateMiss(
                    status: "未找到文本光标",
                    pollInterval: 60_000_000,
                    hostProcessIdentifier:
                        insertionHostProcessIdentifier
                )
            )
        }
        guard snapshot.processIdentifier != ownProcessIdentifier else {
            invalidateCandidate(immediate: true)
            emitStatus("已跳过 PinyinLens 自身窗口")
            return .poll(250_000_000)
        }
        if insertionHostProcessIdentifier != snapshot.processIdentifier {
            insertionOffer = nil
        }
        insertionHostProcessIdentifier = snapshot.processIdentifier
        // The committed-diff baseline belongs to one host document: a
        // focus-host switch invalidates it so the new host's text is
        // never diffed against an unrelated baseline.
        if let baselineHost = committedDiffBaselineHostIdentifier,
            baselineHost != snapshot.processIdentifier
        {
            committedDiffBaselineText = nil
            committedDiffBaselineHostIdentifier = nil
        }
        // The cached pre-caret observation always mirrors the newest tick
        // (a failed read clears it), so a stale reference can never leak
        // into the committed-word diff. On the end tick this is the
        // post-commit text, which is exactly the diff's "after" side.
        lastTextBeforeCaret = snapshot.textBeforeCaret
        lastCaretLocation = snapshot.caretLocation
        guard !snapshot.hasTextSelection else {
            invalidateCandidate(immediate: true, reason: .cancelled)
            emitStatus("已跳过文字选区")
            return .poll(100_000_000)
        }
        let compositionTransition =
            compositionTransitions.observe(snapshot.compositionState)
        if compositionTransition.started {
            // A candidate session (or composition round) begins: snapshot
            // the pre-caret reference the committed-word diff compares
            // against at session end.
            capturePreCaretSessionStartReference(
                textBeforeCaret: snapshot.textBeforeCaret,
                caretLocation: snapshot.caretLocation
            )
        }
        if compositionTransition.ended {
            let end = await compositionSessionEnd(
                hostProcessIdentifier: snapshot.processIdentifier
            )
            if end.reason != .committed {
                emitStatus("候选会话已结束")
            }
            let hadActiveSession = candidateSessionActive
            invalidateCandidate(
                immediate: end.reason == .committed ? false : true,
                reason: end.reason,
                committedText: end.committedText
            )
            if !hadActiveSession {
                // Composition ended without an active candidate session, e.g.
                // the user cleared the pinyin without ever showing a
                // selectable candidate. The transition fires only once per
                // composing→inactive edge, so this cannot spam.
                continuation.yield(
                    .candidateEnded(
                        reason: end.reason,
                        immediate: end.reason != .committed
                    )
                )
            }
            return .poll(40_000_000)
        }
        // Backfill the session-start reference while it is still missing.
        // This runs only when the session did not end on this tick, so the
        // post-commit read can never become the diff's "before" reference.
        if sessionStartTextBeforeCaret == nil,
            candidateSessionActive
                || snapshot.compositionState == .composing
        {
            capturePreCaretSessionStartReference(
                textBeforeCaret: snapshot.textBeforeCaret,
                caretLocation: snapshot.caretLocation
            )
        }
        guard
            CandidateScanGate.allowsScanning(
                compositionState: snapshot.compositionState,
                isEditableTextInput: snapshot.isEditableTextInput,
                hasCaret: snapshot.caretRect != nil,
                allowsProcessFallback: snapshot.usesProcessFallback
            )
        else {
            invalidateCandidate(immediate: true)
            emitStatus("已跳过非文本控件")
            return .poll(200_000_000)
        }
        guard
            snapshot.usesProcessFallback
                || snapshot.caretRect != nil
                || snapshot.elementFrame != nil
        else {
            return await .poll(
                observeCandidateMiss(
                    status: "未找到文本光标",
                    pollInterval: 60_000_000,
                    hostProcessIdentifier:
                        snapshot.processIdentifier,
                    textBeforeCaret: snapshot.textBeforeCaret,
                    caretLocation: snapshot.caretLocation
                )
            )
        }
        return .ready(snapshot)
    }

    func candidateObservationGate(
        source: ActiveInputSource,
        focus snapshot: FocusSnapshot
    ) async -> TickGate<CandidateObservation> {
        let outcome = readCandidate(source: source, focus: snapshot)
        switch outcome {
        case .found(let observation):
            return .ready(observation)
        case .miss(let status, let reason):
            if Self.shouldEndCandidateImmediately(for: reason) {
                let end = await candidateReadMissEnd(
                    missReason: reason,
                    hostProcessIdentifier:
                        snapshot.processIdentifier
                )
                emitStatus(status)
                invalidateCandidate(
                    immediate: end.reason == .committed ? false : true,
                    reason: end.reason,
                    committedText: end.committedText
                )
                return .poll(CandidatePollingPolicy.stableInterval)
            }
            if await activateHostAccessibilityIfNeeded(
                source: source,
                focus: snapshot
            ) {
                return .poll(40_000_000)
            }
            // A non-immediate miss (candidate bar gone, structure
            // temporarily unreadable) must not be classified without
            // evidence: pass the miss reason and the host identity so
            // the debounced end resolves to committed/cancelled instead
            // of killing committed cards with `.contextChanged`. The
            // same tick's pre-caret text is passed as well: when it
            // already proves a committed word, the session ends on the
            // first miss instead of waiting for the full debounce.
            return await .poll(
                observeCandidateMiss(
                    status: status,
                    pollInterval: 60_000_000,
                    missReason: reason,
                    hostProcessIdentifier:
                        snapshot.processIdentifier,
                    textBeforeCaret: snapshot.textBeforeCaret,
                    caretLocation: snapshot.caretLocation
                )
            )
        }
    }

    /// Classifies a candidate-session end from the focus/candidate evidence.
    ///
    /// - `committed`: still in the same host app and the committed-word diff
    ///   (or the observed candidate fallback) confirms a word was accepted on
    ///   screen.
    /// - `cancelled`: composition ended without committing anything (the user
    ///   cleared the pinyin, pressed Esc, or deleted the composition).
    /// - `contextChanged`: the host process changed underneath the session.
    func compositionSessionEnd(
        hostProcessIdentifier: pid_t?
    ) async -> CandidateSessionEnd {
        if let candidateHostProcessIdentifier,
            let hostProcessIdentifier,
            candidateHostProcessIdentifier != hostProcessIdentifier
        {
            return CandidateSessionEnd(
                reason: .contextChanged,
                committedText: nil
            )
        }
        return await resolveCommittedWordEnd(
            fallbackReason: .cancelled,
            allowsObservedCandidateFallback: false
        )
    }

    /// Classifies a candidate-read miss end (candidate bar closed, layout
    /// temporarily unreadable, or the bar simply gone after a commit).
    ///
    /// A host switch is the only `.contextChanged`; within the same host
    /// the committed-word diff decides between `.committed` (the word was
    /// accepted on screen) and `.cancelled` (Esc / deletion). A missing
    /// candidate bar alone is never a context change.
    func candidateReadMissEnd(
        missReason: AXCandidateReadMissReason,
        hostProcessIdentifier: pid_t?
    ) async -> CandidateSessionEnd {
        if let candidateHostProcessIdentifier,
            let hostProcessIdentifier,
            candidateHostProcessIdentifier != hostProcessIdentifier
        {
            return CandidateSessionEnd(
                reason: .contextChanged,
                committedText: nil
            )
        }
        return await resolveCommittedWordEnd(
            fallbackReason: .cancelled,
            allowsObservedCandidateFallback: true
        )
    }

    /// Resolves the word actually committed on screen for a same-host
    /// session end by diffing the pre-caret snapshots taken at session
    /// start and now.
    ///
    /// - A Chinese word from the diff (or the degraded candidate fallback)
    ///   classifies `.committed` and hands the word to the committed-word
    ///   queue.
    /// - Both snapshots readable with no appended text is a real
    ///   cancellation only after the async commit-lag recheck: some input
    ///   methods (Sogou, Electron, browsers) close the candidate bar
    ///   before the text field receives the committed word, so a short
    ///   confirmation window is waited and the snapshot re-read once
    ///   before declaring `.cancelled`.
    /// - Otherwise `fallbackReason` decides the session reason.
    ///
    /// - Parameter allowsObservedCandidateFallback: whether an unchanged
    ///   text box may still resolve to the last observed candidate after
    ///   the recheck. The candidate-read miss path enables it: the bar
    ///   closing before the text field updates is a genuine commit-lag
    ///   shape. The composition-transition path disables it: a clean
    ///   composing→inactive edge with provably unchanged text is an
    ///   Esc/deletion cancellation, and falling back to the observed
    ///   candidate would leak a card for a word the user explicitly
    ///   cancelled.
    func resolveCommittedWordEnd(
        fallbackReason: CandidateEndReason,
        allowsObservedCandidateFallback: Bool = true
    ) async -> CandidateSessionEnd {
        let snapshot = committedTextSnapshotForDiff()
        let committed = CommittedTextExtractor.extractCommittedText(
            before: sessionStartTextBeforeCaret,
            beforeLocation: sessionStartCaretLocation,
            after: snapshot.text,
            afterLocation: snapshot.location,
            fallbackCandidate: lastObservedSelectedText
        )
        if let committed {
            return CandidateSessionEnd(
                reason: .committed,
                committedText: committed
            )
        }
        if CommittedTextExtractor.confirmsNoCommit(
            before: sessionStartTextBeforeCaret,
            beforeLocation: sessionStartCaretLocation,
            after: snapshot.text,
            afterLocation: snapshot.location
        ),
            let fallbackWord = lastObservedSelectedText?
                .trimmingCharacters(in: .whitespacesAndNewlines),
            !fallbackWord.isEmpty
        {
            // Electron/browser IMEs often clear marked pinyin (or end
            // composition) 10–30ms before inserting the committed Chinese
            // word. Always wait the short confirmation window before
            // deciding between commit and cancellation.
            try? await Task.sleep(
                nanoseconds: committedTextRecheckDelayNanoseconds
            )
            let recheck = committedTextSnapshotForDiff()
            if let committed = CommittedTextExtractor.extractCommittedText(
                before: sessionStartTextBeforeCaret,
                beforeLocation: sessionStartCaretLocation,
                after: recheck.text,
                afterLocation: recheck.location,
                fallbackCandidate: nil
            ) {
                return CandidateSessionEnd(
                    reason: .committed,
                    committedText: committed
                )
            }
            if let before = sessionStartTextBeforeCaret,
                let after = recheck.text,
                before.count > after.count,
                before.hasPrefix(after)
            {
                return CandidateSessionEnd(
                    reason: .cancelled,
                    committedText: nil
                )
            }
            if allowsObservedCandidateFallback {
                return CandidateSessionEnd(
                    reason: .committed,
                    committedText: fallbackWord
                )
            }
            return CandidateSessionEnd(
                reason: .cancelled,
                committedText: nil
            )
        }
        return CandidateSessionEnd(
            reason: fallbackReason,
            committedText: nil
        )
    }

    /// Reads the current "text before caret" once for the committed-word
    /// diff. Prefers a fresh focus snapshot; falls back to the newest cached
    /// read when the fresh read is unavailable or comes from a different
    /// host process.
    func committedTextSnapshotForDiff() -> (text: String?, location: Int?) {
        if let fresh = focus.snapshot(),
            candidateHostProcessIdentifier == nil
                || fresh.processIdentifier == nil
                || fresh.processIdentifier == candidateHostProcessIdentifier
        {
            return (fresh.textBeforeCaret, fresh.caretLocation)
        }
        return (lastTextBeforeCaret, lastCaretLocation)
    }

    func processCandidateObservation(
        observation: CandidateObservation,
        focus focusSnapshot: FocusSnapshot,
        inputCaretRect: CGRect?,
        inputFieldRect: CGRect?,
        observationStartedAt: ContinuousClock.Instant
    ) async -> UInt64 {
        candidateMissDebouncer.observeCandidate()
        // Fast-typing catch-up: within one continuous candidate session a
        // word can be committed on screen (space) while the very next
        // word's pinyin is already being typed — the candidate bar simply
        // switches over and no session end ever fires. Detect the landed
        // word from the pre-caret diff and queue it as an independent
        // card right now, before the next word's own processing starts.
        queueMidSessionCommittedWord(
            focus: focusSnapshot,
            highlightedCandidate: observation.snapshot.text
        )
        let selection = candidateSelectionContext(
            observation: observation
        )
        latestCandidateHighlight = selection.displayAnchor
        if let candidateSurfaceFrame =
            observation.candidateSurfaceFrame
        {
            latestCandidateSurfaceFrame = candidateSurfaceFrame
        }
        latestCandidateLayoutOrientation =
            observation.candidateLayoutOrientation
        let context = candidateActivityContext(
            selection: selection,
            inputCaretRect: inputCaretRect,
            inputFieldRect: inputFieldRect,
            candidateSurfaceRect:
                latestCandidateSurfaceFrame,
            candidateLayoutOrientation:
                latestCandidateLayoutOrientation
        )
        await startCandidatePrefetchIfNeeded(
            candidates: context.selection.candidates,
            revision: typingTracker.revision
        )

        switch context.activity {
        case .changed(let revision):
            handleChangedActivity(context, revision: revision)
        case .dwelling(let revision):
            if let interval = handleDwellingActivity(
                context,
                revision: revision,
                observationStartedAt: observationStartedAt
            ) {
                return interval
            }
        case .observing:
            break
        }
        if candidateSessionActive,
            !context.changed,
            selectedCandidateIndexIsExact,
            context.selection.previousSelectedIndex
                != context.selection.selectedIndex
        {
            continuation.yield(
                .selectionChanged(
                    index: context.selection.selectedIndex,
                    revision: typingTracker.revision
                )
            )
        }
        publishLayoutIfNeeded(
            highlight: context.selection.displayAnchor,
            inputCaretRect: latestInputCaretRect,
            inputFieldRect: latestInputFieldRect,
            candidateSurfaceRect:
                latestCandidateSurfaceFrame,
            candidateLayoutOrientation:
                latestCandidateLayoutOrientation
        )
        return nextCandidatePollInterval(after: context.timestamp)
    }

    /// Detects and queues a word that landed in the text box while the
    /// current candidate session kept running (seamless fast typing: the
    /// user hits space and immediately starts the next word's pinyin, so
    /// the candidate bar switches over without any session end).
    ///
    /// The pre-caret diff against the session baseline (or the maintained
    /// committed-diff baseline when the session-start read failed) proves
    /// the word when it appends a Chinese fragment. While composition is
    /// still active, the fragment must additionally differ from the
    /// currently highlighted candidate: the highlight mirrors the marked
    /// (pre-commit) text of the ongoing composition, so an identical
    /// highlight means the fragment is still being composed, while a
    /// different highlight proves the fragment already settled into the
    /// text box and the bar has moved on to the next word. When
    /// composition is not active, the diff fragment is committed text by
    /// definition (marked text is excluded from the pre-caret read).
    ///
    /// After queueing, the session baseline advances to the current text
    /// so the session end diffs against the post-commit text and can
    /// never queue the same word a second time.
    func queueMidSessionCommittedWord(
        focus snapshot: FocusSnapshot,
        highlightedCandidate: String
    ) {
        guard candidateSessionActive else { return }
        guard let textBeforeCaret = snapshot.textBeforeCaret else {
            return
        }
        let baseline =
            sessionStartTextBeforeCaret ?? committedDiffBaselineText
        guard let baseline else { return }
        guard
            let word = CommittedTextExtractor.extractCommittedText(
                before: baseline,
                beforeLocation: sessionStartCaretLocation,
                after: textBeforeCaret,
                afterLocation: snapshot.caretLocation,
                fallbackCandidate: nil
            )
        else { return }
        if snapshot.compositionState == .composing {
            let highlighted = highlightedCandidate
                .trimmingCharacters(in: .whitespacesAndNewlines)
            // The fragment still matches the live highlight: it is the
            // composition's marked (pre-commit) text, not a commit.
            guard highlighted != word else { return }
        }
        monitoringLogger.debug(
            "committed word detected mid-session word_length=\(word.count, privacy: .public)"
        )
        startCommittedWordTranslationIfNeeded(
            text: word,
            anchorRect: committedWordAnchorRect() ?? snapshot.caretRect,
            hostProcessIdentifier: snapshot.processIdentifier
        )
        // Advance the diff baseline immediately: the word above is now
        // queued, and every later read (including the session-end diff)
        // must compare against the post-commit text.
        sessionStartTextBeforeCaret = textBeforeCaret
        sessionStartCaretLocation = snapshot.caretLocation
        committedDiffBaselineText = textBeforeCaret
        committedDiffBaselineHostIdentifier = snapshot.processIdentifier
    }

    func candidateSelectionContext(
        observation: CandidateObservation
    ) -> CandidateSelectionContext {
        let axCandidate = observation.snapshot
        let candidateTexts =
            translationScope == .row
                && !axCandidate.visibleTexts.isEmpty
            ? axCandidate.visibleTexts
            : [axCandidate.text]
        let selectedIndex = min(
            max(
                axCandidate.selectedIndex
                    ?? candidateTexts.firstIndex(of: axCandidate.text)
                    ?? 0,
                0
            ),
            candidateTexts.count - 1
        )
        let candidates = candidateTexts.map {
            Candidate(text: $0, kind: CandidateClassifier.classify($0))
        }
        let trackingIdentity = CandidateTrackingIdentity.make(
            scope: translationScope,
            selectedText: axCandidate.text,
            selectedFrame: observation.selectedFrame,
            rowTexts: candidateTexts,
            rowFrame: observation.displayFrame
        )
        let previousSelectedIndex = selectedCandidateIndex
        selectedCandidateIndex = selectedIndex
        selectedCandidateIndexIsExact = axCandidate.selectionIsExact
        lastObservedSelectedText = axCandidate.text
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .isEmpty
            ? nil
            : axCandidate.text
        return CandidateSelectionContext(
            candidates: candidates,
            selectedIndex: selectedIndex,
            previousSelectedIndex: previousSelectedIndex,
            selectionIsExact: axCandidate.selectionIsExact,
            displayAnchor: observation.displayAnchor,
            trackingText: trackingIdentity.text,
            trackingFrame: trackingIdentity.frame
        )
    }

    func candidateActivityContext(
        selection: CandidateSelectionContext,
        inputCaretRect: CGRect?,
        inputFieldRect: CGRect?,
        candidateSurfaceRect: CGRect?,
        candidateLayoutOrientation: CandidateLayoutOrientation
    ) -> CandidateActivityContext {
        let observationTimestamp = DispatchTime.now().uptimeNanoseconds
        let activity = typingTracker.observe(
            text: selection.trackingText,
            highlightRect: selection.trackingFrame,
            timestamp: observationTimestamp,
            dwellDurationNanoseconds: candidateDwellNanoseconds
        )
        return CandidateActivityContext(
            selection: selection,
            activity: activity,
            timestamp: observationTimestamp,
            changed: {
                if case .changed = activity { return true }
                return false
            }(),
            inputCaretRect: inputCaretRect,
            inputFieldRect: inputFieldRect,
            candidateSurfaceRect: candidateSurfaceRect,
            candidateLayoutOrientation:
                candidateLayoutOrientation
        )
    }

    func handleChangedActivity(
        _ context: CandidateActivityContext,
        revision: UInt64
    ) {
        handledRevision = nil
        dwellDetectedAt = nil
        translationStartedAt = nil
        dwellConfirmedAtNanoseconds = nil
        candidateChangedAtNanoseconds = context.timestamp
        cancelTranslationTask()
        emitCandidateChanged(revision: revision)
        let selected = context.selection.candidates[
            context.selection.selectedIndex
        ]
        monitoringLogger.debug(
            "candidate source=accessibility kind=\(selected.kind.rawValue, privacy: .public) length=\(selected.text.count, privacy: .public) row_count=\(context.selection.candidates.count, privacy: .public) revision=\(revision, privacy: .public) changed"
        )
    }

    func handleDwellingActivity(
        _ context: CandidateActivityContext,
        revision: UInt64,
        observationStartedAt: ContinuousClock.Instant
    ) -> UInt64? {
        guard handledRevision != revision else {
            return CandidatePollingPolicy.stableInterval
        }
        handledRevision = revision
        dwellDetectedAt = .now
        dwellConfirmedAtNanoseconds = context.timestamp
        if let candidateChangedAtNanoseconds {
            monitoringLogger.debug(
                "perf latency phase=dwell revision=\(revision, privacy: .public) scope=\(self.translationScope.rawValue, privacy: .public) mode=\(self.mode.rawValue, privacy: .public) row_count=\(context.selection.candidates.count, privacy: .public) dwell_ms=\(Self.elapsedMilliseconds(from: candidateChangedAtNanoseconds, to: context.timestamp), privacy: .public)"
            )
        }
        monitoringLogger.debug(
            "perf candidate_detect_ms=\(observationStartedAt.duration(to: .now).inMilliseconds, privacy: .public)"
        )
        startTranslation(
            candidates: context.selection.candidates,
            selectedIndex: context.selection.selectedIndex,
            selectionIsExact: context.selection.selectionIsExact,
            highlight: context.selection.displayAnchor,
            revision: revision,
            inputCaretRect: context.inputCaretRect,
            inputFieldRect: context.inputFieldRect,
            candidateSurfaceRect:
                context.candidateSurfaceRect,
            candidateLayoutOrientation:
                context.candidateLayoutOrientation,
            dictionaryPrefetchTasks: dictionaryPrefetchTasks,
            cachedPrefetchResults: cachedPrefetchResults
        )
        return nil
    }

    static func candidateRegion(
        for frame: CGRect
    ) -> CandidateRegion? {
        guard frame.width > 0, frame.height > 0 else {
            return nil
        }
        return CandidateRegion(
            x: Double(frame.minX),
            y: Double(frame.minY),
            width: Double(frame.width),
            height: Double(frame.height)
        )
    }

    static func candidateDisplayFrame(
        scope: CandidateTranslationScope,
        selectedFrame: CGRect,
        options: [AXCandidateOption],
        geometry: AXCandidateGeometry
    ) -> CGRect? {
        let horizontalFrame: CGRect
        if scope == .row {
            let rowFrames = options.compactMap(\.frame).filter {
                $0.width > 0 && $0.height > 0
            }
            guard
                let rowFrame = rowFrames.reduce(
                    nil,
                    { partial, frame in
                        partial?.union(frame) ?? frame
                    })
            else {
                return candidateDisplayFrame(
                    scope: .selected,
                    selectedFrame: selectedFrame,
                    options: [],
                    geometry: geometry
                )
            }
            horizontalFrame = rowFrame
        } else {
            guard
                selectedFrame.width > 0,
                selectedFrame.height > 0
            else {
                return nil
            }
            horizontalFrame = geometry.horizontalAnchor
        }
        return geometry.displayFrame(
            horizontalFrame: horizontalFrame
        )
    }
}
