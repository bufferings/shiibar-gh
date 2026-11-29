// The icons of the boards on their 16 by 16 grid, copied from the SVG in
// docs/design/. Rows whose kind has no icon on a board use the closest one
// from the boards: Conflicts and Removed from merge queue the × of Checks
// failed, Mergeable the ✓.

import Foundation

public enum IconElement: Equatable, Sendable {
    case circle(cx: Double, cy: Double, r: Double, dash: [Double]?)
    case rect(x: Double, y: Double, width: Double, height: Double, radius: Double)
    case path(String)
    /// An arc on the circle around (cx, cy), from `start` to `end` degrees,
    /// angles growing clockwise on the board's y-down grid.
    case arc(cx: Double, cy: Double, r: Double, start: Double, end: Double)
}

public struct BoardIcon: Equatable, Sendable {
    /// The stroked elements.
    public var elements: [IconElement]
    public var lineWidth: Double
    /// Round line caps.
    public var roundCaps: Bool
    public var roundJoins: Bool
    /// The elements filled in the same color, without a line (the eye's
    /// pupil).
    public var fills: [IconElement]

    public init(
        _ elements: [IconElement], lineWidth: Double, roundCaps: Bool = false, roundJoins: Bool = false, fills: [IconElement] = []
    ) {
        self.elements = elements
        self.lineWidth = lineWidth
        self.roundCaps = roundCaps
        self.roundJoins = roundJoins
        self.fills = fills
    }

    /// The same picture with another line width (in grid units): the eye
    /// of the my review mark is the rows' eye drawn smaller with a thicker
    /// line, so the lines look as thick (DESIGN.md, "Constants").
    public func withLineWidth(_ width: Double) -> BoardIcon {
        var icon = self
        icon.lineWidth = width
        return icon
    }
}

public enum BoardIcons {
    /// The menu bar glyph of every account and of the shiibar-gh icon while
    /// there is no account (MenuBarIcon.html), tinted with the account
    /// color: the app icon's picture, a pull request mark whose lower right
    /// node is a cat standing in side view, its back running on into the tail
    /// and the tail into the arrow.
    public static let app = BoardIcon(
        [
            .circle(cx: 2.92, cy: 2.73, r: 1.95, dash: nil), .circle(cx: 2.92, cy: 13.11, r: 1.95, dash: nil),
            .path("M2.92 4.89V10.95"),
            .path("M12 11.43H13.51C14.59 11.43 15.03 10.57 15.03 9.49V5.76C15.03 4.03 14.16 2.73 12.43 2.73H6.38"),
            .path("M7.68 0.78L5.73 2.73L7.68 4.68"),
        ],
        lineWidth: 1.41, roundCaps: true, roundJoins: true,
        fills: [
            .rect(x: 8.11, y: 10.73, width: 6.27, height: 2.81, radius: 0),
            .rect(x: 8.11, y: 10.73, width: 1.41, height: 5.19, radius: 0.7),
            .rect(x: 12.97, y: 10.73, width: 1.41, height: 5.19, radius: 0.7),
            .path("M6.9 7.7L6.55 10.73C6.55 11.71 7.34 12.5 8.32 12.5C9.3 12.5 10.1 11.71 10.1 10.73L9.75 7.7L8.61 9.15H8.04Z"),
        ]
    )
    public static let account = app
    public static let warning = BoardIcon(
        [.path("M8 2l6.5 11.5h-13z"), .path("M8 6.5v3M8 11.6v.1")],
        lineWidth: 1.5, roundJoins: true
    )

