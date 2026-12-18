import CoreGraphics
import PinyinLensCore

enum HUDPlacementMode: Equatable {
    case candidate
    case upperRightOfCaret
    case rightOfCandidate
    case leftOfCandidate
    case verticalClearance
}

struct HUDLayoutResult: Equatable {
    let frame: CGRect
    let placesBelow: Bool
    let placementMode: HUDPlacementMode
    let candidateSide: HUDCandidateSide?
    let hidesHUD: Bool
    let fallbackCandidateHasInputRoomBelow: Bool?
}

enum HUDLayout {
    private static let directionHysteresis: CGFloat = 3
    private static let fallbackClearanceHysteresis: CGFloat = 3
    private static let minimumFallbackInputRowClearance: CGFloat = 24
    private static let fallbackInputRowClearanceRatio: CGFloat = 0.75
    private static let inputFieldOverlapTolerance: CGFloat = 2
    private static let minimumCaretLineHeight: CGFloat = 16

    static func placement(
        near candidateRect: CGRect,
        panelSize: CGSize,
        visibleFrame: CGRect,
        position: HUDPosition = .automatic,
        spacing: Double,
        horizontalOrigin: CGFloat? = nil,
        inputCaretRect: CGRect? = nil,
        inputFieldRect: CGRect? = nil,
        candidateSurfaceRect: CGRect? = nil,
        candidateLayoutOrientation: CandidateLayoutOrientation = .unknown,
        stablePlacesBelow: Bool? = nil,
        stableCandidateSide: HUDCandidateSide? = nil,
        hidesOnAutomaticFlip: Bool = false,
        stableFallbackCandidateHasInputRoomBelow: Bool? = nil,
        horizontalOffset: CGFloat = 0
    ) -> HUDLayoutResult {
        let gap = CGFloat(max(0, spacing))
        let minimumX = visibleFrame.minX
        let maximumX = max(
            minimumX,
            visibleFrame.maxX - panelSize.width
        )
        // A fixed horizontal origin (the follow anchor) already carries the
        // configured offset from the first placement, so only add it again
        // when deriving the X from the candidate bar itself.
        let candidateAlignedX =
            position == .above
            ? candidateRect.minX
            : horizontalOrigin ?? candidateRect.minX
        let preferredX =
            horizontalOrigin == nil
            ? candidateAlignedX + horizontalOffset
            : candidateAlignedX
        let baseX = max(
            minimumX,
            min(preferredX, maximumX)
        )
        let below = candidateRect.minY - panelSize.height - gap
        let above = candidateRect.maxY + gap
        let belowFits = below >= visibleFrame.minY
        let aboveFits =
            above + panelSize.height
            <= visibleFrame.maxY
        let automaticFlipProtectionEnabled =
            hidesOnAutomaticFlip && position == .automatic
        let fallbackCandidateHasInputRoomBelow =
            position == .automatic && inputCaretRect == nil
            ? Self.fallbackCandidateHasInputRoomBelow(
                candidateRect: candidateRect,
                visibleFrame: visibleFrame,
                stableValue:
                    stableFallbackCandidateHasInputRoomBelow
            )
            : nil
        let inputFieldIsFlipped: Bool?
        if inputCaretRect == nil, let inputFieldRect {
            let candidateFrameForDirection =
                candidateSurfaceRect ?? candidateRect
            inputFieldIsFlipped =
                candidateFrameForDirection.minY
                >= inputFieldRect.maxY - Self.inputFieldOverlapTolerance
        } else {
            inputFieldIsFlipped = nil
        }

        let desiredPlacesBelow: Bool
        if position == .above {
            desiredPlacesBelow = false
        } else if let stablePlacesBelow,
            let inputCaretRect,
            abs(candidateRect.midY - inputCaretRect.midY)
                < Self.directionHysteresis
        {
            desiredPlacesBelow = stablePlacesBelow
        } else if let inputFieldIsFlipped {
            desiredPlacesBelow = !inputFieldIsFlipped
        } else {
            // Without reliable caret geometry, prefer below because macOS
            // commonly places the candidate bar under the edited line.
            desiredPlacesBelow =
                inputCaretRect.map {
                    candidateRect.midY <= $0.midY
                } ?? true
        }
        var placesBelow: Bool
        if desiredPlacesBelow, belowFits {
            placesBelow = true
        } else if !desiredPlacesBelow, aboveFits {
            placesBelow = false
        } else {
            placesBelow = belowFits
        }
        let proposedY = placesBelow ? below : above

        let minimumY = visibleFrame.minY
        let maximumY = max(
            minimumY,
            visibleFrame.maxY - panelSize.height
        )
        let baseY = max(
            minimumY,
            min(proposedY, maximumY)
        )

        var x = baseX
        var y = baseY
        var mode = HUDPlacementMode.candidate
        let baseFrame = CGRect(
            x: baseX,
            y: baseY,
            width: panelSize.width,
            height: panelSize.height
        )
        if position == .automatic,
            let inputCaretRect,
            overlapsInputLine(baseFrame, caret: inputCaretRect)
        {
            // Put the HUD above and to the right of the input line instead
            // of on the caret's row. Near the bottom edge the candidate bar
            // may be flipped above the input, so shifting only horizontally
            // would cover the freshly typed text. Even when the candidate
            // bar already sits to the right of the caret, keep its horizontal
            // alignment but still raise the HUD off the input row. Clamp the
            // horizontal shift so bottom-right inputs get the same raised
            // placement.
            let lineHeight = max(
                inputCaretRect.height,
                Self.minimumCaretLineHeight
            )
            let raisedX = max(
                minimumX,
                min(
                    max(
                        baseX,
                        inputCaretRect.maxX + gap + horizontalOffset
                    ),
                    maximumX
                )
            )
            let raisedY = inputCaretRect.maxY + lineHeight + gap
            let clampedRaisedY = max(
                minimumY,
                min(raisedY, maximumY)
            )
            let raisedFrame = CGRect(
                x: raisedX,
                y: clampedRaisedY,
                width: panelSize.width,
                height: panelSize.height
            )
            let surfaceRect = candidateSurfaceRect ?? candidateRect
            if raisedY <= maximumY + 0.5,
                raisedFrame.minY >= inputCaretRect.maxY,
                !surfaceRect.intersects(raisedFrame)
            {
                x = raisedX
                y = clampedRaisedY
                mode = .upperRightOfCaret
            } else {
                // The upper-right spot is blocked (for example by the
                // candidate bar near the top edge); clear the input row in
                // the direction away from the candidate bar.
                let clearAbove = inputCaretRect.maxY + gap
                let clearBelow =
                    inputCaretRect.minY - panelSize.height - gap
                let clearance =
                    placesBelow ? clearBelow : clearAbove
                y = max(
                    minimumY,
                    min(clearance, maximumY)
                )
                mode = .verticalClearance
            }
        }
        let automaticallyFlippedAbove =
            position == .automatic
            && desiredPlacesBelow
            && !placesBelow
        if automaticallyFlippedAbove, inputCaretRect == nil {
            // No caret (common in web editors). The first line above the
            // candidate window may contain the composition, across its full
            // width. Reserve that line plus one line of breathing room.
            let surface = candidateSurfaceRect ?? candidateRect
            let row = inputRowClearance(for: surface)
            let clearedY = max(candidateRect.maxY, surface.maxY) + gap + 2 * row
            y = min(clearedY, maximumY)
            mode = .verticalClearance
        }
        var candidateSide: HUDCandidateSide?
        if position == .automatic,
            candidateLayoutOrientation == .vertical,
            let candidateSurfaceRect,
            let vertical = HUDVerticalCandidateLayout.placement(
                candidateRect: candidateRect,
                surfaceRect: candidateSurfaceRect,
                panelSize: panelSize,
                visibleFrame: visibleFrame,
                gap: gap,
                stableSide: stableCandidateSide
            )
        {
            candidateSide = vertical.side
            x = vertical.origin.x
            y = vertical.origin.y
            switch vertical.side {
            case .right:
                mode = .rightOfCandidate
            case .left:
                mode = .leftOfCandidate
            }
        } else {
            candidateSide = nil
        }
        var frame = CGRect(origin: CGPoint(x: x, y: y), size: panelSize)
        var overlapsTyping = false
        if position == .automatic, let inputCaretRect,
            overlapsInputLine(frame, caret: inputCaretRect)
        {
            // Side placements and screen-edge clamping can move the panel
            // back over the typing line. Try the opposite vertical side.
            let alternate = CGRect(
                origin: CGPoint(x: baseX, y: placesBelow ? above : below),
                size: panelSize
            )
            if visibleFrame.contains(alternate),
                !overlapsInputLine(alternate, caret: inputCaretRect),
                !(candidateSurfaceRect ?? candidateRect).intersects(alternate)
            {
                frame = alternate
                placesBelow.toggle()
                mode = .candidate
                candidateSide = nil
            } else {
                overlapsTyping = true
            }
        }
        if mode == .rightOfCandidate {
            frame.origin.x = min(maximumX, frame.minX + horizontalOffset)
        }
        return HUDLayoutResult(
            frame: frame,
            placesBelow: placesBelow,
            placementMode: mode,
            candidateSide: candidateSide,
            // Only protect a forced upward flip. When the candidate bar is
            // already above the input row, its upper side is the safe side.
            hidesHUD:
                overlapsTyping
                || (candidateSide == nil
                && automaticFlipProtectionEnabled
                && desiredPlacesBelow
                && !placesBelow
                && (inputCaretRect != nil
                    || fallbackCandidateHasInputRoomBelow == false)),
            fallbackCandidateHasInputRoomBelow:
                candidateSide == nil
                ? fallbackCandidateHasInputRoomBelow
                : nil
        )
    }

    private static func overlapsInputLine(
        _ frame: CGRect,
        caret: CGRect
    ) -> Bool {
        frame.minY < caret.maxY
            && frame.maxY > caret.minY
    }


    private static func inputRowClearance(
        for candidateRect: CGRect
    ) -> CGFloat {
        max(
            minimumFallbackInputRowClearance,
            candidateRect.height
                * fallbackInputRowClearanceRatio
        )
    }

    /// Web and accessibility hosts often omit caret geometry. When the
    /// candidate bar has visible room below it, the bar likely already
    /// flipped above the input row; when it is against the screen bottom,
    /// an upward HUD flip would have no safe input row to clear.
    private static func fallbackCandidateHasInputRoomBelow(
        candidateRect: CGRect,
        visibleFrame: CGRect,
        stableValue: Bool?
    ) -> Bool {
        let threshold = inputRowClearance(for: candidateRect)
        let clearance = candidateRect.minY - visibleFrame.minY
        switch stableValue {
        case true:
            return clearance
                >= threshold - fallbackClearanceHysteresis
        case false:
            return clearance
                > threshold + fallbackClearanceHysteresis
        case nil:
            return clearance >= threshold
        }
    }
}
