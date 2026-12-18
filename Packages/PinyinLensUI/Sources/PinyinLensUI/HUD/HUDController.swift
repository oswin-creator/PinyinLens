import AppKit
import PinyinLensCore
import SwiftUI

@MainActor
public final class HUDController {
    private enum Timing {
        static let enter = 0.06
        static let leave = 0.06
        static let textTransition = 0.06
        static let staleOpacity = 0.3
    }

    private enum PointerMetrics {
        static let dragThreshold: CGFloat = 2
        static let trackingIntervalNanoseconds: UInt64 = 16_000_000
    }

    private struct PointerDragState {
        let startMouseLocation: CGPoint
        let startOrigin: CGPoint
        var hasMoved = false
    }

    /// Most committed-word cards kept on screen at once; the oldest card is
    /// evicted (with its countdown) when a fifth would arrive.
    public static let maximumCommittedCards = 6
    /// Fallback cleanup so a pending card whose translation never arrives
    /// cannot stay on screen forever.
    static let pendingCommittedCardTimeout: TimeInterval = 4.5
    /// Default rightward shift that keeps the HUD from sitting directly
    /// above the input caret and covering freshly typed text.
    public static let defaultHorizontalOffset: CGFloat = 18
    /// Upper bound mirrored from the display preferences so a stray value
    /// can never throw the panel off the visible frame.
    static let horizontalOffsetUpperBound: CGFloat = 60

    private let panel: NSPanel
    // Internal (not private) so unit tests can assert soft-handover state.
    let contentModel: HUDPresentationModel
    private var geometryResolver = HUDGeometryResolver()
    private lazy var scheduler = HUDPresentationScheduler(
        present: { [weak self] request in
            self?.present(request)
        },
        dimStaleContent: { [weak self] in
            guard let self, self.panel.isVisible else { return }
            self.animateTextOpacity(Timing.staleOpacity)
        }
    )
    private var panelSize = HUDGeometry.initialPanelSize
    private var displayedRevision: UInt64?
    private var currentRequest: HUDPresentationRequest?
    private var pendingLayoutRequest: HUDPresentationRequest?
    // Keep the active request while hidden so this candidate revision can
    // reappear if layout changes without waiting for another translation.
    private var inputProtectionHidden = false
    private var contentPresentationPending = false
    private var entryAnimationIsActive = false
    private var entryAnimationGeneration = 0
    private var transitionGeneration = 0
    // Post-commit linger: the panel stays visible for a while after the
    // translation commits, then fades out smoothly. A new result arriving
    // during linger cancels the timer and replaces content in place.
    private var lingerTask: Task<Void, Never>?
    private var lingerGeneration = 0

    /// Whether the panel is currently parked in the post-commit linger state.
    public private(set) var isLingering = false

    /// Extra rightward shift applied to candidate-relative placements.
    public private(set) var horizontalOffset: CGFloat =
        HUDController.defaultHorizontalOffset
    // Committed-word card queue state.
    private var committedCardsKeepMultiple = true
    private var cardLingerDuration: TimeInterval = 0
    private var cardTimers: [UUID: Task<Void, Never>] = [:]
    private var cardPendingTimers: [UUID: Task<Void, Never>] = [:]
    private var cardTimerGenerations: [UUID: UInt64] = [:]
    // Last resolved request, used to re-measure the panel when cards are
    // added or expire without a fresh live presentation.
    private var lastResolvedRequest: HUDPresentationRequest?
    // Pointer drag state. `manualOrigin` is the bottom-left origin chosen by
    // the user for the current visible presentation; it overrides automatic
    // placement until the panel fully hides.
    private var pointerDrag: PointerDragState?
    private var manualOrigin: CGPoint?
    private var manualScreenFrame: NSRect?
    private var pointerTrackingTask: Task<Void, Never>?