    // Popover header (Main.html).
    public static let window = BoardIcon(
        [.rect(x: 2, y: 3, width: 12, height: 10, radius: 1.5), .path("M2 6h12")],
        lineWidth: 1.5, roundJoins: true
    )
    /// The window's `Open in popover`: a rounded square with the menu bar's
    /// line near its top and an arrow pointing up under it (DESIGN.md,
    /// "Constants").
    public static let openInPopover = BoardIcon(
        [.rect(x: 2, y: 2.5, width: 12, height: 11, radius: 2.2), .path("M2 5.6h12"), .path("M8 11.6V8M6.1 9.7 8 7.8l1.9 1.9")],
        lineWidth: 1.5, roundCaps: true, roundJoins: true
    )
    /// The header's Settings button: a gear (Main.html).
    public static let settings = BoardIcon(
        [
            .path("M8.00 1.40 L9.29 1.53 L9.88 3.47 L10.72 3.93 L12.67 3.33 L13.49 4.33 L12.53 6.12 L12.81 7.04 L14.60 8.00 L14.47 9.29 L12.53 9.88 L12.07 10.72 L12.67 12.67 L11.67 13.49 L9.88 12.53 L8.96 12.81 L8.00 14.60 L6.71 14.47 L6.12 12.53 L5.28 12.07 L3.33 12.67 L2.51 11.67 L3.47 9.88 L3.19 8.96 L1.40 8.00 L1.53 6.71 L3.47 6.12 L3.93 5.28 L3.33 3.33 L4.33 2.51 L6.12 3.47 L7.04 3.19Z"),
            .circle(cx: 8, cy: 8, r: 2.2, dash: nil),
        ],
        lineWidth: 1.3, roundJoins: true
    )
    /// The General tab of Settings (Settings.html).
    public static let gear = BoardIcon(
        [.circle(cx: 8, cy: 8, r: 2.2, dash: nil), .path("M8 1.5v2M8 12.5v2M1.5 8h2M12.5 8h2M3.4 3.4l1.4 1.4M11.2 11.2l1.4 1.4M3.4 12.6l1.4-1.4M11.2 4.8l1.4-1.4")],
        lineWidth: 1.5
    )
    /// Refresh (Main.html): `M13.5 8a5.5 5.5 0 1 1-1.6-3.9` is the arc of
    /// the circle of radius 5.5 around (8, 8) from 0° clockwise to 315°,
    /// where (11.9, 4.1) lies, and `M13.5 2.5v3h-3` the arrowhead.
    public static let refresh = BoardIcon(
        [.arc(cx: 8, cy: 8, r: 5.5, start: 0, end: 315), .path("M13.5 2.5v3h-3")],
        lineWidth: 1.5, roundCaps: true
    )
    /// Settings tabs (Settings.html).
    public static let tabGeneral = BoardIcon([.circle(cx: 8, cy: 8, r: 2.2, dash: nil), .circle(cx: 8, cy: 8, r: 6, dash: nil)], lineWidth: 1.3)
    public static let tabAccounts = BoardIcon(
        [.circle(cx: 8, cy: 5.5, r: 3, dash: nil), .path("M2.5 14c.8-3 3-4.5 5.5-4.5s4.7 1.5 5.5 4.5")],
        lineWidth: 1.3, roundCaps: true
    )
    /// The Dismissed tab of Settings and the Dismissed button of the tab row
    /// (Settings.html, Main.html `.dbtn`): a box.
    public static let dismissedBox = BoardIcon(
        [.rect(x: 1.8, y: 2.8, width: 12.4, height: 3.2, radius: 1), .path("M3 6v7h10V6M6.5 8.8h3")],
        lineWidth: 1.4, roundCaps: true, roundJoins: true
    )
    /// The display mode switch of the tab row (DESIGN.md, "Compact";
    /// Main.html, the Compact icons).
    /// `Detailed` (`compactOff`): a card frame with a heading line and two
    /// shorter rows; `Compact` (`compactOn`): two slim cards stacked,
    /// headings only. Swap the paths here to change the glyphs.
    public static let compactOff = BoardIcon(
        [.rect(x: 2, y: 2, width: 12, height: 12, radius: 2), .path("M4.6 5h6.8M6.6 8.2h4.8M6.6 11h4.8")],
        lineWidth: 1.4, roundCaps: true, roundJoins: true
    )
    public static let compactOn = BoardIcon(
        [.rect(x: 2, y: 2.6, width: 12, height: 4.4, radius: 1.6), .rect(x: 2, y: 9, width: 12, height: 4.4, radius: 1.6)],
        lineWidth: 1.4, roundCaps: true, roundJoins: true
    )
    /// The Group button at the right end of All's Filter row (DESIGN.md,
    /// "Constants", "Group button glyph"): three lines, the lower two
    /// indented.
    public static let grouping = BoardIcon([.path("M2.5 4h11M5.5 8h8M5.5 12h8")], lineWidth: 1.7, roundCaps: true)

