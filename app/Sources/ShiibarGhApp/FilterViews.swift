// The Filter row (docs/design/Main.html, the Filter row scenes; DESIGN.md,
// "Screens", "Filter", "Constants"): under the search row, always, one row
// of icon controls drawn by the app: the four status toggles, a separator,
// the Muted segment (Hide, Show, Only), a separator, Unread only, ↺ Reset
// while a setting differs from its default, and in All the Group button at
// the right end, which opens the Group menu (GroupMenu.swift). While the
// Filter hides a card with a colored unread row, one line under the row
// says so (`HiddenUnread`). While the Dismissed list shows, its own
// row: no Unread only, no Group, no such line. The controls scale with the
// text size and never take the keyboard focus, so the keys keep working on
// the list and the search field.
//
// AppKit API used, as declared in the SDK headers (NSControl.h, NSView.h,
// NSResponder.h, NSButton.h): `refusesFirstResponder` (NSControl),
// `acceptsFirstResponder` (NSResponder) and `canBecomeKeyView` (NSView),
// overridden to NO here, and `becomeFirstResponder` (NSResponder) too,
// because `makeFirstResponder:` does not ask `acceptsFirstResponder` before
// it and would otherwise give a control the focus. A test (ShiibarGhAppTests,
// FilterControlsTests) checks that none of the controls becomes the first
// responder, asked in code or by Tab.

import AppKit
import ShiibarGhCore
import SwiftUI

/// The Filter row's sizes at text size 12 (DESIGN.md, "Constants", "Filter
/// row"). They grow with the text size but for the lines and the row's
/// insets.
enum FilterRowLayout {
    /// The list keeps at least this height (times the text scale): the
    /// popover and the window are at least as high as that needs
    /// (`SurfaceHeight`).
    static let listMinimum: CGFloat = SurfaceHeight.listMinimum
    static let height: CGFloat = 26
    /// Under the row, before the list, whatever the list starts with.
    static let bottom: CGFloat = 6
    /// Under the line of hidden unread pull requests instead: the row
    /// keeps 2 points under its controls and the line centers its text, so
    /// 4 points here leave the same room above and below the text.
    static let noticeBottom: CGFloat = 4
    /// At the left and the right, as the cards; not scaled.
    static let inset: CGFloat = SurfaceWidth.rowInset
    static let controlHeight: CGFloat = 22
    static let toggleWidth: CGFloat = 24
    static let toggleRadius: CGFloat = 6
    static let toggleGap: CGFloat = 6
    static let glyph: CGFloat = 14
    static let groupGlyph: CGFloat = 13
    /// A separator: 1 point wide (not scaled), 14 high, 6 at either side.
    static let separatorHeight: CGFloat = 14
    static let separatorSpace: CGFloat = 6
    /// The Muted segment: three parts of 26, a 1-point border round them
    /// (not scaled), the lines between them inside the parts.
    static let partWidth: CGFloat = 26
    static let segmentRadius: CGFloat = 7
    /// ↺ Reset after Unread only, and the least room before Group.
    static let resetSpace: CGFloat = 6
    static let groupSpace: CGFloat = 6
    /// The line under the row while the Filter hides unread pull requests
    /// (`HiddenUnread`): 20 high, the unread dot 7 across, 6 between the dot
    /// and the 11-point text, inset as the row.
    static let noticeHeight: CGFloat = 20
    static let noticeDot: CGFloat = 7
    static let noticeGap: CGFloat = 6
    static let noticeFont: CGFloat = 11
}

/// The Filter row: its controls and their settings, and the line under it.
struct FilterRowState: Equatable {
    var controls: [FilterControl]
    var filter: ListFilter
    /// All's Group by, for the Group button's tooltip.
    var groupBy: GroupBy
    /// The unread pull requests the Filter hides (none in the Dismissed
    /// list).
    var hidden: HiddenUnread = .none

    /// The room under the row at the text scale `k`: 6k, or 4k under the
    /// line of hidden unread pull requests.
    func bottom(k: CGFloat) -> CGFloat {
        (hidden.text == nil ? FilterRowLayout.bottom : FilterRowLayout.noticeBottom) * k
    }
}

/// Where each control of the Filter row goes at text scale `k` in a row
/// `width` points wide, in the row's flipped coordinates.
struct FilterRowGeometry: Equatable {
    struct Part: Equatable {
        var control: FilterControl
        var frame: CGRect
    }

