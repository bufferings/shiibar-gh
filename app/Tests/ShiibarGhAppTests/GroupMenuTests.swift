// The Group menu (GroupMenu.swift; DESIGN.md, "All", "Group menu"): its
// items, the rows' states and names, a choice applied at once with the
// menu left open, and no highlight before the user moves. The menu is
// never shown on screen.

import AppKit
@testable import ShiibarGhApp
import ShiibarGhCore
import XCTest

@MainActor
final class GroupMenuTests: XCTestCase {
    static var kept: [AnyObject] = []

    func list() -> SurfaceListModel {
        let socket = FileManager.default.temporaryDirectory.appendingPathComponent("no-daemon-\(UUID().uuidString).sock").path
        let app = AppModel(
            api: SocketDaemonAPI(socketPath: socket), store: UIStateStore(defaults: ScratchDefaults()), opener: NoServices.Opener(),
            notifier: NoServices.Notifier()
        )
        app.handle(.snapshot(accounts: [Account(id: "1001", login: "example-user")], keychain: .known(.ok), dbUnreadable: false))
        let data = app.viewModel("1001")
        let list = data.list(.popover)
        Self.kept += [app, data, list]
        return list
    }

    /// Group by, Then by and Sort by under their section headers, each value
    /// a row the app draws, separators, and `Group Order…` last as a plain
    /// item.
    func testTheItems() {
        let menu = GroupMenuController(list: list())
        let items = menu.menu.items
        let shape = items.map { item -> String in
            if item.isSeparatorItem { return "-" }
            if item.isSectionHeader { return "[" + item.title + "]" }
            return item.view == nil ? item.title : "row"
        }
        XCTAssertEqual(shape, [
            "[Group by]", "row", "row", "row", "row", "row", "-",
            "[Then by]", "row", "row", "row", "row", "row", "-",
            "[Sort by]", "row", "row", "-", "Group Order\u{2026}",
        ])
        XCTAssertEqual(menu.shownRows.map(\.value.title), [
            "None", "Owner", "Repository", "Status", "Involvement", "None", "Owner", "Repository", "Status", "Involvement",
            "Recent activity", "Recently added",
        ])
    }

    /// A choice applies at once and the rows follow: Then by gray under
    /// None, then all but Group by's value; Group by equal to Then by sets
    /// Then by to None. The menu does not close for it (no close is asked).
    func testAChoiceAppliesAtOnce() {
        let list = list()
        let menu = GroupMenuController(list: list)
        var opened: [Bool] = []
        menu.onOpenChange = { opened.append($0) }
        let rows = menu.shownRows
        XCTAssertEqual(rows[5...9].map(\.value.enabled), [false, false, false, false, false], "Then by gray under None")
        XCTAssertTrue(rows[5].value.checked, "✓ on None")
        rows[7].mouseUp(with: NSEvent())
        XCTAssertEqual(list.data.options.thenBy, .none, "a gray row does nothing")
        rows[2].mouseUp(with: NSEvent())
        XCTAssertEqual(list.data.options.groupBy, .repository)
        XCTAssertEqual(rows[5...9].map(\.value.enabled), [true, true, false, true, true])
        XCTAssertEqual(rows[7].enclosingMenuItem?.isEnabled, false, "the item follows")
        rows[8].mouseUp(with: NSEvent())
        XCTAssertEqual(list.data.options.thenBy, .status)
        rows[3].mouseUp(with: NSEvent())
        XCTAssertEqual(list.data.options, ListOptions(groupBy: .status, thenBy: .none), "Group by Then by's value: Then by None")
        rows[11].mouseUp(with: NSEvent())
        XCTAssertEqual(list.data.options.sort, .recentlyAdded)
        XCTAssertEqual(opened, [], "choosing neither opens nor closes the menu")
    }

    /// Assistive apps: a menu item named by its value, valued 1 on the
    /// current one; pressing chooses. No highlight before the user moves.
    func testTheRowsForAssistiveAppsAndTheHighlight() {
        let list = list()
        let menu = GroupMenuController(list: list)
        let row = menu.shownRows[1]
        XCTAssertEqual(row.accessibilityRole(), .menuItem)
        XCTAssertEqual(row.accessibilityLabel(), "Owner")
        XCTAssertEqual(row.accessibilityValue() as? NSNumber, 0)
        XCTAssertEqual(menu.shownRows[0].accessibilityValue() as? NSNumber, 1)
        XCTAssertTrue(row.accessibilityPerformPress())
        XCTAssertEqual(list.data.options.groupBy, .owner)
        XCTAssertEqual(row.accessibilityValue() as? NSNumber, 1)
        menu.menuWillOpen(menu.menu)
        XCTAssertFalse(menu.shownRows.contains(where: \.highlighted), "nothing highlighted at opening")
        menu.menuDidClose(menu.menu)
        XCTAssertFalse(menu.isOpen)
    }

    /// The Group button's on look follows the menu.
    func testTheGroupButtonIsOnWhileTheMenuShows() {
        let view = FilterRowView(frame: NSRect(x: 0, y: 0, width: 460, height: 26))
        let menu = GroupMenuController(list: list())
        view.groupMenu = menu
        view.state = FilterRowState(controls: [.status(.open), .group], filter: ListFilter(), groupBy: .none)
        XCTAssertFalse(view.isOn(.group))
        menu.menuWillOpen(menu.menu)
        XCTAssertTrue(view.isOn(.group))
        menu.menuDidClose(menu.menu)
        XCTAssertFalse(view.isOn(.group))
    }
}