    // The Filter row (Main.html `.frow.fx`): 16 by 16 strokes of 1.4. The
    // board's quarter and half circles are drawn as cubic curves (the
    // usual 0.5523 of the radius for the control points) or as `arc`
    // elements: the path reader has no `a` command.
    /// The four status toggles: GitHub's pull request shapes in one color.
    public static let filterOpen = BoardIcon(
        [
            .circle(cx: 4.5, cy: 3.5, r: 1.6, dash: nil), .circle(cx: 4.5, cy: 12.5, r: 1.6, dash: nil), .path("M4.5 5.1v5.8"),
            .circle(cx: 11.5, cy: 12.5, r: 1.6, dash: nil), .path("M11.5 10.9V6.5C11.5 5.3954 10.6046 4.5 9.5 4.5H7.4"),
            .path("M8.9 3L7.4 4.5 8.9 6"),
        ],
        lineWidth: 1.4, roundCaps: true, roundJoins: true
    )
    public static let filterDraft = BoardIcon(
        [
            .circle(cx: 4.5, cy: 3.5, r: 1.6, dash: nil), .circle(cx: 4.5, cy: 12.5, r: 1.6, dash: nil), .path("M4.5 5.1v5.8"),
            .circle(cx: 11.5, cy: 12.5, r: 1.6, dash: nil), .path("M11.5 8.6v.1M11.5 5.2v.1"),
        ],
        lineWidth: 1.4, roundCaps: true, roundJoins: true
    )
    public static let filterMerged = BoardIcon(
        [
            .circle(cx: 4.5, cy: 3.5, r: 1.6, dash: nil), .circle(cx: 4.5, cy: 12.5, r: 1.6, dash: nil), .path("M4.5 5.1v5.8"),
            .circle(cx: 11.5, cy: 9.5, r: 1.6, dash: nil), .path("M4.5 5.1c0 2.8 2 4.4 5.4 4.4"),
        ],
        lineWidth: 1.4, roundCaps: true, roundJoins: true
    )
    public static let filterClosed = BoardIcon(
        [
            .circle(cx: 4.5, cy: 3.5, r: 1.6, dash: nil), .circle(cx: 4.5, cy: 12.5, r: 1.6, dash: nil), .path("M4.5 5.1v5.8"),
            .circle(cx: 11.5, cy: 12.5, r: 1.6, dash: nil), .path("M11.5 10.9V9"), .path("M9.6 2.6l3.8 3.8M13.4 2.6L9.6 6.4"),
        ],
        lineWidth: 1.4, roundCaps: true, roundJoins: true
    )
    /// The bell of the Muted segment: its body from (4, 11.5) round the top
    /// half circle of radius 3.3 around (8, 7).
    static let bell = "M4 11.5h8.5l-1.2-1.6V7C11.3 5.1774 9.8226 3.7 8 3.7C6.1774 3.7 4.7 5.1774 4.7 7v2.9L4 11.5z"
    /// `Hide`: the bell struck through; its arc stops at (6.1, 4.3), at
    /// -125.1° on that circle, where the stroke crosses it.
    public static let mutedHide = BoardIcon(
        [
            .path("M4 11.5h8.5l-1.2-1.6V7"), .arc(cx: 8, cy: 7, r: 3.3, start: 0, end: -125.1), .path("M4.7 7v2.9L4 11.5"),
            .path("M6.8 13.5h2.4"), .path("M2.5 2.5l11 11"),
        ],
        lineWidth: 1.4, roundCaps: true, roundJoins: true
    )
    /// `Show`: the bell.
    public static let mutedShow = BoardIcon([.path(bell), .path("M6.8 13.5h2.4")], lineWidth: 1.4, roundCaps: true, roundJoins: true)
    /// `Only`: the bell filled.
    public static let mutedOnly = BoardIcon(
        [.path(bell), .path("M6.8 13.5h2.4")], lineWidth: 1.4, roundCaps: true, roundJoins: true, fills: [.path(bell)]
    )
    /// Unread only: a ring with a filled dot.
    public static let unreadOnly = BoardIcon(
        [.circle(cx: 8, cy: 8, r: 5.6, dash: nil)], lineWidth: 1.4, roundCaps: true, roundJoins: true,
        fills: [.circle(cx: 8, cy: 8, r: 2.6, dash: nil)]
    )
    /// ↺ Reset: `M3 8a5 5 0 1 0 1.6-3.7` is the large arc of the circle of
    /// radius 5 around (8, 8) from (3, 8), at 180°, falling through the
    /// bottom and the right to (4.6, 4.3), at -132.6°; `M3 2.6v3h3` the
    /// arrowhead.
    public static let resetFilters = BoardIcon(
        [.arc(cx: 8, cy: 8, r: 5, start: 180, end: -132.6), .path("M3 2.6v3h3")],
        lineWidth: 1.4, roundCaps: true, roundJoins: true
    )

