import AppKit
import CoreGraphics
import PinyinLensCore

struct HUDHorizontalAnchor: Equatable {
    static let followThreshold: CGFloat = 8

    let screenFrame: NSRect
    let offsetX: CGFloat
    private(set) var candidateOriginX: CGFloat

    static func initial(
        screenFrame: NSRect,
        hudOriginX: CGFloat,
        candidateOriginX: CGFloat
    ) -> HUDHorizontalAnchor {
        HUDHorizontalAnchor(
            screenFrame: screenFrame,
            offsetX: hudOriginX - candidateOriginX,
            candidateOriginX: candidateOriginX
        )
    }

    func resolvedHUDOriginX(candidateOriginX: CGFloat) -> CGFloat {
        let acceptedCandidateOriginX =
            shouldFollow(candidateOriginX: candidateOriginX)
            ? candidateOriginX
            : self.candidateOriginX
        return acceptedCandidateOriginX + offsetX
    }

    func following(candidateOriginX: CGFloat) -> HUDHorizontalAnchor {
        guard shouldFollow(candidateOriginX: candidateOriginX) else {
            return self
        }
        return HUDHorizontalAnchor(
            screenFrame: screenFrame,
            offsetX: offsetX,
            candidateOriginX: candidateOriginX
        )
    }

    func shouldFollow(candidateOriginX: CGFloat) -> Bool {
        abs(candidateOriginX - self.candidateOriginX)
            >= Self.followThreshold
    }
}

struct HUDPresentationRequest {
    let revision: UInt64?
    let items: [HUDItem]
    let layoutStyle: HUDLayoutStyle
    let appearance: HUDAppearance
    let screenRect: CGRect
    let inputCaretRect: CGRect?
    let inputFieldRect: CGRect?
    let candidateSurfaceRect: CGRect?
    let candidateLayoutOrientation: CandidateLayoutOrientation
    let position: HUDPosition
    let spacing: Double
    let opacity: Double
    let hidesOnAutomaticFlip: Bool
    let anchoredSourceText: String?
    /// Committed-word cards that must be measured together with the live
    /// items so the panel is sized for the whole queue.
    let committedCards: [HUDCommittedCard]

    init(
        revision: UInt64?,
        items: [HUDItem],
        layoutStyle: HUDLayoutStyle,
        appearance: HUDAppearance,
        screenRect: CGRect,
        inputCaretRect: CGRect?,
        inputFieldRect: CGRect? = nil,
        candidateSurfaceRect: CGRect? = nil,
        candidateLayoutOrientation:
            CandidateLayoutOrientation = .unknown,
        position: HUDPosition = .automatic,
        spacing: Double,
        opacity: Double,
        hidesOnAutomaticFlip: Bool = false,
        anchoredSourceText: String? = nil,
        committedCards: [HUDCommittedCard] = []
    ) {
        self.revision = revision
        self.items = items
        self.layoutStyle = layoutStyle
        self.appearance = appearance
        self.screenRect = screenRect
        self.inputCaretRect = inputCaretRect
        self.inputFieldRect = inputFieldRect
        self.candidateSurfaceRect = candidateSurfaceRect
        self.candidateLayoutOrientation =
            candidateLayoutOrientation
        self.position = position
        self.spacing = spacing
        self.opacity = opacity
        self.hidesOnAutomaticFlip = hidesOnAutomaticFlip
        self.anchoredSourceText = anchoredSourceText
        self.committedCards = committedCards
    }

    func updatingLayout(
        screenRect: CGRect,
        inputCaretRect: CGRect?
    ) -> Self {
        updatingLayout(
            screenRect: screenRect,
            inputCaretRect: inputCaretRect,
            inputFieldRect: inputFieldRect,
            candidateSurfaceRect: candidateSurfaceRect,
            candidateLayoutOrientation:
                candidateLayoutOrientation
        )
    }

    func updatingLayout(
        screenRect: CGRect,
        inputCaretRect: CGRect?,
        candidateSurfaceRect: CGRect?
    ) -> Self {
        updatingLayout(
            screenRect: screenRect,
            inputCaretRect: inputCaretRect,
            inputFieldRect: inputFieldRect,
            candidateSurfaceRect: candidateSurfaceRect,
            candidateLayoutOrientation:
                candidateLayoutOrientation
        )
    }

