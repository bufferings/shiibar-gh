// The account and surface models against a fake daemon: what goes to the
// daemon, what shows at once, the failure band, tabs, the Dismissed list,
// searches, notifications and the saved UI state.

import Foundation
@testable import ShiibarGhCore
import XCTest

final class SurfaceRuleTests: XCTestCase {
    func testWhatASurfaceShows() {
        XCTAssertEqual(SurfaceRules.content(account: sampleAccount(), dbUnreadable: true), .unreadable)
        XCTAssertEqual(SurfaceRules.content(account: Account(id: "a"), dbUnreadable: false), .noOwners)
        XCTAssertEqual(SurfaceRules.content(account: sampleAccount(), dbUnreadable: false), .list)
        XCTAssertEqual(SurfaceRules.noAccountsContent(dbUnreadable: true), .unreadable)
        XCTAssertEqual(SurfaceRules.noAccountsContent(dbUnreadable: false), .noAccounts)
        XCTAssertTrue(SurfaceRules.showsAppIcon([]))
        XCTAssertFalse(SurfaceRules.showsAppIcon([Account(id: "a")]))
    }

    func testOpenSurfacesCountPerAccount() {
        var surfaces = OpenSurfaces()
        XCTAssertTrue(surfaces.opened(.popover, account: "1001"))
        XCTAssertFalse(surfaces.opened(.window, account: "1001"), "already open")
        XCTAssertFalse(surfaces.closed(.popover, account: "1001"), "the window still has the focus")
        XCTAssertTrue(surfaces.closed(.window, account: "1001"))
        XCTAssertFalse(surfaces.closed(.window, account: "1001"), "closing twice sends nothing")
        XCTAssertTrue(surfaces.opened(.window, account: "200001"))
        XCTAssertEqual(surfaces.openAccounts, ["200001"])
    }

    func testTokenChecksRunFromTheSaveAnswerToANewTest() {
        var checks = TokenChecks()
        let old = Account(id: "1000001", token: TokenInfo(lastTest: LastTest(at: 100, results: [])))
        checks.started(old, before: 100, now: T0)
        XCTAssertTrue(checks.isChecking("1000001", now: T0))
        checks.update(Account(id: "1000001", token: TokenInfo(lastTest: nil)))
        XCTAssertTrue(checks.isChecking("1000001", now: T0), "the save clears last_test first")
        checks.update(Account(id: "1000001", token: TokenInfo(lastTest: LastTest(at: 200, results: []))))
        XCTAssertFalse(checks.isChecking("1000001", now: T0), "the new test ends it")

        checks.started(Account(id: "9919001"), before: nil, now: T0)
        XCTAssertTrue(checks.isChecking("9919001", now: T0))
        XCTAssertFalse(checks.isChecking("9919001", now: T0 + TokenChecks.limit), "a check that never ends stops counting")
        checks.forget("9919001")
        XCTAssertFalse(checks.isChecking("9919001", now: T0))

        checks.started(Account(id: "1200", token: TokenInfo(lastTest: LastTest(at: 300, results: []))), before: 100, now: T0)
        XCTAssertFalse(checks.isChecking("1200", now: T0), "the test came before the answer")
    }

}

@MainActor
final class AppModelTests: XCTestCase {
    var defaults: UserDefaults!
    var suite = ""
    var api: FakeAPI!
    var opener: FakeOpener!
    var notifier: FakeNotifier!
    var copier: FakeCopier!
    var model: AppModel!