    /// Mark all as read in header row 2 (DESIGN.md, "Constants"): two
    /// checks side by side.
    public static let markAllRead = BoardIcon(
        [.path("M1.5 8.5l3 3 6-7"), .path("M8.2 10.9l.6.6 6-7")], lineWidth: 1.5, roundCaps: true, roundJoins: true
    )

    /// The card's open and close toggle (DESIGN.md, "Card", "Opening and
    /// closing a card"): three lines on a 12-point frame, then the chevron
    /// on a 10-point frame, down while open, right while closed.
    public static let activityLines = BoardIcon([.path("M3 4.5h10M3 8h10M3 11.5h10")], lineWidth: 1.6, roundCaps: true)
    public static let activityOpen = BoardIcon([.path("M4 6l4 4 4-4")], lineWidth: 2, roundCaps: true, roundJoins: true)
    public static let activityClosed = BoardIcon([.path("M6 4l4 4-4 4")], lineWidth: 2, roundCaps: true, roundJoins: true)
    /// A section header: expanded (down) and collapsed (right).
    public static let sectionOpen = BoardIcon([.path("M4 6l4 4 4-4")], lineWidth: 1.8, roundCaps: true, roundJoins: true)
    public static let sectionClosed = BoardIcon([.path("M6 4l4 4-4 4")], lineWidth: 1.8, roundCaps: true, roundJoins: true)
    public static let chevron = BoardIcon([.path("M4 6l4 4 4-4")], lineWidth: 1.5, roundCaps: true, roundJoins: true)
    /// The operation failure band (Main.html `.fail`).
    public static let failure = BoardIcon(
        [.circle(cx: 8, cy: 8, r: 6.5, dash: nil), .path("M8 4.5v4.2M8 11.2v.1")], lineWidth: 1.5, roundCaps: true
    )

    // Status icons: drawn filled by the app, with a white mark.
    public static let checkMark = BoardIcon([.path("M4.8 8.3l2.2 2.2 4.4-4.8")], lineWidth: 1.9, roundCaps: true, roundJoins: true)
    public static let crossMark = BoardIcon([.path("M5.5 5.5l5 5M10.5 5.5l-5 5")], lineWidth: 1.9, roundCaps: true)
    /// A status still waiting (Review required, In progress, Behind): a
    /// clock, a gray ring with its hands.
    public static let statusClock = BoardIcon(
        [.circle(cx: 8, cy: 8, r: 6.2, dash: nil), .path("M8 4.6V8l2.3 1.5")], lineWidth: 1.5, roundCaps: true, roundJoins: true
    )
    /// A status with no value (None): a short light-gray dash, so the slot
    /// is never empty.
    public static let statusNone = BoardIcon([.path("M5 8h6")], lineWidth: 1.6, roundCaps: true)