    func updatingLayout(
        screenRect: CGRect,
        inputCaretRect: CGRect?,
        inputFieldRect: CGRect?,
        candidateSurfaceRect: CGRect?,
        candidateLayoutOrientation:
            CandidateLayoutOrientation? = nil
    ) -> Self {
        Self(
            revision: revision,
            items: items,
            layoutStyle: layoutStyle,
            appearance: appearance,
            screenRect: screenRect,
            inputCaretRect: inputCaretRect,
            inputFieldRect: inputFieldRect,
            candidateSurfaceRect: candidateSurfaceRect,
            candidateLayoutOrientation:
                candidateLayoutOrientation
                ?? self.candidateLayoutOrientation,
            position: position,
            spacing: spacing,
            opacity: opacity,
            hidesOnAutomaticFlip: hidesOnAutomaticFlip,
            anchoredSourceText: anchoredSourceText,
            committedCards: committedCards
        )
    }

    func withItems(_ items: [HUDItem]) -> Self {
        Self(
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
            committedCards: committedCards
        )
    }

    func withCommittedCards(
        _ committedCards: [HUDCommittedCard]
    ) -> Self {
        Self(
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
            committedCards: committedCards
        )
    }
}

struct HUDPresentationLayout {
    let request: HUDPresentationRequest
    let showsOnlySelectedItem: Bool
    let panelSize: NSSize
    let targetFrame: NSRect
    let placesBelow: Bool
    let hidesHUD: Bool
}

@MainActor
struct HUDGeometryResolver {
    private struct ResolvedScreenContext {
        let candidateRect: CGRect
        let inputCaretRect: CGRect?
        let inputFieldRect: CGRect?
        let candidateSurfaceRect: CGRect?
        let candidateLayoutOrientation: CandidateLayoutOrientation
        let screen: NSScreen
        let fixedOriginX: CGFloat?
    }

    /// Extra rightward shift applied to placements derived from the
    /// candidate bar so the HUD does not sit directly above the caret.
    /// `HUDController` keeps this in sync with the user preference.
    var horizontalOffset: CGFloat = 0

    private var horizontalAnchor: HUDHorizontalAnchor?
    private var previousPlacesBelow: Bool?
    private var previousCandidateSide: HUDCandidateSide?
    private var previousFallbackCandidateHasInputRoomBelow: Bool?
    private var resolvedScreenFrame: NSRect?

    mutating func resolve(
        _ request: HUDPresentationRequest
    ) -> HUDPresentationLayout? {
        guard let context = screenContext(for: request) else {
            return nil
        }
        let maximumWidth = Self.maximumPanelWidth(
            in: context.screen.visibleFrame,
            fixedOriginX: context.fixedOriginX
        )
        // Independent committed-card windows already occupy part of the
        // available width. Fit the live items against what genuinely
        // remains so the whole split row never exceeds the screen space and
        // never truncates text.
        let hasAnchor =
            request.anchoredSourceText.map { !$0.isEmpty } ?? false
        let committedCardsWidth =
            HUDLayoutPlan.committedCardsOccupiedWidth(
                request.committedCards,
                appearance: request.appearance,
                reservesGapForLiveWindow:
                    hasAnchor || !request.items.isEmpty
            )
        let itemsMaximumWidth = max(
            HUDGeometry.minimumPanelWidth,
            maximumWidth - committedCardsWidth
        )
        let fittedItems = HUDLayoutPlan.itemsFittingPartsOfSpeech(
            request.items,
            maximumWidth: itemsMaximumWidth,
            layoutStyle: request.layoutStyle,
            appearance: request.appearance
        )
        let resolvedRequest =
            fittedItems == request.items
            ? request
            : request.withItems(fittedItems)
        let showsOnlySelectedItem = HUDLayoutPlan.requiresSelectedOnly(
            for: resolvedRequest.items,
            maximumWidth: itemsMaximumWidth,
            layoutStyle: resolvedRequest.layoutStyle,
            appearance: resolvedRequest.appearance
        )
        let panelSize = HUDLayoutPlan.panelSize(
            for: resolvedRequest.items,
            maximumWidth: maximumWidth,
            selectedOnly: showsOnlySelectedItem,
            layoutStyle: resolvedRequest.layoutStyle,
            appearance: resolvedRequest.appearance,
            anchoredSourceText: resolvedRequest.anchoredSourceText,
            committedCards: resolvedRequest.committedCards
        )
        let layout = placement(
            context: context,
            panelSize: panelSize,
            position: resolvedRequest.position,
            spacing: resolvedRequest.spacing,
            candidateOriginX: resolvedRequest.screenRect.minX,
            hidesOnAutomaticFlip: resolvedRequest.hidesOnAutomaticFlip
        )
        return HUDPresentationLayout(
            request: resolvedRequest,
            showsOnlySelectedItem: showsOnlySelectedItem,
            panelSize: panelSize,
            targetFrame: layout.frame,
            placesBelow: layout.placesBelow,
            hidesHUD: layout.hidesHUD
        )
    }