    override func setUp() async throws {
        (defaults, suite) = testDefaults()
        api = FakeAPI()
        opener = FakeOpener()
        notifier = FakeNotifier()
        copier = FakeCopier()
        model = AppModel(
            api: api, store: UIStateStore(defaults: defaults), opener: opener, notifier: notifier,
            copier: copier, failureDuration: 0.8, clock: { T0 }
        )
        model.handle(.snapshot(accounts: [sampleAccount(), Account(id: "200001", login: "example-user")], keychain: .known(.ok), dbUnreadable: false))
        // The snapshot reads every account's list (the menu bar dot); the
        // tests count the reads after it.
        await settle()
        api.clearCalls()
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suite)
    }

    /// The popover's list model with the sample cards loaded.
    func loaded(_ cards: [Card] = sampleCards()) async -> SurfaceListModel {
        api.cards = cards
        let data = model.viewModel("1000001")
        data.reload()
        await settle()
        return data.list(.popover)
    }

    func lists() -> [String] {
        api.calls.filter { $0.hasPrefix("list") }
    }

    func calls(_ prefix: String) -> [String] {
        api.calls.filter { $0.hasPrefix(prefix) }
    }

    func testTheListIsAskedOnceWithDismissedCardsAndWorkedOutHere() async {
        let view = model.viewModel("1000001").list(.popover)
        api.cards = sampleCards()
        model.surfaceDisplayed(.popover, account: "1000001", true)
        await settle()
        XCTAssertEqual(lists(), ["list example-work dismissed=include"])
        api.clearCalls()
        view.openTab(.all)
        view.data.setGroupBy(.involvement)
        view.data.setThenBy(.status)
        view.data.setSort(.recentlyAdded)
        view.setSearch("dark")
        view.openTab(.review)
        view.openDismissedList()
        await settle()
        XCTAssertEqual(lists(), [], "tabs, Group by, sort, search and the Dismissed list ask the daemon nothing")
        let store = UIStateStore(defaults: defaults)
        XCTAssertEqual(store.options(account: "1000001"), ListOptions(groupBy: .involvement, thenBy: .status, sort: .recentlyAdded), "kept per account")
        XCTAssertEqual(store.options(account: "200001"), ListOptions())
    }

    /// No wait after `account_changed`; changes during a read make one
    /// more read after it (DESIGN.md, "Showing what an operation did").
    func testAccountChangesReadTheListAtOnceAndOnceMoreAfterABurst() async {
        _ = await loaded()
        model.surfaceDisplayed(.popover, account: "1000001", true)
        await settle()
        api.clearCalls()
        model.handle(.accountChanged(sampleAccount()))
        XCTAssertEqual(lists().count, 0, "the request is on its way")
        await settle()
        XCTAssertEqual(lists().count, 1)
        api.clearCalls()
        for _ in 0..<5 { model.handle(.accountChanged(sampleAccount())) }
        await settle()
        await settle()
        XCTAssertEqual(lists().count, 2, "one now, one for the rest of the burst")
    }

    func testSelectingARowReadsItAndTheDotGoesAtOnce() async throws {
        let view = await loaded()
        view.openTab(.review)
        view.select(.header(card: "T1"))
        view.select(.row(id: "B", card: "T1"))
        await settle()
        XCTAssertEqual(calls("read"), [], "a header and a read row send nothing")
        api.operationDelay = 200_000_000
        view.select(.row(id: "A", card: "T1"))
        XCTAssertEqual(view.data.cards[1].rows[0].unread, false, "shown read before the daemon answers")
        // A list read before the answer still has A unread: the dot stays
        // off.
        view.data.reload()
        await settle()
        XCTAssertEqual(lists().count, 2)
        XCTAssertEqual(view.data.cards[1].rows[0].unread, false)
        var read = sampleCards()
        read[1].rows[0].unread = false
        api.cards = read
        try await Task.sleep(nanoseconds: 300_000_000)
        await settle()
        XCTAssertEqual(calls("read"), ["read A"])
        XCTAssertEqual(lists().count, 3, "read again after the answer")
        XCTAssertEqual(view.data.cards[1].rows[0].unread, false)
        XCTAssertNil(view.data.failure)
    }

    func testARefusedReadBringsTheDotBackWithTheBand() async throws {
        let view = await loaded()
        api.refuse["read"] = DaemonError(code: .notFound, message: "Row not found")
        view.select(.row(id: "A", card: "T1"))
        XCTAssertEqual(view.data.cards[1].rows[0].unread, false)
        await settle()
        XCTAssertEqual(view.data.cards[1].rows[0].unread, true)
        XCTAssertEqual(view.data.failure, "Couldn't mark as read: Row not found")
        try await Task.sleep(nanoseconds: 1_000_000_000)
        XCTAssertNil(view.data.failure, "gone after its time")
    }

    /// DESIGN.md, "Confirming ×": the × asks first and concerns its own
    /// card only; ⌫ and the menu's `Dismiss` do not ask.
    func testTheCrossAsksBeforeDismissing() async {
        let view = await loaded()
        view.openTab(.review)
        view.select(.header(card: "T1"))
        view.perform(.confirmDismiss(card: "N1"))
        XCTAssertEqual(view.confirmingDismiss, .card("N1"))
        XCTAssertEqual(view.confirmingDismiss?.title, "Dismiss this pull request?")
        XCTAssertNil(view.data.cards.first { $0.id == "N1" }?.dismissedAt, "nothing dismissed yet")
        view.press(.delete)
        XCTAssertNil(view.data.cards.first { $0.id == "T1" }?.dismissedAt, "the list takes no key meanwhile")
        XCTAssertEqual(
            KeyRules.decide(KeyPress(keyCode: KeyPress.delete), inSearch: false, hasSearchText: false, confirming: true), .ignore
        )
        XCTAssertEqual(KeyRules.decide(KeyPress(keyCode: KeyPress.returnKey), inSearch: false, hasSearchText: false, confirming: true), .answerDismiss(true))
        XCTAssertEqual(KeyRules.decide(KeyPress(keyCode: KeyPress.escape), inSearch: true, hasSearchText: true, confirming: true), .answerDismiss(false))
        view.answerDismiss(false)
        XCTAssertNil(view.confirmingDismiss)
        XCTAssertNil(view.data.cards.first { $0.id == "N1" }?.dismissedAt, "Cancel changes nothing")
        view.perform(.confirmDismiss(card: "N1"))
        view.answerDismiss(true)
        XCTAssertNotNil(view.data.cards.first { $0.id == "N1" }?.dismissedAt, "Dismiss: the card pressed")
        XCTAssertNil(view.data.cards.first { $0.id == "T1" }?.dismissedAt, "not the selected one")
        XCTAssertEqual(DismissedText.confirmText(keepDays: 7), "It moves to the Dismissed list and is removed after 7 days. You can restore it from there.")
        // ⌫ and the menu's `Dismiss` dismiss at once.
        view.press(.delete)
        XCTAssertNotNil(view.data.cards.first { $0.id == "T1" }?.dismissedAt)
        XCTAssertNil(view.confirmingDismiss)
        view.perform(.dismiss(card: "M2"))
        XCTAssertNotNil(view.data.cards.first { $0.id == "M2" }?.dismissedAt)
    }

    /// DESIGN.md, "Confirming ×": `Don't ask again` counts with `Dismiss`
    /// only; then the × dismisses at once.
    func testDontAskAgainStopsTheConfirmation() async throws {
        let view = await loaded()
        view.openTab(.review)
        view.perform(.confirmDismiss(card: "N1"))
        view.skipsNextConfirmations = true
        view.answerDismiss(false)
        XCTAssertTrue(view.data.app.confirmDismiss, "Cancel leaves the setting")
        view.perform(.confirmDismiss(card: "N1"))
        XCTAssertFalse(view.skipsNextConfirmations, "off each time the sheet opens")
        view.skipsNextConfirmations = true
        view.answerDismiss(true)
        XCTAssertFalse(view.data.app.confirmDismiss)
        XCTAssertNotNil(view.data.cards.first { $0.id == "N1" }?.dismissedAt)
        view.perform(.confirmDismiss(card: "T1"))
        XCTAssertNil(view.confirmingDismiss, "no sheet")
        XCTAssertNotNil(view.data.cards.first { $0.id == "T1" }?.dismissedAt)
        try await Task.sleep(nanoseconds: 100_000_000)
        let saved = try await view.data.app.api.configGet(DismissedText.confirmKey)
        XCTAssertEqual(saved.boolValue, false, "saved as the setting")
    }

    /// Review's Done with D1 and E1–E6 (E6 muted for its author).
    func doneCards() -> [Card] {
        var cards = sampleCards()
        for n in 1...6 {
            cards.append(card("E\(n)", pr: "example-org/web#\(300 + n)", author: n == 6 ? "example-bot" : "ts", state: .merged,
                              placement: review(.done, n), muted: n == 6 ? [.author] : []))
        }
        return cards
    }

    func dismissedIds(_ view: SurfaceListModel) -> Set<String> {
        Set(view.data.cards.filter(\.isDismissed).map(\.id))
    }

    /// DESIGN.md, "`Dismiss all`": the sheet counts the cards shown when it
    /// was pressed (the folded one too, not the muted one the Filter
    /// hides), and `Dismiss` sends one `dismiss` a card.
    func testDismissAllAsksThenDismissesTheCardsShown() async {
        let view = await loaded(doneCards())
        view.openTab(.review)
        view.perform(.dismissAll(section: "review|done"))
        XCTAssertEqual(view.confirmingDismiss, .all(section: "review|done", cards: ["D1", "E1", "E2", "E3", "E4", "E5"]))
        XCTAssertEqual(view.confirmingDismiss?.title, "Dismiss 6 pull requests?")
        XCTAssertEqual(view.confirmingDismiss?.text(keepDays: 7),
                       "They move to the Dismissed list and are removed after 7 days. You can restore them from there.")
        XCTAssertEqual(dismissedIds(view), ["X1", "X2"], "nothing dismissed yet")
        view.press(.delete)
        XCTAssertEqual(dismissedIds(view), ["X1", "X2"], "the list takes no key meanwhile")
        view.answerDismiss(false)
        XCTAssertNil(view.confirmingDismiss)
        XCTAssertEqual(dismissedIds(view), ["X1", "X2"], "Cancel changes nothing")
        api.clearCalls()
        view.perform(.dismissAll(section: "review|done"))
        view.answerDismiss(true)
        XCTAssertEqual(dismissedIds(view), ["X1", "X2", "D1", "E1", "E2", "E3", "E4", "E5"], "shown at once")
        XCTAssertTrue(view.data.app.confirmDismiss, "the setting stays")
        await settle()
        XCTAssertEqual(calls("dismiss").count, 6)
        XCTAssertTrue(calls("dismiss").contains("dismiss example-work acme-corp/infra#58"))
        XCTAssertFalse(calls("dismiss").contains { $0.hasSuffix("#306") }, "the muted card the Filter hides stays")
    }

    /// With search text only the matching cards; one card reads as one.
    /// With search text only the matching cards; one card left: no
    /// `Dismiss all` (its × does the same).
    func testDismissAllTakesTheSearchAndNeedsTwoCards() async {
        let view = await loaded(doneCards())
        view.openTab(.review)
        view.setSearch("Title E3")
        XCTAssertEqual(view.sections.first { $0.isDone }?.detail, "6 PRs", "the heading counts every card")
        XCTAssertNil(view.sections.first { $0.isDone }?.dismissAllCards, "one card")
        view.perform(.dismissAll(section: "review|done"))
        XCTAssertNil(view.confirmingDismiss, "nothing to press")
        view.setSearch("web#30")
        view.perform(.dismissAll(section: "review|done"))
        XCTAssertEqual(view.confirmingDismiss, .all(section: "review|done", cards: ["E1", "E2", "E3", "E4", "E5"]))
        XCTAssertEqual(view.confirmingDismiss?.title, "Dismiss 5 pull requests?")
        view.answerDismiss(true)
        XCTAssertEqual(dismissedIds(view), ["X1", "X2", "E1", "E2", "E3", "E4", "E5"])
        // Collapsed: no `Dismiss all`, the action does nothing.
        view.setSearch("")
        view.data.setCollapsed("review|done", true)
        view.perform(.dismissAll(section: "review|done"))
        XCTAssertNil(view.confirmingDismiss)
    }

    /// The sheet keeps its cards while the list changes; at `Dismiss` a card
    /// no longer in that Done is left out (DESIGN.md, "`Dismiss all`").
    func testDismissAllLeavesOutCardsThatLeftDoneMeanwhile() async {
        let view = await loaded(doneCards())
        view.openTab(.review)
        view.perform(.dismissAll(section: "review|done"))
        let asked = view.confirmingDismiss
        // Meanwhile: E1 back in Inbox (a reopen), E2 dismissed elsewhere,
        // E3 gone, E4 moved to Mine.
        var next = doneCards()
        next[next.firstIndex { $0.id == "E1" }!].placement = review(.inbox, 9)
        next[next.firstIndex { $0.id == "E2" }!].dismissedAt = T0
        next.removeAll { $0.id == "E3" }
        next[next.firstIndex { $0.id == "E4" }!].placement = mine(.inbox, 9)
        api.cards = next
        view.data.reload()
        await settle()
        XCTAssertEqual(view.confirmingDismiss, asked, "the sheet's cards and count stay")
        api.clearCalls()
        view.answerDismiss(true)
        await settle()
        XCTAssertEqual(Set(calls("dismiss")), [
            "dismiss example-work acme-corp/infra#58", "dismiss example-work example-org/web#305",
        ])
    }

    /// `Don't ask again` turns `confirm_dismiss` off for × and `Dismiss
    /// all`; off, `Dismiss all` dismisses at once.
    func testDismissAllFollowsConfirmDismiss() async {
        let m4 = card("M4", pr: "example-org/api#391", author: "example-work", authored: true, state: .merged, placement: mine(.done, 1))
        let view = await loaded(doneCards() + [m4])
        view.openTab(.mine)
        view.perform(.dismissAll(section: "mine|done"))
        XCTAssertEqual(view.confirmingDismiss, .all(section: "mine|done", cards: ["M3", "M4"]))
        XCTAssertFalse(view.skipsNextConfirmations, "off when the sheet opens")
        view.skipsNextConfirmations = true
        view.answerDismiss(true)
        XCTAssertFalse(view.data.app.confirmDismiss)
        XCTAssertTrue(dismissedIds(view).isSuperset(of: ["M3", "M4"]))
        view.openTab(.review)
        view.perform(.dismissAll(section: "review|done"))
        XCTAssertNil(view.confirmingDismiss, "no sheet")
        XCTAssertTrue(dismissedIds(view).isSuperset(of: ["D1", "E1", "E5"]))
        view.perform(.confirmDismiss(card: "T1"))
        XCTAssertNil(view.confirmingDismiss, "nor for ×")
    }

    /// A refused card alone comes back, with one band for the action; the
    /// selected "+ N more PRs" that went is not selected any more.
    func testDismissAllShowsAFailureOnceAndClearsTheSelectionThatWent() async {
        let view = await loaded(doneCards())
        view.openTab(.review)
        view.data.app.stopConfirmingDismiss()
        await settle()
        api.refuseContaining["#302"] = DaemonError(code: .notFound, message: "Pull request not found")
        api.refuseContaining["#303"] = DaemonError(code: .notFound, message: "Pull request not found")
        view.select(.more("review|done"))
        XCTAssertEqual(view.selection, .more("review|done"))
        view.perform(.dismissAll(section: "review|done"))
        XCTAssertNil(view.selection, "the line went with the cards")
        // The daemon dismisses the others.
        api.cards = doneCards().map { card in
            var card = card
            if ["D1", "E1", "E4", "E5"].contains(card.id) { card.dismissedAt = T0 }
            return card
        }
        await settle()
        XCTAssertEqual(dismissedIds(view).intersection(["E2", "E3"]), [], "the refused ones are back")
        XCTAssertEqual(view.data.failure, "Couldn't dismiss: Pull request not found")
        XCTAssertEqual(view.sections.first { $0.isDone }?.matching.map(\.id), ["E2", "E3"])
    }

    /// The requests of the account reach the daemon in the order of the
    /// operations, whatever each one takes (DESIGN.md, "Showing what an
    /// operation did"): here the first is slow to arrive. A refused one is
    /// taken back alone and the later ones still go.
    func testOperationsReachTheDaemonInTheirOrder() async {
        let view = await loaded()
        view.openTab(.mine)
        api.arrivalDelay = ["place": 150_000_000]
        api.refuseContaining = ["restore": DaemonError(code: .notFound, message: "Pull request not found")]
        api.clearCalls()
        view.select(.header(card: "M2"))
        view.press(.moveTo(.doing))
        view.press(.moveTo(.inbox))
        XCTAssertEqual(view.sections[3].cards.map(\.id), ["M2", "M1"], "shown at once: back at the top of Inbox")
        view.perform(.dismiss(card: "N1"))
        view.perform(.restore(card: "X1"))
        view.perform(.mute(.repo, "acme-corp/web"))
        view.data.markRead(["m1"])
        view.perform(.place(PlaceMove(card: "T1", target: .review(.waiting), position: .byDefault, verb: .move)))
        // Each waits for the one before: wait until the last has gone (or
        // 10 seconds), however busy the machine.
        func sent() -> [String] { api.calls.filter { !$0.hasPrefix("list") && !$0.hasPrefix("mutes_get") } }
        for _ in 0..<200 where sent().count < 7 { await settle() }
        await settle()
        XCTAssertEqual(sent(), [
            "place example-work acme-corp/web#77 mine doing",
            "place example-work acme-corp/web#77 mine inbox",
            "dismiss example-work acme-corp/web#80",
            "restore example-work example-org/web#205",
            "mute example-work repo acme-corp/web",
            "read m1",
            "place example-work example-org/api#407 review waiting",
        ])
        XCTAssertEqual(view.data.failure, "Couldn't restore: Pull request not found")
    }

    /// The search field's clear button (DESIGN.md, "Search field"): shown
    /// while there is text; it clears the text of what shows (the tab's or
    /// the Dismissed list's) and puts the keyboard in the field.
    func testTheClearButtonClearsTheTextOfWhatShows() async {
        let view = await loaded()
        view.openTab(.review)
        XCTAssertFalse(view.showsSearchClear, "no text: no button")
        view.setSearch("retry")
        view.data.setSearch("old", .tab(.mine))
        XCTAssertTrue(view.showsSearchClear)
        XCTAssertFalse(view.searchFocused)
        view.clearSearch()
        XCTAssertEqual(view.search, "")
        XCTAssertFalse(view.showsSearchClear)
        XCTAssertTrue(view.searchFocused, "the field takes the keyboard")
        XCTAssertEqual(view.data.search(.tab(.mine)), "old", "another tab's text stays")
        // The Dismissed list's own text.
        view.searchFocused = false
        view.openDismissedList()
        view.setSearch("infra")
        view.data.setSearch("keep", .tab(.review))
        XCTAssertTrue(view.showsSearchClear)
        view.clearSearch()
        XCTAssertEqual(view.data.search(.dismissed), "")
        XCTAssertEqual(view.data.search(.tab(.review)), "keep", "the tab's text stays")
        XCTAssertTrue(view.searchFocused)
        view.leaveSearch()
        XCTAssertFalse(view.searchFocused)
    }

    /// Main.html: "Couldn't dismiss: daemon not running".
    func testADismissShowsAtOnceAndComesBackWhenTheDaemonIsAway() async {
        let view = await loaded()
        view.openTab(.review)
        api.operationDelay = 100_000_000
        api.refuse["dismiss"] = DaemonError.unreachable(SocketError.closed)
        view.select(.header(card: "T1"))
        view.press(.delete)
        XCTAssertFalse(view.sections[3].matching.contains { $0.id == "T1" }, "gone from Inbox at once")
        XCTAssertEqual(view.dismissedCount, 3)
        XCTAssertEqual(view.data.cards.first { $0.id == "T1" }?.dismissExpiresAt, T0 + 7 * 86_400)
        XCTAssertNil(view.selection)
        try? await Task.sleep(nanoseconds: 200_000_000)
        await settle()
        XCTAssertEqual(calls("dismiss"), ["dismiss example-work example-org/api#407"])
        XCTAssertTrue(view.sections[3].matching.contains { $0.id == "T1" }, "back where it was")
        XCTAssertEqual(view.data.failure, "Couldn't dismiss: daemon not running")
        // The next operation clears the band.
        api.refuse = [:]
        api.operationDelay = 0
        view.perform(.restore(card: "X1"))
        XCTAssertNil(view.data.failure)
        await settle()
        XCTAssertEqual(calls("restore"), ["restore example-work example-org/web#205"])
    }

    func testAMoveWaitsInPlaceForTheAnswerAndTheNextList() async throws {
        let view = await loaded()
        view.openTab(.review)
        api.operationDelay = 200_000_000
        view.select(.header(card: "T3"))
        view.press(.moveTo(.doing))
        XCTAssertEqual(view.sections[2].cards.map(\.id), ["R1", "T3"], "at once, at the end of Doing")
        XCTAssertEqual(view.selection, .header(card: "T3"), "the selection follows the card")
        // A list read meanwhile (an account_changed) does not take it back.
        view.data.reload()
        await settle()
        XCTAssertEqual(view.sections[2].cards.map(\.id), ["R1", "T3"])
        // The daemon moved it: the list after the answer has it there.
        var moved = sampleCards()
        moved[3].placement = review(.doing, 1)
        api.cards = moved
        try await Task.sleep(nanoseconds: 300_000_000)
        await settle()
        XCTAssertEqual(calls("place"), ["place example-work example-org/docs#88 review doing"])
        XCTAssertEqual(lists().count, 3, "read again after the answer")
        XCTAssertEqual(view.sections[2].cards.map(\.id), ["R1", "T3"])
        api.clearCalls()
        api.operationDelay = 0
        view.select(.header(card: "T4"))
        view.press(.reorder(up: true))
        await settle()
        XCTAssertEqual(calls("place"), ["place example-work example-org/api#415 review inbox before example-org/web#230"],
                       "`before` names the PR")
    }

    func testDraggingACardPlacesItInBothSurfaces() async {
        let popover = await loaded()
        popover.openTab(.review)
        let window = popover.data.list(.window)
        window.openTab(.review)
        api.operationDelay = 100_000_000
        popover.beginDrag("T4")
        XCTAssertEqual(popover.dragOver(.card("T1", lowerHalf: false)), DropTarget(section: "review|inbox", position: .top), "the first card")
        XCTAssertEqual(popover.dragOver(.card("T2", lowerHalf: false)), DropTarget(section: "review|inbox", position: .before("T2")))
        // Done takes a drop anywhere, by its own order: no position.
        XCTAssertEqual(popover.dragOver(.header("review|done")), DropTarget(section: "review|done", position: .byDefault))
        XCTAssertEqual(popover.dragOver(.card("D1", lowerHalf: true)), DropTarget(section: "review|done", position: .byDefault))
        XCTAssertTrue(popover.drop(.card("D1", lowerHalf: true)))
        XCTAssertEqual(window.sections[0].cards.map(\.id), ["T4", "D1"], "newest entry first, in the window too")
        try? await Task.sleep(nanoseconds: 200_000_000)
        await settle()
        // And out of Done again, onto a heading: the top of the section.
        popover.beginDrag("T4")
        XCTAssertTrue(popover.drop(.header("review|doing")))
        XCTAssertNil(popover.dragging)
        XCTAssertEqual(window.sections[2].cards.map(\.id), ["T4", "R1"], "the window shows it too")
        try? await Task.sleep(nanoseconds: 200_000_000)
        await settle()
        XCTAssertEqual(calls("place"), [
            "place example-work example-org/api#415 review done",
            "place example-work example-org/api#415 review doing top",
        ])
        // A drop where the card already is sends nothing.
        api.clearCalls()
        popover.beginDrag("T2")
        XCTAssertTrue(popover.drop(.card("T3", lowerHalf: false)))
        await settle()
        XCTAssertEqual(calls("place"), [])
    }

    func testMuteFromTheMenuShowsGrayAtOnceAndKeepsTheMutes() async {
        let view = await loaded()
        view.openTab(.review)
        api.mutes = Mutes(repos: ["example-org/web"])
        api.refuse["mute"] = nil
        view.perform(.mute(.repo, "example-org/web"))
        XCTAssertTrue(view.data.cards[0].isMuted)
        await settle()
        XCTAssertEqual(calls("mute"), ["mute example-work repo example-org/web"])
        XCTAssertEqual(view.data.mutes, Mutes(repos: ["example-org/web"]))
        api.refuse["unmute"] = DaemonError(code: .notFound, message: "Not muted")
        view.perform(.unmute(.user, "example-bot"))
        await settle()
        XCTAssertEqual(view.data.failure, "Couldn't unmute: Not muted")
        XCTAssertTrue(view.data.cards[6].isMuted, "back to muted")
        // A mute made elsewhere (Settings, the CLI) comes with
        // `account_changed`: the mutes are read again.
        api.mutes = Mutes(repos: ["example-org/web"], users: ["alice"])
        api.clearCalls()
        model.handle(.accountChanged(view.data.account!))
        await settle()
        XCTAssertTrue(calls("mutes_get").count >= 1)
        XCTAssertEqual(view.data.mutes, Mutes(repos: ["example-org/web"], users: ["alice"]))
    }

    func testTheVerbsOfTheBand() async {
        let view = await loaded()
        view.openTab(.review)
        api.refuse["place"] = DaemonError(code: .invalid, message: "Invalid")
        view.perform(.place(PlaceMove(card: "N1", target: .mine(.inbox), position: .byDefault, verb: .add)))
        await settle()
        XCTAssertEqual(view.data.failure, "Couldn't add: Invalid")
        view.perform(.place(PlaceMove(card: "M2", target: .none, position: .byDefault, verb: .remove)))
        await settle()
        XCTAssertEqual(view.data.failure, "Couldn't remove: Invalid")
        view.select(.header(card: "T1"))
        view.press(.reorder(up: false))
        await settle()
        XCTAssertEqual(view.data.failure, "Couldn't move: Invalid")
    }

    func testOpeningOpensAndReads() async {
        let view = await loaded()
        view.openTab(.review)
        view.select(.header(card: "T1"))
        view.press(.open)
        view.perform(.expandRows(card: "T1"))
        view.select(.row(id: "D", card: "T1"))
        view.press(.open)
        await settle()
        XCTAssertEqual(opener.opened.map(\.absoluteString), ["https://github.com/p/T1", "https://github.com/c/D"])
        XCTAssertEqual(calls("read"), ["read D"], "a header opens the PR only")
    }

    func testRightClickSelectsReadsAndOffersTheMenu() async {
        let view = await loaded()
        view.openTab(.review)
        let menu = view.rightClick(.row(id: "A", card: "T1"))
        XCTAssertEqual(view.selection, .row(id: "A", card: "T1"))
        XCTAssertEqual(menu.compactMap { $0?.title }, ["Open on GitHub", "Copy link", "Mute @al", "Mark this pull request as read", "Mark tab as read"],
                       "the folded row D of the card is still unread")
        view.perform(.copyLink("https://github.com/c/A"))
        await settle()
        XCTAssertEqual(calls("read"), ["read A"])
        XCTAssertEqual(calls("mutes_get"), ["mutes_get example-work"], "a row's menu reads the mutes once")
        XCTAssertEqual(copier.copied, ["https://github.com/c/A"])
    }

    /// The right-click reads the row before the menu is made: on a card
    /// whose only unread row it was, the pull request item does not show.
    func testARowMenuLeavesOutThePullRequestItemWhenTheRowWasTheLastUnread() async {
        let view = await loaded()
        view.openTab(.mine)
        let menu = view.rightClick(.row(id: "m1", card: "M1"))
        XCTAssertEqual(menu.compactMap { $0?.title }, ["Open on GitHub", "Copy link"],
                       "m1 was the card's and the tab's only unread row")
    }

    func testMarkAllAsReadSendsTheRowsOfTheTab() async {
        let view = await loaded()
        view.openTab(.mine)
        view.press(.markAllRead)
        await settle()
        XCTAssertEqual(calls("read"), ["read m1"], "only the tab's; never read_all")
        view.openTab(.review)
        view.setSearch("example-bot")
        view.perform(.markAllRead)
        await settle()
        XCTAssertEqual(
            calls("read"), ["read m1", "read A,D,t7"],
            "every colored unread row of the tab, the mention on a muted card the Filter hides and cards the search hides too; not t6, gray"
        )
        XCTAssertFalse(api.calls.contains { $0.hasPrefix("read_all") })
    }

    func testTabsAreKeptPerSurfaceAndCountTheirUnreadCards() async {
        let popover = await loaded()
        let window = popover.data.list(.window)
        XCTAssertEqual(popover.tab, .all)
        popover.openTab(.review)
        window.openTab(.mine)
        XCTAssertEqual(popover.unreadCount(.all), 3)
        XCTAssertEqual(popover.unreadCount(.review), 2)
        XCTAssertEqual(popover.unreadCount(.mine), 1)
        let store = UIStateStore(defaults: defaults)
        XCTAssertEqual(store.lastTab(account: "1000001", surface: .popover), .review)
        XCTAssertEqual(store.lastTab(account: "1000001", surface: .window), .mine)
        let again = AccountViewModel(account: "1000001", app: model)
        XCTAssertEqual(again.list(.popover).tab, .review)
        XCTAssertEqual(again.list(.window).tab, .mine)
        popover.press(.tab(.mine))
        XCTAssertEqual(popover.tab, .mine)
        XCTAssertEqual(window.tab, .mine)
    }

    func testTheDismissedListHasItsOwnSearchAndKeepsIt() async {
        let view = await loaded()
        model.surfaceOpened(.popover, account: "1000001")
        view.openTab(.review)
        view.setSearch("retry")
        view.openDismissedList()
        XCTAssertTrue(view.showingDismissed)
        XCTAssertEqual(view.search, "", "its own search")
        XCTAssertEqual(view.dismissedCards.map(\.id), ["X2", "X1"])
        XCTAssertEqual(view.rowsToRead, [])
        view.setSearch("bastion infra")
        XCTAssertEqual(view.dismissedCards.map(\.id), [], "no match")
        view.setSearch("infra")
        XCTAssertEqual(view.dismissedCards.map(\.id), ["X2"])
        view.select(.header(card: "X2"))
        view.press(.delete)
        await settle()
        XCTAssertEqual(calls("restore"), ["restore example-work acme-corp/infra#55"])
        view.press(.back)
        XCTAssertFalse(view.showingDismissed)
        XCTAssertEqual(view.search, "retry", "the tab's search stays")
        view.openDismissedList()
        XCTAssertEqual(view.search, "infra", "closing the list keeps its search (DESIGN.md, \"Dismissed list\")")
        view.setSearch("zzz-none")
        view.press(.tab(.all))
        XCTAssertFalse(view.showingDismissed, "⌘1 opens the tab")
        view.openDismissedList()
        model.surfaceClosed(.popover, account: "1000001")
        XCTAssertFalse(view.showingDismissed, "the next opening shows the tab")
        XCTAssertEqual(view.data.search(.dismissed), "zzz-none", "closing the popover keeps it")
        XCTAssertEqual(view.data.search(.tab(.review)), "retry")
        view.openDismissedList()
        XCTAssertEqual(view.search, "zzz-none")
        XCTAssertEqual(view.dismissedCards.map(\.id), [], "and it still applies")
    }

    func testSearchIsPerTabAndKeptWhenThePopoverCloses() async {
        let view = await loaded()
        model.surfaceOpened(.popover, account: "1000001")
        view.press(.find)
        XCTAssertTrue(view.searchFocused)
        view.setSearch("retry")
        view.openTab(.mine)
        XCTAssertEqual(view.search, "", "Mine has its own")
        view.openTab(.all)
        XCTAssertEqual(view.search, "retry")
        view.leaveSearch()
        XCTAssertFalse(view.searchFocused)
        XCTAssertEqual(view.search, "retry", "↓ keeps the text")
        view.searchFocused = true
        view.clearSearch()
        XCTAssertEqual(view.search, "", "Esc clears it")
        XCTAssertTrue(view.searchFocused, "and stays in the field")
        view.setSearch("x")
        model.surfaceClosed(.popover, account: "1000001")
        XCTAssertEqual(view.search, "x", "closing the popover keeps it")
        XCTAssertFalse(view.searchFocused)
        model.surfaceOpened(.popover, account: "1000001")
        XCTAssertEqual(view.search, "x", "the next opening shows it")
        XCTAssertFalse(view.searchFocused, "the field does not take the keyboard")
        view.setSearch("")
        XCTAssertEqual(view.search, "", "the clear button empties it")
        XCTAssertEqual(UIStateStore(defaults: defaults).searches(account: "1000001"), [:], "nothing left saved")
    }

    /// DESIGN.md, "Surface form": a window that loses the focus and takes
    /// it back keeps the search field's focus; closing it leaves the field.
    func testAWindowTakingTheFocusBackKeepsTheSearchFieldsFocus() async {
        let popover = await loaded()
        let window = popover.data.list(.window)
        model.surfaceDisplayed(.window, account: "1000001", true)
        model.surfaceOpened(.window, account: "1000001")
        window.searchFocused = true
        model.surfaceClosed(.window, account: "1000001")
        model.surfaceOpened(.window, account: "1000001")
        XCTAssertTrue(window.searchFocused, "another app took the focus, then the window")
        model.surfaceDisplayed(.window, account: "1000001", false)
        XCTAssertFalse(window.searchFocused, "the window closed")
    }

    /// DESIGN.md, "Search field" and "Keyboard": with no item in the list, ↓
    /// in the search field stays there, and no hint offers ↓ or ↑↓.
    func testWithNoItemTheArrowsAreNotOffered() async {
        let view = await loaded()
        view.setSearch("zzz-no-such-text")
        XCTAssertTrue(view.items.isEmpty)
        view.searchFocused = true
        XCTAssertEqual(view.hints, [KeyHint("esc", "Clear")])
        let down = KeyPress(keyCode: KeyPress.downArrow)
        XCTAssertEqual(KeyRules.decide(down, inSearch: true, hasSearchText: true, hasItems: false), .pass)
        XCTAssertEqual(KeyRules.decide(down, inSearch: true, hasSearchText: true, hasItems: true), .leaveSearch)
        view.leaveSearch()
        XCTAssertFalse(view.hints.contains { $0.text == "Move" })
        view.setSearch("")
        XCTAssertTrue(view.hints.contains { $0.text == "Move" })
    }

    /// DESIGN.md, "Keyboard": with no item, the list side still offers ⇧R
    /// and ⌘F, and the search field with no text offers Esc to go there
    /// (the key itself: `SelectionKeyTests`).
    func testAnEmptyListOffersMarkAllReadAndSearchAndTheFieldOffersEscList() async {
        let view = await loaded()
        view.setSearch("zzz-no-such-text")
        XCTAssertEqual(view.hints, [KeyHint("\u{21E7}R", "Mark tab read"), KeyHint("\u{2318}F", "Search")])
        view.searchFocused = true
        view.setSearch("")
        view.toggleStatus(.open)
        view.toggleStatus(.draft)
        view.toggleStatus(.merged)
        view.toggleStatus(.closed)
        XCTAssertTrue(view.items.isEmpty)
        XCTAssertEqual(view.hints, [KeyHint("esc", "List")])
    }

    /// No hints while a confirmation sheet shows: only its ⏎ and Esc work.
    func testNoHintsWhileASheetShows() async {
        let view = await loaded()
        view.openTab(.review)
        view.select(.header(card: "T1"))
        XCTAssertFalse(view.hints.isEmpty)
        view.perform(.confirmDismiss(card: "N1"))
        XCTAssertEqual(view.hints, [])
        view.answerDismiss(false)
        XCTAssertFalse(view.hints.isEmpty)
    }

    /// Opening and closing the Dismissed list keep the search field's
    /// focus, as switching tabs does.
    func testTheDismissedListKeepsTheSearchFieldsFocus() async {
        let view = await loaded()
        view.searchFocused = true
        view.openTab(.review)
        XCTAssertTrue(view.searchFocused)
        view.openDismissedList()
        XCTAssertTrue(view.searchFocused)
        view.closeDismissedList()
        XCTAssertTrue(view.searchFocused)
        view.openDismissedList()
        view.press(.tab(.mine))
        XCTAssertTrue(view.searchFocused, "⌘3 from the Dismissed list")
        XCTAssertFalse(view.showingDismissed)
    }

    /// With no owner the surface shows no list and no search field: ⌘F,
    /// ⌘1–3 and ⌘A do nothing.
    func testWithNoListTheListKeysDoNothing() async {
        let view = model.viewModel("200001").list(.popover)
        XCTAssertFalse(view.showsList)
        view.press(.find)
        XCTAssertFalse(view.searchFocused)
        let tab = view.tab
        view.press(.tab(tab == .mine ? .all : .mine))
        XCTAssertEqual(view.tab, tab)
        let shown = await loaded()
        XCTAssertTrue(shown.showsList)
    }

    /// `⌥↑↓ Reorder` only while ⌥↑ or ⌥↓ moves the card, one card or
    /// several: not for a card alone among the section's cards shown.
    func testReorderIsOfferedOnlyWhenItMoves() async {
        let view = await loaded()
        view.openTab(.review)
        guard let section = view.sections.first(where: { $0.accepts && !$0.isDone && $0.matching.count > 1 }),
              let first = section.matching.first else { return XCTFail("a section with two cards") }
        view.select(.header(card: first.id))
        XCTAssertTrue(view.hints.contains { $0.text == "Reorder" })
        view.setSearch(first.title)
        XCTAssertEqual(view.sections.first(where: { $0.key == section.key })?.matching.map(\.id), [first.id])
        XCTAssertFalse(view.hints.contains { $0.text == "Reorder" }, "alone after the search")
        view.press(.reorder(up: false))
        await settle()
        XCTAssertEqual(calls("place"), [], "and the key does nothing")
        view.setSearch("")
        view.click(card: section.matching[1].id, extent: .toggle)
        XCTAssertEqual(view.selectedCards.cards.count, 2)
        XCTAssertEqual(view.hints.contains { $0.text == "Reorder" }, section.matching.count > 2,
                       "two cards selected: they move past a third one only")
        for card in section.matching.dropFirst(2) { view.click(card: card.id, extent: .toggle) }
        XCTAssertEqual(Set(view.selectedCards.cards), Set(section.matching.map(\.id)))
        XCTAssertFalse(view.hints.contains { $0.text == "Reorder" }, "every card of the section selected: nothing to pass")
    }

    /// Mark tab as read leaves gray rows: with only those left, it cannot be
    /// pressed nor is it in the menus, and the pull request item still
    /// reads them.
    func testGrayRowsStayForTheTabAndGoWithTheirCard() async {
        api.appliesReads = true
        let view = await loaded()
        view.openTab(.review)
        view.perform(.markAllRead)
        await settle()
        guard let gray = view.data.cards.first(where: { $0.tab == .review && $0.rows.contains(where: \.isGrayUnread) }) else {
            return XCTFail("a Review card with a gray unread row")
        }
        XCTAssertFalse(view.canMarkAllRead, "only gray rows left")
        XCTAssertFalse(PopoverLogic.readEntries([gray], selected: false, canMarkAllRead: view.canMarkAllRead).compactMap { $0?.title }
            .contains(PopoverLogic.tabReadTitle))
        api.clearCalls()
        view.perform(.markRead(cards: [gray.id]))
        await settle()
        XCTAssertEqual(calls("read "), ["read " + gray.rows.filter(\.unread).map(\.id).joined(separator: ",")])
        XCTAssertFalse(view.data.cards.first { $0.id == gray.id }!.rows.contains(where: \.unread))
    }

    /// The pull request item reads every unread row of the card, those
    /// folded under `+ N more` too, and no other card's.
    func testMarkAsReadReadsTheCardOnly() async {
        api.appliesReads = true
        let view = await loaded()
        view.openTab(.review)
        guard let card = view.data.cards.first(where: { c in c.rows.filter(\.unread).count > 1 }) else {
            return XCTFail("a card with two unread rows")
        }
        let others = view.data.cards.filter { $0.id != card.id }.flatMap(\.rows).filter(\.unread).map(\.id)
        let mine = card.rows.filter(\.unread).map(\.id)
        XCTAssertTrue(card.rows.dropFirst(Listing.rowsShown).contains(where: \.unread), "an unread row folded under + N more")
        view.perform(.markRead(cards: [card.id]))
        await settle()
        XCTAssertEqual(calls("read "), ["read " + mine.joined(separator: ",")])
        XCTAssertFalse(view.data.cards.first { $0.id == card.id }!.rows.contains(where: \.unread))
        XCTAssertEqual(view.data.cards.filter { $0.id != card.id }.flatMap(\.rows).filter(\.unread).map(\.id), others)
    }

    /// DESIGN.md, "Search field": the search text is kept like the Filter:
    /// per tab and for the Dismissed list, per account, shared by the
    /// popover and the window, kept when they close and after a restart.
    func testTheSearchTextIsTheAccountsSharedAndKept() async {
        let popover = await loaded()
        let window = popover.data.list(.window)
        model.surfaceDisplayed(.window, account: "1000001", true)
        model.surfaceOpened(.window, account: "1000001")
        popover.openTab(.review)
        window.openTab(.review)
        window.setSearch("retry")
        XCTAssertEqual(popover.search, "retry", "the window's text is the popover's")
        XCTAssertEqual(popover.sections.flatMap { $0.matching.map(\.id) }, window.sections.flatMap { $0.matching.map(\.id) })
        popover.openTab(.mine)
        popover.setSearch("api")
        XCTAssertEqual(window.search, "retry", "per tab")
        window.openTab(.mine)
        XCTAssertEqual(window.search, "api")
        window.openDismissedList()
        window.setSearch("infra")
        XCTAssertEqual(popover.search, "api", "the Dismissed list has its own")
        popover.openDismissedList()
        XCTAssertEqual(popover.search, "infra", "shared too")
        popover.closeDismissedList()
        model.surfaceClosed(.window, account: "1000001")
        XCTAssertEqual(window.search, "infra", "losing the focus keeps it")
        model.surfaceDisplayed(.window, account: "1000001", false)
        XCTAssertFalse(window.showingDismissed, "closing the window closes its Dismissed list")
        XCTAssertEqual(window.search, "api", "closing the window keeps the texts")
        XCTAssertEqual(popover.data.search(.dismissed), "infra")
        model.surfaceClosed(.popover, account: "1000001")

        // Another account has its own.
        let other = model.viewModel("200001")
        XCTAssertEqual(other.search(.tab(.review)), "")
        other.setSearch("dark", .tab(.review))
        XCTAssertEqual(popover.data.search(.tab(.review)), "retry")

        // A restart: a new store over the same UserDefaults.
        let store = UIStateStore(defaults: defaults)
        XCTAssertEqual(
            store.searches(account: "1000001"), [.tab(.review): "retry", .tab(.mine): "api", .dismissed: "infra"]
        )
        XCTAssertEqual(store.searches(account: "200001"), [.tab(.review): "dark"])
        let again = AppModel(
            api: api, store: UIStateStore(defaults: defaults), opener: opener, notifier: notifier, copier: copier, clock: { T0 }
        )
        let data = AccountViewModel(account: "1000001", app: again)
        let restarted = data.list(.popover)
        restarted.openTab(.review)
        XCTAssertEqual(restarted.search, "retry")
        restarted.openTab(.all)
        XCTAssertEqual(restarted.search, "")
        restarted.openDismissedList()
        XCTAssertEqual(restarted.search, "infra")
        withExtendedLifetime((again, data)) {}
    }

    func testFoldsAndExpansionsAreKeptPerSectionAndShared() async {
        let popover = await loaded()
        popover.data.setFilter(ListFilter(muted: .show), tab: .review)
        popover.openTab(.review)
        popover.perform(.toggleMore("review|inbox"))
        XCTAssertEqual(popover.sections[3].foldLine, "Show less")
        popover.perform(.toggleSection("review|waiting"))
        let window = popover.data.list(.window)
        window.openTab(.review)
        XCTAssertEqual(window.sections[3].cards.count, 7, "the expansion is the account's")
        XCTAssertTrue(window.sections[1].collapsed)
        model.surfaceOpened(.popover, account: "1000001")
        model.surfaceClosed(.popover, account: "1000001")
        XCTAssertEqual(popover.sections[3].foldLine, "Show less", "kept across openings")
        let store = UIStateStore(defaults: defaults)
        XCTAssertEqual(store.expanded(account: "1000001"), ["review|inbox"])
        XCTAssertEqual(store.collapsed(account: "1000001"), ["review|waiting"])
        popover.select(.more("review|inbox"))
        popover.press(.open)
        XCTAssertEqual(popover.sections[3].foldLine, "+ 2 more PRs")
        XCTAssertEqual(popover.selection, .more("review|inbox"))
        XCTAssertEqual(store.expanded(account: "1000001"), [])
    }

    /// DESIGN.md, "Rows in a card": "+ N more" stays expanded until `Show
    /// less`, across closing, kept per account and PR and shared by the
    /// popover and the window; forgotten once the card is gone.
    func testRowsStayExpandedUntilShowLess() async {
        let view = await loaded()
        view.openTab(.review)
        view.select(.moreRows(card: "T1"))
        view.press(.open)
        XCTAssertEqual(view.expandedRows, ["T1"])
        XCTAssertEqual(view.selection, .header(card: "T1"))
        XCTAssertTrue(view.items.contains(.olderActivity(card: "T1")))
        XCTAssertEqual(view.items.last { $0.owningCard == "T1" }, .lessRows(card: "T1"), "Show less ends the rows")
        view.select(.olderActivity(card: "T1"))
        view.press(.open)
        XCTAssertEqual(opener.opened.map(\.absoluteString), ["https://github.com/p/T1"])
        model.surfaceOpened(.popover, account: "1000001")
        model.surfaceClosed(.popover, account: "1000001")
        XCTAssertEqual(view.expandedRows, ["T1"], "closing keeps it")
        XCTAssertEqual(view.data.list(.window).expandedRows, ["T1"], "the window shares it")
        let store = UIStateStore(defaults: defaults)
        XCTAssertEqual(store.expandedRows(account: "1000001"), ["T1"])
        XCTAssertEqual(AccountViewModel(account: "1000001", app: model).expandedRows, ["T1"], "read back")
        view.select(.lessRows(card: "T1"))
        XCTAssertEqual(view.selectedCards.cards, ["T1"], "Show less selects its card")
        view.press(.open)
        XCTAssertEqual(view.expandedRows, [])
        XCTAssertEqual(view.selection, .moreRows(card: "T1"), "+ N more takes the place of Show less")
        XCTAssertEqual(store.expandedRows(account: "1000001"), [])
        view.perform(.expandRows(card: "T1"))
        api.cards = sampleCards().filter { $0.id != "T1" }
        view.data.reload()
        await settle()
        XCTAssertEqual(store.expandedRows(account: "1000001"), [], "the card is gone")
    }

    /// DESIGN.md, "Row body": `more` and `less` keep the selection and the
    /// unread state; the state is kept per account and row until `less`,
    /// and forgotten when the row is gone.
    func testRowBodiesExpandUntilLess() async {
        let view = await loaded()
        view.openTab(.review)
        view.select(.header(card: "T2"))
        view.perform(.toggleBody(row: "A"))
        XCTAssertEqual(view.expandedBodies, ["A"])
        XCTAssertEqual(view.selection, .header(card: "T2"), "the selection stays")
        await settle()
        XCTAssertEqual(calls("read"), [], "not read")
        XCTAssertEqual(view.data.list(.window).expandedBodies, ["A"])
        let store = UIStateStore(defaults: defaults)
        XCTAssertEqual(store.expandedBodies(account: "1000001"), ["A"])
        model.surfaceOpened(.popover, account: "1000001")
        model.surfaceClosed(.popover, account: "1000001")
        XCTAssertEqual(view.expandedBodies, ["A"], "kept across closing")
        view.perform(.toggleBody(row: "A"))
        XCTAssertEqual(view.expandedBodies, [])
        view.perform(.toggleBody(row: "B"))
        var gone = sampleCards()
        gone[1].rows.remove(at: 1)
        api.cards = gone
        view.data.reload()
        await settle()
        XCTAssertEqual(store.expandedBodies(account: "1000001"), [], "the row was deleted")
    }

    func testGroupOrdersAreKeptAndNewRepositoriesComeLast() async {
        let view = await loaded()
        let data = view.data
        XCTAssertEqual(data.repositories, ["acme-corp/infra", "acme-corp/web", "example-org/api", "example-org/docs", "example-org/web"])
        data.moveGroups(.repository, from: [4], to: 0)
        XCTAssertEqual(data.groups(.repository).first?.title, "example-org/web")
        // DESIGN.md, "All", "Group by": Status starts as Merged, Closed,
        // Open, Draft until the user changes it.
        XCTAssertEqual(data.groups(.status).map(\.title), ["Merged", "Closed", "Open", "Draft"])
        data.moveGroups(.status, from: [1], to: 0)
        XCTAssertEqual(data.groups(.status).map(\.title), ["Closed", "Merged", "Open", "Draft"])
        api.cards = sampleCards() + [card("Q", pr: "aaa/first#1")]
        data.reload()
        await settle()
        XCTAssertEqual(data.repositories.last, "aaa/first", "a new repository comes at the end")
        let store = UIStateStore(defaults: defaults)
        XCTAssertEqual(store.repositories(account: "1000001").first, "example-org/web")
        XCTAssertEqual(store.groupOrders(account: "1000001")[.status], ["closed", "merged", "open", "draft"])
        XCTAssertEqual(AccountViewModel(account: "1000001", app: model).groups(.status).first?.title, "Closed")
    }

    /// 0.4 reads no UI state of 0.3 (DESIGN.md, "Updating from 0.3 and
    /// 0.2").
    func testTheUIStateOf03IsNotRead() {
        let options = try! JSONEncoder().encode(["groupBy": "status", "sort": "recently_added"])
        defaults.set(options, forKey: "popover.filter.1000001")
        defaults.set(["owner:o2": true], forKey: "popover.collapsed.1000001")
        defaults.set(false, forKey: "window.keepOnTop.1000001")
        defaults.set("{{0, 0}, {10, 10}}", forKey: "window.frame.1000001")
        let store = UIStateStore(defaults: defaults)
        XCTAssertEqual(store.options(account: "1000001"), ListOptions())
        XCTAssertEqual(store.collapsed(account: "1000001"), [])
        XCTAssertTrue(store.keepOnTop(account: "1000001"))
        XCTAssertNil(store.windowFrame(account: "1000001"))
        store.setKeepOnTop(false, account: "1000001")
        XCTAssertEqual(defaults.object(forKey: "v4.window.keepOnTop.1000001") as? Bool, false)
    }

    /// DESIGN.md, "macOS notifications": an individual notification opens
    /// the tab of the PR, clears the search and unfolds the card.
    func testAClickedNotificationShowsTheCard() async {
        let view = await loaded()
        var shown: [String] = []
        model.onShowAccount = { shown.append("\($0) \($1)") }
        view.openTab(.mine)
        view.setSearch("keep")
        view.openTab(.review)
        view.setSearch("nothing")
        view.perform(.toggleSection("review|inbox"))
        let note = DaemonNotification(id: "n", type: .single, account: "1000001", pr: "example-org/api#402", url: "https://github.com/x", title: "t")
        model.handle(.notify(note))
        XCTAssertEqual(notifier.shown, [note])
        model.notificationClicked(type: .single, account: "1000001", url: "https://github.com/x", pr: "example-org/api#402")
        XCTAssertEqual(shown, ["1000001 popover"])
        XCTAssertEqual(view.data.filter(.review).muted, .show, "T7 is muted: Review's Muted goes to Show to show it")
        XCTAssertEqual(view.data.filter(.all), ListFilter(), "the other tabs' Filters stay")
        XCTAssertEqual(view.tab, .review)
        XCTAssertEqual(view.search, "")
        XCTAssertEqual(view.data.list(.window).data.search(.tab(.review)), "", "the account's text: the window's too")
        XCTAssertEqual(UIStateStore(defaults: defaults).searches(account: "1000001"), [.tab(.mine): "keep"], "and the saved one")
        XCTAssertEqual(view.data.search(.tab(.mine)), "keep", "the other tabs' texts stay")
        XCTAssertEqual(view.selection, .header(card: "T7"))
        XCTAssertTrue(view.sections[3].cards.contains { $0.id == "T7" }, "unfolded and expanded")
        XCTAssertEqual(opener.opened, [], "no browser, no read")
        XCTAssertEqual(calls("read"), [])
        // A PR without a placement opens All; a dismissed one only its tab.
        model.notificationClicked(type: .single, account: "1000001", url: nil, pr: "acme-corp/web#80")
        XCTAssertEqual(view.tab, .all)
        XCTAssertEqual(view.selection, .header(card: "N1"))
        model.notificationClicked(type: .single, account: "1000001", url: nil, pr: "acme-corp/infra#55")
        XCTAssertEqual(view.tab, .review)
        XCTAssertNil(view.selection)
        // With the window open, the window shows it.
        model.surfaceDisplayed(.window, account: "1000001", true)
        model.notificationClicked(type: .single, account: "1000001", url: nil, pr: "example-org/api#421")
        XCTAssertEqual(shown.last, "1000001 window")
        XCTAssertEqual(view.data.list(.window).selection, .header(card: "M1"))
        model.notificationClicked(type: .summary, account: "200001", url: nil)
        XCTAssertEqual(shown.last, "200001 popover", "the popover form: its popover")
        // A summary with the window open: the window comes to the front,
        // never closed (DESIGN.md, "macOS notifications").
        model.notificationClicked(type: .summary, account: "1000001", url: nil)
        XCTAssertEqual(shown.last, "1000001 window")
    }

    /// The notification came before the list: the card shows once it is
    /// read.
    func testANotificationBeforeTheListShowsTheCardWhenItComes() async {
        model.onShowAccount = { _, _ in }
        api.cards = sampleCards()
        model.notificationClicked(type: .single, account: "1000001", url: nil, pr: "acme-corp/web#77")
        let view = model.viewModel("1000001").list(.popover)
        XCTAssertNil(view.selection)
        view.data.reload()
        await settle()
        XCTAssertEqual(view.tab, .mine)
        XCTAssertEqual(view.selection, .header(card: "M2"))
    }

    func testThePlacementTagOpensItsTab() async {
        let view = await loaded()
        view.perform(.showInTab(card: "M2"))
        XCTAssertEqual(view.tab, .mine)
        XCTAssertEqual(view.selection, .header(card: "M2"))
    }

    func testRefreshShowsProgressUntilTheAnswer() async {
        model.refresh("1000001")
        XCTAssertEqual(model.refreshing, ["1000001"])
        await settle()
        XCTAssertEqual(model.refreshing, [])
        XCTAssertEqual(api.calls.last, "refresh example-work")
    }

    /// ⌘R (DESIGN.md, "Keyboard"): Refresh, but nothing while the account's
    /// refresh still runs.
    func testCommandRRefreshesUnlessARefreshRuns() async {
        api.clearCalls()
        model.refreshByKey("1000001")
        XCTAssertEqual(model.refreshing, ["1000001"])
        model.refreshByKey("1000001")
        await settle()
        XCTAssertEqual(api.calls.filter { $0.hasPrefix("refresh") }, ["refresh example-work"], "once")
        model.refreshByKey("1000001")
        await settle()
        XCTAssertEqual(api.calls.filter { $0.hasPrefix("refresh") }.count, 2, "again once the first answered")
    }

    func testTheDaysToKeepFollowTheSetting() async {
        api.config["dismissed_keep_days"] = .int(3)
        await model.loadConfig()
        XCTAssertEqual(model.keepDays, 3)
        model.handle(.configChanged(key: "dismissed_keep_days", value: .int(10)))
        XCTAssertEqual(model.keepDays, 10)
        let view = await loaded()
        view.perform(.dismiss(card: "N1"))
        XCTAssertEqual(view.data.cards.first { $0.id == "N1" }?.dismissExpiresAt, T0 + 10 * 86_400)
    }

    /// Opening reads the list at once; the open state is not sent to the
    /// daemon (DESIGN.md, "Wire format").
    func testOpeningReadsTheListAtOnce() async throws {
        let list = model.viewModel("1000001").list(.popover)
        // Closed with the keyboard in the search field.
        model.surfaceOpened(.popover, account: "1000001")
        list.searchFocused = true
        model.surfaceClosed(.popover, account: "1000001")
        await settle()
        api.clearCalls()
        model.surfaceDisplayed(.popover, account: "1000001", true, opening: true)
        model.surfaceOpened(.popover, account: "1000001")
        XCTAssertFalse(list.searchFocused, "the search field does not take the keyboard on open")
        await settle()
        XCTAssertEqual(lists().count, 1)
        XCTAssertEqual(api.calls.filter { $0.hasPrefix("popover") }, [])
    }

    /// `show_labels` (DESIGN.md, "Card", "GitHub labels"): read at
    /// connection; a `config_changed` turns the label line and the search
    /// of label names off at once, so a card matched only by a label hides
    /// and leaves the selection while the search text stays.
    func testShowLabelsFollowsConfigChangedAtOnce() async {
        api.config["show_labels"] = .bool(false)
        await model.loadConfig()
        XCTAssertFalse(model.showLabels)
        model.handle(.configChanged(key: "show_labels", value: .bool(true)))
        XCTAssertTrue(model.showLabels)
        var cards = sampleCards()
        let index = cards.firstIndex { $0.id == "T2" }!
        cards[index].labels = [PRLabel(name: "needs-triage-zq", color: "ededed")]
        let view = await loaded(cards)
        view.openTab(.review)
        view.setSearch("triage-zq")
        XCTAssertEqual(view.sections.flatMap(\.cards).map(\.id), ["T2"])
        XCTAssertEqual(view.sections.count, 4, "every section, the others with their frame")
        XCTAssertTrue(view.showLabels)
        view.select(.header(card: "T2"))
        model.handle(.configChanged(key: "show_labels", value: .bool(false)))
        XCTAssertFalse(view.showLabels)
        XCTAssertEqual(view.sections, [], "no card matches without the label names")
        XCTAssertEqual(view.emptyText, "Nothing matches")
        XCTAssertNil(view.selection, "the card no longer shown leaves the selection")
        XCTAssertEqual(view.search, "triage-zq", "the search text stays")
        model.handle(.configChanged(key: "show_labels", value: .bool(true)))
        XCTAssertEqual(view.sections.flatMap(\.cards).map(\.id), ["T2"], "on again: it matches again")
    }

    func testTextSizeKeysSendConfigSetAndStopAtTheEnds() async {
        api.config["text_size"] = .int(17)
        await model.loadConfig()
        XCTAssertEqual(model.textSize, 17)
        model.changeTextSize(.larger)
        await settle()
        XCTAssertEqual(model.textSize, 18)
        api.clearCalls()
        model.changeTextSize(.larger)
        await settle()
        XCTAssertEqual(api.calls, [], "⌘= at 18 sends nothing")
        model.changeTextSize(.reset)
        await settle()
        XCTAssertEqual(api.calls, ["config_set text_size int(12)"])
        model.handle(.configChanged(key: "text_size", value: .int(9)))
        XCTAssertEqual(model.textSize, 9, "config_changed applies at once")
        api.clearCalls()
        model.changeTextSize(.smaller)
        await settle()
        XCTAssertEqual(api.calls, [], "⌘− at 9 sends nothing")
    }

    // MARK: Copy

    func testCommandCCopiesTheLinkAndTheMenuHasNoCopy() async {
        let view = await loaded()
        view.openTab(.review)
        XCTAssertFalse(view.rightClick(.header(card: "T1")).compactMap { $0?.title }.contains("Copy"))
        view.press(.copy)
        view.select(.row(id: "A", card: "T1"))
        view.press(.copy)
        view.select(.section("review|inbox"))
        view.press(.copy)
        XCTAssertEqual(copier.copied, ["https://github.com/p/T1", "https://github.com/c/A"], "nothing for a heading")
    }

    func testKeepOnTopIsKeptPerAccount() {
        let view = model.viewModel("1000001").list(.popover)
        XCTAssertTrue(view.data.keepOnTop, "on by default")
        view.data.toggleKeepOnTop()
        XCTAssertFalse(view.data.keepOnTop)
        XCTAssertFalse(UIStateStore(defaults: defaults).keepOnTop(account: "1000001"))
        XCTAssertTrue(model.viewModel("200001").keepOnTop)
        XCTAssertFalse(AccountViewModel(account: "1000001", app: model).keepOnTop, "read back")
    }

    func testPopoverAndWindowShareOneOpenStatePerAccount() async {
        model.surfaceOpened(.popover, account: "1000001")
        model.surfaceOpened(.window, account: "1000001")
        model.surfaceClosed(.popover, account: "1000001")
        XCTAssertTrue(model.isOpen("1000001"), "the window still counts as open")
        model.surfaceClosed(.window, account: "1000001")
        XCTAssertFalse(model.isOpen("1000001"))
        await settle()
        XCTAssertEqual(api.calls.filter { $0.hasPrefix("popover") }, [], "nothing goes to the daemon")
    }

    func testAccountsChangeAndGoAway() {
        var changed = sampleAccount()
        changed.login = "renamed"
        model.handle(.accountChanged(changed))
        XCTAssertEqual(model.account("1000001")?.login, "renamed")
        model.handle(.accountChanged(Account(id: "8800")))
        XCTAssertEqual(model.accounts.map(\.id), ["1000001", "200001", "8800"])
        model.handle(.accountRemoved("200001"))
        XCTAssertEqual(model.accounts.map(\.id), ["1000001", "8800"])
        model.handle(.unknown("later"))
        XCTAssertEqual(model.accounts.count, 2)
    }

    func testTheKeychainDialogShowsOnceAndAgainAfterAFailedRetry() async {
        var dialogs: [KeychainDialog] = []
        model.onKeychainDialog = { dialogs.append($0) }
        model.handle(.keychainChanged(.known(.unavailable)))
        model.handle(.snapshot(accounts: [], keychain: .known(.unavailable), dbUnreadable: false))
        XCTAssertEqual(dialogs, [.unavailable])
        XCTAssertEqual(model.keychain, .unavailable)
        api.refreshWarnings = [Warning(kind: .keychainUnavailable)]
        model.keychainAction(.unavailable)
        await settle()
        XCTAssertEqual(api.calls.last, "refresh ")
        XCTAssertEqual(dialogs, [.unavailable, .unavailable], "Retry failed: the same dialog again")
        api.refreshWarnings = []
        model.keychainAction(.unavailable)
        await settle()
        XCTAssertEqual(dialogs.count, 2, "Retry worked")
        model.handle(.keychainChanged(.known(.unreadable)))
        model.keychainAction(.unreadable)
        await settle()
        XCTAssertEqual(api.calls.last, "token_reset")
        XCTAssertEqual(dialogs, [.unavailable, .unavailable, .unreadable])
        model.handle(.keychainChanged(.known(.ok)))
        XCTAssertEqual(model.keychain, .ok)
    }

    func testAccountsGoneFromASnapshotLeaveNoViewModel() {
        _ = model.viewModel("1000001")
        _ = model.viewModel("200001")
        model.surfaceDisplayed(.popover, account: "200001", true)
        model.handle(.snapshot(accounts: [sampleAccount()], keychain: .known(.ok), dbUnreadable: false))
        XCTAssertTrue(model.hasViewModel("1000001"))
        XCTAssertFalse(model.hasViewModel("200001"))
    }

    func testBannerButtons() {
        var settings: [SettingsDestination] = []
        var dialogs: [KeychainDialog] = []
        model.onOpenSettings = { settings.append($0) }
        model.onKeychainDialog = { dialogs.append($0) }
        model.bannerButton(.settings, account: "1000001")
        model.bannerButton(.authorize("https://github.com/orgs/x/sso"), account: "1000001")
        model.bannerButton(.retry, account: "1000001")
        model.bannerButton(.resetTokens, account: nil)
        XCTAssertEqual(settings, [.account("1000001")])
        XCTAssertEqual(opener.opened.map(\.absoluteString), ["https://github.com/orgs/x/sso"])
        XCTAssertEqual(dialogs, [.unavailable, .unreadable])
    }

    func testLaunchAtLoginAppliesTheDefaultOnceAndTheSettingFollows() async throws {
        let store = UIStateStore(defaults: defaults)
        let item = FakeLoginItem(.notRegistered)
        let launch = LaunchAtLogin(service: item, api: api, store: store)
        await launch.applyAtLaunch(runningFromBundle: true)
        XCTAssertEqual(item.calls, ["register"])
        XCTAssertTrue(launch.isOn)

        try await launch.set(false)
        await settle()
        XCTAssertEqual(api.config["launch_at_login"], .bool(false), "the setting follows the status")
        await launch.applyAtLaunch(runningFromBundle: true)
        XCTAssertEqual(item.calls, ["register", "unregister"], "the default is not applied again")

        item.registerResult = .requiresApproval
        try await launch.set(true)
        await settle()
        XCTAssertTrue(launch.isOn, "waiting for approval counts as on")
        XCTAssertEqual(api.config["launch_at_login"], .bool(true))

        let fresh = FakeLoginItem(.notRegistered)
        let (other, otherSuite) = testDefaults()
        defer { other.removePersistentDomain(forName: otherSuite) }
        await LaunchAtLogin(service: fresh, api: api, store: UIStateStore(defaults: other)).applyAtLaunch(runningFromBundle: false)
        XCTAssertEqual(fresh.calls, [], "only an app bundle registers")
    }

    func testAvatarsLoadOnceAndFailuresStayEmpty() async {
        let loader = FakeImages()
        let avatars = AvatarStore(loader: loader)
        avatars.request("https://avatars.example/a")
        avatars.request("https://avatars.example/a")
        avatars.request("https://avatars.example/fail")
        avatars.request("file:///etc/passwd")
        avatars.request(nil)
        await settle()
        XCTAssertEqual(avatars.image(for: "https://avatars.example/a"), Data([1]))
        XCTAssertNil(avatars.image(for: "https://avatars.example/fail"))
        avatars.request("https://avatars.example/fail")
        await settle()
        XCTAssertEqual(loader.loads.sorted(), ["https://avatars.example/a", "https://avatars.example/fail"])
    }

    func testOnlyHttpsAvatarsAreLoaded() async {
        let loader = FakeImages()
        let avatars = AvatarStore(loader: loader)
        avatars.request("http://avatars.example/plain")
        avatars.request("https://avatars.example/secure")
        await settle()
        XCTAssertEqual(loader.loads, ["https://avatars.example/secure"])
        XCTAssertNil(avatars.image(for: "http://avatars.example/plain"))
        XCTAssertEqual(avatars.image(for: "https://avatars.example/secure"), Data([1]))
    }

    func testAFailedAvatarIsTriedAgainLater() async {
        let loader = FakeImages()
        var now = Date(timeIntervalSince1970: 0)
        let avatars = AvatarStore(loader: loader, retryAfter: 300, clock: { now })
        avatars.request("https://avatars.example/fail")
        await settle()
        avatars.request("https://avatars.example/fail")
        await settle()
        XCTAssertEqual(loader.loads.count, 1, "not right away")
        now = now.addingTimeInterval(301)
        avatars.request("https://avatars.example/fail")
        await settle()
        XCTAssertEqual(loader.loads.count, 2)
    }
}