    var k: CGFloat
    var parts: [Part]
    var separators: [CGRect]
    /// The Muted segment's outline.
    var segment: CGRect
    var height: CGFloat

    init(controls: [FilterControl], width: CGFloat, k: CGFloat) {
        let L = FilterRowLayout.self
        let height = L.height * k
        let h = L.controlHeight * k
        let y = (height - h) / 2
        var x = L.inset
        var parts: [Part] = []
        var separators: [CGRect] = []
        var segment = CGRect.zero
        func separator() {
            x += L.separatorSpace * k
            separators.append(CGRect(x: x, y: (height - L.separatorHeight * k) / 2, width: 1, height: L.separatorHeight * k))
            x += 1 + L.separatorSpace * k
        }
        let statuses = controls.filter { if case .status = $0 { return true } else { return false } }
        for (index, control) in statuses.enumerated() {
            if index > 0 { x += L.toggleGap * k }
            parts.append(Part(control: control, frame: CGRect(x: x, y: y, width: L.toggleWidth * k, height: h)))
            x += L.toggleWidth * k
        }
        let muted = controls.filter { if case .muted = $0 { return true } else { return false } }
        if !muted.isEmpty {
            separator()
            segment = CGRect(x: x, y: y, width: CGFloat(muted.count) * L.partWidth * k + 2, height: h)
            for (index, control) in muted.enumerated() {
                let frame = CGRect(x: x + 1 + CGFloat(index) * L.partWidth * k, y: y + 1, width: L.partWidth * k, height: h - 2)
                parts.append(Part(control: control, frame: frame))
            }
            x = segment.maxX
        }
        if controls.contains(.unreadOnly) {
            separator()
            parts.append(Part(control: .unreadOnly, frame: CGRect(x: x, y: y, width: L.toggleWidth * k, height: h)))
            x += L.toggleWidth * k
        }
        if controls.contains(.reset) {
            x += L.resetSpace * k
            parts.append(Part(control: .reset, frame: CGRect(x: x, y: y, width: L.toggleWidth * k, height: h)))
            x += L.toggleWidth * k
        }
        if controls.contains(.group) {
            // At the right end, at least 6 points after the rest.
            let right = max(x + L.groupSpace * k, width - L.inset - L.toggleWidth * k)
            parts.append(Part(control: .group, frame: CGRect(x: right, y: y, width: L.toggleWidth * k, height: h)))
        }
        self.k = k
        self.height = height
        self.parts = parts
        self.separators = separators
        self.segment = segment
    }

    /// The width of the controls, from the first to the last.
    var contentWidth: CGFloat {
        guard let first = parts.first, let last = parts.last else { return 0 }
        return last.frame.maxX - first.frame.minX
    }

    func part(_ control: FilterControl) -> Part? { parts.first { $0.control == control } }

    /// The control under a point; a part of the segment takes its share of
    /// the border.
    func control(at point: CGPoint) -> FilterControl? {
        for part in parts {
            var frame = part.frame
            if case .muted = part.control { frame = frame.insetBy(dx: 0, dy: -1) }
            if frame.contains(point) { return part.control }
        }
        return nil
    }

}

/// The Filter row of the surface: the tab's, or the Dismissed list's; the
/// line of hidden unread pull requests under it; then the room before the
/// list (`FilterRowState.bottom`).
struct FilterRowSlot: View {
    var list: SurfaceListModel
    @ObservedObject var state: Derived<FilterRowState>
    /// The list's content, whose anchor tells the surface's least height
    /// the line's height.
    var content: ListContent
    /// `Group Order…` of the Group menu.
    var openGroupOrder: () -> Void
    @Environment(\.textScale) var k

    var body: some View {
        VStack(spacing: 0) {
            FilterRowControl(state: state.value, list: list, openGroupOrder: openGroupOrder) { [list] control in list.pressFilter(control) }
                .frame(height: FilterRowLayout.height * k)
            if let text = state.value.hidden.text {
                HiddenUnreadLine(text: text, toolTip: state.value.hidden.toolTip)
                    .background(SurfaceAnchor(content: content, part: .notice))
            }
        }
        .padding(.bottom, state.value.bottom(k: k))
    }
}

/// The line under the Filter row while the Filter hides a card with a
/// colored unread row (DESIGN.md, "Filter", "Hidden unread"): the unread
/// dot and `Unread pull requests are hidden by the filter`. No button and no
/// action; its tooltip names what hides them. Like the bands, the
/// surface's least height leaves it out (the list gets less room).
struct HiddenUnreadLine: View {
    var text: String
    var toolTip: String
    @Environment(\.textScale) var k