    // Row icons, 11 points in an 18 point tile.
    public static let mergeQueue = BoardIcon([.path("M3 4h10M3 8h6M3 12h4M12 8v5M10 11l2 2 2-2")], lineWidth: 1.6, roundCaps: true)
    public static let reaction = BoardIcon(
        [.circle(cx: 8, cy: 8, r: 6, dash: nil), .path("M5.5 9.5s1 1.5 2.5 1.5 2.5-1.5 2.5-1.5M6 6.3h.1M10 6.3h.1")],
        lineWidth: 1.6, roundCaps: true
    )
    public static let merged = BoardIcon(
        [
            .circle(cx: 4, cy: 3.5, r: 1.8, dash: nil), .circle(cx: 4, cy: 12.5, r: 1.8, dash: nil),
            .circle(cx: 12, cy: 8, r: 1.8, dash: nil), .path("M4 5.3v5.4M4 7c0 1.5 2.5 1.5 6.2 1"),
        ],
        lineWidth: 1.6, roundCaps: true
    )
    public static let reviewRequest = BoardIcon([.circle(cx: 8, cy: 8, r: 5.5, dash: [2.2, 1.9])], lineWidth: 1.6, roundCaps: true)

    // Row kind icons of Main.html (`.ki`, 14 points, no tile). The mention's two arcs are `.arc` elements: `a1.5 1.5 0 0 0 3 0`
    // from (11, 9.5) is the lower half of the circle around (12.5, 9.5), and
    // `a6 6 0 1 0-2.3 4.7` from (14, 8) the large arc of the circle around
    // (8, 8) through the top to (11.7, 12.7), at 51.8°.
    public static let kindMention = BoardIcon(
        [
            .circle(cx: 8, cy: 8, r: 3, dash: nil), .path("M11 8v1.5"),
            .arc(cx: 12.5, cy: 9.5, r: 1.5, start: 180, end: 0), .path("M14 9.5V8"),
            .arc(cx: 8, cy: 8, r: 6, start: 0, end: -308.2),
        ],
        lineWidth: 1.4, roundCaps: true
    )
    public static let kindComment = BoardIcon([.path("M2.5 3.5h11v7h-6l-3 2.5v-2.5h-2z")], lineWidth: 1.4, roundJoins: true)
    /// Bad news (Changes requested, Closed, Checks failed, Conflicts,
    /// Removed from merge queue): a × in a circle.
    public static let kindChangesRequested = BoardIcon(
        [.circle(cx: 8, cy: 8, r: 6.5, dash: nil), .path("M5.5 5.5l5 5M10.5 5.5l-5 5")],
        lineWidth: 1.4, roundCaps: true
    )
    public static let kindMerged = BoardIcon([.path("M3 8h10M9 4l4 4-4 4")], lineWidth: 1.4, roundCaps: true, roundJoins: true)
    /// Good news (Approved, Checks passed, Mergeable, Conflicts resolved):
    /// a ✓ in a circle.
    public static let kindPassed = BoardIcon(
        [.circle(cx: 8, cy: 8, r: 6.5, dash: nil), .path("M5 8.3l2 2 4-4.3")], lineWidth: 1.4, roundCaps: true, roundJoins: true
    )
    /// Reopened: `M3.2 9.5A5 5 0 1 0 4.6 4.4` is the large arc of the circle
    /// of radius 5 around (8, 8) from (3.2, 9.5), at 162.6°, with the angle
    /// falling (sweep flag 0) through the bottom, the right and the top to
    /// (4.6, 4.4), at -133.4°; and `M3.5 1.8v3h3` the arrowhead.
    public static let kindReopened = BoardIcon(
        [.arc(cx: 8, cy: 8, r: 5, start: 162.6, end: -133.4), .path("M3.5 1.8v3h3")],
        lineWidth: 1.4, roundCaps: true, roundJoins: true
    )

    /// Assigned (Main.html, "Row Assigned"): a person, the head a circle of
    /// radius 2.75 around (8, 5.5) and the shoulders an arch from (2.75, 14)
    /// to (13.25, 14).
    public static let kindAssigned = BoardIcon(
        [.circle(cx: 8, cy: 5.5, r: 2.75, dash: nil), .path("M2.75 14c.6-2.9 2.7-4.6 5.25-4.6s4.65 1.7 5.25 4.6")],
        lineWidth: 1.4, roundCaps: true, roundJoins: true
    )

