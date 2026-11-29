// The Group menu (docs/design/Main.html, the Group menu scenes; DESIGN.md,
// "All", "Group menu"): a standard NSMenu that the Group button of All's
// Filter row opens under itself. The sections Group by, Then by and Sort by
// (`NSMenuItem.sectionHeader(title:)`), each value a row drawn like a menu
// item (`NSMenuItem.view`): a click or ⏎ applies the value to the list
// behind at once and the menu stays open; ↑↓ move, Esc, a click outside
// and a press on the Group button close it. The last item, `Group Order…`,
// is a plain item: it closes the menu and opens Settings on the account's
// Group order.
//
// Behavior of a menu with view items, observed with a minimal app that has
// none of this app's code (posted mouse and key events, macOS 27.2,
// 2026-11-29):
// - The menu window takes the key while the menu shows; the popover does
//   not close for it (`popoverShouldClose` is not called), and the
//   surface's open state ignores it (`SurfaceController`).
// - Tracking runs the main run loop in its event tracking mode; the list
//   behind applies a change from observers of the common modes.
// - The keys go to the highlighted view: ⏎ there chooses, ↑↓ and Esc are
//   passed on to the menu.
// - At opening the first enabled view item is highlighted without the
//   mouse on it. The rows draw no highlight until the mouse moves or a key
//   is pressed in the menu, so nothing looks chosen at first; the first ↑
//   or ↓ only shows the highlight where it is.
// - After a click on a view item the highlight goes until the mouse moves
//   (AppKit's tracking); nothing is done about it.
// - A press on the Group button while the menu shows is taken by the
//   menu's tracking, which closes it; the button gets no click.
//
// AppKit API used, as declared in the SDK headers (NSMenu.h, NSMenuItem.h,
// NSView.h): `popUp(positioning:at:in:)`, `NSMenuItem.sectionHeader(title:)`,
// `NSMenuItem.view`, `enclosingMenuItem`, `isHighlighted`,
// `menuWillOpen(_:)`, `menuDidClose(_:)`, `menu(_:willHighlight:)`.

import AppKit
import ShiibarGhCore

@MainActor
final class GroupMenuController: NSObject, NSMenuDelegate {
    let menu = NSMenu()
    private weak var list: SurfaceListModel?
    /// `Group Order…`: Settings on the account's Group order.
    var openGroupOrder: () -> Void = {}
    /// The menu opened (true) or closed (false): the Group button shows
    /// on while it is open.
    var onOpenChange: (Bool) -> Void = { _ in }
    private var rows: [GroupMenuRowView] = []
    private(set) var isOpen = false
    /// The mouse moved or a key was pressed since the menu opened: the
    /// highlight shows from then on.
    fileprivate var interacted = false
    /// Where the mouse was when the menu opened.
    private var openedAt: CGPoint?

    init(list: SurfaceListModel) {
        self.list = list
        super.init()
        menu.delegate = self
        menu.autoenablesItems = false
        build()
    }

    private var options: ListOptions { list?.data.options ?? ListOptions() }

