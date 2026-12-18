import CoreGraphics
import Foundation

/// Hit regions for the visible glass capsules inside the transparent HUD
/// panel. Rects use panel-local AppKit coordinates (origin at bottom-left);
/// each capsule spans the full panel height and starts vertically at zero.
struct HUDHitRegions: Equatable {
    let capsuleRects: [CGRect]

    static let empty = HUDHitRegions(capsuleRects: [])

    var isEmpty: Bool { capsuleRects.isEmpty }

    func contains(localPoint: CGPoint) -> Bool {
        capsuleRects.contains {
            Self.capsuleContains(localPoint, in: $0)
        }
    }

    func contains(screenPoint: CGPoint, panelFrame: CGRect) -> Bool {
        guard panelFrame.contains(screenPoint) else { return false }
        let localPoint = CGPoint(
            x: screenPoint.x - panelFrame.minX,
            y: screenPoint.y - panelFrame.minY
        )
        return contains(localPoint: localPoint)
    }

    /// Matches the SwiftUI `Capsule` surface: a rounded rectangle whose
    /// corner radius is half the shorter side. Points in the transparent
    /// corners outside the capsule are not interactive.
    static func capsuleContains(
        _ point: CGPoint,
        in rect: CGRect
    ) -> Bool {
        guard rect.width > 0, rect.height > 0, rect.contains(point) else {
            return false
        }
        let radius = min(rect.width, rect.height) / 2
        let path = CGPath(
            roundedRect: rect,
            cornerWidth: radius,
            cornerHeight: radius,
            transform: nil
        )
        return path.contains(point)
    }
}
