import CoreGraphics
import Foundation

/// Auto-Advance decision for the continuous reader: should the viewport move
/// to keep the active block visible?
///
/// The comfort zone leaves the viewport alone while the active block is
/// well inside it; scrolling happens only when the block approaches or
/// leaves the reading area. Frames are in the scroll view's bounds space.
public enum ScrollFollowPolicy {
    /// - blockFrame: the active block's frame, or nil when it isn't laid out
    ///   (far off-screen) — which always warrants scrolling.
    /// - viewport: the scroll view's bounds (0,0,w,h).
    public static func shouldScroll(
        blockFrame: CGRect?,
        viewport: CGRect,
        topComfort: Double = 24,
        bottomComfort: Double = 132
    ) -> Bool {
        guard let blockFrame else { return true }
        guard viewport.height > topComfort + bottomComfort else {
            // Degenerate viewport: fall back to plain intersection.
            return !viewport.intersects(blockFrame)
        }
        let comfortZone = CGRect(
            x: viewport.minX,
            y: viewport.minY + topComfort,
            width: viewport.width,
            height: viewport.height - topComfort - bottomComfort
        )
        if blockFrame.height >= comfortZone.height {
            // Block taller than the zone: scrolled enough while its top is in view.
            return !(blockFrame.minY >= comfortZone.minY - 1 && blockFrame.minY <= comfortZone.maxY)
        }
        return !comfortZone.contains(blockFrame)
    }
}

/// Auto-Advance decision for the paged reader: which page should be shown?
public enum PageFollowPolicy {
    /// - cursorPage: page containing the active sentence (nil while layout
    ///   is in flight).
    /// - manualHold: the user recently turned pages by hand; don't fight them.
    /// - autoAdvance: the user's Auto-Advance setting.
    public static func displayedPage(
        cursorPage: Int?,
        currentPage: Int,
        pageCount: Int,
        autoAdvance: Bool,
        manualHold: Bool
    ) -> Int {
        guard pageCount > 0 else { return 0 }
        let clampedCurrent = min(max(currentPage, 0), pageCount - 1)
        guard autoAdvance, !manualHold, let cursorPage else { return clampedCurrent }
        return min(max(cursorPage, 0), pageCount - 1)
    }
}
