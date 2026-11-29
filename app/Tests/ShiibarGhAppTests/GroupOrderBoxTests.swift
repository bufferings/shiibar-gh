// Group order in Settings › Accounts (AccountsTab.swift; DESIGN.md,
// "Settings › Accounts", "Group order", "Constants"): the right list's rows
// are as tall as List draws them, the list follows the height it is given
// instead of the number of rows, and the drop line and the row separators
// run from the box's left edge to its right edge. No window is shown.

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
        try laidOut(height: height).table
    }

    func laidOut(height: CGFloat, scale: CGFloat = 2) throws -> (host: NSView, table: NSTableView) {
        let (settings, data) = models()
        let host = NSHostingView(rootView: GroupOrderBox(settings: settings, model: data).frame(width: 500, height: height))
        host.appearance = NSAppearance(named: .aqua)
        let window = ScaledWindow(contentRect: NSRect(x: 0, y: 0, width: 500, height: height), scale: scale)
        window.contentView = host
        Self.kept.append(window)
        for _ in 0..<5 {
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
        return (host, try XCTUnwrap(tables(host).first))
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

    /// AppKit draws the drop line from 3 points left of the table to 11
    /// points short of its right edge, and the row separators from the
    /// table's left edge at the earliest: the list is 11 points wider than
    /// its box, the table starts 3 points in, and the separators are the
    /// list's own, drawn from 3 points left of the table. Both reach the
    /// box's border at the left and the right (DESIGN.md, "Constants",
    /// "Group order"). The border is one pixel wide, half a point on a
    /// Retina display and a whole point on one that is not.
    func testTheDropLineAndTheSeparatorsSpanTheBox() throws {
        var dropLine = true
        for scale in [CGFloat(1), 2] {
            dropLine = try dropLineAndSeparators(scale: scale) && dropLine
        }
        if !dropLine { throw XCTSkip("AppKit has no addDropBetweenFeedbackViewsForRow:") }
    }

    /// False where AppKit has no drop line to add.
    func dropLineAndSeparators(scale: CGFloat) throws -> Bool {
        let (host, table) = try laidOut(height: 400, scale: scale)
        let pixel = 1 / scale
        // The box: right of the 150 point column and inside its 12 point
        // padding; in the host's top-left coordinates.
        let box = CGRect(x: GroupOrderBox.sideWidth + 12, y: 8, width: 500 - GroupOrderBox.sideWidth - 24, height: 400 - 16)
        func topLeft(_ view: NSView) -> CGRect {
            var frame = view.convert(view.bounds, to: host)
            if !host.isFlipped { frame.origin.y = host.bounds.height - frame.maxY }
            return frame
        }
        XCTAssertEqual(topLeft(table).minX, box.minX + 3, accuracy: 0.01, "the table starts 3 points in")

        func render() throws -> NSBitmapImageRep {
            let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: rep)
            XCTAssertEqual(CGFloat(rep.pixelsWide) / host.bounds.width, scale, "drawn at the window's scale")
            return rep
        }
        /// The leftmost and rightmost ink at `y` inside the box's border.
        func ink(_ rep: NSBitmapImageRep, y: CGFloat) -> ClosedRange<CGFloat>? {
            var xs: [Int] = []
            for x in Int((box.minX + pixel) * scale)..<Int((box.maxX - pixel) * scale) {
                guard let c = rep.colorAt(x: x, y: Int(y * scale))?.usingColorSpace(.sRGB) else { continue }
                if c.redComponent * c.alphaComponent + (1 - c.alphaComponent) < 0.97 { xs.append(x) }
            }
            guard let first = xs.first, let last = xs.last else { return nil }
            return CGFloat(first) / scale...CGFloat(last + 1) / scale
        }

        // The separators: under every row but the last, in the row's last
        // pixel, from the border at the left to the border at the right.
        let image = try render()
        let rowTop = topLeft(table).minY
        for row in 0..<table.numberOfRows {
            let line = rowTop + CGFloat(row + 1) * GroupOrderBox.rowHeight - pixel / 2
            if row == table.numberOfRows - 1 {
                XCTAssertNil(ink(image, y: line), "none under the last row at scale \(scale)")
                continue
            }
            let span = try XCTUnwrap(ink(image, y: line), "row \(row) at scale \(scale)")
            XCTAssertEqual(span.lowerBound, box.minX + pixel, accuracy: 0.01, "row \(row): from the left border at scale \(scale)")
            XCTAssertEqual(span.upperBound, box.maxX - pixel, accuracy: 0.01, "row \(row): to the right border at scale \(scale)")
        }

        // The drop line, between the first two rows. The selector is
        // AppKit's private one; the test is skipped where it is gone.
        let drop = NSSelectorFromString("addDropBetweenFeedbackViewsForRow:")
        guard table.responds(to: drop) else { return false }
        let before = Set(table.subviews.map(ObjectIdentifier.init))
        typealias Add = @convention(c) (AnyObject, Selector, Int) -> Void
        unsafeBitCast(table.method(for: drop), to: Add.self)(table, drop, 1)
        let indicator = try XCTUnwrap(table.subviews.first { !before.contains(ObjectIdentifier($0)) })
        let frame = topLeft(indicator)
        XCTAssertEqual(frame.minX, box.minX, accuracy: 0.01, "starts at the box's left edge at scale \(scale)")
        XCTAssertGreaterThanOrEqual(frame.maxX, box.maxX, "reaches the box's right edge at scale \(scale)")
        let line = try XCTUnwrap(ink(try render(), y: frame.midY))
        XCTAssertEqual(line.lowerBound, box.minX + pixel, accuracy: 1, "the circle whole, at the left border at scale \(scale)")
        XCTAssertEqual(line.upperBound, box.maxX - pixel, accuracy: 0.01, "the line to the right border at scale \(scale)")
        return true
    }
}
