// Group order in Settings › Accounts (AccountsTab.swift; DESIGN.md,
// "Settings › Accounts", "Group order", "Constants"): the right list's rows
// are as tall as List draws them, and the list follows the height it is
// given instead of the number of rows. No window is shown.

import AppKit
@testable import ShiibarGhApp
import ShiibarGhCore
import SwiftUI
import XCTest

@MainActor
final class GroupOrderBoxTests: XCTestCase {
    static var kept: [AnyObject] = []

    func models() -> (SettingsModel, AccountViewModel) {
        let socket = FileManager.default.temporaryDirectory.appendingPathComponent("no-daemon-\(UUID().uuidString).sock").path
        let app = AppModel(
            api: SocketDaemonAPI(socketPath: socket), store: UIStateStore(defaults: ScratchDefaults()), opener: NoServices.Opener(),
            notifier: NoServices.Notifier()
        )
        app.handle(.snapshot(accounts: [Account(id: "1001", login: "example-user")], keychain: .known(.ok), dbUnreadable: false))
        let settings = SettingsModel(app: app, launch: nil)
        settings.show(.groupOrder("1001"))
        settings.pickGroupOrder(.status)
        let data = app.viewModel("1001")
        Self.kept += [app, settings, data]
        return (settings, data)
    }

    func tables(_ view: NSView) -> [NSTableView] {
        ((view as? NSTableView).map { [$0] } ?? []) + view.subviews.flatMap(tables)
    }

    /// The box laid out at `height`: the table of the right list.
    func table(height: CGFloat) throws -> NSTableView {
        let (settings, data) = models()
        let host = NSHostingView(rootView: GroupOrderBox(settings: settings, model: data).frame(width: 500, height: height))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 500, height: height), styleMask: [.borderless], backing: .buffered, defer: true)
        window.contentView = host
        Self.kept.append(window)
        for _ in 0..<5 {
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
        return try XCTUnwrap(tables(host).first)
    }

    /// Status has four groups; each row is drawn 28 points tall (the
    /// content's 20 and List's 4 above and below), the value in Constants.
    func testTheRowsAreAsTallAsListDrawsThem() throws {
        let table = try table(height: 400)
        XCTAssertEqual(table.numberOfRows, 4)
        for row in 0..<table.numberOfRows {
            XCTAssertEqual(table.rect(ofRow: row).height, GroupOrderBox.rowHeight, "row \(row)")
        }
        XCTAssertEqual(GroupOrderBox.rowHeight, 28)
        XCTAssertEqual(GroupOrderBox.leastListHeight, 8 * 28 + 2)
    }

    /// The list reaches the bottom of the box whatever the number of rows,
    /// grows with the height, and is never shorter than eight rows.
    func testTheListFollowsTheHeight() throws {
        func listHeight(_ height: CGFloat) throws -> CGFloat {
            let table = try table(height: height)
            return try XCTUnwrap(table.enclosingScrollView).frame.height
        }
        let short = try listHeight(300)
        let tall = try listHeight(500)
        XCTAssertEqual(tall - short, 200, accuracy: 1, "follows the height")
        XCTAssertEqual(tall, 500 - 16, accuracy: 2, "to the bottom, inside the 8 point padding")
        XCTAssertGreaterThanOrEqual(try listHeight(100), GroupOrderBox.leastListHeight - 2, "eight rows at least")
    }
}
