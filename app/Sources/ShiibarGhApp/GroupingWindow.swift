// The Grouping window (docs/design/Main.html, the Grouping window scenes;
// DESIGN.md, "All", "Grouping settings", "Constants"): opened by the Group
// button of All's Filter row, over the popover or the window it was opened
// from. It looks like Settings (only the close button works, a toolbar of
// two tabs with an icon and a name: Group and Order) and does not follow the
// text size. A choice applies to the list behind at once; `Done`, ⏎, Esc,
// the close button and ⌘W close it.
//
// It is modal to the surface that opened it, not to the app: the surface
// takes no press nor key meanwhile (`SurfaceController`), while the other
// accounts' icons, the global shortcuts, Settings and the other windows
// work. No `NSApp.runModal`: the rule that stops the icons and the global
// shortcuts reads `NSApp.modalWindow`. It is not a reason to be a regular
// app. It closes with the surface; over a window it is the window's child
// window and moves with it.
//
// AppKit API used, as declared in the SDK headers (NSWindow.h, NSView.h,
// NSResponder.h): `addChildWindow(_:ordered:)`, `standardWindowButton(_:)`,
// `cancelOperation(_:)`, `performKeyEquivalent(with:)`,
// `drawFocusRingMask()`, `focusRingMaskBounds`, `noteFocusRingMaskChanged()`.

import AppKit
import Combine
import ShiibarGhCore
import SwiftUI

/// The tabs of the Grouping window.
enum GroupingTab: String, CaseIterable {
    case group = "Group"
    case order = "Order"

    var icon: BoardIcon {
        switch self {
        case .group: return BoardIcons.groupingTab
        case .order: return BoardIcons.orderTab
        }
    }
}

/// Sizes of the Grouping window (DESIGN.md, "Constants", "Grouping window").
enum GroupingLayout {
    static let width: CGFloat = 600
    /// The Order tab at most; a longer list scrolls.
    static let orderMaxHeight: CGFloat = 320
    static let margin = EdgeInsets(top: 16, leading: 20, bottom: 20, trailing: 20)
    static let column: CGFloat = 180
    static let columnGap: CGFloat = 10
    static let rowHeight: CGFloat = 24
    static let listRadius: CGFloat = 6
    static let sideWidth: CGFloat = 170
    static let paneMargin = EdgeInsets(top: 14, leading: 16, bottom: 16, trailing: 16)
    /// Between the content and `Done`.
    static let footerGap: CGFloat = 20
}

/// What the window shows: the tab (Group on every opening) and the value
/// whose groups the Order tab lists.
@MainActor
final class GroupingState: ObservableObject {
    @Published var tab: GroupingTab = .group
    @Published var orderOf: GroupBy

    /// The four values with a group order.
    static let ordered: [GroupBy] = [.owner, .repository, .status, .involvement]

    init(groupBy: GroupBy) {
        orderOf = groupBy == .none ? .owner : groupBy
    }
}

/// The rules of the Group tab's three lists (DESIGN.md, "Grouping
/// settings"): every value shows, ✓ on the current one; Then by's row of
/// the current Group by is gray and cannot be picked, and while Group by is
/// None the whole column is gray with ✓ on None.
enum GroupingRules {
    struct Row: Equatable {
        var title: String
        var checked: Bool
        var enabled: Bool
    }

    static func groupBy(_ options: ListOptions) -> [Row] {
        GroupBy.allCases.map { Row(title: $0.title, checked: $0 == options.groupBy, enabled: true) }
    }

    static func thenBy(_ options: ListOptions) -> [Row] {
        GroupBy.allCases.map { value in
            Row(title: value.title, checked: value == options.thenBy, enabled: options.groupBy != .none && value != options.groupBy)
        }
    }

    static func sortBy(_ options: ListOptions) -> [Row] {
        ShiibarGhCore.SortOrder.allCases.map { Row(title: $0.title, checked: $0 == options.sort, enabled: true) }
    }
}

// MARK: - The window