    var body: some View {
        let L = FilterRowLayout.self
        HStack(spacing: L.noticeGap * k) {
            Circle().fill(Palette.unread.color).frame(width: L.noticeDot * k, height: L.noticeDot * k)
            Text(text).font(.system(size: L.noticeFont * k)).foregroundColor(Palette.secondary.color).lineLimit(1)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, FilterRowLayout.inset + 2)
        .frame(height: L.noticeHeight * k)
        .contentShape(Rectangle())
        .quickHelp(toolTip)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(text)
    }
}

/// The Filter row, drawn by the app (Main.html `.frow.fx`): standard
/// controls keep their size whatever the text size. Mouse only; assistive
/// apps see one element per control, named as its tooltip with its state.
final class FilterRowView: NSView {
    var state = FilterRowState(controls: [], filter: ListFilter(), groupBy: .none) {
        didSet { if state != oldValue { relayout() } }
    }
    var k: CGFloat = 1 { didSet { if k != oldValue { relayout() } } }
    var press: (FilterControl) -> Void = { _ in }
    /// The Group menu, opened by the Group button (GroupMenu.swift).
    var groupMenu: GroupMenuController? {
        didSet {
            groupMenu?.onOpenChange = { [weak self] open in self?.groupMenuOpen = open }
        }
    }
    /// The Group menu shows: the Group button is drawn on.
    /// While it shows, the Group button shows no tooltip: the pointer is
    /// still on the button and a tooltip would cover the menu (DESIGN.md,
    /// "Filter"). One pending or shown goes as it opens.
    private(set) var groupMenuOpen = false {
        didSet {
            guard groupMenuOpen != oldValue else { return }
            if groupMenuOpen {
                tipControl = nil
                QuickTip.cancel(owner: tipOwner)
            }
            needsDisplay = true
            updateAccessibility()
        }
    }

    private var hovered: FilterControl? { didSet { if hovered != oldValue { needsDisplay = true } } }
    private var pressed: FilterControl? { didSet { if pressed != oldValue { needsDisplay = true } } }
    private let tipOwner = QuickTip.Owner()
    private var tipControl: FilterControl?
    private var trackingArea: NSTrackingArea?
    private var elements: [FilterControlElement] = []

    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Filter")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { false }
    override var canBecomeKeyView: Bool { false }
    override func becomeFirstResponder() -> Bool { false }

