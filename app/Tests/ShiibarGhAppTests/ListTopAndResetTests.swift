// The list's first line, revealing a card, the room under the Filter row,
// and the `Reset` button of an empty list whose every status is off
// (DESIGN.md, "Filter", "First run, failure and empty"). No daemon: the
// cards are handed to the account's model.

import AppKit
@testable import ShiibarGhApp
@testable import ShiibarGhCore
import XCTest

@MainActor
final class ListTopAndResetTests: XCTestCase {
    static var kept: [AnyObject] = []

    func list(_ cards: [Card]) -> SurfaceListModel {
        let socket = FileManager.default.temporaryDirectory.appendingPathComponent("no-daemon-\(UUID().uuidString).sock").path
        let app = AppModel(
            api: SocketDaemonAPI(socketPath: socket), store: UIStateStore(defaults: ScratchDefaults()), opener: NoServices.Opener(),
            notifier: NoServices.Notifier()
        )
        app.handle(.snapshot(accounts: [Account(id: "1001", login: "example-user")], keychain: .known(.ok), dbUnreadable: false))
        let data = app.viewModel("1001")
        data.arrived(cards, number: 1)
        let list = data.list(.popover)
        Self.kept += [app, data, list]
        return list
    }

    let open = Card(id: "A", pr: "example-org/api#1", account: "1001", title: "Alpha", authoredByMe: false)
    let dismissed = Card(id: "D", pr: "example-org/api#2", account: "1001", title: "Delta", authoredByMe: false, dismissedAt: 1)

    func turnEveryStatusOff(_ list: SurfaceListModel) {
        for status in PRStatus.allCases { list.toggleStatus(status) }
    }

    /// A tab's list starts with its first line, a heading without a gap
    /// above; the Dismissed list starts with its band.
    func testTheFirstLine() {
        let list = list([open, dismissed])
        list.openTab(.all)
        list.data.setGroupBy(.repository)
        let grouped = ListContent(list: list).entries
        if case .heading(let heading) = grouped.first {
            XCTAssertEqual(heading.gap, 0, "the 6 points under the Filter row are the room above it")
        } else {
            XCTFail("a heading first: \(grouped.map(\.id))")
        }
        list.openDismissedList()
        if case .heading = ListContent(list: list).entries.first {} else {
            XCTFail("the Dismissed list's band first")
        }
    }

    /// Every status off: `Nothing matches` with `Reset` in a tab and in a
    /// Dismissed list with cards; a Dismissed list without any says `No
    /// dismissed pull requests`, without `Reset`.
    func testTheResetOfAnEmptyList() {
        let list = list([open, dismissed])
        list.openTab(.all)
        turnEveryStatusOff(list)
        XCTAssertEqual(ListContent(list: list).entries.first, .message(EmptyState.nothingMatches, reset: true))
        list.openDismissedList()
        turnEveryStatusOff(list)
        XCTAssertEqual(ListContent(list: list).entries.first, .message(EmptyState.nothingMatches, reset: true))
        let none = self.list([open])
        none.openDismissedList()
        turnEveryStatusOff(none)
        XCTAssertEqual(ListContent(list: none).entries.first, .message(EmptyState.dismissed, reset: false))
        XCTAssertFalse(none.offersFilterReset)
    }

    /// `Reset` centered under the text, 8k below it; pressing it (the mouse
    /// going up over it, or an assistive app) acts.
    func testTheResetButton() {
        for k: CGFloat in [0.75, 1, 1.5] {
            let height = LineLayout.message(EmptyState.nothingMatches, reset: true, width: 460, k: k)
            XCTAssertGreaterThan(height, LineLayout.message(EmptyState.nothingMatches, reset: false, width: 460, k: k))
            let view = MessageLineView(frame: NSRect(x: 0, y: 0, width: 460, height: height))
            view.k = k
            view.text = EmptyState.nothingMatches
            var pressed = 0
            view.reset = { pressed += 1 }
            let frame = try! XCTUnwrap(view.resetFrame)
            XCTAssertEqual(frame.midX, 230, accuracy: 1, "k \(k): centered")
            XCTAssertLessThanOrEqual(frame.maxY, height, "k \(k): inside the line")
            let button = try! XCTUnwrap(view.subviews.compactMap { $0 as? TextLinkButton }.first)
            XCTAssertEqual(button.frame, frame)
            XCTAssertEqual(button.accessibilityRole(), .button)
            XCTAssertEqual(button.accessibilityLabel(), "Reset")
            XCTAssertFalse(button.acceptsFirstResponder)
            XCTAssertTrue(button.accessibilityPerformPress())
            XCTAssertEqual(pressed, 1)
            view.reset = nil
            XCTAssertTrue(view.subviews.isEmpty, "no button without Reset")
        }
    }

    /// The Filter row's room under it: 6k in every list, 4k under the line
    /// of hidden unread pull requests.
    func testTheRoomUnderTheFilterRow() {
        let row = FilterRowState(controls: [], filter: ListFilter(), groupBy: .none)
        let notice = FilterRowState(controls: [], filter: ListFilter(), groupBy: .none, hidden: HiddenUnread(hiders: ["Merged"]))
        for k: CGFloat in [0.75, 1, 1.5] {
            XCTAssertEqual(row.bottom(k: k), 6 * k, accuracy: 0.001)
            XCTAssertEqual(notice.bottom(k: k), 4 * k, accuracy: 0.001)
        }
    }

    /// The line over the list's top edge shows only while the list is
    /// scrolled, and is one whole point high.
    func testTheLineOverTheScrolledList() {
        let line = ScrollEdgeLine(frame: .zero)
        XCTAssertTrue(line.isHidden)
        line.offset = 0.5
        XCTAssertFalse(line.isHidden)
        line.offset = 0
        XCTAssertTrue(line.isHidden)
        XCTAssertEqual(ScrollEdgeLine.height, 1)
        XCTAssertNil(line.hitTest(.zero))
    }

    /// Revealing a card shows its own height, not the 8 points under it;
    /// a card taller than the list shows the item alone.
    func testTheRevealTarget() {
        let row = CGRect(x: 0, y: 100, width: 460, height: 108)
        let card = ListTableController.revealTarget(row: row, isCard: true, visibleHeight: 400) { XCTFail("not asked"); return nil }
        XCTAssertEqual(card, CGRect(x: 0, y: 100, width: 460, height: 100))
        let line = ListTableController.revealTarget(row: row, isCard: false, visibleHeight: 400) { nil }
        XCTAssertEqual(line, row)
        let item = CGRect(x: 0, y: 150, width: 460, height: 20)
        XCTAssertEqual(ListTableController.revealTarget(row: row, isCard: true, visibleHeight: 50) { item }, item)
    }
}
