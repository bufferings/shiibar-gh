// The cards' open and closed state, ← and →, the Dismissed list's Restore
// and Remove from Dismissed of several cards, Mark all as read, the Group
// menu's rules and Group by's one-time change to None (DESIGN.md, "Card",
// "Opening and closing a card", "Compact", "Keyboard", "Dismissed list",
// "Remove from Dismissed", "All", "Group menu", "Updating from 0.10"),
// without a screen and against a fake daemon.

import Foundation
@testable import ShiibarGhCore
import XCTest

@MainActor
final class CardOpenTests: XCTestCase {
    var defaults: UserDefaults!
    var suite = ""
    var api: FakeAPI!
    var model: AppModel!

    override func setUp() async throws {
        (defaults, suite) = testDefaults()
        api = FakeAPI()
        model = AppModel(
            api: api, store: UIStateStore(defaults: defaults), opener: FakeOpener(), notifier: FakeNotifier(), copier: FakeCopier(),
            failureDuration: 0.8, clock: { T0 }
        )
        model.handle(.snapshot(accounts: [sampleAccount()], keychain: .known(.ok), dbUnreadable: false))
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suite)
    }

    func loaded(_ tab: ListTab, cards: [Card] = sampleCards(), surface: Surface = .popover) async -> SurfaceListModel {
        api.cards = cards
        let data = model.viewModel("1000001")
        data.reload()
        await settle()
        let list = data.list(surface)
        list.openTab(tab)
        return list
    }

    func items(_ list: SurfaceListModel, _ card: String) -> [SelectionItem] {
        list.items.filter { $0.owningCard == card }
    }

    // MARK: Open and closed

    /// The toggle closes and opens one card; a closed card shows its
    /// heading only; Detailed keeps only the closed ones, Compact only the
    /// open ones; switching the mode forgets them all.
    func testTheToggleAndTheMemory() async {
        let list = await loaded(.review)
        let data = list.data
        let t1 = data.cards.first { $0.id == "T1" }!
        XCTAssertTrue(list.isOpen(t1), "Detailed: open")
        XCTAssertGreaterThan(items(list, "T1").count, 1, "its rows are items")
        list.perform(.toggleOpen(card: "T1"))
        XCTAssertFalse(list.isOpen(t1))
        XCTAssertEqual(items(list, "T1"), [.header(card: "T1")], "closed: the heading only")
        XCTAssertEqual(data.cardToggles, ["T1"], "Detailed keeps the closed card")
        XCTAssertEqual(UIStateStore(defaults: defaults).cardToggles(account: "1000001"), ["T1"], "saved")
        list.perform(.toggleOpen(card: "T1"))
        XCTAssertTrue(list.isOpen(t1))
        XCTAssertEqual(data.cardToggles, [], "back to the mode: forgotten")
        list.toggleCompact()
        XCTAssertFalse(list.isOpen(t1), "Compact: closed")
        list.perform(.toggleOpen(card: "T1"))
        XCTAssertTrue(list.isOpen(t1))
        XCTAssertEqual(data.cardToggles, ["T1"], "Compact keeps the open card")
        list.toggleCompact()
        XCTAssertEqual(data.cardToggles, [], "a mode switch forgets every card")
        XCTAssertTrue(list.isOpen(t1))
        // Shared by the popover and the window, and the tabs.
        list.perform(.toggleOpen(card: "T1"))
        let window = data.list(.window)
        window.openTab(.all)
        XCTAssertFalse(window.isOpen(t1))
    }

    /// A card without rows has no state: `No activity`, no toggle, ← and →
    /// do nothing.
    func testACardWithoutRowsHasNoState() async {
        let list = await loaded(.review)
        let t2 = list.data.cards.first { $0.id == "T2" }!
        XCTAssertFalse(list.isOpen(t2), "no rows: not open")
        list.perform(.toggleOpen(card: "T2"))
        XCTAssertEqual(list.data.cardToggles, [])
        list.select(.header(card: "T2"))
        list.press(.showActivity)
        list.press(.hideActivity)
        XCTAssertEqual(list.data.cardToggles, [])
        XCTAssertEqual(CardOpenState.noActivity, "No activity")
        XCTAssertEqual(CardOpenState.hideActivity, "Hide activity")
        XCTAssertEqual(CardOpenState.showActivity, "Show activity")
    }

    /// ← closes: from the heading, or from a row (the heading takes the
    /// selection); → opens from the heading only; several cards: all of
    /// them; a section heading does nothing; rows stay unread.
    func testLeftAndRight() async {
        let list = await loaded(.review)
        let t1 = { list.data.cards.first { $0.id == "T1" }! }
        list.select(.row(id: "B", card: "T1"))
        list.press(.hideActivity)
        XCTAssertFalse(list.isOpen(t1()))
        XCTAssertEqual(list.selection, .header(card: "T1"), "the row's card closes, its heading selected")
        list.press(.hideActivity)
        XCTAssertFalse(list.isOpen(t1()), "already closed: nothing")
        list.press(.showActivity)
        XCTAssertTrue(list.isOpen(t1()))
        list.select(.row(id: "B", card: "T1"))
        list.press(.showActivity)
        XCTAssertTrue(list.isOpen(t1()), "open with a row selected: nothing")
        list.select(.section("review|inbox"))
        list.press(.hideActivity)
        XCTAssertEqual(list.data.cardToggles, [], "a section heading: nothing")
        // Several: R1 and T1 close and open together.
        list.select(.header(card: "R1"))
        list.click(card: "T1", extent: .toggle)
        list.press(.hideActivity)
        XCTAssertEqual(list.data.cardToggles, ["R1", "T1"])
        list.press(.showActivity)
        XCTAssertEqual(list.data.cardToggles, [])
        XCTAssertTrue(list.hints.contains(KeyHint("\u{2190}\u{2192}", "Hide/Show activity")))
        XCTAssertTrue(t1().rows.contains { $0.id == "D" && $0.unread }, "nothing is read")
        // The Dismissed list: nothing.
        list.openDismissedList()
        list.select(.header(card: "X1"))
        list.press(.hideActivity)
        XCTAssertEqual(list.data.cardToggles, [])
    }

    /// The memory follows the card: gone from the list (Remove from Dismissed,
    /// the m days, an owner or account removed), it goes; dismissed, it stays.
    func testTheMemoryGoesWithTheCard() async {
        let list = await loaded(.review)
        list.perform(.toggleOpen(card: "T1"))
        list.perform(.toggleOpen(card: "R1"))
        var dismissed = sampleCards()
        if let index = dismissed.firstIndex(where: { $0.id == "T1" }) {
            dismissed[index].dismissedAt = T0
            dismissed[index].dismissExpiresAt = T0 + 86_400
        }
        api.cards = dismissed
        list.data.reload()
        await settle()
        XCTAssertEqual(list.data.cardToggles, ["R1", "T1"], "dismissed: kept")
        api.cards = dismissed.filter { $0.id != "T1" }
        list.data.reload()
        await settle()
        XCTAssertEqual(list.data.cardToggles, ["R1"], "gone: forgotten")
        XCTAssertEqual(UIStateStore(defaults: defaults).cardToggles(account: "1000001"), ["R1"])
    }

    /// A card the daemon keeps but does not list (`hidden`: a disabled
    /// owner's PR, an unreadable PR) keeps its open or closed state, its
    /// `+ N more` and its row bodies; they go only once the PR is in
    /// neither `cards` nor `hidden`.
    func testTheMemoriesStayWhileTheCardIsHidden() async {
        let list = await loaded(.review)
        let data = list.data
        list.perform(.toggleOpen(card: "T1"))
        data.setRowsExpanded("T1", true)
        data.setBodyExpanded("A", true)
        let store = UIStateStore(defaults: defaults)
        func check(_ toggles: Set<String>, _ rows: Set<String>, _ bodies: Set<String>, _ message: String) {
            XCTAssertEqual(data.cardToggles, toggles, message)
            XCTAssertEqual(data.expandedRows, rows, message)
            XCTAssertEqual(data.expandedBodies, bodies, message)
            XCTAssertEqual(store.cardToggles(account: "1000001"), toggles, message)
            XCTAssertEqual(store.expandedRows(account: "1000001"), rows, message)
            XCTAssertEqual(store.expandedBodies(account: "1000001"), bodies, message)
        }
        check(["T1"], ["T1"], ["A"], "set")
        // The owner disabled, or the PR unreadable: not listed, in `hidden`.
        api.cards = sampleCards().filter { $0.id != "T1" }
        api.hidden = [HiddenCard(id: "T1", rowIds: ["A", "B", "C", "D", "E"])]
        data.reload()
        await settle()
        check(["T1"], ["T1"], ["A"], "hidden: kept")
        // Listed again: the same state.
        api.cards = sampleCards()
        api.hidden = []
        data.reload()
        await settle()
        check(["T1"], ["T1"], ["A"], "listed again: kept")
        XCTAssertFalse(list.isOpen(data.cards.first { $0.id == "T1" }!), "still closed")
        // A hidden PR's row deleted: its body memory goes.
        api.cards = sampleCards().filter { $0.id != "T1" }
        api.hidden = [HiddenCard(id: "T1", rowIds: ["B", "C", "D", "E"])]
        data.reload()
        await settle()
        check(["T1"], ["T1"], [], "a deleted row of a hidden PR: forgotten")
        // Listed again with row A's kind's List off: A is not in the card's
        // rows but still held (`held_rows`), so its body memory stays.
        api.hidden = [HiddenCard(id: "T1", rowIds: ["A", "B", "C", "D", "E"])]
        data.reload()
        await settle()
        data.setBodyExpanded("A", true)
        var listOff = sampleCards()
        if let i = listOff.firstIndex(where: { $0.id == "T1" }) { listOff[i].rows.removeAll { $0.id == "A" } }
        api.cards = listOff
        api.hidden = []
        api.heldRows = ["A", "B", "C", "D", "E"]
        data.reload()
        await settle()
        check(["T1"], ["T1"], ["A"], "a List-off row of a listed card: kept")
        api.heldRows = []
        data.reload()
        await settle()
        check(["T1"], ["T1"], [], "the row no longer held: forgotten")
        // Gone from both (the owner removed): all go.
        api.cards = sampleCards().filter { $0.id != "T1" }
        api.hidden = []
        data.reload()
        await settle()
        check([], [], [], "gone: forgotten")
    }

    /// A new row does not open a closed card; the closed card's mark shows
    /// in the list's line (`CardLine.unread`, not tested here).
    func testANewRowDoesNotOpenAClosedCard() async {
        let list = await loaded(.review)
        list.perform(.toggleOpen(card: "T1"))
        var cards = sampleCards()
        if let index = cards.firstIndex(where: { $0.id == "T1" }) {
            cards[index].rows.insert(row("new", pr: cards[index].pr, kind: .comment, text: "new", actor: "zz", unread: true), at: 0)
        }
        api.cards = cards
        list.data.reload()
        await settle()
        XCTAssertFalse(list.isOpen(list.data.cards.first { $0.id == "T1" }!))
    }

    /// A notification or a placement tag for a closed card selects its
    /// heading and leaves it closed.
    func testRevealSelectsTheHeadingOfAClosedCard() async {
        let list = await loaded(.all)
        list.perform(.toggleOpen(card: "T1"))
        list.perform(.showInTab(card: "T1"))
        XCTAssertEqual(list.tab, .review)
        XCTAssertEqual(list.selection, .header(card: "T1"))
        XCTAssertFalse(list.isOpen(list.data.cards.first { $0.id == "T1" }!), "not opened")
        list.openTab(.all)
        model.notificationClicked(type: .single, account: "1000001", url: nil, pr: "example-org/api#407")
        XCTAssertEqual(list.selection, .header(card: "T1"))
        XCTAssertFalse(list.isOpen(list.data.cards.first { $0.id == "T1" }!))
    }

    // MARK: Mark all as read

    /// Mark all as read can be pressed while ⇧R's range has an unread row,
    /// not in the Dismissed list; it sends what ⇧R sends.
    func testMarkAllAsReadIsEnabledWithUnreadRowsOnly() async {
        api.appliesReads = true
        let list = await loaded(.review)
        XCTAssertTrue(list.canMarkAllRead)
        list.openDismissedList()
        XCTAssertFalse(list.canMarkAllRead, "the Dismissed list")
        list.closeDismissedList()
        let rows = list.rowsToRead
        list.perform(.markAllRead)
        await settle()
        XCTAssertEqual(api.calls.filter { $0.hasPrefix("read ") }, ["read " + rows.joined(separator: ",")])
        XCTAssertFalse(list.canMarkAllRead, "nothing unread left")
        list.openTab(.mine)
        XCTAssertTrue(list.canMarkAllRead, "Mine has its own unread row")
    }

    /// The Filter and the search do not narrow Mark all as read: with every
    /// unread card hidden it can still be pressed and reads the hidden rows.
    func testMarkAllAsReadTakesTheRowsTheFilterAndSearchHide() async {
        api.appliesReads = true
        let list = await loaded(.review)
        let rows = list.rowsToRead
        XCTAssertFalse(rows.isEmpty)
        list.toggleStatus(.open)
        list.toggleStatus(.draft)
        list.toggleStatus(.closed)
        list.setSearch("zzz-no-match")
        XCTAssertEqual(list.shownCards, [], "the Filter and the search hide every card")
        XCTAssertTrue(list.canMarkAllRead, "hidden unread rows count")
        XCTAssertEqual(list.rowsToRead, rows)
        list.perform(.markAllRead)
        await settle()
        XCTAssertEqual(api.calls.filter { $0.hasPrefix("read ") }, ["read " + rows.joined(separator: ",")])
        XCTAssertFalse(list.canMarkAllRead, "nothing unread left")
    }

    // MARK: The Dismissed list: Restore and Remove from Dismissed

    func dismissedCards() -> [Card] {
        var cards = sampleCards()
        cards.append(card("X3", pr: "example-org/api#300", dismissedAt: T0 - 50, expires: T0 + 86_400))
        return cards
    }

    /// ⌫ and the menu's Restore take every selected card; a card's Restore
    /// button only that card.
    func testRestoreSeveralCards() async {
        let list = await loaded(.review, cards: dismissedCards())
        list.openDismissedList()
        list.select(.header(card: "X1"))
        list.click(card: "X3", extent: .toggle)
        list.press(.delete)
        await settle()
        XCTAssertEqual(api.calls.filter { $0.hasPrefix("restore") }.sorted(), ["restore example-work example-org/api#300", "restore example-work example-org/web#205"])
        api.clearCalls()
        list.select(.header(card: "X2"))
        list.click(card: "X1", extent: .toggle)
        list.perform(.restore(card: "X2"))
        await settle()
        XCTAssertEqual(api.calls.filter { $0.hasPrefix("restore") }, ["restore example-work acme-corp/infra#55"], "the button: that card only")
    }

    /// A refused card the search hides by the time the daemon answers is not
    /// selected again: cards no longer shown leave the selection.
    func testARefusedCardHiddenMeanwhileIsNotSelectedAgain() async {
        let list = await loaded(.review, cards: dismissedCards())
        api.refuseContaining = ["example-org/api#300": DaemonError(code: .internal, message: "disk full")]
        api.operationDelay = 100_000_000
        list.openDismissedList()
        list.select(.header(card: "X1"))
        list.click(card: "X3", extent: .toggle)
        list.press(.delete)
        // The search hides X3 while the requests are on their way.
        list.data.setSearch("infra", .dismissed)
        await settle()
        try? await Task.sleep(nanoseconds: 400_000_000)
        await settle()
        XCTAssertNotNil(list.data.failure, "refused")
        XCTAssertFalse(list.dismissedCards.contains { $0.id == "X3" }, "hidden by the search")
        XCTAssertFalse(list.selectedCards.contains("X3"))
        XCTAssertNotEqual(list.selection, .header(card: "X3"))
    }

    /// A Restore of several cards the daemon refuses for one: that card is
    /// the whole selection again, shown selected.
    func testARefusedRestoreComesBackAsTheSelection() async {
        let list = await loaded(.review, cards: dismissedCards())
        api.refuseContaining = ["example-org/api#300": DaemonError(code: .internal, message: "disk full")]
        list.openDismissedList()
        list.select(.header(card: "X1"))
        list.click(card: "X3", extent: .toggle)
        list.press(.delete)
        await settle()
        await settle()
        XCTAssertEqual(list.selectedCards.cards, ["X3"])
        XCTAssertEqual(list.selection, .header(card: "X3"))
    }

    /// The menus: one card `Open on GitHub`, `Copy link`, `Restore`, a
    /// separator, `Remove from Dismissed…`; several `Copy link`, `Restore`, a
    /// separator, `Remove from Dismissed…`.
    func testTheDismissedListsMenus() async {
        let list = await loaded(.review, cards: dismissedCards())
        list.openDismissedList()
        let one = list.rightClick(.header(card: "X1")).map { $0?.title ?? "-" }
        XCTAssertEqual(one, ["Open on GitHub", "Copy link", "Restore", "-", "Remove from Dismissed\u{2026}"])
        list.click(card: "X3", extent: .toggle)
        let several = list.rightClick(.header(card: "X3"))
        XCTAssertEqual(several.map { $0?.title ?? "-" }, ["Copy link", "Restore", "-", "Remove from Dismissed\u{2026}"])
        XCTAssertEqual(several.last??.action, .confirmRemove(cards: ["X3", "X1"]), "in the order shown")
    }

    /// A Dismissed card's ×: the confirmation for that card alone, though
    /// several are selected, and with Confirm before dismissing off.
    func testTheDismissedCardsXAsksForThatCardAlone() async {
        model.stopConfirmingDismiss()
        let list = await loaded(.review, cards: dismissedCards())
        list.openDismissedList()
        list.select(.header(card: "X1"))
        list.click(card: "X3", extent: .toggle)
        list.perform(.confirmRemove(cards: ["X1"]))
        XCTAssertEqual(list.confirmingRemove?.cards, ["X1"])
        XCTAssertEqual(list.confirmingRemove?.title, "Remove example-org/web #205 from Dismissed?")
        list.answerConfirmation(false)
        await settle()
        XCTAssertTrue(api.calls.filter { $0.hasPrefix("dismissed_remove") }.isEmpty, "Cancel")
        XCTAssertEqual(DismissedText.removeOne, "Remove from Dismissed")
    }

    /// ⌘⌫: the confirmation, always (Confirm before dismissing off too),
    /// for the cards selected then; its title and text by their count;
    /// `Cancel` removes nothing; `Remove` sends one `dismissed_remove` a
    /// card.
    func testRemoveAsksAndSendsOneRequestACard() async {
        model.stopConfirmingDismiss()
        let list = await loaded(.review, cards: dismissedCards())
        list.openDismissedList()
        list.select(.header(card: "X1"))
        list.press(.removeFromDismissed)
        XCTAssertEqual(list.confirmingRemove?.cards, ["X1"])
        XCTAssertEqual(list.confirmingRemove?.title, "Remove example-org/web #205 from Dismissed?")
        XCTAssertEqual(
            list.confirmingRemove?.text,
            "It is removed now, without waiting for the days left. It still comes back on a mention, reply, review request, assignment or reopen."
        )
        XCTAssertTrue(list.confirming)
        list.press(.down)
        XCTAssertEqual(list.selection, .header(card: "X1"), "the list takes no key meanwhile")
        list.answerConfirmation(false)
        await settle()
        XCTAssertTrue(api.calls.filter { $0.hasPrefix("dismissed_remove") }.isEmpty, "Cancel")
        list.click(card: "X3", extent: .toggle)
        list.press(.removeFromDismissed)
        XCTAssertEqual(list.confirmingRemove?.title, "Remove 2 pull requests from Dismissed?")
        XCTAssertEqual(
            list.confirmingRemove?.text,
            "They are removed now, without waiting for the days left. They still come back on a mention, reply, review request, assignment or reopen."
        )
        list.answerConfirmation(true)
        XCTAssertFalse(list.dismissedCards.contains { $0.id == "X1" || $0.id == "X3" }, "shown at once")
        await settle()
        XCTAssertEqual(api.calls.filter { $0.hasPrefix("dismissed_remove") }, ["dismissed_remove example-work example-org/api#300", "dismissed_remove example-work example-org/web#205"])
        XCTAssertNil(list.data.failure)
    }

    /// `not_found` counts as done: no failure band. Another refusal takes
    /// that card back alone, selected, with one band.
    func testNotFoundIsDoneAndAFailureComesBackAlone() async {
        let list = await loaded(.review, cards: dismissedCards())
        api.refuseContaining = [
            "example-org/api#300": DaemonError(code: .notFound, message: "example-org/api#300 is not in the Dismissed list"),
            "example-org/web#205": DaemonError(code: .internal, message: "disk full"),
        ]
        list.openDismissedList()
        list.press(.selectAll)
        list.press(.removeFromDismissed)
        list.answerConfirmation(true)
        await settle()
        XCTAssertEqual(list.data.failure, "Couldn't remove: disk full")
        XCTAssertTrue(list.dismissedCards.contains { $0.id == "X1" }, "the refused card comes back")
        XCTAssertEqual(list.selectedCards.cards, ["X1"], "selected; the removed card is not")
        XCTAssertEqual(list.selection, .header(card: "X1"), "shown selected: the keys act on it")
        XCTAssertFalse(list.multiple)
        // One card refused while the selection had moved on to a neighbour:
        // the refused card alone is the selection again.
        api.refuseContaining = ["example-org/web#205": DaemonError(code: .internal, message: "disk full")]
        api.cards = dismissedCards()
        list.data.reload()
        await settle()
        list.select(.header(card: "X1"))
        list.press(.removeFromDismissed)
        list.answerConfirmation(true)
        XCTAssertNotEqual(list.selection, .header(card: "X1"), "moved on while it is gone")
        await settle()
        XCTAssertEqual(list.selectedCards.cards, ["X1"])
        XCTAssertEqual(list.selection, .header(card: "X1"))
        list.press(.removeFromDismissed)
        XCTAssertEqual(list.confirmingRemove?.cards, ["X1"], "⌘⌫ acts on it")
        list.answerConfirmation(false)
        XCTAssertEqual(LocalChange.removeFromDismissed(card: "X1").verb, .remove)
    }

    /// Cards no longer in the Dismissed list when `Remove` is pressed are
    /// left out; closing the surface ends the sheet as `Cancel`.
    func testRemoveSkipsCardsThatLeftAndClosingCancels() async {
        let list = await loaded(.review, cards: dismissedCards())
        list.openDismissedList()
        list.press(.selectAll)
        list.press(.removeFromDismissed)
        api.cards = dismissedCards().map { card in
            var card = card
            if card.id == "X1" { card.dismissedAt = nil; card.dismissExpiresAt = nil }
            return card
        }
        list.data.reload()
        await settle()
        list.answerConfirmation(true)
        await settle()
        XCTAssertFalse(api.calls.contains { $0.contains("example-org/web#205") && $0.hasPrefix("dismissed_remove") }, "X1 came back meanwhile")
        api.clearCalls()
        list.openDismissedList()
        list.press(.selectAll)
        list.press(.removeFromDismissed)
        model.surfaceDisplayed(.popover, account: "1000001", true, opening: true)
        model.surfaceOpened(.popover, account: "1000001")
        model.surfaceClosed(.popover, account: "1000001")
        XCTAssertNil(list.confirmingRemove)
        await settle()
        XCTAssertTrue(api.calls.filter { $0.hasPrefix("dismissed_remove") }.isEmpty)
    }

    /// Esc in the Dismissed list goes back to the tab with cards selected,
    /// no step that clears the selection first.
    func testEscGoesBackWithCardsSelected() async {
        let list = await loaded(.review, cards: dismissedCards())
        list.openDismissedList()
        list.press(.selectAll)
        let esc = KeyRules.decide(KeyPress(keyCode: KeyPress.escape), inSearch: false, hasSearchText: false, inDismissed: true, hasSelection: true)
        XCTAssertEqual(esc, .key(.back))
        list.press(.back)
        XCTAssertFalse(list.showingDismissed)
        XCTAssertTrue(list.selectedCards.isEmpty)
    }

    /// ⌘⌫ and ←/→ as keys; in the search field they edit the text.
    func testTheNewKeys() {
        let commandBackspace = KeyPress(keyCode: KeyPress.delete, characters: "\u{7F}", modifiers: [.command])
        XCTAssertEqual(KeyRules.decide(commandBackspace, inSearch: false, hasSearchText: false, inDismissed: true), .key(.removeFromDismissed))
        XCTAssertEqual(KeyRules.decide(commandBackspace, inSearch: false, hasSearchText: false, inDismissed: false), .ignore, "nothing in a tab")
        XCTAssertEqual(KeyRules.decide(commandBackspace, inSearch: true, hasSearchText: true, inDismissed: true), .pass, "text editing")
        XCTAssertEqual(KeyRules.decide(KeyPress(keyCode: KeyPress.leftArrow), inSearch: false, hasSearchText: false), .key(.hideActivity))
        XCTAssertEqual(KeyRules.decide(KeyPress(keyCode: KeyPress.rightArrow), inSearch: false, hasSearchText: false), .key(.showActivity))
        XCTAssertEqual(KeyRules.decide(KeyPress(keyCode: KeyPress.leftArrow), inSearch: true, hasSearchText: false), .pass)
        XCTAssertEqual(KeyRules.decide(KeyPress(keyCode: KeyPress.returnKey), inSearch: false, hasSearchText: false, confirming: true), .answerDismiss(true))
    }

    // MARK: The Group menu

    /// Every value, ✓ on the current one; Then by's value of Group by
    /// cannot be chosen; while Group by is None no Then by can, ✓ on None.
    func testTheGroupMenusRows() {
        let none = ListOptions()
        XCTAssertEqual(GroupMenuRules.Section.allCases.map(\.title), ["Group by", "Then by", "Sort by"])
        XCTAssertEqual(GroupMenuRules.groupBy(none).map(\.title), ["None", "Owner", "Repository", "Status", "Involvement"])
        XCTAssertEqual(GroupMenuRules.groupBy(none).map(\.checked), [true, false, false, false, false])
        XCTAssertEqual(GroupMenuRules.thenBy(none).map(\.enabled), [false, false, false, false, false], "all gray under None")
        XCTAssertEqual(GroupMenuRules.thenBy(none).map(\.checked), [true, false, false, false, false], "✓ on None")
        let repository = ListOptions(groupBy: .repository, thenBy: .status)
        XCTAssertEqual(GroupMenuRules.thenBy(repository).map(\.enabled), [true, true, false, true, true], "Repository gray")
        XCTAssertEqual(GroupMenuRules.thenBy(repository).map(\.checked), [false, false, false, true, false])
        XCTAssertEqual(GroupMenuRules.sortBy(repository).map(\.title), ["Recent activity", "Recently added"])
        XCTAssertEqual(GroupMenuRules.sortBy(ListOptions(sort: .recentlyAdded)).map(\.checked), [false, true])
        XCTAssertEqual(GroupMenuRules.groupOrderTitle, "Group Order\u{2026}")
        XCTAssertEqual(GroupMenuRules.groupOrderStart(.none), .owner, "None shows Owner first")
        XCTAssertEqual(GroupMenuRules.groupOrderStart(.status), .status)
        XCTAssertEqual(GroupMenuRules.ordered, [.owner, .repository, .status, .involvement])
    }

    /// A choice: Group by equal to Then by sets Then by to None; a value
    /// that cannot be chosen changes nothing.
    func testTheGroupMenusChoices() {
        let options = ListOptions(groupBy: .repository, thenBy: .status)
        XCTAssertEqual(GroupMenuRules.choose(.groupBy, 3, in: options), ListOptions(groupBy: .status, thenBy: .none))
        XCTAssertEqual(GroupMenuRules.choose(.thenBy, 2, in: options), options, "Repository cannot be chosen")
        XCTAssertEqual(GroupMenuRules.choose(.thenBy, 4, in: options), ListOptions(groupBy: .repository, thenBy: .involvement))
        XCTAssertEqual(GroupMenuRules.choose(.thenBy, 1, in: ListOptions()), ListOptions(), "nothing under None")
        XCTAssertEqual(GroupMenuRules.choose(.sortBy, 1, in: options).sort, .recentlyAdded)
        XCTAssertEqual(GroupMenuRules.choose(.groupBy, 0, in: options), ListOptions(sort: options.sort), "None clears Then by")
    }

    /// A summary notification, like an individual one, ends a confirmation
    /// sheet as Cancel: nothing is dismissed or removed.
    func testASummaryNotificationEndsTheConfirmation() async {
        let list = await loaded(.review, cards: dismissedCards())
        list.perform(.confirmDismiss(card: "T1"))
        XCTAssertNotNil(list.confirmingDismiss, "confirm_dismiss is on by default")
        model.notificationClicked(type: .summary, account: "1000001", url: nil)
        XCTAssertNil(list.confirmingDismiss, "ended as Cancel")
        list.openDismissedList()
        list.select(.header(card: "X1"))
        list.press(.removeFromDismissed)
        XCTAssertNotNil(list.confirmingRemove)
        model.notificationClicked(type: .summary, account: "1000001", url: nil)
        XCTAssertNil(list.confirmingRemove)
        await settle()
        XCTAssertTrue(api.calls.filter { $0.hasPrefix("dismiss") }.isEmpty, "nothing dismissed or removed")
    }

    /// The Group tab's lists: every value, ✓ on the current one, Then by's
    /// row of Group by gray, the whole column gray with ✓ on None while
    /// Group by is None; picking Group by's value of Then by sets Then by
    /// to None; a change applies to the list at once.
    func testTheGroupTabsRules() async {
        let list = await loaded(.all)
        let data = list.data
        XCTAssertEqual(data.options.groupBy, .none, "a new account starts at None")
        XCTAssertEqual(list.sections.count, 1, "one list without headings")
        data.setGroupBy(.repository)
        XCTAssertGreaterThan(list.sections.count, 1, "applied at once")
        data.setThenBy(.status)
        XCTAssertEqual(data.options.thenBy, .status)
        data.setGroupBy(.status)
        XCTAssertEqual(data.options.thenBy, .none, "Group by took Then by's value")
        data.setThenBy(.status)
        XCTAssertEqual(data.options.thenBy, .none, "Group by's own value cannot be picked")
        data.setGroupBy(.none)
        data.setThenBy(.owner)
        XCTAssertEqual(data.options.thenBy, .none, "nothing under None")
    }

    /// The Order tab's four orders change whatever Group by is.
    func testEveryOrderChangesAnyTime() async {
        let list = await loaded(.all)
        let data = list.data
        XCTAssertEqual(data.options.groupBy, .none)
        let status = data.groups(.status).map(\.key)
        data.moveGroups(.status, from: IndexSet(integer: 0), to: status.count)
        XCTAssertEqual(data.groups(.status).map(\.key), Array(status.dropFirst()) + [status[0]])
        let owners = data.groups(.owner).map(\.key)
        data.moveGroups(.owner, from: IndexSet(integer: owners.count - 1), to: 0)
        XCTAssertEqual(data.groups(.owner).first?.key, owners.last)
    }
}