    var geometry: FilterRowGeometry { FilterRowGeometry(controls: state.controls, width: bounds.width, k: k) }

    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: FilterRowLayout.height * k) }

    private func relayout() {
        invalidateIntrinsicContentSize()
        needsDisplay = true
        updateAccessibility()
        if let tipControl, !state.controls.contains(tipControl) {
            self.tipControl = nil
            QuickTip.cancel(owner: tipOwner)
        }
    }

    override func setFrameSize(_ newSize: NSSize) {
        let changed = newSize != frame.size
        super.setFrameSize(newSize)
        if changed { relayout() }
    }

    func act(_ control: FilterControl) {
        if control == .group, let groupMenu, let part = geometry.part(.group) {
            // The menu shows the button on, without the hover or press
            // shade over it until the menu closes (popUp returns then).
            hovered = nil
            pressed = nil
            groupMenu.popUp(under: part.frame, in: self)
            return
        }
        press(control)
    }

    /// Drawn on: the setting's state, and the Group button while its menu
    /// shows.
    func isOn(_ control: FilterControl) -> Bool {
        control == .group ? groupMenuOpen : control.isOn(state.filter)
    }

    /// The tooltip of a control.
    func toolTip(_ control: FilterControl) -> String {
        control.toolTip(groupBy: state.groupBy)
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        let geometry = geometry
        let k = geometry.k
        let L = FilterRowLayout.self
        for line in geometry.separators {
            Palette.border.nsColor.setFill()
            line.fill()
        }
        // The Muted segment: the card's color under every part, the gray
        // ground over the chosen part (DESIGN.md, "Colors", "On and
        // selected buttons", as the display-mode switch), the lines between
        // the parts inside them, the outer border; all clipped to its
        // outline.
        if geometry.segment != .zero {
            let outline = NSBezierPath(
                roundedRect: geometry.segment.insetBy(dx: 0.5, dy: 0.5), xRadius: L.segmentRadius * k - 0.5, yRadius: L.segmentRadius * k - 0.5
            )
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(roundedRect: geometry.segment, xRadius: L.segmentRadius * k, yRadius: L.segmentRadius * k).addClip()
            Palette.surface.nsColor.setFill()
            geometry.segment.fill()
            for part in geometry.parts {
                guard case .muted = part.control else { continue }
                if part.control.isOn(state.filter) {
                    Palette.onFill(key: window?.isKeyWindow ?? true).nsColor.setFill()
                    part.frame.fill(using: .sourceOver)
                }
                if hovered == part.control || pressed == part.control {
                    Palette.hoverShade.nsColor.setFill()
                    part.frame.fill(using: .sourceOver)
                }
            }
            Palette.border.nsColor.setFill()
            for part in geometry.parts.dropFirst() where part.frame.minX > geometry.segment.minX + 1.5 {
                if case .muted = part.control {
                    CGRect(x: part.frame.minX, y: geometry.segment.minY, width: 1, height: geometry.segment.height).fill()
                }
            }
            NSGraphicsContext.restoreGraphicsState()
            Palette.border.nsColor.setStroke()
            outline.lineWidth = 1
            outline.stroke()
        }
        for part in geometry.parts {
            let on = isOn(part.control)
            if case .muted = part.control {} else {
                let path = NSBezierPath(roundedRect: part.frame, xRadius: L.toggleRadius * k, yRadius: L.toggleRadius * k)
                if on {
                    Palette.onFill(key: window?.isKeyWindow ?? true).nsColor.setFill()
                    path.fill()
                }
                if hovered == part.control || pressed == part.control {
                    Palette.hoverShade.nsColor.setFill()
                    path.fill()
                }
            }
            let glyph = (part.control == .group ? L.groupGlyph : L.glyph) * k
            let icon = Self.icon(part.control)
            let square = CGRect(x: part.frame.midX - glyph / 2, y: part.frame.midY - glyph / 2, width: glyph, height: glyph)
            // The lines keep their width at every text size (DESIGN.md,
            // "Constants").
            Shapes.icon(icon.withLineWidth(icon.lineWidth / k), in: square, color: Self.ink(part.control, on: on, key: window?.isKeyWindow ?? true))
        }
    }

    /// A glyph's color (DESIGN.md, "Colors", "On and selected buttons"): on,
    /// white on the accent color, or the label color in a window that is
    /// not key (`Palette.onGlyph(key:)`); off, the secondary label color.
    static func ink(_ control: FilterControl, on: Bool, key: Bool = true) -> NSColor {
        if on { return Palette.onGlyph(key: key).nsColor }
        return Palette.secondary.nsColor
    }

    static func icon(_ control: FilterControl) -> BoardIcon {
        switch control {
        case .status(.open): return BoardIcons.filterOpen
        case .status(.draft): return BoardIcons.filterDraft
        case .status(.merged): return BoardIcons.filterMerged
        case .status(.closed): return BoardIcons.filterClosed
        case .muted(.hide): return BoardIcons.mutedHide
        case .muted(.show): return BoardIcons.mutedShow
        case .muted(.only): return BoardIcons.mutedOnly
        case .unreadOnly: return BoardIcons.unreadOnly
        case .reset: return BoardIcons.resetFilters
        case .group: return BoardIcons.grouping
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    // MARK: Mouse

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }

    private func follow(_ event: NSEvent) {
        // The menu shows: no hover shade and no tooltip until it closes.
        guard !groupMenuOpen else { return }
        let control = geometry.control(at: convert(event.locationInWindow, from: nil))
        hovered = control
        guard control != tipControl else { return }
        tipControl = control
        if let control {
            QuickTip.schedule(toolTip(control), owner: tipOwner, appearance: effectiveAppearance)
        } else {
            QuickTip.cancel(owner: tipOwner)
        }
    }

    override func mouseEntered(with event: NSEvent) { follow(event) }
    override func mouseMoved(with event: NSEvent) { follow(event) }

    override func mouseExited(with event: NSEvent) {
        hovered = nil
        tipControl = nil
        QuickTip.cancel(owner: tipOwner)
    }

    override func mouseDown(with event: NSEvent) {
        tipControl = nil
        QuickTip.cancel(owner: tipOwner)
        pressed = geometry.control(at: convert(event.locationInWindow, from: nil))
    }

    override func mouseDragged(with event: NSEvent) {}

    override func mouseUp(with event: NSEvent) {
        defer { pressed = nil }
        guard let pressed, geometry.control(at: convert(event.locationInWindow, from: nil)) == pressed else { return }
        act(pressed)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { QuickTip.cancel(owner: tipOwner) }
    }

    // MARK: Accessibility

    private func updateAccessibility() {
        let parts = geometry.parts
        if elements.map(\.control) != parts.map(\.control) {
            elements = parts.map { FilterControlElement(control: $0.control, owner: self) }
        }
        for (element, part) in zip(elements, parts) {
            element.update(
                name: part.control.accessibilityName(filter: state.filter, groupBy: state.groupBy),
                on: part.control.isOn(state.filter), frame: part.frame
            )
        }
        setAccessibilityChildren(elements)
    }

    /// The elements as assistive apps see them (tests).
    var accessibilityParts: [FilterControlElement] { elements }
}