    /// The one eye of the app (DESIGN.md, "Card", "My review mark", and
    /// "Constants"; GitHub's octicon eye-16): an almond outline stroked,
    /// from 1 to 15 across and 2.75 to 13.25 down, and a filled pupil of
    /// radius 2 at the center. The rows Review requested, Review requested
    /// to my team and Ready for review draw it at 14 pt with a 1.4 line,
    /// the waiting state of the my review mark at 12 pt with a 1.63 line.
    public static let eye = BoardIcon(
        [.path("M1 8C2.6 4.9 5 2.75 8 2.75S13.4 4.9 15 8C13.4 11.1 11 13.25 8 13.25S2.6 11.1 1 8z")],
        lineWidth: 1.4, roundCaps: true, roundJoins: true, fills: [.circle(cx: 8, cy: 8, r: 2, dash: nil)]
    )
    /// Converted to draft: GitHub's draft pull request (octicon
    /// git-pull-request-draft), a pull request whose right line is dashed
    /// (Main.html, "Rows Ready for review and Converted to draft").
    public static let kindConvertedToDraft = BoardIcon(
        [
            .circle(cx: 4, cy: 3.5, r: 1.7, dash: nil), .circle(cx: 4, cy: 12.5, r: 1.7, dash: nil), .path("M4 5.2v5.6"),
            .circle(cx: 12, cy: 12.5, r: 1.7, dash: nil), .path("M12 2.6v1.2M12 5.9v1.2M12 9.2v1.2"),
        ],
        lineWidth: 1.4, roundCaps: true, roundJoins: true
    )
    /// Auto-merge enabled and Auto-merge disabled: GitHub's pull request
    /// (octicon git-pull-request), the same for both (Main.html, "Rows
    /// Auto-merge enabled, Auto-merge disabled and Conflicts resolved").
    public static let kindAutoMerge = BoardIcon(
        [
            .circle(cx: 4, cy: 3.5, r: 1.7, dash: nil), .circle(cx: 4, cy: 12.5, r: 1.7, dash: nil), .path("M4 5.2v5.6"),
            .circle(cx: 12, cy: 12.5, r: 1.7, dash: nil), .path("M12 10.8V6C12 4.8954 11.1046 4 10 4H7.4"),
            .path("M9.2 2.3L7.4 4l1.8 1.8"),
        ],
        lineWidth: 1.4, roundCaps: true, roundJoins: true
    )
    /// The signs of the my review mark (Main.html `.myrv`), on a 10 by 10
    /// grid: ✓ for Approved and × for Changes requested, 1.8 lines.
    public static let myReviewApproved = BoardIcon([.path("M2 5.3l2 2L8.2 3")], lineWidth: 1.8, roundCaps: true, roundJoins: true)
    public static let myReviewChangesRequested = BoardIcon([.path("M2.6 2.6l4.8 4.8M7.4 2.6l-4.8 4.8")], lineWidth: 1.8, roundCaps: true)
    /// The waiting state's eye: `eye` with the line of the mark.
    public static let myReviewWaiting = eye.withLineWidth(1.63)

