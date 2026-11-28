// The height of a popover or window (DESIGN.md, "Screens", "Open in
// window", "Minimum height"): the one the user set, raised to the least
// height the content needs. The list keeps its minimum, so the least height
// is what is above the list (the header, the tab row, the search row, the
// Filter row and the room under it), the list's minimum and what is below
// it, never under 300 points. The Filter row never wraps, so the value
// depends on the text size only. A larger text size raises it; a smaller
// one lets the surface go back to the height the user set, which is the
// one kept. The window's least width (`SurfaceWidth`) fits the Filter row.

import CoreGraphics
import Foundation

public struct SurfaceHeight: Equatable {
    /// The smallest height of a popover or window (DESIGN.md, "Constants").
    public static let floor: CGFloat = 300
    /// The list's minimum at text size 12, multiplied by the text scale.
    public static let listMinimum: CGFloat = 100

    /// The least height for the parts above and below the list at the text
    /// scale `k`.
    public static func minimum(above: CGFloat, below: CGFloat, k: CGFloat) -> CGFloat {
        max(floor, (above + listMinimum * k + below).rounded(.up))
    }

    /// The height the user set (dragging, the window's frame), or the one
    /// the surface opened with.
    public private(set) var user: CGFloat
    /// What the content needs now.
    public private(set) var minimum: CGFloat = SurfaceHeight.floor

    public init(user: CGFloat) {
        self.user = max(Self.floor, user)
    }

    /// The height to show: the user's, raised to the minimum, within
    /// `room` (the screen's) when there is less: then the room, and the
    /// list gets what is left.
    public func shown(room: CGFloat? = nil) -> CGFloat {
        let wanted = max(user, minimum)
        guard let room else { return wanted }
        return min(wanted, max(Self.floor, room))
    }

    /// The content needs `value`; true when it changed.
    @discardableResult
    public mutating func setMinimum(_ value: CGFloat) -> Bool {
        let value = max(Self.floor, value)
        guard abs(value - minimum) >= 0.5 else { return false }
        minimum = value
        return true
    }

    /// The height `minimum` raises this one to, within `room`.
    public func raised(to minimum: CGFloat, room: CGFloat?) -> CGFloat {
        var copy = self
        copy.setMinimum(minimum)
        return copy.shown(room: room)
    }

    /// The user set this height (a drag, a resize): kept as set.
    public mutating func setByUser(_ value: CGFloat) {
        user = max(Self.floor, value)
    }
}

/// The least width of a window (DESIGN.md, "Open in window", "Minimum
/// width"): the widest Filter row (All with ↺ shown: 300 points times the
/// text scale for its controls and spaces, 4 for its two separators and the
/// Muted segment's side borders) and the row's 12-point insets, never under
/// 300 points: 300 at text size 9, 328 at 12, 478 at 18.
public enum SurfaceWidth {
    public static let floor: CGFloat = 300
    /// The widest Filter row's content: `300k + 4`.
    public static func filterRow(k: CGFloat) -> CGFloat { 300 * k + 4 }
    /// The row's insets at the left and the right, not scaled.
    public static let rowInset: CGFloat = 12

    public static func minimum(k: CGFloat) -> CGFloat {
        // A hair off before rounding up: 300 × 13/12 must not round to 326.
        max(floor, (filterRow(k: k) + 2 * rowInset - 1e-6).rounded(.up))
    }
}