    private static var animationsAreSuppressed: Bool {
        !NSApplication.shared.isRunning
            || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    public init() {
        let contentModel = HUDPresentationModel(
            text: "",
            appearance: .default,
            backgroundOpacity: 0.8,
            animatesTransitions: !Self.animationsAreSuppressed
        )
        let panel = HUDPanel(
            contentRect: NSRect(origin: .zero, size: panelSize),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .popUpMenu
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.ignoresMouseEvents = true
        panel.isReleasedWhenClosed = false
        panel.alphaValue = 0
        let hostingView = HUDInteractiveHostingView(
            rootView: HUDLiveView(model: contentModel)
        )
        // HUDGeometryResolver owns the panel geometry. Without this,
        // NSHostingView can shrink the panel to its intrinsic content height
        // after ordering it on screen, moving the candidate-facing edge.
        hostingView.sizingOptions = []
        panel.contentView = hostingView
        self.contentModel = contentModel
        self.panel = panel
        hostingView.hitRegionProvider = { [weak self] in
            self?.currentHitRegions() ?? .empty
        }
        hostingView.onMouseDown = { [weak self] in
            self?.beginUserDrag(at: NSEvent.mouseLocation)
        }
        hostingView.onMouseDragged = { [weak self] in
            self?.updateUserDrag(to: NSEvent.mouseLocation)
        }
        hostingView.onMouseUp = { [weak self] in
            self?.endUserDrag()
        }
        geometryResolver.horizontalOffset = horizontalOffset
    }

    /// Applies the user-configured rightward shift (「水平右移偏移」) so the
    /// HUD clears the input caret instead of covering freshly typed text.
    /// Values are clamped to the same 0...60 range as the preference.
    public func setHorizontalOffset(_ offset: CGFloat) {
        let valid =
            offset.isFinite
            ? offset
            : Self.defaultHorizontalOffset
        horizontalOffset = min(
            max(valid, 0),
            Self.horizontalOffsetUpperBound
        )
        geometryResolver.horizontalOffset = horizontalOffset
    }

    // MARK: - Pointer hit regions & manual dragging

    /// Frames of the visible glass capsules in panel-local AppKit
    /// coordinates. Only these surfaces accept a drag; transparent gaps,
    /// rounded-out corners and trailing measurement padding remain
    /// click-through.
    func currentHitRegions() -> HUDHitRegions {
        HUDHitRegions(
            capsuleRects: HUDLayoutPlan.capsuleLocalRects(
                for: contentModel.displayedItems,
                layoutStyle: contentModel.layoutStyle,
                appearance: contentModel.appearance,
                anchoredSourceText: contentModel.anchoredSourceText,
                committedCards: contentModel.committedCards
            )
        )
    }

    func beginUserDrag(at mouseLocation: CGPoint) {
        guard panel.isVisible, pointerDrag == nil else { return }
        panel.ignoresMouseEvents = false
        pointerDrag = PointerDragState(
            startMouseLocation: mouseLocation,
            startOrigin: panel.frame.origin
        )
    }

    func updateUserDrag(to mouseLocation: CGPoint) {
        guard var drag = pointerDrag else { return }
        let deltaX = mouseLocation.x - drag.startMouseLocation.x
        let deltaY = mouseLocation.y - drag.startMouseLocation.y
        if !drag.hasMoved,
            hypot(deltaX, deltaY) < PointerMetrics.dragThreshold
        {
            return
        }
        drag.hasMoved = true
        pointerDrag = drag
        let proposedOrigin = CGPoint(
            x: drag.startOrigin.x + deltaX,
            y: drag.startOrigin.y + deltaY
        )
        let panelCenter = CGPoint(
            x: panel.frame.midX,
            y: panel.frame.midY
        )
        let screen =
            screen(containing: mouseLocation)
            ?? screen(containing: panelCenter)
            ?? NSScreen.main
        let bounds = screen?.visibleFrame
        let clampedOrigin = Self.clampedOrigin(
            proposedOrigin,
            panelSize: panel.frame.size,
            within: bounds
        )
        manualOrigin = clampedOrigin
        manualScreenFrame = bounds
        if panel.frame.origin != clampedOrigin {
            panel.setFrame(
                NSRect(origin: clampedOrigin, size: panel.frame.size),
                display: true
            )
        }
    }

    func endUserDrag() {
        pointerDrag = nil
        refreshPointerPassthrough(at: NSEvent.mouseLocation)
    }

    func refreshPointerPassthrough(at screenPoint: CGPoint) {
        guard panel.isVisible else {
            panel.ignoresMouseEvents = true
            return
        }
        guard pointerDrag == nil else {
            panel.ignoresMouseEvents = false
            return
        }
        let acceptsPointer = currentHitRegions().contains(
            screenPoint: screenPoint,
            panelFrame: panel.frame
        )
        let shouldIgnore = !acceptsPointer
        if panel.ignoresMouseEvents != shouldIgnore {
            panel.ignoresMouseEvents = shouldIgnore
        }
    }

    private func screen(containing point: CGPoint) -> NSScreen? {
        NSScreen.screens.first { $0.frame.contains(point) }
    }

    private static func clampedOrigin(
        _ origin: CGPoint,
        panelSize: CGSize,
        within bounds: NSRect?
    ) -> CGPoint {
        guard let bounds else { return origin }
        let maximumX = max(bounds.minX, bounds.maxX - panelSize.width)
        let maximumY = max(bounds.minY, bounds.maxY - panelSize.height)
        return CGPoint(
            x: min(max(origin.x, bounds.minX), maximumX),
            y: min(max(origin.y, bounds.minY), maximumY)
        )
    }

    private func effectiveTargetFrame(for autoFrame: NSRect) -> NSRect {
        guard let manualOrigin else { return autoFrame }
        let panelCenter = CGPoint(
            x: panel.frame.midX,
            y: panel.frame.midY
        )
        let bounds =
            manualScreenFrame
            ?? screen(containing: panelCenter)?.visibleFrame
            ?? NSScreen.main?.visibleFrame
        let origin = Self.clampedOrigin(
            manualOrigin,
            panelSize: autoFrame.size,
            within: bounds
        )
        return NSRect(origin: origin, size: autoFrame.size)
    }

    private var allowsAutomaticMovementAnimation: Bool {
        !Self.animationsAreSuppressed
            && manualOrigin == nil
            && pointerDrag == nil
    }

    private func startPointerTrackingIfNeeded() {
        guard pointerTrackingTask == nil else { return }
        pointerTrackingTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                if let self {
                    self.refreshPointerPassthrough(
                        at: NSEvent.mouseLocation
                    )
                } else {
                    return
                }
                do {
                    try await Task.sleep(
                        nanoseconds:
                            PointerMetrics
                            .trackingIntervalNanoseconds
                    )
                } catch {
                    return
                }
            }
        }
    }