final class FakeImages: ImageLoading, @unchecked Sendable {
    private let lock = NSLock()
    private var log: [String] = []

    var loads: [String] {
        lock.lock()
        defer { lock.unlock() }
        return log
    }

    func load(_ url: URL) async throws -> Data {
        lock.withLock { log.append(url.absoluteString) }
        if url.absoluteString.contains("fail") { throw URLError(.badServerResponse) }
        return Data([1])
    }
}

/// The menu bar dot, decided by the app (DESIGN.md, "How unread clears"):
/// a colored unread row that was not an unread row of the account the last
/// time a screen of it was open.
@MainActor
final class MenuBarDotTests: XCTestCase {
    var defaults: UserDefaults!
    var suite = ""
    var api: FakeAPI!
    var model: AppModel!
    let account = "1000001"
    let pr = "example-org/api#1"

    override func setUp() async throws {
        (defaults, suite) = testDefaults()
        api = FakeAPI()
        api.cards = []
        model = makeModel()
        model.handle(.snapshot(accounts: [sampleAccount()], keychain: .known(.ok), dbUnreadable: false))
        await settle()
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suite)
    }

    func makeModel() -> AppModel {
        AppModel(api: api, store: UIStateStore(defaults: defaults), opener: FakeOpener(), notifier: FakeNotifier(), clock: { T0 })
    }

    var dot: Bool { model.dots.contains(account) }

    func list(_ cards: [Card], hidden: [HiddenCard] = [], held: [String] = []) async {
        api.cards = cards
        api.hidden = hidden
        api.heldRows = held
        model.handle(.accountChanged(sampleAccount()))
        await settle()
    }

    func open() async {
        model.surfaceDisplayed(.popover, account: account, true, opening: true)
        model.surfaceOpened(.popover, account: account)
        await settle()
    }

    func close() {
        model.surfaceClosed(.popover, account: account)
        model.surfaceDisplayed(.popover, account: account, false)
    }

    func pr1(_ rows: [Row], muted: [MuteReason] = [], dismissed: Bool = false) -> Card {
        card("P1", pr: pr, muted: muted, rows: rows, dismissedAt: dismissed ? T0 - 10 : nil, expires: dismissed ? T0 + 86_400 : nil)
    }

    func unread(_ id: String, muted: Bool = false, kind: RowKind = .comment) -> Row {
        row(id, pr: pr, kind: kind, unread: true, muted: muted)
    }

    /// A new row while closed raises the dot, also on an account no screen
    /// shows; reading it elsewhere (the CLI) takes it down at the next list.
    func testANewRowWhileClosedAndItsReadElsewhere() async {
        XCTAssertFalse(dot, "nothing saved: the first list counts as seen")
        await list([pr1([unread("M1", kind: .mentioned)])])
        XCTAssertTrue(dot, "a mention that was not there")
        XCTAssertFalse(model.isDisplayed(.popover, account: account), "no screen shows the account")
        await list([pr1([row("M1", pr: pr, kind: .mentioned)])])
        XCTAssertFalse(dot, "read with the CLI: gone at the next list")
    }

    /// Opening takes the dot down at once; nothing raises it while open; the
    /// unread rows left at the close raise nothing.
    func testOpenAndClose() async {
        await list([pr1([unread("A")])])
        XCTAssertTrue(dot)
        await open()
        XCTAssertFalse(dot)
        await list([pr1([unread("A"), unread("B")])])
        XCTAssertFalse(dot, "a new row while open")
        close()
        XCTAssertFalse(dot)
        await list([pr1([unread("A"), unread("B")])])
        XCTAssertFalse(dot, "A and B were seen")
        await list([pr1([unread("A"), unread("B"), unread("C")])])
        XCTAssertTrue(dot, "C came after the close")
    }

    /// The window counts as open while it has the focus, like the popover.
    func testTheWindowWhileItCountsAsOpen() async {
        model.surfaceDisplayed(.window, account: account, true, opening: true)
        model.surfaceOpened(.window, account: account)
        await settle()
        await list([pr1([unread("A")])])
        XCTAssertFalse(dot)
        model.surfaceClosed(.window, account: account)
        await list([pr1([unread("A"), unread("B")])])
        XCTAssertTrue(dot, "the window shows, but no longer counts as open")
    }

    /// A row that was unread at the last open comes back by Restore or
    /// Unmute: no dot. A row that came gray while closed turns blue by an
    /// Unmute: the dot.
    func testRestoreAndUnmute() async {
        let other = card("P2", pr: "example-org/api#2", rows: [row("G1", pr: "example-org/api#2", unread: true, muted: true)], dismissedAt: T0 - 10, expires: T0 + 86_400)
        await open()
        await list([pr1([unread("D1")], dismissed: true), other])
        close()
        // Restore of P1, Unmute of G1's card: both rows were seen.
        await list([pr1([unread("D1")]), card("P2", pr: "example-org/api#2", rows: [row("G1", pr: "example-org/api#2", unread: true)])])
        XCTAssertFalse(dot, "seen at the last open")
        // A gray row arrives while closed, then its PR is unmuted.
        await list([pr1([unread("D1"), unread("N1", muted: true)], muted: [.pr])])
        XCTAssertFalse(dot, "gray rows raise nothing")
        await list([pr1([unread("D1"), unread("N1")])])
        XCTAssertTrue(dot, "N1 turned blue and was not seen")
    }

    /// Rows the daemon kept out of the cards at the last open existed: a
    /// disabled owner enabled again, a PR readable again (`hidden`) and a
    /// List turned back on (`held_rows`) raise no dot for them. A row that
    /// came while closed still does.
    func testRowsKeptOutOfTheCardsExisted() async {
        let other = "example-org/api#2"
        await open()
        await list(
            [pr1([unread("A")])],
            hidden: [HiddenCard(id: "P2", rowIds: ["H1"])],
            held: ["A", "L1"]
        )
        close()
        // The owner enabled again, or the PR readable again: P2 is listed.
        await list([pr1([unread("A")]), card("P2", pr: other, rows: [row("H1", pr: other, unread: true)])], held: ["A", "H1", "L1"])
        XCTAssertFalse(dot, "H1 existed in a hidden PR")
        // The List turned back on: L1 shows in its card.
        await list(
            [pr1([unread("A"), unread("L1")]), card("P2", pr: other, rows: [row("H1", pr: other, unread: true)])],
            held: ["A", "H1", "L1"]
        )
        XCTAssertFalse(dot, "L1 existed under a List that was off")
        // A row made while P2 was hidden was not there at the open.
        await list(
            [pr1([unread("A"), unread("L1")]), card("P2", pr: other, rows: [row("H1", pr: other, unread: true), row("H2", pr: other, unread: true)])],
            held: ["A", "H1", "H2", "L1"]
        )
        XCTAssertTrue(dot, "H2 came while closed")
    }

    /// A muted card's mention is colored; a dismissed card's rows count for
    /// nothing.
    func testWhatCounts() async {
        await list([pr1([unread("X")], dismissed: true)])
        XCTAssertFalse(dot, "a dismissed card")
        await list([pr1([unread("X"), unread("Y", muted: true)], dismissed: true)])
        XCTAssertFalse(dot)
        await list([pr1([unread("M", muted: true, kind: .mentioned)], muted: [.author])])
        XCTAssertTrue(dot, "a mention on a muted card")
    }

    /// What was seen is saved per account: a new launch compares its first
    /// list with it. Removing the account forgets it.
    func testItSurvivesARelaunchAndGoesWithTheAccount() async {
        await open()
        await list([pr1([unread("A")])])
        close()
        XCTAssertEqual(UIStateStore(defaults: defaults).seenRows(account: account), ["A"])
        model = makeModel()
        api.cards = [pr1([unread("A")])]
        model.handle(.snapshot(accounts: [sampleAccount()], keychain: .known(.ok), dbUnreadable: false))
        await settle()
        XCTAssertFalse(dot, "A was seen before the quit")
        model = makeModel()
        api.cards = [pr1([unread("A"), unread("B")])]
        model.handle(.snapshot(accounts: [sampleAccount()], keychain: .known(.ok), dbUnreadable: false))
        await settle()
        XCTAssertTrue(dot, "B came while the app was not running")
        model.handle(.accountRemoved(account))
        XCTAssertFalse(dot)
        XCTAssertNil(UIStateStore(defaults: defaults).seenRows(account: account))
    }

    func testTheRules() {
        let cards = [
            card("A", rows: [row("1", pr: "p", unread: true), row("2", pr: "p", unread: true, muted: true), row("3", pr: "p")]),
            card("B", rows: [row("4", pr: "q", unread: true)], dismissedAt: T0, expires: T0 + 1),
        ]
        XCTAssertEqual(
            MenuBarDot.knownRows(cards: cards, hidden: [HiddenCard(id: "C", rowIds: ["5"])], heldRows: ["1", "6"]),
            ["1", "2", "3", "4", "5", "6"], "read or not, dismissed cards, hidden PRs and List-off rows too"
        )
        XCTAssertEqual(MenuBarDot.coloredRows(cards), ["1"])
        XCTAssertTrue(MenuBarDot.shows(cards: cards, seen: []))
        XCTAssertFalse(MenuBarDot.shows(cards: cards, seen: ["1"]))
    }
}