    /// Keep on top (Main.html `.pin`): filled while on, outlined while off.
    public static let pin = BoardIcon(
        [.path("M9.5 1.5l5 5-1.4 1.4-.7-.7-3 3 .4 2.6-1.2 1.2L5.7 11 2.5 14.2 1.3 13l3.2-3.2L1.6 6.9l1.2-1.2 2.6.4 3-3-.7-.7z")],
        lineWidth: 1.2, roundJoins: true
    )
    /// The chain icon that copies a link (Main.html `.op.ln`). The board's
    /// SVG arcs (`a`) are drawn as `arc` elements: each arc of the board is
    /// half a circle of radius 2.7 between its end points.
    public static let link = BoardIcon(
        [
            .path("M6.6 9.4l2.8-2.8"),
            .path("M7.4 4.8l1.1-1.1"), .arc(cx: 10.4, cy: 5.6, r: 2.7, start: 225, end: 405), .path("M12.3 7.5l-1.1 1.1"),
            .path("M8.6 11.2l-1.1 1.1"), .arc(cx: 5.6, cy: 10.4, r: 2.7, start: 45, end: 225), .path("M3.7 8.5l1.1-1.1"),
        ],
        lineWidth: 1.6, roundCaps: true, roundJoins: true
    )
    /// The check the chain icon turns into for a second after a copy.
    public static let copied = BoardIcon([.path("M3.5 8.5l3 3 6-7")], lineWidth: 1.8, roundCaps: true, roundJoins: true)
    /// The × that dismisses a card (Main.html `.iz`).
    public static let dismiss = BoardIcon([.path("M4.5 4.5l7 7M11.5 4.5l-7 7")], lineWidth: 1.7, roundCaps: true)
    /// The search field's magnifier (Main.html `.search`).
    public static let search = BoardIcon([.circle(cx: 7, cy: 7, r: 4.5, dash: nil), .path("M10.5 10.5L14 14")], lineWidth: 1.6, roundCaps: true)
    /// The search field's clear button (Main.html `.sclr`): the × drawn in
    /// the field's color over a filled circle (the standard search field's
    /// clear glyph). This is the ×; the circle is filled under it.
    public static let clearSearch = BoardIcon([.path("M5.6 5.6l4.8 4.8M10.4 5.6l-4.8 4.8")], lineWidth: 1.6, roundCaps: true)
}

extension BoardIcons {
    /// The kind icon of a row (Main.html `.ki`). Every ✓ and × is circled:
    /// good news the circled ✓, bad news the circled × (DESIGN.md, "State
    /// change rows"); the label tells which event it is.
    public static func row(_ kind: Lenient<RowKind>) -> BoardIcon {
        switch kind.value {
        // GitHub's icons (DESIGN.md, "Card", "My review mark"): the eye
        // for a review request and for a draft made ready.
        case .reviewRequested, .teamReviewRequested, .readyForReview: return eye
        case .assigned: return kindAssigned
        case .mentioned, .teamMentioned: return kindMention
        // Main.html draws Reaction with the comment icon too.
        case .comment, .commentOther, .reply, .replyMentioned, .reaction, nil: return kindComment
        case .changesRequested, .closed, .myReviewChangesRequested, .checksFailed, .conflicts, .mergeQueueRemoved:
            return kindChangesRequested
        case .merged: return kindMerged
        case .approved, .checksPassed, .myReviewApproved, .conflictsResolved, .mergeable: return kindPassed
        case .reopened: return kindReopened
        case .mergeQueueAdded: return mergeQueue
        case .convertedToDraft: return kindConvertedToDraft
        case .autoMergeEnabled, .autoMergeDisabled: return kindAutoMerge
        }
    }
}

/// The marks on an account's menu bar icon (DESIGN.md, "Screens";
/// MenuBarIcon.html): the dot in the unread blue top right and the triangle
/// bottom left.
/// There is no number.
public struct MenuBarMarks: Equatable {
    public var dot: Bool
    public var triangle: Bool

    public init(dot: Bool, triangle: Bool) {
        self.dot = dot
        self.triangle = triangle
    }

    /// `dot`: the app's decision (`MenuBarDot`, `AppModel.dots`).
    public init(_ account: Account, dot: Bool) {
        self.init(dot: dot, triangle: Warnings.hasTriangle(account))
    }

    /// `Shiibar GH, <login>`, then `, unread` with the dot and `, needs
    /// attention` with the triangle (DESIGN.md, "Screens").
    public static func accessibilityLabel(_ account: Account, dot: Bool) -> String {
        var text = MainMenu.appName + ", " + account.login
        if dot { text += ", unread" }
        if Warnings.hasTriangle(account) { text += ", needs attention" }
        return text
    }

    /// The app's icon shown while there is no account.
    public static let noAccountsLabel = MainMenu.appName + ", no accounts"
    /// Its tooltip.
    public static let noAccountsToolTip = MainMenu.appName
}