/// Group by set to None once (DESIGN.md, "Updating from 0.10").
final class GroupByResetTests: XCTestCase {
    func testGroupBySetToNoneOnceAndTheRestKept() throws {
        let (defaults, suite) = testDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        // As 0.10 saved it: Repository, Then by Status, Recently added.
        let saved = try JSONEncoder().encode(ListOptions(groupBy: .repository, thenBy: .status, sort: .recentlyAdded))
        defaults.set(saved, forKey: "v4.options.1")
        defaults.set(["repository": ["o/r"]], forKey: "v4.groupOrders.1")
        let store = UIStateStore(defaults: defaults)
        let first = store.options(account: "1")
        XCTAssertEqual(first.groupBy, .none)
        XCTAssertEqual(first.thenBy, .none)
        XCTAssertEqual(first.sort, .recentlyAdded, "the sort stays")
        XCTAssertEqual(store.groupOrders(account: "1")[.repository], ["o/r"], "the orders stay")
        XCTAssertEqual(defaults.object(forKey: "v4.groupByReset.1") as? Bool, true, "recorded")
        // The user picks Owner: the next launch keeps it.
        store.setOptions(ListOptions(groupBy: .owner, sort: .recentlyAdded), account: "1")
        XCTAssertEqual(UIStateStore(defaults: defaults).options(account: "1").groupBy, .owner, "not again")
        // A new account: None, recorded.
        XCTAssertEqual(store.options(account: "2").groupBy, .none)
        XCTAssertEqual(defaults.object(forKey: "v4.groupByReset.2") as? Bool, true)
        store.setOptions(ListOptions(groupBy: .status), account: "2")
        XCTAssertEqual(store.options(account: "2").groupBy, .status)
    }
}

