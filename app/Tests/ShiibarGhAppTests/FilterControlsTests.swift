// The Filter row (DESIGN.md, "Filter", "Constants"; Main.html `.frow.fx`):
// its controls, laid out at every text size, their looks and names, and
// that they never take the keyboard focus (they are for the mouse, so the
// keys keep working on the list and the search field). A window that is
// never shown: a control asked to become the first responder refuses, and
// Tab (the key view loop, which Full Keyboard Access walks) never reaches
// one. A text field in the same window does take the focus, so the window
// does pass it on.

import AppKit
@testable import ShiibarGhApp
import ShiibarGhCore
import SwiftUI
import XCTest

@MainActor
final class FilterControlsTests: XCTestCase {
    static let all: [FilterControl] = [
        .status(.open), .status(.draft), .status(.merged), .status(.closed), .muted(.hide), .muted(.show), .muted(.only), .unreadOnly,
        .reset, .group,
    ]

    func controls() -> [NSView] {
        let checkbox = LabelCheckbox(frame: .zero)
        checkbox.title = "Skip"
        let row = FilterRowView(frame: .zero)
        row.state = FilterRowState(controls: Self.all, filter: ListFilter(), groupBy: .none)
        return [checkbox, row]
    }

    func testTheRowNeverBecomesTheFirstResponder() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 200), styleMask: [.titled], backing: .buffered, defer: true)
        let field = NSTextField(frame: NSRect(x: 10, y: 150, width: 200, height: 22))
        window.contentView?.addSubview(field)
        let controls = controls()
        for (i, control) in controls.enumerated() {
            control.frame = NSRect(x: 10, y: 10 + CGFloat(i) * 40, width: 360, height: 26)
            window.contentView?.addSubview(control)
            XCTAssertFalse(control.acceptsFirstResponder, "\(type(of: control))")
            XCTAssertFalse(control.canBecomeKeyView, "\(type(of: control))")
            // `makeFirstResponder:` answers YES when the view refuses (the
            // window takes the focus itself; NSWindow documentation).
            window.makeFirstResponder(control)
            XCTAssertFalse(window.firstResponder === control, "\(type(of: control))")
        }
        XCTAssertTrue(window.makeFirstResponder(field), "the window passes the focus to a field")
        // Tab and ⇧Tab go round the key view loop: never to a control.
        window.recalculateKeyViewLoop()
        for _ in 0..<6 {
            window.selectNextKeyView(nil)
            XCTAssertFalse(controls.contains { $0 === window.firstResponder }, "Tab reached \(String(describing: window.firstResponder))")
        }
        for _ in 0..<6 {
            window.selectPreviousKeyView(nil)
            XCTAssertFalse(controls.contains { $0 === window.firstResponder })
        }
    }

    /// `Don't ask again` (DESIGN.md, "Confirming ×", "Colors"): the
    /// standard checkbox's layout (a 16-point box frame, the title at 22),
    /// a checkbox for VoiceOver named by its title and valued 0 or 1, a
    /// press toggling through `press`, and the box in the accent color when
    /// on.
    func testTheConfirmationCheckboxIsDrawnInTheAccentColor() throws {
        let box = LabelCheckbox(frame: .zero)
        box.title = "Don't ask again"
        box.font = .systemFont(ofSize: 12)
        let text = ("Don't ask again" as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 12)])
        XCTAssertEqual(box.intrinsicContentSize.width, 22 + ceil(text.width))
        XCTAssertEqual(box.intrinsicContentSize.height, 16)
        XCTAssertEqual(box.accessibilityRole(), .checkBox)
        XCTAssertEqual(box.accessibilityLabel(), "Don't ask again")
        XCTAssertEqual(box.accessibilityValue() as? NSNumber, 0)
        var value = false
        box.press = { value.toggle(); return value }
        XCTAssertTrue(box.accessibilityPerformPress())
        XCTAssertTrue(box.isOn)
        XCTAssertEqual(box.accessibilityValue() as? NSNumber, 1)
        for dark in [false, true] {
            box.frame = NSRect(origin: .zero, size: box.intrinsicContentSize)
            box.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            let rep = try XCTUnwrap(box.bitmapImageRepForCachingDisplay(in: box.bounds))
            box.cacheDisplay(in: box.bounds, to: rep)
            let scale = CGFloat(rep.pixelsWide) / box.bounds.width
            // The box's fill, away from the ✓: the accent color.
            let fill = try XCTUnwrap(rep.colorAt(x: Int(11 * scale), y: Int(12 * scale))?.usingColorSpace(.sRGB))
            var accent = NSColor.clear
            box.effectiveAppearance.performAsCurrentDrawingAppearance { accent = NSColor.controlAccentColor.usingColorSpace(.sRGB)! }
            XCTAssertEqual(fill.redComponent, accent.redComponent, accuracy: 0.05, "dark \(dark)")
            XCTAssertEqual(fill.greenComponent, accent.greenComponent, accuracy: 0.05, "dark \(dark)")
            XCTAssertEqual(fill.blueComponent, accent.blueComponent, accuracy: 0.05, "dark \(dark)")
        }
    }

    /// DESIGN.md, "Constants", "Filter row": 26k high; toggles 24k × 22k,
    /// 6k apart; separators 1 × 14k with 6k at either side; the Muted
    /// segment 78k + 2 wide; ↺ 6k after Unread only; Group at the right
    /// end; the content 300k + 4 wide with ↺ (274 at 12 without it), from
    /// the 12-point inset. At 9, 12 and 18.
    func testTheRowsGeometry() {
        for size in [9, 12, 18] {
            let k = CGFloat(TextSize.ratio(size))
            let width = SurfaceWidth.minimum(k: k)
            let row = FilterRowGeometry(controls: Self.all, width: width, k: k)
            XCTAssertEqual(row.height, 26 * k, accuracy: 0.001, "\(size)")
            let open = row.part(.status(.open))!.frame
            XCTAssertEqual(open.minX, 12, "\(size): the inset")
            XCTAssertEqual(open.size.width, 24 * k, accuracy: 0.001)
            XCTAssertEqual(open.size.height, 22 * k, accuracy: 0.001)
            XCTAssertEqual(open.midY, row.height / 2, accuracy: 0.001, "centered")
            XCTAssertEqual(row.part(.status(.draft))!.frame.minX - open.maxX, 6 * k, accuracy: 0.001)
            XCTAssertEqual(row.separators.count, 2)
            XCTAssertEqual(row.separators[0].width, 1)
            XCTAssertEqual(row.separators[0].height, 14 * k, accuracy: 0.001)
            XCTAssertEqual(row.separators[0].minX - row.part(.status(.closed))!.frame.maxX, 6 * k, accuracy: 0.001)
            XCTAssertEqual(row.segment.width, 78 * k + 2, accuracy: 0.001)
            XCTAssertEqual(row.segment.minX - row.separators[0].maxX, 6 * k, accuracy: 0.001)
            XCTAssertEqual(row.part(.muted(.hide))!.frame.width, 26 * k, accuracy: 0.001)
            XCTAssertEqual(row.part(.unreadOnly)!.frame.minX - row.separators[1].maxX, 6 * k, accuracy: 0.001)
            XCTAssertEqual(row.part(.reset)!.frame.minX - row.part(.unreadOnly)!.frame.maxX, 6 * k, accuracy: 0.001)
            let group = row.part(.group)!.frame
            XCTAssertGreaterThanOrEqual(group.minX - row.part(.reset)!.frame.maxX, 6 * k - 0.001, "\(size): at least 6k before Group")
            XCTAssertEqual(group.maxX, width - 12, accuracy: 0.001, "\(size): Group at the right end, in the narrowest window")
            // Laid out in its own width (6k before Group), the content is
            // 300k + 4.
            let tight = FilterRowGeometry(controls: Self.all, width: 300 * k + 4 + 24, k: k)
            XCTAssertEqual(tight.contentWidth, 300 * k + 4, accuracy: 0.001, "\(size)")
        }
        let defaults = FilterRowGeometry(controls: Self.all.filter { $0 != .reset }, width: 460, k: 1)
        XCTAssertEqual(defaults.part(.unreadOnly)!.frame.maxX - 12 + 6 + 24, 274, accuracy: 0.001, "the defaults' content, Group 6 after")
        XCTAssertEqual(defaults.part(.group)!.frame.maxX, 460 - 12, "Group at the right end")
    }

    /// The window's least width (DESIGN.md, "Open in window", "Minimum
    /// width"): max(300, ⌈300k + 4 + 24⌉).
    func testTheLeastWidth() {
        XCTAssertEqual(SurfaceWidth.minimum(k: CGFloat(TextSize.ratio(9))), 300)
        XCTAssertEqual(SurfaceWidth.minimum(k: CGFloat(TextSize.ratio(12))), 328)
        XCTAssertEqual(SurfaceWidth.minimum(k: CGFloat(TextSize.ratio(18))), 478)
        XCTAssertEqual(SurfaceWidth.minimum(k: CGFloat(TextSize.ratio(13))), 353, "325 + 4 + 24, not rounded past it")
        for size in 9...18 {
            let k = CGFloat(TextSize.ratio(size))
            XCTAssertLessThan(SurfaceWidth.minimum(k: k), CGFloat(TextSize.width(size)), "\(size): the popover is wider")
        }
    }

    /// A press reaches the control under the pointer; the Dismissed list's
    /// row has no Unread only and no Group.
    func testPressesAndTheDismissedRow() {
        let row = FilterRowGeometry(controls: Self.all, width: 460, k: 1)
        for control in Self.all {
            let frame = row.part(control)!.frame
            XCTAssertEqual(row.control(at: CGPoint(x: frame.midX, y: frame.midY)), control)
        }
        XCTAssertNil(row.control(at: CGPoint(x: 2, y: 13)), "the inset")
        let dismissed = FilterRowGeometry(controls: Array(Self.all.prefix(7)), width: 460, k: 1)
        XCTAssertNil(dismissed.part(.unreadOnly))
        XCTAssertNil(dismissed.part(.group))
        XCTAssertEqual(dismissed.separators.count, 1, "the separator before the segment only")
    }

    /// Each control is an element named as its tooltip with its state; the
    /// roles; pressing one through an assistive app acts.
    func testTheAccessibilityElements() {
        let view = FilterRowView(frame: NSRect(x: 0, y: 0, width: 460, height: 26))
        var pressed: [FilterControl] = []
        view.press = { pressed.append($0) }
        view.state = FilterRowState(
            controls: Self.all, filter: ListFilter(muted: .hide, statuses: [.open, .draft, .merged]), groupBy: .repository,
            hidden: HiddenUnread(hiders: ["Closed", "Muted"])
        )
        let parts = view.accessibilityParts
        XCTAssertEqual(parts.map(\.control), Self.all)
        XCTAssertEqual(parts[3].accessibilityLabel(), "Show closed pull requests, off")
        XCTAssertEqual(parts[0].accessibilityLabel(), "Show open pull requests, on")
        XCTAssertEqual(parts[4].accessibilityLabel(), "Hide muted pull requests, selected")
        XCTAssertEqual(parts[5].accessibilityLabel(), "Show muted pull requests")
        XCTAssertEqual(parts[7].accessibilityLabel(), "Unread only, off")
        XCTAssertEqual(parts[8].accessibilityLabel(), "Reset filters")
        XCTAssertEqual(parts[9].accessibilityLabel(), "Group by: Repository")
        XCTAssertEqual(parts[0].accessibilityRole(), .checkBox)
        XCTAssertEqual(parts[4].accessibilityRole(), .radioButton)
        XCTAssertEqual(parts[8].accessibilityRole(), .button)
        XCTAssertEqual(parts[9].accessibilityRole(), .menuButton, "Group opens a menu")
        XCTAssertEqual(view.toolTip(.status(.closed)), "Show closed pull requests", "no unread line in a tooltip")
        XCTAssertEqual(view.toolTip(.status(.open)), "Show open pull requests")
        XCTAssertTrue(parts[9].accessibilityPerformPress())
        XCTAssertEqual(pressed, [.group])
    }

    /// The glyphs' colors (DESIGN.md, "Colors", "On and selected buttons"):
    /// on, white on the accent color, the label color on gray in a window
    /// that is not key; every control off, secondary; Group on while its
    /// menu shows.
    func testTheGlyphColors() {
        XCTAssertEqual(FilterRowView.ink(.status(.open), on: true), Palette.onGlyph.nsColor)
        XCTAssertEqual(FilterRowView.ink(.status(.open), on: true, key: false), Palette.text.nsColor)
        XCTAssertEqual(FilterRowView.ink(.muted(.only), on: true, key: true), Palette.onGlyph.nsColor)
        XCTAssertEqual(FilterRowView.ink(.group, on: true), Palette.onGlyph.nsColor)
        for control in Self.all {
            XCTAssertEqual(FilterRowView.ink(control, on: false), Palette.secondary.nsColor, "\(control)")
            XCTAssertEqual(FilterRowView.ink(control, on: false, key: false), Palette.secondary.nsColor, "\(control)")
        }
        let view = FilterRowView(frame: NSRect(x: 0, y: 0, width: 460, height: 26))
        view.state = FilterRowState(controls: Self.all, filter: ListFilter(), groupBy: .none)
        XCTAssertFalse(view.isOn(.group), "the Group button is off while its menu is closed")
        XCTAssertTrue(view.isOn(.status(.open)))
    }

    /// The glyphs of the board (Main.html `.frow.fx`), one per control.
    func testTheGlyphs() {
        XCTAssertEqual(FilterRowView.icon(.status(.open)), BoardIcons.filterOpen)
        XCTAssertEqual(FilterRowView.icon(.muted(.only)), BoardIcons.mutedOnly)
        XCTAssertEqual(FilterRowView.icon(.group), BoardIcons.grouping)
        XCTAssertEqual(Set(Self.all.map { "\(FilterRowView.icon($0))" }).count, Self.all.count, "each its own")
        XCTAssertFalse(BoardIcons.mutedOnly.fills.isEmpty, "Only: the bell filled")
        XCTAssertTrue(BoardIcons.mutedShow.fills.isEmpty)
    }

    /// The search row (DESIGN.md, "Screens"): the search field alone, the
    /// whole width of the row. Its view takes no tab, Filter or Dismissed
    /// state, so the width is the same in every tab.
    func testTheSearchFieldTakesTheWholeRow() {
        for k: CGFloat in [1, 1.5] {
            guard let field = SearchRowProbe.field(k: k, width: 460 * k) else { return XCTFail("no search field") }
            XCTAssertGreaterThanOrEqual(field.minX, 12)
            // The text field sits inside the rounded box (icon and padding
            // at the left), so its right edge is compared loosely.
            XCTAssertEqual(field.maxX, 460 * k - 12 - 8, accuracy: 4, "k \(k): to the right end")
        }
        let narrow = SearchRowProbe.field(k: 1, width: 300)
        XCTAssertEqual(narrow?.maxX ?? 0, 300 - 12 - 8, accuracy: 4)
    }

    /// Restore: 22 points with 12-point text and 10 points of room on
    /// either side, at text size 12, in proportion to the text size.
    func testRestoreFollowsTheTextSize() {
        for size in [9, 12, 18] {
            let k = CGFloat(TextSize.ratio(size))
            let restore = ListButton.restoreSize(k: k)
            XCTAssertEqual(restore.height, (22 * k).rounded(), "\(size)")
            let restoreText = Ink.width("Restore", Ink.font(12 * k))
            XCTAssertEqual(restore.width, (restoreText + 20 * k).rounded(.up), "\(size)")
        }
    }

    /// The display mode switch (DESIGN.md, "Compact"): two segments,
    /// `Detailed` at the left and `Compact` at the right with the board's
    /// glyphs (Main.html); the rest of the switch is in TabRowTests.
    func testTheDisplayModes() {
        XCTAssertEqual(DisplayMode.allCases.map(\.title), ["Detailed", "Compact"])
        XCTAssertEqual(DisplayMode.detailed.rawValue, 0)
        XCTAssertEqual(DisplayMode.detailed.icon, BoardIcons.compactOff)
        XCTAssertEqual(DisplayMode.compact.icon, BoardIcons.compactOn)
        XCTAssertNotEqual(BoardIcons.compactOff, BoardIcons.compactOn)
    }
}