    mutating func resolveLayoutOnly(
        _ request: HUDPresentationRequest,
        panelSize: NSSize
    ) -> NSRect? {
        guard let context = screenContext(for: request) else {
            return nil
        }
        let maximumWidth = Self.maximumPanelWidth(
            in: context.screen.visibleFrame,
            fixedOriginX: context.fixedOriginX
        )
        // Nil asks the controller to run the full content layout when the
        // current panel is wider than the remaining target-screen space.
        guard panelSize.width <= maximumWidth + 0.5 else {
            return nil
        }
        let layout = placement(
            context: context,
            panelSize: panelSize,
            position: request.position,
            spacing: request.spacing,
            candidateOriginX: request.screenRect.minX,
            hidesOnAutomaticFlip: request.hidesOnAutomaticFlip
        )
        return layout.hidesHUD ? nil : layout.frame
    }

    mutating func reset() {
        horizontalAnchor = nil
        previousPlacesBelow = nil
        previousCandidateSide = nil
        previousFallbackCandidateHasInputRoomBelow = nil
        resolvedScreenFrame = nil
    }

    static func maximumPanelWidth(
        in visibleFrame: CGRect,
        fixedOriginX: CGFloat?
    ) -> CGFloat {
        let fullWidth = visibleFrame.width
        guard let fixedOriginX else {
            return max(HUDGeometry.minimumPanelWidth, fullWidth)
        }
        let availableWidth =
            visibleFrame.maxX - fixedOriginX
        return max(
            HUDGeometry.minimumPanelWidth,
            min(fullWidth, availableWidth)
        )
    }

    /// Bounds used for placement decisions. The top, left and right edges
    /// keep following the system visible frame (so the HUD stays clear of
    /// the menu bar), while the bottom edge extends to the display's full
    /// frame. `visibleFrame` excludes a visible Dock, which previously made
    /// the HUD flip above the candidate bar while the input still visibly
    /// sat well above the screen bottom.
    static func placementBounds(
        visibleFrame: CGRect,
        screenFrame: CGRect
    ) -> CGRect {
        let bottomEdge = min(visibleFrame.minY, screenFrame.minY)
        return CGRect(
            x: visibleFrame.minX,
            y: bottomEdge,
            width: visibleFrame.width,
            height: max(0, visibleFrame.maxY - bottomEdge)
        )
    }

    private func screenContext(
        for request: HUDPresentationRequest
    ) -> ResolvedScreenContext? {
        guard
            let mainScreen = NSScreen.screens.first(where: {
                $0.frame.origin == .zero
            })
                ?? NSScreen.main
        else {
            return nil
        }
        let candidateRect = CGRect(
            x: request.screenRect.minX,
            y: mainScreen.frame.maxY - request.screenRect.maxY,
            width: request.screenRect.width,
            height: request.screenRect.height
        )
        let inputCaretRect = request.inputCaretRect.map {
            CGRect(
                x: $0.minX,
                y: mainScreen.frame.maxY - $0.maxY,
                width: $0.width,
                height: $0.height
            )
        }
        let inputFieldRect = request.inputFieldRect.map {
            CGRect(
                x: $0.minX,
                y: mainScreen.frame.maxY - $0.maxY,
                width: $0.width,
                height: $0.height
            )
        }
        let candidateSurfaceRect = request.candidateSurfaceRect.map {
            CGRect(
                x: $0.minX,
                y: mainScreen.frame.maxY - $0.maxY,
                width: $0.width,
                height: $0.height
            )
        }
        let targetScreen =
            NSScreen.screens.first {
                $0.frame.contains(
                    NSPoint(
                        x: candidateRect.midX,
                        y: candidateRect.midY
                    )
                )
            } ?? mainScreen
        let candidateOriginX = candidateRect.minX
        let fixedOriginX =
            request.position == .automatic
            ? horizontalAnchor.flatMap { anchor -> CGFloat? in
                guard anchor.screenFrame == targetScreen.frame else {
                    return nil
                }
                let hudOriginX = anchor.resolvedHUDOriginX(
                    candidateOriginX: candidateOriginX
                )
                let availableWidth =
                    targetScreen.visibleFrame.maxX
                    - hudOriginX
                return availableWidth >= HUDGeometry.minimumPanelWidth
                    ? hudOriginX
                    : nil
            }
            : nil
        return ResolvedScreenContext(
            candidateRect: candidateRect,
            inputCaretRect: inputCaretRect,
            inputFieldRect: inputFieldRect,
            candidateSurfaceRect: candidateSurfaceRect,
            candidateLayoutOrientation:
                request.candidateLayoutOrientation,
            screen: targetScreen,
            fixedOriginX: fixedOriginX
        )
    }

