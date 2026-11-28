// The Grouping window (GroupingWindow.swift; DESIGN.md, "All", "Grouping
// settings", "Constants"): its lists' rules and keys, its window (its size,
// its buttons, a child window of a window surface, in front of it), and how
// it closes. Windows are never shown on screen.

import AppKit
@testable import ShiibarGhApp
import ShiibarGhCore
import SwiftUI
import XCTest

@MainActor
final class GroupingWindowTests: XCTestCase {
    static var kept: [AnyObject] = []

    func list() -> SurfaceListModel {
        let socket = FileManager.default.temporaryDirectory.appendingPathComponent("no-daemon-\(UUID().uuidString).sock").path
        let app = AppModel(
            api: SocketDaemonAPI(socketPath: socket), store: UIStateStore(defaults: ScratchDefaults()), opener: NoServices.Opener(),
            notifier: NoServices.Notifier()
        )
        app.handle(.snapshot(accounts: [Account(id: "1001", login: "example-user")], keychain: .known(.ok), dbUnreadable: false))
        let data = app.viewModel("1001")
        let list = data.list(.window)
        Self.kept += [app, data, list]
        return list
    }

    /// Every value, ✓ on the current one; Then by's row of Group by gray;
    /// the whole Then by column gray with ✓ on None while Group by is None.
    func testTheGroupTabsRows() {
        let none = ListOptions()
        XCTAssertEqual(GroupingRules.groupBy(none).map(\.title), ["None", "Owner", "Repository", "Status", "Involvement"])
        XCTAssertEqual(GroupingRules.groupBy(none).map(\.checked), [true, false, false, false, false])
        XCTAssertEqual(GroupingRules.thenBy(none).map(\.enabled), [false, false, false, false, false], "all gray under None")
        XCTAssertEqual(GroupingRules.thenBy(none).map(\.checked), [true, false, false, false, false], "✓ on None")
        let repository = ListOptions(groupBy: .repository, thenBy: .status)
        XCTAssertEqual(GroupingRules.thenBy(repository).map(\.enabled), [true, true, false, true, true], "Repository gray")
        XCTAssertEqual(GroupingRules.thenBy(repository).map(\.checked), [false, false, false, true, false])
        XCTAssertEqual(GroupingRules.sortBy(repository).map(\.title), ["Recent activity", "Recently added"])
        XCTAssertEqual(GroupingRules.sortBy(ListOptions(sort: .recentlyAdded)).map(\.checked), [false, true])
        XCTAssertEqual(GroupingState(groupBy: .none).orderOf, .owner, "None opens the Order tab on Owner")
        XCTAssertEqual(GroupingState(groupBy: .status).orderOf, .status)
        XCTAssertEqual(GroupingState(groupBy: .status).tab, .group, "the Group tab on every opening")
        XCTAssertEqual(GroupingState.ordered, [.owner, .repository, .status, .involvement])
        XCTAssertEqual(GroupingTab.allCases.map(\.rawValue), ["Group", "Order"])
    }

    /// A list takes the keyboard focus; ↑↓ picks the next row that can be
    /// picked, skipping gray ones; a click on a gray row does nothing.
    func testTheListsKeysAndClicks() {
        let view = ChoiceListView(frame: NSRect(x: 0, y: 0, width: 180, height: 122))
        var picked: [Int] = []
        view.pick = { index in
            picked.append(index)
            view.rows = view.rows.enumerated().map { GroupingRules.Row(title: $1.title, checked: $0 == index, enabled: $1.enabled) }
        }
        view.rows = GroupingRules.thenBy(ListOptions(groupBy: .owner, thenBy: .none))
        XCTAssertTrue(view.acceptsFirstResponder)
        XCTAssertTrue(view.canBecomeKeyView)
        view.step(up: false)
        XCTAssertEqual(picked, [2], "Owner skipped")
        view.step(up: true)
        XCTAssertEqual(picked, [2, 0])
        view.step(up: true)
        XCTAssertEqual(picked, [2, 0], "the top: nothing")
        let window = NSWindow(contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: true)
        window.contentView = view
        let gray = view.rowFrame(1)
        let down = NSEvent.mouseEvent(
            with: .leftMouseDown, location: view.convert(CGPoint(x: gray.midX, y: gray.midY), to: nil), modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
        )!
        view.mouseDown(with: down)
        XCTAssertEqual(picked, [2, 0], "a gray row is not picked")
        XCTAssertTrue(window.firstResponder === view, "a click gives it the focus")
    }