/// One control of `FilterRowView` for assistive apps: a check box per
/// toggle, a radio button per part of the Muted segment, a button for ↺
/// and Group.
final class FilterControlElement: NSAccessibilityElement {
    let control: FilterControl
    private weak var owner: FilterRowView?

    init(control: FilterControl, owner: FilterRowView) {
        self.control = control
        self.owner = owner
        super.init()
        switch control {
        case .status, .unreadOnly: setAccessibilityRole(.checkBox)
        case .muted: setAccessibilityRole(.radioButton)
        case .reset: setAccessibilityRole(.button)
        case .group: setAccessibilityRole(.menuButton)
        }
        setAccessibilityParent(owner)
    }

    func update(name: String, on: Bool, frame: CGRect) {
        setAccessibilityLabel(name)
        switch control {
        case .status, .unreadOnly, .muted: setAccessibilityValue(on ? 1 : 0)
        case .reset, .group: break
        }
        setAccessibilityFrameInParentSpace(frame)
    }

    override func accessibilityPerformPress() -> Bool {
        owner?.act(control)
        return true
    }
}

struct FilterRowControl: NSViewRepresentable {
    var state: FilterRowState
    var list: SurfaceListModel
    var openGroupOrder: () -> Void
    var press: (FilterControl) -> Void
    @Environment(\.textScale) var k

    func makeNSView(context: Context) -> FilterRowView {
        let view = FilterRowView(frame: .zero)
        view.setContentHuggingPriority(.required, for: .vertical)
        view.setContentCompressionResistancePriority(.required, for: .vertical)
        view.groupMenu = GroupMenuController(list: list)
        update(view)
        return view
    }

    func updateNSView(_ view: FilterRowView, context: Context) {
        update(view)
    }

    private func update(_ view: FilterRowView) {
        view.press = press
        view.groupMenu?.openGroupOrder = openGroupOrder
        view.k = k
        view.state = state
    }

    /// As wide as offered, the row's height.
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: FilterRowView, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? nsView.bounds.width, height: FilterRowLayout.height * k)
    }
}

// MARK: - Controls that never take the keyboard focus

/// The `Don't ask again` checkbox of the × and `Dismiss all` confirmation
/// (DESIGN.md, "Confirming ×", "Colors"), drawn by the app in the label
/// color, as the rest of the list's sheets, with the layout of a standard
/// checkbox (`NSButton` with `checkboxWithTitle:`, measured on macOS 27.2):
/// a 16 × 16 box frame, the title 22 points from the left edge, 16 points
/// high or the title's height; mouse only (it never takes the keyboard focus, so Space does
/// not reach it); for VoiceOver a checkbox named by its title, valued 0 or
/// 1, pressed to toggle.
final class LabelCheckbox: NSView {
    static let box: CGFloat = 16
    static let titleX: CGFloat = 22