    private mutating func placement(
        context: ResolvedScreenContext,
        panelSize: NSSize,
        position: HUDPosition,
        spacing: Double,
        candidateOriginX: CGFloat,
        hidesOnAutomaticFlip: Bool = false
    ) -> HUDLayoutResult {
        let placementBounds = Self.placementBounds(
            visibleFrame: context.screen.visibleFrame,
            screenFrame: context.screen.frame
        )
        let stablePlacesBelow =
            resolvedScreenFrame == context.screen.frame
            ? previousPlacesBelow
            : nil
        let stableFallbackCandidateHasInputRoomBelow =
            resolvedScreenFrame == context.screen.frame
            ? previousFallbackCandidateHasInputRoomBelow
            : nil
        let stableCandidateSide =
            resolvedScreenFrame == context.screen.frame
            ? previousCandidateSide
            : nil
        let layout = HUDLayout.placement(
            near: context.candidateRect,
            panelSize: panelSize,
            visibleFrame: placementBounds,
            position: position,
            spacing: spacing,
            horizontalOrigin: context.fixedOriginX,
            inputCaretRect: context.inputCaretRect,
            inputFieldRect: context.inputFieldRect,
            candidateSurfaceRect:
                context.candidateSurfaceRect,
            candidateLayoutOrientation:
                context.candidateLayoutOrientation,
            stablePlacesBelow: stablePlacesBelow,
            stableCandidateSide: stableCandidateSide,
            hidesOnAutomaticFlip: hidesOnAutomaticFlip,
            stableFallbackCandidateHasInputRoomBelow:
                stableFallbackCandidateHasInputRoomBelow,
            horizontalOffset: horizontalOffset
        )
        let alignedFrame = Self.pixelAligned(
            layout.frame,
            scale: context.screen.backingScaleFactor
        )
        let alignedLayout = HUDLayoutResult(
            frame: alignedFrame,
            placesBelow: layout.placesBelow,
            placementMode: layout.placementMode,
            candidateSide: layout.candidateSide,
            hidesHUD: layout.hidesHUD,
            fallbackCandidateHasInputRoomBelow:
                layout.fallbackCandidateHasInputRoomBelow
        )
        if position == .above {
            horizontalAnchor = nil
        } else if alignedLayout.placementMode == .candidate {
            if let horizontalAnchor,
                context.fixedOriginX != nil,
                horizontalAnchor.screenFrame == context.screen.frame
            {
                self.horizontalAnchor =
                    horizontalAnchor.following(
                        candidateOriginX: candidateOriginX
                    )
            } else {
                self.horizontalAnchor =
                    HUDHorizontalAnchor.initial(
                        screenFrame: context.screen.frame,
                        hudOriginX: alignedLayout.frame.minX,
                        candidateOriginX: candidateOriginX
                    )
            }
        } else {
            horizontalAnchor = nil
        }
        resolvedScreenFrame = context.screen.frame
        previousPlacesBelow = alignedLayout.placesBelow
        previousCandidateSide = alignedLayout.candidateSide
        previousFallbackCandidateHasInputRoomBelow =
            alignedLayout.fallbackCandidateHasInputRoomBelow
        return alignedLayout
    }

    private static func pixelAligned(
        _ frame: CGRect,
        scale: CGFloat
    ) -> CGRect {
        guard scale.isFinite, scale > 0 else { return frame }
        return CGRect(
            x: (frame.minX * scale).rounded() / scale,
            y: (frame.minY * scale).rounded() / scale,
            width: frame.width,
            height: frame.height
        )
    }
}