    private func stopPointerTracking() {
        pointerTrackingTask?.cancel()
        pointerTrackingTask = nil
        panel.ignoresMouseEvents = true
    }

    private func clearManualPlacement() {
        pointerDrag = nil
        manualOrigin = nil
        manualScreenFrame = nil
    }

    public func beginUpdate() {
        scheduler.cancelQueuedPresentations()
        guard panel.isVisible else { return }
        transitionGeneration &+= 1
        let reduceMotion = Self.animationsAreSuppressed
        contentModel.animatesTransitions = !reduceMotion
        if reduceMotion {
            panel.alphaValue = 1
        } else if !entryAnimationIsActive,
            panel.alphaValue < 0.999
        {
            animate(
                duration: Timing.enter,
                alpha: 1,
                frame: nil
            )
        }
        if isLingering || contentModel.items.isEmpty {
            // Soft handover: committed cards or lingering translations stay
            // crisp and fully opaque while the next word is being typed.
            scheduler.cancelStaleDimming()
            if contentModel.textOpacity < 0.999 {
                animateTextOpacity(1)
            }
            return
        }
        guard !scheduler.isStaleDimPending,
            contentModel.textOpacity >= 0.999
        else {
            return
        }
        scheduler.startStaleDimmingIfNeeded()
    }