    var title = "" { didSet { if title != oldValue { invalidateIntrinsicContentSize(); needsDisplay = true; setAccessibilityLabel(title) } } }
    var font = NSFont.systemFont(ofSize: 12) { didSet { if font != oldValue { invalidateIntrinsicContentSize(); needsDisplay = true } } }
    var isOn = false { didSet { if isOn != oldValue { needsDisplay = true } } }
    /// Makes the change and returns the value the box then shows.
    var press: () -> Bool = { false }
    private var pressing = false { didSet { if pressing != oldValue { needsDisplay = true } } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityElement(true)
        setAccessibilityRole(.checkBox)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { false }
    override var canBecomeKeyView: Bool { false }
    override func becomeFirstResponder() -> Bool { false }

    override var intrinsicContentSize: NSSize {
        let text = (title as NSString).size(withAttributes: [.font: font])
        return NSSize(width: Self.titleX + ceil(text.width), height: max(Self.box, ceil(text.height)))
    }

    override func accessibilityValue() -> Any? { NSNumber(value: isOn ? 1 : 0) }

    override func accessibilityPerformPress() -> Bool {
        toggle()
        return true
    }

    private func toggle() {
        isOn = press()
        NSAccessibility.post(element: self, notification: .valueChanged)
    }

    override func mouseDown(with event: NSEvent) {
        pressing = true
    }

    override func mouseDragged(with event: NSEvent) {
        pressing = bounds.contains(convert(event.locationInWindow, from: nil))
    }

    override func mouseUp(with event: NSEvent) {
        let inside = bounds.contains(convert(event.locationInWindow, from: nil))
        pressing = false
        if inside { toggle() }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    /// The box, 14 points in its 16-point frame, vertically centered: on,
    /// filled in the accent color with a white ✓; off, the
    /// card's color with a gray border. Pressed, a light shade over it.
    override func draw(_ dirtyRect: NSRect) {
        let frame = CGRect(x: 0, y: (bounds.height - Self.box) / 2, width: Self.box, height: Self.box)
        let box = frame.insetBy(dx: 1, dy: 1)
        let path = NSBezierPath(roundedRect: box, xRadius: 3.5, yRadius: 3.5)
        if isOn {
            Palette.control.nsColor.setFill()
            path.fill()
            let check = NSBezierPath()
            check.move(to: CGPoint(x: box.minX + 3.2, y: box.midY + 0.2))
            check.line(to: CGPoint(x: box.minX + 5.8, y: box.maxY - 3.4))
            check.line(to: CGPoint(x: box.maxX - 3, y: box.minY + 3.4))
            check.lineWidth = 1.8
            check.lineCapStyle = .round
            check.lineJoinStyle = .round
            Palette.onGlyph.nsColor.setStroke()
            check.stroke()
        } else {
            Palette.surface.nsColor.setFill()
            path.fill()
            let edge = NSBezierPath(roundedRect: box.insetBy(dx: 0.5, dy: 0.5), xRadius: 3, yRadius: 3)
            edge.lineWidth = 1
            Palette.secondary.nsColor.setStroke()
            edge.stroke()
        }
        if pressing {
            Palette.hoverShade.nsColor.setFill()
            path.fill()
        }
        let text = (title as NSString).size(withAttributes: [.font: font])
        (title as NSString).draw(
            at: CGPoint(x: Self.titleX, y: (bounds.height - text.height) / 2),
            withAttributes: [.font: font, .foregroundColor: Palette.text.nsColor]
        )
    }
}

/// The app-drawn checkbox in SwiftUI. `press` makes the change and returns
/// the value the box then shows.
struct CheckBox: NSViewRepresentable {
    var title: String
    var on: Bool
    var press: () -> Bool
    @Environment(\.textScale) var k

    func makeNSView(context: Context) -> LabelCheckbox {
        let box = LabelCheckbox(frame: .zero)
        box.setContentHuggingPriority(.required, for: .horizontal)
        box.setContentCompressionResistancePriority(.required, for: .horizontal)
        update(box)
        return box
    }

    func updateNSView(_ box: LabelCheckbox, context: Context) {
        update(box)
    }

    private func update(_ box: LabelCheckbox) {
        box.press = press
        box.font = NSFont.systemFont(ofSize: 12 * k)
        box.title = title
        box.isOn = on
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: LabelCheckbox, context: Context) -> CGSize? {
        nsView.intrinsicContentSize
    }
}

// MARK: - Detailed and Compact

/// The display mode of the cards (DESIGN.md, "Compact"): `Detailed` at the
/// left, `Compact` at the right, a two-segment switch with one icon each
/// (BoardIcons `compactOff`, `compactOn`). The current mode is the selected
/// segment; the other one switches; the current one does nothing. The
/// names are the segments' tooltips, shown after 0.4 seconds (QuickTip).
/// Mouse only, like the Filter row.
enum DisplayMode: Int, CaseIterable {
    case detailed = 0, compact = 1

    var title: String { self == .detailed ? "Detailed" : "Compact" }
    var icon: BoardIcon { self == .detailed ? BoardIcons.compactOff : BoardIcons.compactOn }
}

/// The switch's size at a text scale `k` (text size / 12): the board's
/// `.dmode .dseg` (26 × 22 points and 7-point corners, the frame of the
/// Filter row's Muted segment, the 14-point icon) multiplied by `k` as a
/// whole, so the icons keep their proportion to the bezel at every text
/// size; the border and the icons' lines keep their width, as the Filter
/// row's (DESIGN.md, "Screens", "Constants"). The two segments share the
/// border between them.
struct ModeSwitchLayout: Equatable {
    var k: CGFloat

    var segment: CGSize { CGSize(width: 26 * k, height: 22 * k) }
    var size: CGSize { CGSize(width: segment.width * 2 - 1, height: segment.height) }
    var icon: CGFloat { 14 * k }
    var radius: CGFloat { 7 * k }

    /// The frame of a segment in the switch's (flipped) bounds.
    func frame(_ mode: DisplayMode) -> CGRect {
        CGRect(x: CGFloat(mode.rawValue) * (segment.width - 1), y: 0, width: segment.width, height: segment.height)
    }

    /// The icon's square, centered in its segment.
    func iconFrame(_ mode: DisplayMode) -> CGRect {
        let box = frame(mode)
        return CGRect(x: box.midX - icon / 2, y: box.midY - icon / 2, width: icon, height: icon)
    }

    /// The segment under a point, nil outside.
    func mode(at point: CGPoint) -> DisplayMode? {
        guard CGRect(origin: .zero, size: size).contains(point) else { return nil }
        return point.x < size.width / 2 ? .detailed : .compact
    }
}

/// The switch, drawn by the app (Main.html `.dmode`): a standard
/// segmented control keeps its height whatever the text size, so its icons
/// would crowd its bezel at large sizes. It never takes the keyboard focus
/// (DESIGN.md, "Filter"); assistive apps see a radio group of two radio
/// buttons named after the modes.
final class ModeSwitchView: NSView {
    var mode: DisplayMode = .detailed {
        didSet { if mode != oldValue { needsDisplay = true; updateAccessibility() } }
    }
    var layout = ModeSwitchLayout(k: 1) {
        didSet { if layout != oldValue { invalidateIntrinsicContentSize(); needsDisplay = true; updateAccessibility() } }
    }
    /// The other segment was pressed: the mode to switch to.
    var choose: (DisplayMode) -> Void = { _ in }

    private let tipOwner = QuickTip.Owner()
    private var tipArea: NSTrackingArea?
    private var tipMode: DisplayMode?
    private var pressed: DisplayMode?
    private lazy var segments: [ModeSegmentElement] = DisplayMode.allCases.map { ModeSegmentElement(mode: $0, owner: self) }

    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityElement(true)
        setAccessibilityRole(.radioGroup)
        setAccessibilityLabel("Display mode")
        updateAccessibility()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { false }
    override var canBecomeKeyView: Bool { false }
    override func becomeFirstResponder() -> Bool { false }
    override var intrinsicContentSize: NSSize { layout.size }

    /// The other segment switches; the current one does nothing.
    func press(_ next: DisplayMode) {
        if next != mode { choose(next) }
    }

    override func draw(_ dirtyRect: NSRect) {
        // The selected segment last: its border covers the shared one.
        for mode in DisplayMode.allCases.sorted(by: { a, _ in a != self.mode }) {
            draw(mode, on: mode == self.mode)
        }
    }

    private func draw(_ mode: DisplayMode, on: Bool) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let box = layout.frame(mode).insetBy(dx: 0.5, dy: 0.5)
        let r = layout.radius
        let path = CGMutablePath()
        let left = mode == .detailed
        // Rounded at the outer corners only.
        path.move(to: CGPoint(x: box.midX, y: box.minY))
        if left {
            path.addLine(to: CGPoint(x: box.maxX, y: box.minY))
            path.addLine(to: CGPoint(x: box.maxX, y: box.maxY))
            path.addArc(tangent1End: CGPoint(x: box.minX, y: box.maxY), tangent2End: CGPoint(x: box.minX, y: box.minY), radius: r)
            path.addArc(tangent1End: CGPoint(x: box.minX, y: box.minY), tangent2End: CGPoint(x: box.maxX, y: box.minY), radius: r)
        } else {
            path.addArc(tangent1End: CGPoint(x: box.maxX, y: box.minY), tangent2End: CGPoint(x: box.maxX, y: box.maxY), radius: r)
            path.addArc(tangent1End: CGPoint(x: box.maxX, y: box.maxY), tangent2End: CGPoint(x: box.minX, y: box.maxY), radius: r)
            path.addLine(to: CGPoint(x: box.minX, y: box.maxY))
            path.addLine(to: CGPoint(x: box.minX, y: box.minY))
        }
        path.closeSubpath()
        // On: the on ground and glyph (`Palette.onFill(key:)`,
        // `onGlyph(key:)`); off, the secondary label color (DESIGN.md,
        // "Colors", "On and selected buttons"); the border stays the
        // separator.
        let key = window?.isKeyWindow ?? true
        let ink = on ? Palette.onGlyph(key: key).nsColor : Palette.secondary.nsColor
        context.addPath(path)
        context.setFillColor(Palette.surface.nsColor.cgColor)
        context.fillPath()
        if on {
            context.addPath(path)
            context.setFillColor(Palette.onFill(key: key).nsColor.cgColor)
            context.fillPath()
        }
        let stroke = Palette.border.nsColor
        context.addPath(path)
        context.setStrokeColor(stroke.cgColor)
        context.setLineWidth(1)
        context.strokePath()
        // The lines keep their width at every text size, as the Filter
        // row's (DESIGN.md, "Constants").
        Shapes.icon(mode.icon.withLineWidth(mode.icon.lineWidth / layout.k), in: layout.iconFrame(mode), color: ink)
    }

    // MARK: Mouse

    override func mouseDown(with event: NSEvent) {
        tipMode = nil
        QuickTip.cancel(owner: tipOwner)
        pressed = layout.mode(at: convert(event.locationInWindow, from: nil))
    }

    /// As a segmented control: the segment pressed acts when the button is
    /// released over it.
    override func mouseUp(with event: NSEvent) {
        defer { pressed = nil }
        guard let pressed, layout.mode(at: convert(event.locationInWindow, from: nil)) == pressed else { return }
        press(pressed)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tipArea { removeTrackingArea(tipArea) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(area)
        tipArea = area
    }

    private func followTip(_ event: NSEvent) {
        let mode = layout.mode(at: convert(event.locationInWindow, from: nil))
        guard mode != tipMode else { return }
        tipMode = mode
        if let mode {
            QuickTip.schedule(mode.title, owner: tipOwner, appearance: effectiveAppearance)
        } else {
            QuickTip.cancel(owner: tipOwner)
        }
    }

    override func mouseEntered(with event: NSEvent) { followTip(event) }
    override func mouseMoved(with event: NSEvent) { followTip(event) }

    override func mouseExited(with event: NSEvent) {
        tipMode = nil
        QuickTip.cancel(owner: tipOwner)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { QuickTip.cancel(owner: tipOwner) }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    // MARK: Accessibility

    private func updateAccessibility() {
        setAccessibilityValue(mode.title)
        setAccessibilityChildren(segments)
        for element in segments { element.update() }
    }
}

/// One segment of `ModeSwitchView` for assistive apps: a radio button named
/// after its mode, on while it is the current one; pressing it switches.
final class ModeSegmentElement: NSAccessibilityElement {
    let mode: DisplayMode
    private weak var owner: ModeSwitchView?

    init(mode: DisplayMode, owner: ModeSwitchView) {
        self.mode = mode
        self.owner = owner
        super.init()
        setAccessibilityRole(.radioButton)
        setAccessibilityLabel(mode.title)
        setAccessibilityParent(owner)
    }

    func update() {
        guard let owner else { return }
        setAccessibilityValue(owner.mode == mode ? 1 : 0)
        setAccessibilityFrameInParentSpace(owner.layout.frame(mode))
    }

    override func accessibilityPerformPress() -> Bool {
        owner?.press(mode)
        return true
    }
}

struct DisplayModeSwitch: NSViewRepresentable {
    var mode: DisplayMode
    /// The other segment was pressed: the mode to switch to.
    var choose: (DisplayMode) -> Void
    @Environment(\.textScale) var k

    func makeNSView(context: Context) -> ModeSwitchView {
        let view = ModeSwitchView(frame: .zero)
        view.setContentHuggingPriority(.required, for: .horizontal)
        view.setContentHuggingPriority(.required, for: .vertical)
        update(view)
        return view
    }

    func updateNSView(_ view: ModeSwitchView, context: Context) {
        update(view)
    }

    private func update(_ view: ModeSwitchView) {
        view.choose = choose
        view.layout = ModeSwitchLayout(k: k)
        view.mode = mode
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: ModeSwitchView, context: Context) -> CGSize? {
        ModeSwitchLayout(k: k).size
    }
}