/// What a status item shows. The image is set again only when this changes
/// (DESIGN.md, "UI": the appearance, the account color, the dot and its
/// color, the triangle), and the label and tooltip only when they
/// change: setting the image of a status button redraws it and notifies its
/// effective appearance, which made 0.3.0 redraw in a loop.
public struct StatusItemLook: Equatable {
    public var dark: Bool
    public var color: AccountColor
    public var marks: MenuBarMarks
    /// The unread blue the dot is drawn in, as sRGB components (it changes
    /// with the system colors, such as Increase contrast).
    public var dotColor: [CGFloat]
    public var accessibilityLabel: String
    public var toolTip: String

    public init(
        dark: Bool, color: AccountColor, marks: MenuBarMarks, dotColor: [CGFloat] = [], accessibilityLabel: String, toolTip: String
    ) {
        self.dark = dark
        self.color = color
        self.marks = marks
        self.dotColor = dotColor
        self.accessibilityLabel = accessibilityLabel
        self.toolTip = toolTip
    }

    /// The parts of the look the image is drawn from. The dot's color
    /// counts only while the dot shows.
    public func sameImage(as other: StatusItemLook?) -> Bool {
        guard let other else { return false }
        return dark == other.dark && color == other.color && marks == other.marks
            && (!marks.dot || dotColor == other.dotColor)
    }
}

/// The looks last set on the status buttons, by button: `update` answers
/// what to set again for a new look and keeps it.
public struct StatusItemLooks {
    private var looks: [ObjectIdentifier: StatusItemLook] = [:]

    public init() {}

    public mutating func update(_ id: ObjectIdentifier, to look: StatusItemLook) -> StatusItemUpdate {
        let change = StatusItemUpdate(from: looks[id], to: look)
        if !change.isEmpty { looks[id] = look }
        return change
    }

    public mutating func forget(_ id: ObjectIdentifier) {
        looks[id] = nil
    }
}

/// What to set on a status button for a new look, given the one set last.
public struct StatusItemUpdate: Equatable {
    public var image: Bool
    public var accessibilityLabel: Bool
    public var toolTip: Bool

    public init(from old: StatusItemLook?, to new: StatusItemLook) {
        image = !new.sameImage(as: old)
        accessibilityLabel = old?.accessibilityLabel != new.accessibilityLabel
        toolTip = old?.toolTip != new.toolTip
    }

    public var isEmpty: Bool { !image && !accessibilityLabel && !toolTip }

    /// The same update with the label and the tooltip as given (tests).
    func with(label: Bool, tip: Bool) -> StatusItemUpdate {
        var update = self
        update.accessibilityLabel = label
        update.toolTip = tip
        return update
    }
}

/// DESIGN.md, "How unread clears": the menu bar dot, decided by the app
/// alone. It shows while the account has a colored unread row that did not
/// exist in the account (on any card, the Dismissed ones included, nor in
/// the rows the daemon keeps out of the cards) the last time a screen of
/// the account was open.
public enum MenuBarDot {
    /// Every row the account's list knows, read or not: the cards' rows,
    /// `held_rows` (kinds whose List is off) and the rows of the `hidden`
    /// PRs (a disabled owner's, an unreadable one). What a screen saw while
    /// open; a read row never turns unread again, so read ones do no harm.
    public static func knownRows(cards: [Card], hidden: [HiddenCard], heldRows: [String]) -> Set<String> {
        var out = Set(heldRows)
        for card in cards {
            for row in card.rows { out.insert(row.id) }
        }
        for card in hidden { out.formUnion(card.rowIds) }
        return out
    }

    /// The colored unread rows: those the tabs count (not on a dismissed
    /// card; a muted row only when it is a mention).
    public static func coloredRows(_ cards: [Card]) -> Set<String> {
        var out = Set<String>()
        for card in cards where card.dismissedAt == nil {
            for row in card.rows where row.isBlueUnread { out.insert(row.id) }
        }
        return out
    }

    /// Whether the dot shows while every screen of the account is closed.
    public static func shows(cards: [Card], seen: Set<String>) -> Bool {
        !coloredRows(cards).isSubset(of: seen)
    }
}