    /// The window: the title, 600 points of content, only the close button
    /// enabled; over a window surface its child window and in front of it;
    /// `Done`, Esc, ⏎ and ⌘W close it (the surface's `showsGrouping` off).
    func testTheWindowOverAWindowSurface() throws {
        let list = list()
        list.openTab(.all)
        let surface = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 460, height: 620), styleMask: SurfaceController.windowStyle, backing: .buffered, defer: true)
        surface.level = .floating
        list.openGrouping()
        XCTAssertTrue(list.showsGrouping)
        let controller = GroupingWindowController(list: list, over: surface, appearance: nil)
        Self.kept += [controller, surface]
        let panel = controller.panel
        XCTAssertEqual(panel.title, "Grouping")
        XCTAssertEqual(panel.standardWindowButton(.miniaturizeButton)?.isEnabled, false)
        XCTAssertEqual(panel.standardWindowButton(.zoomButton)?.isEnabled, false)
        XCTAssertNotNil(panel.standardWindowButton(.closeButton))
        XCTAssertFalse(panel.styleMask.contains(.resizable), "its size is not the user's")
        XCTAssertEqual(GroupingWindowController.level(over: surface), .floating, "a pinned window's level; a child stays above it")
        let popoverLike = NSWindow(contentRect: .zero, styleMask: [.borderless], backing: .buffered, defer: true)
        popoverLike.level = .popUpMenu
        XCTAssertGreaterThan(GroupingWindowController.level(over: popoverLike).rawValue, NSWindow.Level.popUpMenu.rawValue, "above a popover")
        controller.show(filterRowBottom: 600)
        XCTAssertEqual(panel.contentRect(forFrameRect: panel.frame).width, 600, accuracy: 0.5)
        XCTAssertEqual(panel.frame.maxY, 600, accuracy: 0.5, "its top at the Filter row's bottom")
        XCTAssertEqual(panel.frame.midX, surface.frame.midX, accuracy: 0.5, "centered over the surface")
        XCTAssertTrue(panel.parent === surface, "the window's child: it moves with it")
        XCTAssertNil(NSApp.modalWindow, "not modal to the app")
        panel.cancelOperation(nil)
        XCTAssertFalse(list.showsGrouping, "Esc")
        list.openGrouping()
        panel.keyDown(with: NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: panel.windowNumber, context: nil,
            characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: KeyPress.returnKey
        )!)
        XCTAssertFalse(list.showsGrouping, "⏎ (Done)")
        list.openGrouping()
        XCTAssertTrue(panel.performKeyEquivalent(with: NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [.command], timestamp: 0, windowNumber: panel.windowNumber, context: nil,
            characters: "w", charactersIgnoringModifiers: "w", isARepeat: false, keyCode: 13
        )!))
        XCTAssertFalse(list.showsGrouping, "⌘W")
        controller.close()
        XCTAssertNil(panel.parent)
        XCTAssertFalse(panel.isVisible)
    }

    /// The Order tab keeps to 320 points, its list scrolling beyond.
    func testTheOrderTabKeepsTo320Points() throws {
        let list = list()
        let owners = (0..<30).map { Owner(id: "o\($0)", name: "owner-\($0)", kind: .org, enabled: true, prCount: 0) }
        list.data.app.handle(.snapshot(accounts: [Account(id: "1001", login: "example-user", owners: owners)], keychain: .known(.ok), dbUnreadable: false))
        let state = GroupingState(groupBy: .owner)
        state.tab = .order
        let host = NSHostingView(rootView: GroupingView(model: list.data, state: state, done: {}))
        XCTAssertGreaterThan(host.fittingSize.height, 200, "a long list")
        XCTAssertLessThanOrEqual(host.fittingSize.height, 320 + 70, "the tab (320 at most) and the toolbar: \(host.fittingSize.height)")
        state.tab = .group
        let group = NSHostingView(rootView: GroupingView(model: list.data, state: state, done: {}))
        XCTAssertEqual(group.fittingSize.width, 600, accuracy: 0.5)
        XCTAssertGreaterThan(group.fittingSize.height, 150)
    }
}