/// The window: closes on Esc, ⏎ and ⌘W, as `Done` and its close button.
final class GroupingPanel: NSWindow {
    var onDone: () -> Void = {}

    override var canBecomeKey: Bool { true }

    override func cancelOperation(_ sender: Any?) {
        onDone()
    }

    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags.isEmpty, event.keyCode == KeyPress.returnKey || event.keyCode == KeyPress.enter {
            onDone()
            return
        }
        super.keyDown(with: event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags == [.command], event.charactersIgnoringModifiers == "w" {
            onDone()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

/// Shows the Grouping window over a surface and keeps it there while the
/// surface's `showsGrouping` is on.
@MainActor
final class GroupingWindowController: NSObject, NSWindowDelegate {
    let panel: GroupingPanel
    let list: SurfaceListModel
    private let state: GroupingState
    private let host: NSHostingView<GroupingView>
    private(set) weak var surface: NSWindow?
    /// Closed by `Done`, Esc, ⌘W or its close button (not by its surface
    /// closing or a notification): the surface becomes key again.
    private(set) var closedByUser = false
    private var cancellables: Set<AnyCancellable> = []

    init(list: SurfaceListModel, over surface: NSWindow, appearance: NSAppearance?) {
        self.list = list
        self.surface = surface
        state = GroupingState(groupBy: list.data.options.groupBy)
        let panel = GroupingPanel(
            contentRect: NSRect(x: 0, y: 0, width: GroupingLayout.width, height: 240),
            styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false
        )
        panel.title = "Grouping"
        panel.isReleasedWhenClosed = false
        panel.appearance = appearance
        // Only the close button works (DESIGN.md, "Grouping settings").
        panel.standardWindowButton(.miniaturizeButton)?.isEnabled = false
        panel.standardWindowButton(.zoomButton)?.isEnabled = false
        panel.autorecalculatesKeyViewLoop = true
        self.panel = panel
        host = NSHostingView(rootView: GroupingView(model: list.data, state: state, done: {}))
        super.init()
        host.rootView = GroupingView(model: list.data, state: state) { [weak self] in self?.userClosed() }
        host.sizingOptions = []
        panel.contentView = host
        panel.delegate = self
        panel.onDone = { [weak self] in self?.userClosed() }
        // The height follows the tab and the Order tab's list.
        Publishers.Merge(state.objectWillChange.map { _ in () }, list.data.objectWillChange.map { _ in () })
            .sink { [weak self] in DispatchQueue.main.async { self?.fit(keepingTop: true) } }
            .store(in: &cancellables)
    }

    /// Shows it: centered over the surface, its top at the bottom of the
    /// surface's Filter row, inside the screen's visible part, in front of
    /// the surface (a child window of a window surface, above the popover's
    /// level).
    func show(filterRowBottom: CGFloat?) {
        guard let surface else { return }
        fit(keepingTop: false)
        let size = panel.frame.size
        let top = filterRowBottom ?? surface.frame.maxY
        var frame = NSRect(x: surface.frame.midX - size.width / 2, y: top - size.height, width: size.width, height: size.height)
        if let visible = (surface.screen ?? NSScreen.main)?.visibleFrame {
            frame.origin.x = min(max(visible.minX, frame.minX), visible.maxX - frame.width)
            frame.origin.y = min(max(visible.minY, frame.minY), visible.maxY - frame.height)
        }
        panel.setFrame(frame, display: false)
        panel.level = Self.level(over: surface)
        if surface.styleMask.contains(.titled) {
            surface.addChildWindow(panel, ordered: .above)
        }
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(panel.contentView?.firstKeyView(of: ChoiceListView.self))
    }

    /// In front of the surface: the popover's level and above, a pinned
    /// window's level (a child window stays above its parent).
    static func level(over surface: NSWindow) -> NSWindow.Level {
        if surface.styleMask.contains(.titled) { return max(surface.level, .normal) }
        return NSWindow.Level(rawValue: max(surface.level.rawValue, NSWindow.Level.floating.rawValue) + 1)
    }

    /// The content's height for its tab: what it needs (the Order tab's
    /// list keeps it to 320 points under the toolbar, `GroupingView`).
    private func fit(keepingTop: Bool) {
        let height = host.fittingSize.height
        let content = NSSize(width: GroupingLayout.width, height: height.rounded(.up))
        let frameSize = panel.frameRect(forContentRect: NSRect(origin: .zero, size: content)).size
        guard abs(frameSize.height - panel.frame.height) > 0.5 || abs(frameSize.width - panel.frame.width) > 0.5 else { return }
        var frame = panel.frame
        if keepingTop { frame.origin.y += frame.height - frameSize.height }
        frame.size = frameSize
        panel.setFrame(frame, display: true)
    }

    private func userClosed() {
        closedByUser = true
        list.closeGrouping()
    }

    func close() {
        cancellables = []
        panel.parent?.removeChildWindow(panel)
        panel.delegate = nil
        panel.orderOut(nil)
        panel.close()
    }

    /// The close button.
    nonisolated func windowWillClose(_ notification: Notification) {
        MainActor.assumeIsolated { userClosed() }
    }
}

extension NSView {
    /// The first subview of a type, depth first (the first list takes the
    /// keyboard when the window opens).
    func firstKeyView<T: NSView>(of type: T.Type) -> T? {
        for view in subviews {
            if let match = view as? T { return match }
            if let match = view.firstKeyView(of: type) { return match }
        }
        return nil
    }
}

// MARK: - The content

struct GroupingView: View {
    @ObservedObject var model: AccountViewModel
    @ObservedObject var state: GroupingState
    var done: () -> Void

    /// Standard controls (switches, checkboxes, segmented controls) take
    /// the label color where they accept a tint (DESIGN.md, "Colors").
    var body: some View {
        main.tint(Palette.control.color).environment(\.labelControls, true)
    }

    private var main: some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                ForEach(GroupingTab.allCases, id: \.self) { tab in
                    ToolbarTab(icon: tab.icon, title: tab.rawValue, selected: state.tab == tab) { state.tab = tab }
                }
            }
            .padding(EdgeInsets(top: 6, leading: 12, bottom: 6, trailing: 12))
            .frame(maxWidth: .infinity)
            .background(Palette.settingsBackground.color)
            .overlay(alignment: .bottom) { Rectangle().fill(Palette.border.color).frame(height: 1) }
            switch state.tab {
            case .group: groupTab
            case .order: orderTab
            }
        }
        .frame(width: GroupingLayout.width)
        .background(Palette.settingsBackground.color)
        .foregroundColor(Palette.text.color)
        .font(.system(size: 13))
    }