/// The rows Auto-merge enabled, Auto-merge disabled and Conflicts resolved
/// (DESIGN.md, "Row kinds and states", "Auto-merge enabled and Auto-merge
/// disabled rows", "State change rows").
final class NewRowKindTests: XCTestCase {
    func testTheirWireValuesLabelsIconsActorsAndBodies() throws {
        for (raw, kind) in [("conflicts_resolved", RowKind.conflictsResolved), ("auto_merge_enabled", .autoMergeEnabled), ("auto_merge_disabled", .autoMergeDisabled)] {
            let json = #"{"id":"r","pr":"o/r#1","account":"1000001","owner":"o1","kind":"\#(raw)","text":null,"actor":null,"url":"https://github.com/o/r/pull/1","occurred_at":0,"unread":true,"muted":false,"pr_title":"T"}"#
            let row = try JSONDecoder().decode(Row.self, from: Data(json.utf8))
            XCTAssertEqual(row.kind, .known(kind), raw)
            XCTAssertEqual(EventKind(rawValue: raw)?.rawValue, raw)
        }
        XCTAssertEqual(RowText.label(.known(.conflictsResolved)), "Conflicts resolved")
        XCTAssertEqual(RowText.label(.known(.autoMergeEnabled)), "Auto-merge enabled")
        XCTAssertEqual(RowText.label(.known(.autoMergeDisabled)), "Auto-merge disabled")
        XCTAssertEqual(BoardIcons.row(.known(.autoMergeEnabled)), BoardIcons.kindAutoMerge, "GitHub's pull request")
        XCTAssertEqual(BoardIcons.row(.known(.autoMergeDisabled)), BoardIcons.kindAutoMerge, "the same for both")
        XCTAssertEqual(BoardIcons.row(.known(.conflictsResolved)), BoardIcons.kindPassed, "the ✓ of the board")
        XCTAssertTrue(RowPresentation.showsActor(.autoMergeEnabled))
        XCTAssertTrue(RowPresentation.showsActor(.autoMergeDisabled))
        XCTAssertFalse(RowPresentation.showsActor(.conflictsResolved), "a state change: no one")
        let disabled = Row(id: "d", kind: .autoMergeDisabled, text: "Pull request was converted to draft", actor: "mk", occurredAt: 0)
        let p = RowPresentation(disabled, now: 60)
        XCTAssertEqual(p.actor, "mk")
        XCTAssertEqual(p.body, "Pull request was converted to draft", "reason as it is")
        XCTAssertNil(RowPresentation(Row(id: "e", kind: .autoMergeEnabled, actor: "mk", occurredAt: 0), now: 60).body)
        XCTAssertNil(RowPresentation(Row(id: "n", kind: .autoMergeDisabled, text: "", occurredAt: 0), now: 60).body, "empty: no body")
        XCTAssertNil(RowPresentation(Row(id: "c", kind: .conflictsResolved, actor: "x", occurredAt: 0), now: 60).actor)
        // An app that does not know a kind keeps its text (`Lenient`).
        let unknown = try JSONDecoder().decode(Lenient<RowKind>.self, from: Data(#""auto_merge_paused""#.utf8))
        XCTAssertEqual(RowText.label(unknown), "Auto merge paused")
    }
}