    /// Keeps the visible panel on screen for `duration` seconds after a
    /// commit, then fades out smoothly. A non-positive duration (or a panel
    /// that is not visible) hides immediately. Any newer `show(...)` result
    /// cancels the pending hide and replaces the content in place.
    public func beginLinger(duration: TimeInterval) {
        cancelLinger()
        guard duration.isFinite,
            duration > 0,
            panel.isVisible
        else {
            hide(animated: true)
            return
        }
        isLingering = true
        lingerGeneration &+= 1
        let generation = lingerGeneration
        lingerTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(
                    nanoseconds: UInt64(duration * 1_000_000_000)
                )
            } catch {
                return
            }
            guard let self,
                self.lingerGeneration == generation,
                self.isLingering
            else {
                return
            }
            self.lingerTask = nil
            self.hide(animated: true)
        }
    }

    private func cancelLinger() {
        lingerGeneration &+= 1
        lingerTask?.cancel()
        lingerTask = nil
        isLingering = false
    }

    public func updateSelection(itemID: Int) {
        let updated = contentModel.items.map { item in
            HUDItem(
                id: item.id,
                number: item.number,
                text: item.text,
                isSelected: item.id == itemID
            )
        }
        guard updated != contentModel.items else { return }
        withoutAnimation {
            contentModel.items = updated
        }
    }

    public func show(
        items: [HUDItem],
        near screenRect: CGRect,
        inputCaretRect: CGRect? = nil,
        inputFieldRect: CGRect? = nil,
        candidateSurfaceRect: CGRect? = nil,
        candidateLayoutOrientation:
            CandidateLayoutOrientation = .unknown,
        layoutStyle: HUDLayoutStyle = .candidateRow,
        position: HUDPosition = .automatic,
        spacing: Double = 8,
        opacity: Double = 0.8,
        appearance: HUDAppearance = .default,
        revision: UInt64? = nil,
        hidesOnAutomaticFlip: Bool = false,
        anchoredSourceText: String? = nil
    ) {
        // A fresh result for the next word takes over immediately: cancel
        // any pending post-commit hide and replace content in place.
        cancelLinger()
        // Single-card mode keeps the legacy behavior: a fresh live result
        // replaces the lone committed card. Queue mode never clears cards
        // that are still counting down; they ride along behind the new
        // live candidates.
        if !committedCardsKeepMultiple,
            !contentModel.committedCards.isEmpty
        {
            cancelAllCommittedCardTimers()
            withoutAnimation {
                contentModel.committedCards = []
            }
        }
        let request = HUDPresentationRequest(
            revision: revision,
            items: items,
            layoutStyle: layoutStyle,
            appearance: appearance,
            screenRect: screenRect,
            inputCaretRect: inputCaretRect,
            inputFieldRect: inputFieldRect,
            candidateSurfaceRect: candidateSurfaceRect,
            candidateLayoutOrientation:
                candidateLayoutOrientation,
            position: position,
            spacing: spacing,
            opacity: opacity,
            hidesOnAutomaticFlip: hidesOnAutomaticFlip,
            anchoredSourceText: anchoredSourceText,
            committedCards: contentModel.committedCards
        )
        currentRequest = request
        pendingLayoutRequest = nil
        contentPresentationPending = true
        scheduler.enqueue(
            request
        )
    }

    public func updateLayout(
        screenRect: CGRect,
        inputCaretRect: CGRect?,
        inputFieldRect: CGRect? = nil,
        candidateSurfaceRect: CGRect? = nil,
        candidateLayoutOrientation:
            CandidateLayoutOrientation = .unknown
    ) {
        guard let currentRequest else {
            guard panel.isVisible, !contentModel.committedCards.isEmpty else {
                return
            }
            lastResolvedRequest = lastResolvedRequest?.updatingLayout(
                screenRect: screenRect,
                inputCaretRect: inputCaretRect,
                inputFieldRect: inputFieldRect,
                candidateSurfaceRect: candidateSurfaceRect,
                candidateLayoutOrientation: candidateLayoutOrientation
            )
            refreshCommittedCardGeometry()
            return
        }
        let updated = currentRequest.updatingLayout(
            screenRect: screenRect,
            inputCaretRect: inputCaretRect,
            inputFieldRect: inputFieldRect,
            candidateSurfaceRect: candidateSurfaceRect,
            candidateLayoutOrientation:
                candidateLayoutOrientation
        )
        guard
            updated.screenRect != currentRequest.screenRect
                || updated.inputCaretRect
                    != currentRequest.inputCaretRect
                || updated.inputFieldRect
                    != currentRequest.inputFieldRect
                || updated.candidateSurfaceRect
                    != currentRequest.candidateSurfaceRect
                || updated.candidateLayoutOrientation
                    != currentRequest.candidateLayoutOrientation
        else {
            return
        }
        self.currentRequest = updated
        if contentPresentationPending {
            scheduler.enqueue(updated)
            return
        }
        guard panel.isVisible || inputProtectionHidden else { return }
        guard !entryAnimationIsActive else {
            pendingLayoutRequest = updated
            return
        }
        applyLayoutOnly(updated)
    }

    private func present(_ request: HUDPresentationRequest) {
        cancelLinger()
        scheduler.cancelStaleDimming()
        let reduceMotion = Self.animationsAreSuppressed
        contentModel.animatesTransitions = !reduceMotion
        transitionGeneration &+= 1

        if panel.isVisible, entryAnimationIsActive {
            scheduler.deferUntilPresentationReady(request)
            return
        }

        // Measure against the committed cards that exist right now, even
        // if they changed while this request was coalescing.
        let geometryRequest = request.withCommittedCards(
            contentModel.committedCards
        )
        guard let layout = geometryResolver.resolve(geometryRequest) else {
            inputProtectionHidden = false
            applyContent(
                request,
                textOpacity: 1,
                animatesText: false
            )
            contentPresentationPending = false
            panel.alphaValue = 1
            panel.orderFrontRegardless()
            displayedRevision = request.revision
            startPointerTrackingIfNeeded()
            refreshPointerPassthrough(at: NSEvent.mouseLocation)
            return
        }
        lastResolvedRequest = layout.request
        guard !layout.hidesHUD else {
            hideForInputProtection(layout)
            return
        }
        startPointerTrackingIfNeeded()
        let wasInputProtectionHidden = inputProtectionHidden
        inputProtectionHidden = false
        let update =
            wasInputProtectionHidden
            ? .entry
            : HUDPresentationScheduler.contentUpdate(
                displayedRevision: displayedRevision,
                incomingRevision: request.revision,
                isVisible: panel.isVisible
            )
        if update == .entry {
            presentEntry(layout, reduceMotion: reduceMotion)
        } else {
            presentVisible(
                layout,
                update: update,
                reduceMotion: reduceMotion
            )
        }
    }

    private func hideForInputProtection(
        _ layout: HUDPresentationLayout
    ) {
        scheduler.cancelStaleDimming()
        clearManualPlacement()
        stopPointerTracking()
        inputProtectionHidden = true
        contentPresentationPending = false
        pendingLayoutRequest = nil
        displayedRevision = nil
        panelSize = layout.panelSize
        applyContent(
            layout.request,
            showsOnlySelectedItem: layout.showsOnlySelectedItem,
            textOpacity: 1,
            animatesText: false
        )
        let reduceMotion = Self.animationsAreSuppressed
        guard panel.isVisible, !reduceMotion else {
            panel.orderOut(nil)
            panel.alphaValue = 0
            return
        }
        let generation = transitionGeneration
        NSAnimationContext.runAnimationGroup { context in
            context.duration = Timing.leave
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().alphaValue = 0
        } completionHandler: { [weak self] in
            guard let self else { return }
            Task { @MainActor in
                self.finishInputProtectionHide(
                    generation: generation
                )
            }
        }
    }

    private func finishInputProtectionHide(generation: Int) {
        guard
            transitionGeneration == generation,
            inputProtectionHidden
        else {
            return
        }
        panel.orderOut(nil)
        panel.alphaValue = 0
    }

    private func presentEntry(
        _ layout: HUDPresentationLayout,
        reduceMotion: Bool
    ) {
        contentPresentationPending = false
        panelSize = layout.panelSize
        applyContent(
            layout.request,
            showsOnlySelectedItem: layout.showsOnlySelectedItem,
            textOpacity: 1,
            animatesText: false
        )
        let targetFrame = effectiveTargetFrame(for: layout.targetFrame)
        let entryOffset: CGFloat = layout.placesBelow ? 2 : -2
        let entryFrame =
            reduceMotion
            ? targetFrame
            : targetFrame.offsetBy(dx: 0, dy: entryOffset)
        panel.setFrame(entryFrame, display: false)
        panel.alphaValue = reduceMotion ? 1 : 0
        panel.orderFrontRegardless()
        startPointerTrackingIfNeeded()
        refreshPointerPassthrough(at: NSEvent.mouseLocation)
        displayedRevision = layout.request.revision
        guard !reduceMotion else { return }

        entryAnimationGeneration &+= 1
        let generation = entryAnimationGeneration
        entryAnimationIsActive = true
        NSAnimationContext.runAnimationGroup { context in
            context.duration = Timing.enter
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().alphaValue = 1
            panel.animator().setFrame(targetFrame, display: true)
        } completionHandler: { [weak self] in
            guard let self else { return }
            Task { @MainActor in
                self.finishEntryAnimation(generation: generation)
            }
        }
    }

    private func finishEntryAnimation(generation: Int) {
        guard generation == entryAnimationGeneration,
            entryAnimationIsActive
        else {
            return
        }
        entryAnimationIsActive = false
        panel.alphaValue = 1
        if let pendingLayoutRequest {
            self.pendingLayoutRequest = nil
            applyLayoutOnly(pendingLayoutRequest)
        }
        guard let request = scheduler.takePendingRequest() else { return }
        present(request)
    }

    private func presentVisible(
        _ layout: HUDPresentationLayout,
        update: HUDContentUpdate,
        reduceMotion: Bool
    ) {
        contentPresentationPending = false
        panelSize = layout.panelSize
        if reduceMotion {
            panel.alphaValue = 1
        } else if !entryAnimationIsActive,
            panel.alphaValue < 0.999
        {
            animate(
                duration: Timing.enter,
                alpha: 1,
                frame: nil
            )
        } else {
            panel.alphaValue = 1
        }
        let animatesText =
            update == .transition
            && contentModel.textOpacity < 0.999
        applyContent(
            layout.request,
            showsOnlySelectedItem: layout.showsOnlySelectedItem,
            textOpacity: 1,
            animatesText: animatesText
        )
        // Commit content and geometry in one display pass so the old capsule
        // cannot appear clipped by the resized panel for a frame.
        panel.contentView?.layoutSubtreeIfNeeded()
        let targetFrame = effectiveTargetFrame(for: layout.targetFrame)
        if panel.frame != targetFrame {
            movePanelFrame(
                to: targetFrame,
                animated: allowsAutomaticMovementAnimation
            )
        }
        displayedRevision = layout.request.revision
    }

    private func movePanelFrame(
        to targetFrame: NSRect,
        animated: Bool
    ) {
        guard animated else {
            panel.setFrame(targetFrame, display: true)
            return
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.14
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            context.allowsImplicitAnimation = true
            panel.animator().setFrame(targetFrame, display: true)
        }
    }

    private func applyLayoutOnly(
        _ request: HUDPresentationRequest
    ) {
        guard panel.isVisible || inputProtectionHidden else { return }
        if inputProtectionHidden {
            present(request)
            return
        }
        if let targetFrame = geometryResolver.resolveLayoutOnly(
            request,
            panelSize: panelSize
        ) {
            lastResolvedRequest = request
            let effectiveFrame = effectiveTargetFrame(for: targetFrame)
            if panel.frame != effectiveFrame {
                movePanelFrame(
                    to: effectiveFrame,
                    animated: allowsAutomaticMovementAnimation
                )
            }
            return
        }
        guard let layout = geometryResolver.resolve(request) else {
            return
        }
        lastResolvedRequest = layout.request
        guard !layout.hidesHUD else {
            hideForInputProtection(layout)
            return
        }
        panelSize = layout.panelSize
        applyContent(
            layout.request,
            showsOnlySelectedItem: layout.showsOnlySelectedItem,
            textOpacity: contentModel.textOpacity,
            animatesText: false
        )
        panel.contentView?.layoutSubtreeIfNeeded()
        let targetFrame = effectiveTargetFrame(for: layout.targetFrame)
        if panel.frame != targetFrame {
            movePanelFrame(
                to: targetFrame,
                animated: allowsAutomaticMovementAnimation
            )
        }
    }

    public func hide(animated: Bool = true) {
        cancelLinger()
        clearManualPlacement()
        stopPointerTracking()
        // The panel is going away; no committed card may keep a timer
        // alive or reappear with the next result.
        cancelAllCommittedCardTimers()
        lastResolvedRequest = nil
        if !contentModel.committedCards.isEmpty {
            withoutAnimation {
                contentModel.committedCards = []
            }
        }
        scheduler.reset()
        currentRequest = nil
        pendingLayoutRequest = nil
        inputProtectionHidden = false
        contentPresentationPending = false
        entryAnimationGeneration &+= 1
        entryAnimationIsActive = false
        transitionGeneration &+= 1
        let generation = transitionGeneration
        guard panel.isVisible else {
            panel.alphaValue = 0
            geometryResolver.reset()
            return
        }
        let reduceMotion = Self.animationsAreSuppressed
        guard animated, !reduceMotion else {
            finishHiding(generation: generation)
            return
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = Timing.leave
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().alphaValue = 0
        } completionHandler: { [weak self] in
            guard let self else { return }
            Task { @MainActor in
                self.finishHiding(generation: generation)
            }
        }
    }

    // MARK: - Committed-word card queue

    /// Adds or updates one committed-word card.
    ///
    /// - When `keepMultiple` is `false`, the card replaces every existing
    ///   card (legacy single-card behavior).
    /// - When `keepMultiple` is `true`, an existing card with the same id
    ///   has its translation updated; otherwise the card is appended after
    ///   the current queue. More than `maximumCommittedCards` cards evict
    ///   the oldest card together with its countdown.
    /// - Every card runs its own countdown: pending cards get a fallback
    ///   cleanup timeout, and once a translation is displayed the card
    ///   starts (or resets) an independent `lingerDuration` timer. When a
    ///   card's timer expires only that card fades out; the panel hides
    ///   smoothly once neither cards nor live candidates remain.
    public func upsertCommittedCard(
        id: UUID,
        sourceText: String,
        translation: String?,
        anchorRect: CGRect?,
        inputCaretRect: CGRect? = nil,
        inputFieldRect: CGRect? = nil,
        candidateSurfaceRect: CGRect? = nil,
        candidateLayoutOrientation: CandidateLayoutOrientation = .unknown,
        lingerDuration: TimeInterval,
        keepMultiple: Bool
    ) {
        committedCardsKeepMultiple = keepMultiple
        let isNewCommit = !contentModel.committedCards.contains { $0.id == id }
        cardLingerDuration = lingerDuration.isFinite
            ? max(0, lingerDuration)
            : 0

        // The committed word must not appear twice: drop live candidates
        // that already show this word's translation.
        if let translation, !translation.isEmpty {
            removeLiveItems(
                matchingTranslation: translation,
                sourceText: sourceText
            )
        }

        guard cardLingerDuration > 0 else {
            // Linger disabled: committed words leave no card behind.
            cancelAllCommittedCardTimers()
            if !contentModel.committedCards.isEmpty {
                withoutAnimation {
                    contentModel.committedCards = []
                }
            }
            if panel.isVisible, contentModel.items.isEmpty {
                hide(animated: true)
            }
            return
        }

        let animates =
            contentModel.animatesTransitions
            && !Self.animationsAreSuppressed
        let mutate: () -> Void = {
            if keepMultiple {
                if let index = self.contentModel.committedCards
                    .firstIndex(where: { $0.id == id })
                {
                    self.contentModel.committedCards[index].translation =
                        translation
                } else {
                    self.contentModel.committedCards.append(
                        HUDCommittedCard(
                            id: id,
                            sourceText: sourceText,
                            translation: translation
                        )
                    )
                    self.evictOverflowCommittedCards()
                }
            } else {
                self.cancelAllCommittedCardTimers()
                self.contentModel.committedCards = [
                    HUDCommittedCard(
                        id: id,
                        sourceText: sourceText,
                        translation: translation
                    )
                ]
            }
        }
        if animates {
            withAnimation(
                .easeOut(duration: Timing.textTransition)
            ) {
                mutate()
            }
        } else {
            withoutAnimation(mutate)
        }

        // Only the upserted card is re-armed; every other card keeps its
        // own already-running countdown untouched.
        armCommittedCardTimers(for: id)

        if contentModel.committedCards.isEmpty
            && contentModel.items.isEmpty
        {
            if panel.isVisible {
                hide(animated: true)
            }
            return
        }

        if panel.isVisible {
            // Only a new word moves the row. An older translation finishing
            // out of order must never restore its previous input position.
            if isNewCommit, let anchorRect, !anchorRect.isEmpty {
                lastResolvedRequest = lastResolvedRequest?.updatingLayout(
                    screenRect: anchorRect,
                    inputCaretRect: inputCaretRect,
                    inputFieldRect: inputFieldRect,
                    candidateSurfaceRect: candidateSurfaceRect,
                    candidateLayoutOrientation: candidateLayoutOrientation
                )
            }
            refreshCommittedCardGeometry()
            return
        }

        // Fast typing can commit a word before any live preview ever opened
        // the panel (or after the previous cards faded out). Present the
        // panel directly from the committed word's anchor rect so committed
        // cards are never trapped invisible.
        guard let targetAnchor = anchorRect ?? lastResolvedRequest?.screenRect,
            !targetAnchor.isNull,
            !targetAnchor.isEmpty
        else {
            return
        }
        let base = lastResolvedRequest
        let entryRequest = HUDPresentationRequest(
            revision: nil,
            items: contentModel.items,
            layoutStyle: base?.layoutStyle ?? .selectedTranslations,
            appearance: base?.appearance ?? contentModel.appearance,
            screenRect: targetAnchor,
            inputCaretRect: inputCaretRect,
            inputFieldRect: inputFieldRect ?? base?.inputFieldRect,
            candidateSurfaceRect: candidateSurfaceRect,
            candidateLayoutOrientation: candidateLayoutOrientation,
            position: base?.position ?? .automatic,
            spacing: base?.spacing ?? DisplayPreferences.defaultCandidateSpacing,
            opacity: base?.opacity ?? contentModel.backgroundOpacity,
            hidesOnAutomaticFlip: false,
            anchoredSourceText: nil,
            committedCards: contentModel.committedCards
        )
        guard let layout = geometryResolver.resolve(entryRequest),
            !layout.hidesHUD
        else {
            return
        }
        lastResolvedRequest = layout.request
        inputProtectionHidden = false
        presentEntry(layout, reduceMotion: Self.animationsAreSuppressed)
    }

    /// Removes one committed card, e.g. when its translation failed and
    /// the placeholder should not stay. Hides the panel when neither cards
    /// nor live candidates remain.
    public func removeCommittedCard(id: UUID) {
        expireCommittedCard(id)
    }

    /// Clears only the live (not-yet-committed) candidate items, for
    /// example when Esc cancels the current pinyin. Committed cards keep
    /// running their own countdowns; the panel hides only when nothing
    /// remains at all.
    public func clearLiveCandidates(animated: Bool = true) {
        scheduler.cancelQueuedPresentations()
        cancelLinger()
        currentRequest = nil
        pendingLayoutRequest = nil
        inputProtectionHidden = false
        contentPresentationPending = false
        displayedRevision = nil
        entryAnimationGeneration &+= 1
        entryAnimationIsActive = false
        transitionGeneration &+= 1
        withoutAnimation {
            contentModel.items = []
            contentModel.anchoredSourceText = nil
        }
        lastResolvedRequest = lastResolvedRequest?.withItems([])
        guard !contentModel.committedCards.isEmpty else {
            hide(animated: animated)
            return
        }
        guard panel.isVisible else { return }
        refreshCommittedCardGeometry()
    }

    /// Full reset for app switches or monitoring stops: cancels every card
    /// countdown, empties committed cards and live items, and hides the
    /// panel.
    public func hideAll(animated: Bool = true) {
        cancelAllCommittedCardTimers()
        withoutAnimation {
            contentModel.committedCards = []
            contentModel.items = []
            contentModel.anchoredSourceText = nil
        }
        hide(animated: animated)
    }

    private func evictOverflowCommittedCards() {
        while contentModel.committedCards.count
            > Self.maximumCommittedCards
        {
            let evicted = contentModel.committedCards.removeFirst()
            cancelCardTimers(evicted.id)
        }
    }

    /// Arms the independent countdown of a single card: pending cards get
    /// the fallback cleanup timeout, translated cards start (or reset)
    /// their own linger timer.
    private func armCommittedCardTimers(for id: UUID) {
        guard let card = contentModel.committedCards.first(
            where: { $0.id == id }
        ) else {
            return
        }
        if card.isPending {
            cancelCommittedCardLingerTimer(id)
            startPendingCommittedCardTimeout(id)
        } else {
            cancelPendingCommittedCardTimeout(id)
            startCommittedCardLingerTimer(
                id: id,
                duration: cardLingerDuration
            )
        }
    }

    private func startCommittedCardLingerTimer(
        id: UUID,
        duration: TimeInterval
    ) {
        cancelCommittedCardLingerTimer(id)
        cardTimerGenerations[id, default: 0] &+= 1
        let generation = cardTimerGenerations[id] ?? 0
        cardTimers[id] = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(
                    nanoseconds: UInt64(duration * 1_000_000_000)
                )
            } catch {
                return
            }
            guard let self,
                self.cardTimerGenerations[id] == generation
            else {
                return
            }
            self.cardTimers[id] = nil
            self.expireCommittedCard(id)
        }
    }

    private func cancelCommittedCardLingerTimer(_ id: UUID) {
        cardTimerGenerations[id, default: 0] &+= 1
        cardTimers[id]?.cancel()
        cardTimers[id] = nil
    }

    private func cancelCardTimers(_ id: UUID) {
        cancelCommittedCardLingerTimer(id)
        cancelPendingCommittedCardTimeout(id)
        cardTimerGenerations[id] = nil
    }

    private func cancelAllCommittedCardTimers() {
        for id in Array(cardTimers.keys) {
            cancelCommittedCardLingerTimer(id)
        }
        cardTimers.removeAll()
        for task in cardPendingTimers.values {
            task.cancel()
        }
        cardPendingTimers.removeAll()
        cardTimerGenerations.removeAll()
    }

    private func startPendingCommittedCardTimeout(_ id: UUID) {
        guard cardPendingTimers[id] == nil else { return }
        cardPendingTimers[id] = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(
                    nanoseconds: UInt64(
                        Self.pendingCommittedCardTimeout
                            * 1_000_000_000
                    )
                )
            } catch {
                return
            }
            guard let self else { return }
            self.cardPendingTimers[id] = nil
            // The translation never arrived; drop the placeholder card.
            guard let card = self.contentModel.committedCards.first(
                where: { $0.id == id }
            ), card.isPending else { return }
            self.expireCommittedCard(id)
        }
    }

    private func cancelPendingCommittedCardTimeout(_ id: UUID) {
        cardPendingTimers[id]?.cancel()
        cardPendingTimers[id] = nil
    }

    /// Fades out exactly one card. Remaining cards keep their own
    /// countdowns; the whole panel hides smoothly only when neither
    /// committed cards nor live candidates remain.
    private func expireCommittedCard(_ id: UUID) {
        cancelCardTimers(id)
        guard contentModel.committedCards.contains(where: { $0.id == id })
        else {
            return
        }
        let animates =
            contentModel.animatesTransitions
            && !Self.animationsAreSuppressed
        let changes = {
            self.contentModel.committedCards.removeAll { $0.id == id }
        }
        if animates {
            withAnimation(
                .easeOut(duration: Timing.leave)
            ) {
                changes()
            }
        } else {
            withoutAnimation(changes)
        }
        if contentModel.committedCards.isEmpty
            && contentModel.items.isEmpty
        {
            hide(animated: true)
            return
        }
        refreshCommittedCardGeometry()
    }

    /// Drops live candidates that duplicate a committed word's translation
    /// so the same word cannot appear in both areas at once.
    private func removeLiveItems(
        matchingTranslation translation: String,
        sourceText: String
    ) {
        let duplicate = contentModel.items.contains {
            $0.text == translation
        }
        let anchorMatches =
            contentModel.anchoredSourceText == sourceText
        guard duplicate || anchorMatches else { return }
        let animates =
            contentModel.animatesTransitions
            && !Self.animationsAreSuppressed
        let changes = {
            if duplicate {
                self.contentModel.items.removeAll {
                    $0.text == translation
                }
            }
            if anchorMatches {
                self.contentModel.anchoredSourceText = nil
            }
        }
        if animates {
            withAnimation(
                .easeOut(duration: Timing.textTransition)
            ) {
                changes()
            }
        } else {
            withoutAnimation(changes)
        }
        if currentRequest?.items == contentModel.items {
            currentRequest = currentRequest?.withItems(
                contentModel.items
            )
        }
    }

    /// Re-measures and repositions the panel after the card queue changed,
    /// so cards and live candidates never overlap or clip.
    private func refreshCommittedCardGeometry() {
        guard panel.isVisible else { return }
        guard let base = lastResolvedRequest else { return }
        let stamped = base
            .withItems(contentModel.items)
            .withCommittedCards(contentModel.committedCards)
        guard let layout = geometryResolver.resolve(stamped),
            !layout.hidesHUD
        else {
            return
        }
        panelSize = layout.panelSize
        let targetFrame = effectiveTargetFrame(for: layout.targetFrame)
        guard panel.frame != targetFrame else { return }
        let animates =
            contentModel.animatesTransitions
            && allowsAutomaticMovementAnimation
        guard animates else {
            panel.setFrame(targetFrame, display: true)
            return
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = Timing.leave
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().setFrame(
                targetFrame,
                display: true
            )
        }
    }

    private func animate(
        duration: TimeInterval,
        alpha: CGFloat,
        frame: NSRect?
    ) {
        NSAnimationContext.runAnimationGroup { context in
            context.duration = duration
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().alphaValue = alpha
            if let frame {
                panel.animator().setFrame(frame, display: true)
            }
        }
    }

    private func finishHiding(generation: Int) {
        guard generation == transitionGeneration else { return }
        panel.orderOut(nil)
        panel.alphaValue = 0
        displayedRevision = nil
        currentRequest = nil
        pendingLayoutRequest = nil
        inputProtectionHidden = false
        contentPresentationPending = false
        geometryResolver.reset()
    }

    private func applyContent(
        _ request: HUDPresentationRequest,
        showsOnlySelectedItem: Bool? = nil,
        textOpacity: Double,
        animatesText: Bool
    ) {
        let changes = {
            self.contentModel.items = request.items
            self.contentModel.layoutStyle = request.layoutStyle
            self.contentModel.appearance = request.appearance
            self.contentModel.backgroundOpacity = request.opacity
            self.contentModel.anchoredSourceText =
                request.anchoredSourceText
            if let showsOnlySelectedItem {
                self.contentModel.showsOnlySelectedItem =
                    showsOnlySelectedItem
            }
            self.contentModel.textOpacity = textOpacity
        }
        if animatesText {
            withAnimation(
                .easeOut(duration: Timing.textTransition)
            ) {
                changes()
            }
        } else {
            withoutAnimation(changes)
        }
    }

    private func animateTextOpacity(_ opacity: Double) {
        if contentModel.animatesTransitions {
            withAnimation(
                .easeOut(duration: Timing.textTransition)
            ) {
                contentModel.textOpacity = opacity
            }
        } else {
            withoutAnimation {
                contentModel.textOpacity = opacity
            }
        }
    }

    private func withoutAnimation(_ changes: () -> Void) {
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction, changes)
    }

}

/// Borderless HUD panel that never becomes key or main, so clicking a
/// capsule to drag it cannot steal focus from the host editor or IME.
private final class HUDPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Persistent hosting view that limits mouse interaction to the visible
/// capsule surfaces and reports drag events to `HUDController`.
@MainActor
private final class HUDInteractiveHostingView<Content: View>:
    NSHostingView<Content>
{
    var hitRegionProvider: (() -> HUDHitRegions)?
    var onMouseDown: (() -> Void)?
    var onMouseDragged: (() -> Void)?
    var onMouseUp: (() -> Void)?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        // `hitTest` receives window-base coordinates for the window's
        // content view; capsule rects use the same bottom-left local axes.
        let localPoint = CGPoint(
            x: point.x - frame.minX,
            y: point.y - frame.minY
        )
        guard
            hitRegionProvider?().contains(localPoint: localPoint)
                ?? false
        else {
            return nil
        }
        return self
    }

    override func mouseDown(with event: NSEvent) {
        onMouseDown?()
    }

    override func mouseDragged(with event: NSEvent) {
        onMouseDragged?()
    }

    override func mouseUp(with event: NSEvent) {
        onMouseUp?()
    }
}