    private func build() {
        menu.removeAllItems()
        rows = []
        for section in GroupMenuRules.Section.allCases {
            if section != .groupBy { menu.addItem(.separator()) }
            menu.addItem(NSMenuItem.sectionHeader(title: section.title))
            for index in 0..<section.count {
                let item = NSMenuItem()
                let row = GroupMenuRowView(controller: self, section: section, index: index)
                rows.append(row)
                item.view = row
                // The title for type-select; the view draws it.
                item.title = GroupMenuRules.rows(section, options)[index].title
                menu.addItem(item)
            }
        }
        menu.addItem(.separator())
        let order = NSMenuItem(title: GroupMenuRules.groupOrderTitle, action: #selector(groupOrderChosen), keyEquivalent: "")
        order.target = self
        menu.addItem(order)
        refresh()
    }

    /// The rows follow the options: ✓, enabled, the names for assistive
    /// apps.
    func refresh() {
        let options = options
        for row in rows {
            let value = GroupMenuRules.rows(row.section, options)[row.index]
            row.enclosingMenuItem?.isEnabled = value.enabled
            row.value = value
        }
    }

    /// The rows as they show now (tests).
    var shownRows: [GroupMenuRowView] { rows }

    /// Opens the menu under `rect` of `view` (the Group button); returns
    /// when it closes.
    func popUp(under rect: CGRect, in view: NSView) {
        refresh()
        let y = view.isFlipped ? rect.maxY + 4 : rect.minY - 4
        menu.popUp(positioning: nil, at: CGPoint(x: rect.minX, y: y), in: view)
    }

    func choose(_ row: GroupMenuRowView) {
        guard let list, row.value.enabled else { return }
        let data = list.data
        switch row.section {
        case .groupBy: data.setGroupBy(GroupBy.allCases[row.index])
        case .thenBy: data.setThenBy(GroupBy.allCases[row.index])
        case .sortBy: data.setSort(ShiibarGhCore.SortOrder.allCases[row.index])
        }
        refresh()
    }

    /// After the menu has closed and `popUp` has returned: Settings closes
    /// the popover the menu was opened from.
    @objc private func groupOrderChosen() {
        let open = openGroupOrder
        DispatchQueue.main.async { open() }
    }

    /// Shows the highlight from now on.
    fileprivate func interact() {
        guard !interacted else { return }
        interacted = true
        rows.forEach { $0.needsDisplay = true }
    }

    // MARK: NSMenuDelegate

    nonisolated func menuWillOpen(_ menu: NSMenu) {
        MainActor.assumeIsolated {
            isOpen = true
            interacted = false
            openedAt = NSEvent.mouseLocation
            onOpenChange(true)
        }
    }

    nonisolated func menuDidClose(_ menu: NSMenu) {
        MainActor.assumeIsolated {
            isOpen = false
            onOpenChange(false)
        }
    }

    nonisolated func menu(_ menu: NSMenu, willHighlight item: NSMenuItem?) {
        MainActor.assumeIsolated {
            // The highlight AppKit sets at opening, with the mouse still on
            // the button, does not count; the mouse moving does.
            if let openedAt, NSEvent.mouseLocation != openedAt { return interact() }
            switch NSApp.currentEvent?.type {
            case .mouseMoved?, .leftMouseDragged?, .rightMouseDragged?, .otherMouseDragged?: interact()
            default: break
            }
        }
    }
}

/// A value of the Group menu, drawn like a standard menu item: the
/// highlight under the pointer or the keys, ✓ on the current value, gray
/// when it cannot be chosen. A click or ⏎ chooses it; the menu stays open.
/// Assistive apps see a menu item named by its value, checked on the
/// current one.
final class GroupMenuRowView: NSView {
    static let height: CGFloat = 22
    static let width: CGFloat = 190
    /// The highlight's inset from the menu's sides and its corners.
    static let highlightInset: CGFloat = 5
    static let highlightRadius: CGFloat = 4
    /// Where ✓ and the title start.
    static let checkX: CGFloat = 12
    static let titleX: CGFloat = 28

    private unowned let controller: GroupMenuController
    let section: GroupMenuRules.Section
    let index: Int
    var value = GroupMenuRules.Row(title: "", checked: false, enabled: true) {
        didSet {
            guard value != oldValue else { return }
            needsDisplay = true
            setAccessibilityLabel(value.title)
            setAccessibilityEnabled(value.enabled)
        }
    }

    init(controller: GroupMenuController, section: GroupMenuRules.Section, index: Int) {
        self.controller = controller
        self.section = section
        self.index = index
        super.init(frame: NSRect(x: 0, y: 0, width: Self.width, height: Self.height))
        autoresizingMask = [.width]
        setAccessibilityElement(true)
        setAccessibilityRole(.menuItem)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    /// Highlighted by the pointer or the keys, once the user moved either.
    var highlighted: Bool {
        controller.interacted && (enclosingMenuItem?.isHighlighted ?? false) && value.enabled
    }

    override func accessibilityValue() -> Any? { NSNumber(value: value.checked ? 1 : 0) }

    override func accessibilityPerformPress() -> Bool {
        controller.choose(self)
        return true
    }

    override func draw(_ dirtyRect: NSRect) {
        let highlighted = highlighted
        if highlighted {
            NSColor.selectedContentBackgroundColor.setFill()
            NSBezierPath(
                roundedRect: bounds.insetBy(dx: Self.highlightInset, dy: 0), xRadius: Self.highlightRadius, yRadius: Self.highlightRadius
            ).fill()
        }
        let color: NSColor = !value.enabled ? .disabledControlTextColor : (highlighted ? .selectedMenuItemTextColor : .labelColor)
        let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.menuFont(ofSize: 0), .foregroundColor: color]
        let title = value.title as NSString
        let size = title.size(withAttributes: attributes)
        let y = (bounds.height - size.height) / 2
        if value.checked {
            ("\u{2713}" as NSString).draw(at: CGPoint(x: Self.checkX, y: y), withAttributes: attributes)
        }
        title.draw(at: CGPoint(x: Self.titleX, y: y), withAttributes: attributes)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        guard value.enabled else { return }
        controller.choose(self)
    }

    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        // Before the highlight shows, the first ⏎, ↑ or ↓ only shows it
        // where it is (nothing is chosen unseen); then ⏎ chooses and ↑↓
        // move it.
        let keys: Set<UInt16> = [KeyPress.returnKey, KeyPress.enter, KeyPress.upArrow, KeyPress.downArrow]
        if flags.isEmpty, keys.contains(event.keyCode), !controller.interacted {
            controller.interact()
            return
        }
        if flags.isEmpty, event.keyCode == KeyPress.returnKey || event.keyCode == KeyPress.enter {
            controller.choose(self)
            return
        }
        controller.interact()
        super.keyDown(with: event)
    }
}