/// Lays a view out at a width in a window that is never shown.
@MainActor
enum Probe {
    static func host<V: View>(_ view: V, width: CGFloat) -> NSHostingView<some View> {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 80), styleMask: [.borderless], backing: .buffered, defer: true)
        let hosting = NSHostingView(rootView: view.frame(width: width))
        hosting.frame = NSRect(x: 0, y: 0, width: width, height: 80)
        window.contentView = hosting
        hosting.layoutSubtreeIfNeeded()
        return hosting
    }

    static func walk(_ view: NSView, _ visit: (NSView) -> Void) {
        visit(view)
        view.subviews.forEach { walk($0, visit) }
    }
}

/// A window that is never shown, with a backing scale fixed by the test
/// instead of taken from the screen: AppKit and SwiftUI place views on the
/// pixel grid of the window's backing scale, so a test that measures
/// positions runs at both 1 (a display that is not Retina) and 2 whatever
/// screen it runs on.
final class ScaledWindow: NSWindow {
    let scale: CGFloat

    init(contentRect: NSRect, scale: CGFloat) {
        self.scale = scale
        super.init(contentRect: contentRect, styleMask: [.borderless], backing: .buffered, defer: true)
    }

    override var backingScaleFactor: CGFloat { scale }
}

/// The search row, and the search field (an NSTextField) in it.
@MainActor
enum SearchRowProbe {
    struct Host: View {
        var k: CGFloat
        @FocusState var focused: Bool
        @State var text = ""

        init(k: CGFloat, text: String = "") {
            self.k = k
            _text = State(initialValue: text)
        }

        var body: some View {
            SearchRowContent(search: $text, focused: $focused).environment(\.textScale, k)
        }
    }

    static func field(k: CGFloat, width: CGFloat, text: String = "") -> NSRect? {
        let hosting = Probe.host(Host(k: k, text: text), width: width)
        var field: NSRect?
        Probe.walk(hosting) { view in
            if let text = view as? NSTextField, text.isEditable { field = text.convert(text.bounds, to: hosting) }
        }
        return field
    }
}

/// The outside services of an app model in the tests that need none.
enum NoServices {
    final class Opener: URLOpening { func open(_ url: URL) {} }
    final class Notifier: NotificationPresenting {
        func requestAuthorization() {}
        func present(_ notification: DaemonNotification) {}
    }
}