    private var groupTab: some View {
        let options = model.options
        return VStack(alignment: .leading, spacing: GroupingLayout.footerGap) {
            HStack(alignment: .top, spacing: 0) {
                column("Group by", rows: GroupingRules.groupBy(options), name: "Group by") { index in
                    model.setGroupBy(GroupBy.allCases[index])
                }
                arrow
                column("Then by", rows: GroupingRules.thenBy(options), name: "Then by") { index in
                    model.setThenBy(GroupBy.allCases[index])
                }
                arrow
                column("Sort by", rows: GroupingRules.sortBy(options), name: "Sort by") { index in
                    model.setSort(ShiibarGhCore.SortOrder.allCases[index])
                }
                Spacer(minLength: 0)
            }
            footer
        }
        .padding(GroupingLayout.margin)
    }

    private var arrow: some View {
        Text("\u{203A}")
            .font(.system(size: 13))
            .foregroundColor(Palette.secondary.color)
            .frame(width: GroupingLayout.columnGap)
            .padding(.top, 70)
    }

    private func column(_ title: String, rows: [GroupingRules.Row], name: String, pick: @escaping (Int) -> Void) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.system(size: 11)).foregroundColor(Palette.secondary.color).padding(.leading, 2)
            ChoiceList(rows: rows, name: name, pick: pick)
                .frame(width: GroupingLayout.column, height: CGFloat(rows.count) * GroupingLayout.rowHeight + 2)
        }
        .frame(width: GroupingLayout.column, alignment: .leading)
    }

    private var footer: some View {
        HStack {
            Spacer()
            SettingsButton(title: "Done", primary: true, action: done)
        }
    }

    private var orderTab: some View {
        let groups = model.groups(state.orderOf)
        // The list scrolls past what the 320 points leave it.
        let fixed: CGFloat = GroupingLayout.paneMargin.top + 15 + 6 + GroupingLayout.footerGap + 24 + GroupingLayout.paneMargin.bottom
        let listHeight = min(CGFloat(groups.count) * GroupingLayout.rowHeight + 2, GroupingLayout.orderMaxHeight - fixed)
        return HStack(alignment: .top, spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(GroupingState.ordered, id: \.self) { value in
                    Button { state.orderOf = value } label: {
                        Text(value.title)
                            .font(.system(size: 12, weight: state.orderOf == value ? .semibold : .regular))
                            .foregroundColor(Palette.text.color)
                            .padding(EdgeInsets(top: 6, leading: 8, bottom: 6, trailing: 8))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(RoundedRectangle(cornerRadius: 6).fill(state.orderOf == value ? Palette.rowSelection.color : .clear))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                Spacer(minLength: 0)
            }
            .padding(EdgeInsets(top: 10, leading: 8, bottom: 10, trailing: 8))
            .frame(width: GroupingLayout.sideWidth)
            .frame(maxHeight: .infinity)
            .overlay(alignment: .trailing) { Rectangle().fill(Palette.border.color).frame(width: 1) }
            VStack(alignment: .leading, spacing: 0) {
                Text("Order of " + state.orderOf.title).font(.system(size: 12, weight: .semibold)).padding(.leading, 4)
                    .frame(height: 15)
                    .padding(.bottom, 6)
                OrderList(model: model, by: state.orderOf, groups: groups)
                    .frame(height: listHeight)
                Spacer(minLength: GroupingLayout.footerGap)
                footer
            }
            .padding(GroupingLayout.paneMargin)
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// A tab of the toolbar under the title bar: an icon over its name, as the
/// tabs of Settings (`TabButton`).
struct ToolbarTab: View {
    var icon: BoardIcon
    var title: String
    var selected: Bool
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 3) {
                IconView(icon: icon, size: 18, color: Palette.text.color)
                Text(title).font(.system(size: 11))
            }
            .foregroundColor(Palette.text.color)
            .frame(minWidth: 72)
            .padding(EdgeInsets(top: 6, leading: 8, bottom: 6, trailing: 8))
            .background(RoundedRectangle(cornerRadius: 7).fill(selected ? Palette.fill.color : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// One group order, its rows moved by dragging (List `onMove`), in a
/// rounded box.
struct OrderList: View {
    @ObservedObject var model: AccountViewModel
    var by: GroupBy
    var groups: [GroupItem]

    var body: some View {
        List {
            ForEach(groups) { group in
                HStack(spacing: 8) {
                    Text("\u{2261}").foregroundColor(Palette.tertiary.color)
                    Text(group.title).lineLimit(1)
                }
                .font(.system(size: 12))
                .frame(height: GroupingLayout.rowHeight - 4)
            }
            .onMove { source, destination in model.moveGroups(by, from: source, to: destination) }
        }
        .listStyle(.plain)
        .environment(\.defaultMinListRowHeight, GroupingLayout.rowHeight)
        .clipShape(RoundedRectangle(cornerRadius: GroupingLayout.listRadius))
        .overlay(RoundedRectangle(cornerRadius: GroupingLayout.listRadius).stroke(Palette.border.color, lineWidth: 1))
    }
}

// MARK: - A list that picks one value

/// A bordered list of values, one checked (DESIGN.md, "Grouping settings";
/// Main.html `.glist`): a click picks a row; with the keyboard focus (the
/// standard focus ring), ↑↓ moves to the next row that can be picked and
/// picks it. A gray row cannot be picked. The row picked shows by its ✓
/// alone; no row is filled.
final class ChoiceListView: NSView {
    var rows: [GroupingRules.Row] = [] { didSet { if rows != oldValue { needsDisplay = true; updateAccessibility() } } }
    var pick: (Int) -> Void = { _ in }
    var name = "" { didSet { setAccessibilityLabel(name) } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityElement(true)
        setAccessibilityRole(.list)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override var canBecomeKeyView: Bool { true }

    override func becomeFirstResponder() -> Bool {
        noteFocusRingMaskChanged()
        return true
    }

    override func resignFirstResponder() -> Bool {
        noteFocusRingMaskChanged()
        return true
    }

    override var focusRingMaskBounds: NSRect { bounds }

    override func drawFocusRingMask() {
        NSBezierPath(roundedRect: bounds, xRadius: GroupingLayout.listRadius, yRadius: GroupingLayout.listRadius).fill()
    }

    func rowFrame(_ index: Int) -> CGRect {
        CGRect(x: 1, y: 1 + CGFloat(index) * GroupingLayout.rowHeight, width: bounds.width - 2, height: GroupingLayout.rowHeight)
    }

    override func draw(_ dirtyRect: NSRect) {
        let outline = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: GroupingLayout.listRadius - 0.5, yRadius: GroupingLayout.listRadius - 0.5)
        Palette.surface.nsColor.setFill()
        outline.fill()
        let font = NSFont.systemFont(ofSize: 12)
        for (index, row) in rows.enumerated() {
            let frame = rowFrame(index)
            if index > 0 {
                Palette.border.nsColor.setFill()
                CGRect(x: frame.minX, y: frame.minY, width: frame.width, height: 1).fill()
            }
            let color = row.enabled ? Palette.text.nsColor : Palette.tertiary.nsColor
            let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
            if row.checked {
                let check = "\u{2713}" as NSString
                let size = check.size(withAttributes: attributes)
                check.draw(at: CGPoint(x: frame.minX + 5 + (14 - size.width) / 2, y: frame.midY - size.height / 2), withAttributes: attributes)
            }
            let title = row.title as NSString
            let size = title.size(withAttributes: attributes)
            title.draw(at: CGPoint(x: frame.minX + 5 + 14 + 4, y: frame.midY - size.height / 2), withAttributes: attributes)
        }
        Palette.border.nsColor.setStroke()
        outline.lineWidth = 1
        outline.stroke()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let point = convert(event.locationInWindow, from: nil)
        guard let index = rows.indices.first(where: { rowFrame($0).contains(point) }), rows[index].enabled else { return }
        pick(index)
    }

    /// ↑ or ↓: the next row that can be picked, picked.
    func step(up: Bool) {
        var index = rows.firstIndex(where: \.checked) ?? (up ? rows.count : -1)
        while true {
            index += up ? -1 : 1
            guard rows.indices.contains(index) else { return }
            if rows[index].enabled { break }
        }
        pick(index)
    }

    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        guard flags.isEmpty else { return super.keyDown(with: event) }
        switch event.keyCode {
        case KeyPress.upArrow: step(up: true)
        case KeyPress.downArrow: step(up: false)
        default: super.keyDown(with: event)
        }
    }

    private func updateAccessibility() {
        let selected = rows.first(where: \.checked)?.title ?? ""
        setAccessibilityValue(selected)
    }
}

struct ChoiceList: NSViewRepresentable {
    var rows: [GroupingRules.Row]
    var name: String
    var pick: (Int) -> Void

    func makeNSView(context: Context) -> ChoiceListView {
        let view = ChoiceListView(frame: .zero)
        update(view)
        return view
    }

    func updateNSView(_ view: ChoiceListView, context: Context) {
        update(view)
    }

    private func update(_ view: ChoiceListView) {
        view.rows = rows
        view.name = name
        view.pick = pick
    }
}
