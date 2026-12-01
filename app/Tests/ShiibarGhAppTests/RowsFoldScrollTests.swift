// `+ N more` and `Show less` in a card never scroll the list (DESIGN.md,
// "Row body", "Selection and keys"): the card's top stays and only its
// bottom moves; the selection handed on does not scroll to it either; no row
// view shows away from its row while the heights animate. A real list in an
// offscreen window; no daemon (the socket path names nothing).

import AppKit
@testable import ShiibarGhApp
@testable import ShiibarGhCore
import XCTest

@MainActor
final class RowsFoldScrollTests: XCTestCase {
    static var kept: [AnyObject] = []

    final class NoImages: ImageLoading, @unchecked Sendable {
        func load(_ url: URL) async throws -> Data { throw URLError(.fileDoesNotExist) }
    }

    func spin(_ seconds: TimeInterval) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }

    /// Five cards of ten rows each in Review's Inbox, `expanded` with its
    /// rows expanded, shown in a list 600 points high.
    func makeList(expanded: String = "C2") -> (SurfaceListModel, ListTableController, NSWindow) {
        let socket = FileManager.default.temporaryDirectory.appendingPathComponent("no-daemon-\(UUID().uuidString).sock").path
        let app = AppModel(
            api: SocketDaemonAPI(socketPath: socket), store: UIStateStore(defaults: ScratchDefaults()), opener: NoServices.Opener(),
            notifier: NoServices.Notifier()
        )
        app.handle(.snapshot(accounts: [Account(id: "1001", login: "example-user")], keychain: .known(.ok), dbUnreadable: false))
        let data = app.viewModel("1001")
        let cards = (0..<5).map { c in
            Card(
                id: "C\(c)", pr: "example-org/api#\(c + 1)", account: "1001", title: "Change \(c)", authoredByMe: false,
                awaitingReview: true, updatedAt: Int64(100 - c),
                rows: (0..<10).map { r in
                    Row(id: "C\(c)-\(r)", pr: "example-org/api#\(c + 1)", account: "1001", kind: .comment, text: "Comment \(r)",
                        actor: "example-reviewer", occurredAt: Int64(1000 - r), unread: false)
                },
                placement: Placement(tab: .review, section: .inbox, position: c)
            )
        }
        data.arrived(cards, number: 1)
        data.setRowsExpanded(expanded, true)
        let list = data.list(.popover)
        list.openTab(.review)
        let context = CardContext.of(list, avatars: AvatarStore(loader: NoImages()))
        let controller = ListTableController(content: context.content)
        let window = NSWindow(contentRect: NSRect(x: -4000, y: 0, width: 460, height: 600), styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = controller.scrollView
        controller.scrollView.frame = window.contentView!.bounds
        Self.kept += [app, data, list, controller, window]
        controller.update(now: 2000, k: 1)
        spin(0.3)
        return (list, controller, window)
    }

    func cardView(_ controller: ListTableController, _ id: String) -> CardLineView? {
        controller.cardViews.first { $0.line?.card.id == id }
    }

    /// The top edge of a card's footer in the window (points up from the
    /// window's bottom edge).
    func footTop(_ controller: ListTableController, _ item: SelectionItem) -> CGFloat? {
        guard let id = item.owningCard, let view = cardView(controller, id), let line = view.line else { return nil }
        let geometry = LineLayout.card(line, width: view.bounds.width + 24, k: 1, now: 2000)
        guard let foot = geometry.feet.first(where: { $0.item == item }) else { return nil }
        return view.convert(foot.frame, to: nil).maxY
    }

    func cardTop(_ controller: ListTableController, _ id: String) -> CGFloat? {
        cardView(controller, id).map { $0.convert($0.bounds, to: nil).maxY }
    }

    func scroll(_ controller: ListTableController, to y: CGFloat) {
        let clip = controller.scrollView.contentView
        clip.scroll(to: NSPoint(x: 0, y: y))
        controller.scrollView.reflectScrolledClipView(clip)
        spin(0.2)
    }

    /// The row rectangles of the table, by line.
    func rowRects(_ controller: ListTableController) -> [CGRect] {
        (0..<controller.table.numberOfRows).map { controller.table.rect(ofRow: $0) }
    }

    /// Runs `press` and watches the list for 0.5 seconds: the scroll
    /// positions shown, and each row view shown outside the span of its
    /// row's place before and after the change.
    func watch(_ controller: ListTableController, _ press: () -> Void) -> (strays: [String], scrolls: Set<CGFloat>) {
        let clip = controller.scrollView.contentView
        let before = rowRects(controller)
        press()
        // The change applied now (as before the run loop next sleeps).
        _ = controller.offsetForMeasurement(ofLine: "end")
        let after = rowRects(controller)
        var strays: [String] = []
        var scrolls: Set<CGFloat> = []
        let start = Date()
        while Date().timeIntervalSince(start) < 0.5 {
            spin(0.01)
            scrolls.insert((clip.layer?.presentation()?.bounds.minY ?? clip.bounds.minY).rounded())
            for index in 0..<min(before.count, after.count) {
                guard let view = controller.table.rowView(atRow: index, makeIfNecessary: false),
                      let shown = view.layer?.presentation()?.frame ?? view.layer?.frame else { continue }
                let span = before[index].union(after[index]).insetBy(dx: 0, dy: -1)
                if shown.minY < span.minY || shown.maxY > span.maxY {
                    strays.append(String(format: "row %d shown at y %.1f–%.1f, its span %.1f–%.1f", index, shown.minY, shown.maxY, span.minY, span.maxY))
                }
            }
        }
        return (strays, scrolls)
    }

    /// `Show less` with the card's top 170 points above the list: nothing
    /// scrolls, the card's top stays and its bottom rises (the collapsed
    /// card may leave the view upward), `+ N more` takes the selection, and
    /// no row view is shown outside its row's old and new place while it
    /// moves.
    func testShowLessKeepsTheCardTopAndDoesNotScroll() throws {
        let (list, controller, window) = makeList()
        let row = try XCTUnwrap(controller.offsetForMeasurement(ofLine: "card:C2"))
        let clip = controller.scrollView.contentView
        scroll(controller, to: clip.bounds.minY + row + 170)
        XCTAssertEqual(try XCTUnwrap(controller.offsetForMeasurement(ofLine: "card:C2")), -170, accuracy: 0.5)
        let pressed = try XCTUnwrap(footTop(controller, .lessRows(card: "C2")), "Show less in view")
        XCTAssertGreaterThan(pressed, 0)
        let top = try XCTUnwrap(cardTop(controller, "C2"))
        let bottom = try XCTUnwrap(cardView(controller, "C2").map { $0.convert($0.bounds, to: nil).minY })
        let scrollBefore = clip.bounds.minY
        // A click on `Show less`: it is selected, then pressed.
        let watched = watch(controller) {
            list.select(.lessRows(card: "C2"))
            list.perform(.collapseRows(card: "C2"))
        }
        spin(0.3)
        XCTAssertEqual(list.selection, .moreRows(card: "C2"), "+ N more takes the selection")
        XCTAssertEqual(clip.bounds.minY, scrollBefore, accuracy: 0.01, "no scroll")
        XCTAssertEqual(watched.scrolls, [scrollBefore.rounded()], "no scroll during the animation")
        XCTAssertEqual(try XCTUnwrap(controller.offsetForMeasurement(ofLine: "card:C2")), -170, accuracy: 0.5, "the card's top stays")
        XCTAssertEqual(try XCTUnwrap(cardTop(controller, "C2")), top, accuracy: 0.5, "the card's top stays")
        let view = try XCTUnwrap(cardView(controller, "C2"))
        XCTAssertGreaterThan(view.convert(view.bounds, to: nil).minY, bottom + 1, "the bottom rises")
        let replacement = try XCTUnwrap(footTop(controller, .moreRows(card: "C2")))
        XCTAssertGreaterThan(replacement, pressed + 1, "+ N more ends above where Show less was")
        XCTAssertEqual(watched.strays, [], "no row view away from its row")
        XCTAssertEqual(controller.consistencyProblems(), [])
        _ = window
    }

    /// `+ N more`: the card grows downward; nothing scrolls, though the
    /// heading that takes the selection is above the list.
    func testMoreRowsDoesNotScroll() throws {
        let (list, controller, _) = makeList()
        list.data.setRowsExpanded("C2", false)
        spin(0.3)
        let clip = controller.scrollView.contentView
        let row = try XCTUnwrap(controller.offsetForMeasurement(ofLine: "card:C2"))
        scroll(controller, to: clip.bounds.minY + row + 60)
        let pressed = try XCTUnwrap(footTop(controller, .moreRows(card: "C2")))
        let top = try XCTUnwrap(cardTop(controller, "C2"))
        let scrollBefore = clip.bounds.minY
        let watched = watch(controller) {
            list.select(.moreRows(card: "C2"))
            list.perform(.expandRows(card: "C2"))
        }
        spin(0.3)
        XCTAssertEqual(watched.strays, [], "no row view away from its row")
        XCTAssertEqual(list.selection, .header(card: "C2"))
        XCTAssertEqual(clip.bounds.minY, scrollBefore, accuracy: 0.01, "no scroll to the heading")
        XCTAssertEqual(watched.scrolls, [scrollBefore.rounded()], "no scroll during the animation")
        XCTAssertEqual(try XCTUnwrap(cardTop(controller, "C2")), top, accuracy: 0.5, "the card's top stays")
        // The fourth row is where "+ N more" was.
        let geometry = try XCTUnwrap(cardView(controller, "C2").flatMap { view in
            view.line.map { LineLayout.card($0, width: view.bounds.width + 24, k: 1, now: 2000) }
        })
        let fourth = try XCTUnwrap(cardView(controller, "C2")).convert(geometry.rows[3].frame, to: nil).maxY
        XCTAssertEqual(fourth, pressed, accuracy: 1)
        XCTAssertEqual(controller.consistencyProblems(), [])
    }

    /// A click on `+ N more` or `Show less` in a card acts and keeps the
    /// selection where it was (DESIGN.md, "Selection and keys").
    func testAClickOnACardsFooterKeepsTheSelection() throws {
        let (list, controller, window) = makeList()
        list.data.setRowsExpanded("C2", false)
        spin(0.3)
        list.select(.header(card: "C1"))
        func click(_ item: SelectionItem) throws {
            let view = try XCTUnwrap(cardView(controller, "C0"))
            let line = try XCTUnwrap(view.line)
            let geometry = LineLayout.card(line, width: view.bounds.width + 24, k: 1, now: 2000)
            let foot = try XCTUnwrap(geometry.feet.first { $0.item == item }, "\(item) shown")
            let rect = view.convert(foot.frame, to: nil)
            let event = try XCTUnwrap(NSEvent.mouseEvent(
                with: .leftMouseDown, location: CGPoint(x: rect.midX, y: rect.midY), modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
            ))
            view.mouseDown(with: event)
            spin(0.3)
        }
        try click(.moreRows(card: "C0"))
        XCTAssertTrue(list.data.expandedRows.contains("C0"), "+ N more acts")
        XCTAssertEqual(list.selection, .header(card: "C1"), "the selection stays")
        try click(.lessRows(card: "C0"))
        XCTAssertFalse(list.data.expandedRows.contains("C0"), "Show less acts")
        XCTAssertEqual(list.selection, .header(card: "C1"), "the selection stays")
    }

    /// The first click in a window that is not key only brings the window
    /// forward: the table does not take it as a press on the list's empty
    /// part.
    func testTheTableDoesNotTakeTheFirstClick() {
        XCTAssertFalse(ListTableView().acceptsFirstMouse(for: nil))
    }
}
