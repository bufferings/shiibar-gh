// The Filter (DESIGN.md, "Filter", "All", "Review", "Mine", "Section
// size", "What a press does": "Hidden cards and places", "Selection and
// operating on several cards", "How unread clears", "macOS notifications",
// "First run, failure and empty", "Saved state"),
// without a screen. No test waits for the 5 seconds of `Unread only`: the
// clock and the timer are the test's (`FakeLingerClock`).

import Combine
import Foundation
@testable import ShiibarGhCore
import XCTest

// MARK: - The settings and what they hide

final class FilterValueTests: XCTestCase {
    /// One card for each status (Mergeable is Open), muted or not, with a
    /// colored unread row or not (a muted card without one has a gray unread
    /// row: hidden by `Unread only` too).
    func grid() -> [Card] {
        var out: [Card] = []
        let states: [StateLabel] = [.open, .mergeable, .draft, .merged, .closed]
        for (i, state) in states.enumerated() {
            for muted in [false, true] {
                for blue in [false, true] {
                    let id = "\(state.rawValue)-\(muted ? "m" : "n")-\(blue ? "b" : "r")"
                    let pr = "example-org/api#\(i * 10 + (muted ? 2 : 0) + (blue ? 1 : 0))"
                    var rows: [Row] = []
                    if blue {
                        rows.append(row(id + "-row", pr: pr, kind: muted ? .mentioned : .comment, unread: true))
                    } else if muted {
                        rows.append(row(id + "-row", pr: pr, unread: true, muted: true))
                    }
                    out.append(card(id, pr: pr, author: muted ? "example-bot" : "al", state: state, muted: muted ? [.author] : [], rows: rows))
                }
            }
        }
        return out
    }

    /// Every combination of Muted (3), the statuses on (the 15 non-empty
    /// sets) and `Unread only` (2): the cards shown.
    func testEveryCombination() {
        let cards = grid()
        XCTAssertEqual(cards.filter(\.hasBlueUnread).count, 10)
        XCTAssertEqual(cards.filter { $0.isMuted && !$0.hasBlueUnread }.allSatisfy(\.hasGrayUnread), true)
        var combinations = 0
        for muted in MuteChoice.allCases {
            for mask in 1..<16 {
                let statuses = Set(PRStatus.allCases.enumerated().filter { mask & (1 << $0.offset) != 0 }.map(\.element))
                for unreadOnly in [false, true] {
                    let filter = ListFilter(muted: muted, statuses: statuses, unreadOnly: unreadOnly)
                    let shown = Listing.shown(cards, tab: .all, visibility: shows(filter)).map(\.id)
                    let expected = cards.filter { card in
                        let status: PRStatus
                        switch card.stateLabel.value {
                        case .draft?: status = .draft
                        case .merged?: status = .merged
                        case .closed?: status = .closed
                        default: status = .open
                        }
                        let byMute = muted == .show || (muted == .hide ? !card.isMuted : card.isMuted)
                        return byMute && statuses.contains(status) && (!unreadOnly || card.hasBlueUnread)
                    }.map(\.id)
                    XCTAssertEqual(shown, expected, "\(muted) \(statuses.map(\.rawValue).sorted()) unread only \(unreadOnly)")
                    combinations += 1
                }
            }
        }
        XCTAssertEqual(combinations, 90)
    }

    /// The status is the one Group by Status uses.
    func testTheStatusIsGroupByStatus() {
        for card in grid() {
            XCTAssertEqual(Listing.status(card).rawValue, Listing.groupKey(card, .status))
        }
        XCTAssertEqual(Listing.status(card("x", state: .mergeable)), .open)
    }

    /// Every status can be off: the Filter then hides every card.
    func testEveryStatusCanBeOff() {
        var filter = ListFilter()
        filter.setStatus(.open, false)
        filter.setStatus(.draft, false)
        filter.setStatus(.merged, false)
        XCTAssertEqual(filter.statuses, [.closed])
        XCTAssertFalse(filter.hidesEveryStatus)
        filter.setStatus(.closed, false)
        XCTAssertEqual(filter.statuses, [], "the last one goes off too")
        XCTAssertTrue(filter.hidesEveryStatus)
        XCTAssertFalse(filter.isDefault)
        XCTAssertTrue(filter.hidesByStatus(card("x")), "every card hidden")
        filter.setStatus(.open, true)
        XCTAssertEqual(filter.statuses, [.open])
        XCTAssertEqual(ListFilter(statuses: []).statuses, [])
    }

    /// The defaults: every status, Muted Hide, not Unread only; ↺ shows
    /// for anything else (DESIGN.md, "Filter").
    func testTheDefaults() {
        XCTAssertTrue(ListFilter().isDefault)
        XCTAssertFalse(ListFilter(muted: .show).isDefault)
        XCTAssertFalse(ListFilter(statuses: [.open]).isDefault)
        XCTAssertFalse(ListFilter(unreadOnly: true).isDefault)
    }

    /// The tooltips are fixed, on and off alike; the accessibility names
    /// add the state (DESIGN.md, "Filter").
    func testTheControlsTextsAndNames() {
        let filter = ListFilter(muted: .hide, statuses: [.open, .draft, .merged], unreadOnly: false)
        XCTAssertEqual(FilterControl.status(.open).toolTip(), "Show open pull requests")
        XCTAssertEqual(FilterControl.status(.draft).toolTip(), "Show draft pull requests")
        XCTAssertEqual(FilterControl.status(.merged).toolTip(), "Show merged pull requests")
        XCTAssertEqual(FilterControl.status(.closed).toolTip(), "Show closed pull requests")
        XCTAssertEqual(FilterControl.muted(.hide).toolTip(), "Hide muted pull requests")
        XCTAssertEqual(FilterControl.muted(.show).toolTip(), "Show muted pull requests")
        XCTAssertEqual(FilterControl.muted(.only).toolTip(), "Show only muted pull requests")
        XCTAssertEqual(FilterControl.unreadOnly.toolTip(), "Unread only")
        XCTAssertEqual(FilterControl.reset.toolTip(), "Reset filters")
        XCTAssertEqual(FilterControl.group.toolTip(groupBy: .repository), "Group by: Repository")
        XCTAssertEqual(FilterControl.group.toolTip(groupBy: .none), "Group by: None")
        XCTAssertEqual(FilterControl.status(.closed).accessibilityName(filter: filter), "Show closed pull requests, off")
        XCTAssertEqual(FilterControl.status(.open).accessibilityName(filter: filter), "Show open pull requests, on")
        XCTAssertEqual(FilterControl.muted(.hide).accessibilityName(filter: filter), "Hide muted pull requests, selected")
        XCTAssertEqual(FilterControl.muted(.show).accessibilityName(filter: filter), "Show muted pull requests", "a part not chosen")
        XCTAssertEqual(FilterControl.unreadOnly.accessibilityName(filter: filter), "Unread only, off")
        XCTAssertEqual(FilterControl.unreadOnly.accessibilityName(filter: ListFilter(unreadOnly: true)), "Unread only, on")
        XCTAssertEqual(FilterControl.reset.accessibilityName(filter: filter), "Reset filters")
        XCTAssertEqual(FilterControl.group.accessibilityName(filter: filter, groupBy: .status), "Group by: Status")
    }

    /// A press: a toggle flips (the last status on too), a part is chosen,
    /// ↺ goes back to the defaults; Group changes nothing.
    func testAPressOnAControl() {
        let filter = ListFilter(muted: .show, statuses: [.closed], unreadOnly: true)
        XCTAssertEqual(FilterControl.status(.closed).pressed(filter).statuses, [], "the last one on goes off")
        XCTAssertEqual(FilterControl.status(.open).pressed(filter).statuses, [.open, .closed])
        XCTAssertEqual(FilterControl.muted(.only).pressed(filter).muted, .only)
        XCTAssertFalse(FilterControl.unreadOnly.pressed(filter).unreadOnly)
        XCTAssertEqual(FilterControl.reset.pressed(filter), ListFilter())
        XCTAssertEqual(FilterControl.group.pressed(filter), filter)
        XCTAssertTrue(FilterControl.status(.closed).isOn(filter))
        XCTAssertFalse(FilterControl.status(.open).isOn(filter))
        XCTAssertTrue(FilterControl.muted(.show).isOn(filter))
        XCTAssertTrue(FilterControl.unreadOnly.isOn(filter))
        XCTAssertFalse(FilterControl.reset.isOn(filter))
    }

    func testTheSettingsReadBack() throws {
        let filter = ListFilter(muted: .only, statuses: [.merged, .open], unreadOnly: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let data = try encoder.encode(filter)
        XCTAssertEqual(String(data: data, encoding: .utf8), #"{"muted":"only","statuses":["open","merged"],"unreadOnly":true}"#)
        XCTAssertEqual(try JSONDecoder().decode(ListFilter.self, from: data), filter)
        let odd = Data(#"{"muted":"maybe","statuses":["later"]}"#.utf8)
        XCTAssertEqual(try JSONDecoder().decode(ListFilter.self, from: odd), ListFilter(), "unknown values: the defaults")
        let none = Data(#"{"muted":"hide","statuses":[]}"#.utf8)
        XCTAssertEqual(try JSONDecoder().decode(ListFilter.self, from: none).statuses, [], "every status off is kept")
    }

    /// The tab opened to select a card: only what hides it changes.
    func testRevealingChangesOnlyWhatHidesTheCard() {
        let muted = card("m", muted: [.author], rows: [row("r", pr: "example-org/api#m", unread: true, muted: true)])
        let plain = card("p", state: .merged)
        let custom = ListFilter(muted: .hide, statuses: [.open, .draft], unreadOnly: false)
        XCTAssertEqual(custom.revealing(muted), ListFilter(muted: .show, statuses: [.open, .draft]), "Hide: Show")
        XCTAssertEqual(custom.revealing(plain), ListFilter(muted: .hide, statuses: [.open, .draft, .merged]), "its status on")
        XCTAssertEqual(ListFilter(muted: .only).revealing(plain), ListFilter(muted: .show, statuses: [.open, .draft, .merged, .closed]))
        XCTAssertEqual(ListFilter(muted: .only).revealing(muted), ListFilter(muted: .only), "Only shows a muted card: it stays Only")
        XCTAssertEqual(ListFilter(unreadOnly: true).revealing(plain), ListFilter(), "read: Unread only off")
        XCTAssertEqual(ListFilter(muted: .show, unreadOnly: true).revealing(muted), ListFilter(muted: .show), "gray rows only: hidden by Unread only")
    }
}

// MARK: - The lists the Filter makes

final class FilterListTests: XCTestCase {
    /// The tab's unread count ignores the Filter and the search.
    func testTheUnreadCountsIgnoreTheFilter() {
        let cards = sampleCards()
        XCTAssertEqual(Listing.unreadCount(cards, tab: .review), 2, "T1 and the hidden T7 (a mention)")
        XCTAssertEqual(Listing.unreadCount(cards, tab: .all), 3, "T1, T7 and M1")
        // The function takes no Filter: whatever it hides, the count stays.
        XCTAssertEqual(Listing.shown(cards, tab: .review, visibility: shows(ListFilter(statuses: [.merged]))).count, 1)
    }

    /// The line of hidden unread pull requests: it shows while the Filter
    /// hides a card with a colored unread row, with what hides them in the
    /// Filter row's order, a card hidden by two settings naming both; never
    /// by Unread only; the search plays no part; only the tab given; one
    /// text without a number (DESIGN.md, "Filter", "Hidden unread").
    func testTheHiddenUnreadLine() {
        let cards = sampleCards()
        XCTAssertEqual(Listing.hiddenUnread(cards, tab: .review, filter: mutedHidden), HiddenUnread(hiders: ["Muted"]),
                       "T7's unread mention, hidden by Hide")
        XCTAssertEqual(Listing.hiddenUnread(cards, tab: .review, filter: mutedShown), .none)
        let merged = Listing.hiddenUnread(cards, tab: .review, filter: ListFilter(muted: .show, statuses: [.merged]))
        XCTAssertTrue(merged.hiders.contains("Open"), "T1, hidden by its status: \(merged)")
        XCTAssertFalse(merged.hiders.contains("Muted"), "Show hides nothing")
        XCTAssertEqual(Listing.hiddenUnread(cards, tab: .review, filter: ListFilter(muted: .show, unreadOnly: true)), .none,
                       "Unread only alone never hides a blue card")
        XCTAssertEqual(Listing.hiddenUnread(cards, tab: .review, filter: ListFilter(muted: .only)).hiders, ["Only muted"], "T1 hidden by Only")
        // T7 hidden by Hide and by its status off: both named, the status
        // first (T1, of the same status, is hidden too).
        let t7 = Listing.status(cards[7])
        let both = Listing.hiddenUnread(cards, tab: .review, filter: ListFilter(muted: .hide, statuses: ListFilter.allStatuses.subtracting([t7])))
        XCTAssertEqual(both, HiddenUnread(hiders: [t7.title, "Muted"]))
        XCTAssertEqual(both.toolTip, "Hidden by: \(t7.title), Muted")
        // Per tab: Mine's M1 is blue, not hidden by Hide.
        XCTAssertEqual(Listing.hiddenUnread(cards, tab: .mine, filter: mutedHidden), .none)
        XCTAssertTrue(Listing.hiddenUnread(cards, tab: .mine, filter: ListFilter(statuses: [.closed])).isShown)
        // Every status off hides every blue card of the tab.
        XCTAssertGreaterThan(Listing.unreadCount(cards, tab: .review), 0)
        XCTAssertTrue(Listing.hiddenUnread(cards, tab: .review, filter: ListFilter(muted: .show, statuses: [])).isShown)
        // A gray unread row does not bring the line.
        var gray = cards
        gray[7].rows[0].unread = false
        XCTAssertEqual(Listing.hiddenUnread(gray, tab: .review, filter: mutedHidden), .none, "T6 has a gray unread row only")
        // A dismissed card does not bring the line.
        var dismissed = cards
        dismissed[7].dismissedAt = T0
        XCTAssertEqual(Listing.hiddenUnread(dismissed, tab: .review, filter: mutedHidden), .none)
        // One text, without a number, however many cards are hidden; none
        // while nothing is hidden.
        XCTAssertEqual(HiddenUnread(hiders: ["Closed"]).text, "Unread pull requests are hidden by the filter")
        XCTAssertEqual(both.text, "Unread pull requests are hidden by the filter")
        XCTAssertFalse(HiddenUnread.none.isShown)
        XCTAssertNil(HiddenUnread.none.text)
    }

    /// Headings, "+ N more PRs" and groups count what the Filter shows.
    func testHeadingsFoldsAndGroupsFollowTheFilter() {
        let open = ListFilter(muted: .show, statuses: [.open])
        let inbox = layout(.review, filter: open)[3]
        XCTAssertEqual(inbox.detail, "7 PRs")
        let merged = layout(.review, filter: ListFilter(muted: .show, statuses: [.merged, .closed]))
        XCTAssertEqual(merged.map(\.detail), ["1 PR", "0 PRs", "0 PRs", "0 PRs"], "the empty sections stay for a drop")
        XCTAssertEqual(merged.map(\.key), ["review|done", "review|waiting", "review|doing", "review|inbox"])
        XCTAssertNil(merged[3].foldLine)
        // Mine: Review's four sections, the empty ones kept.
        let mine = layout(.mine, filter: ListFilter(statuses: [.closed]))
        XCTAssertEqual(mine.map(\.key), ["mine|done", "mine|waiting", "mine|doing", "mine|inbox"])
        XCTAssertEqual(mine.map(\.matching.count), [1, 0, 0, 0])
        // Unread only: Inbox holds T1 alone; the other sections empty.
        let unread = layout(.review, filter: ListFilter(unreadOnly: true))
        XCTAssertEqual(unread.map(\.detail), ["0 PRs", "0 PRs", "0 PRs", "1 PR"])
        // A Filter that leaves no card: no section at all.
        XCTAssertEqual(layout(.review, filter: ListFilter(muted: .hide, statuses: [.closed])).map(\.key), [])
        // All: groups without a card are not shown.
        let all = layout(.all, filter: ListFilter(muted: .only))
        XCTAssertEqual(all.map(\.title), ["example-org/api", "example-org/web"])
        XCTAssertEqual(all.map(\.detail), ["1 PR", "1 PR"])
        // Six cards fold; with the Filter hiding two of them, they do not.
        let six = (0..<6).map { card("F\($0)", placement: review(.inbox, $0), rows: $0 < 4 ? [row("f\($0)", pr: "example-org/api#F\($0)", unread: true)] : []) }
        XCTAssertEqual(layout(.review, cards: six, filter: mutedHidden)[3].foldLine, "+ 1 more PR")
        XCTAssertNil(layout(.review, cards: six, filter: ListFilter(unreadOnly: true))[3].foldLine)
    }

    /// An empty tab: `Nothing matches` when it has a card and there is a
    /// search or a Filter off its defaults; its own text otherwise, with no
    /// card at all whatever the search and the Filter.
    func testTheEmptyTexts() {
        let none: [Card] = []
        XCTAssertEqual(Listing.emptyText(loaded: true, tab: .all, cards: none, search: "", visibility: shows(mutedHidden), labels: true), EmptyState.all)
        XCTAssertEqual(Listing.emptyText(loaded: true, tab: .all, cards: none, search: "x", visibility: shows(mutedHidden), labels: true), EmptyState.all,
                       "no card at all: the tab's own text, search text too")
        XCTAssertEqual(Listing.emptyText(loaded: true, tab: .mine, cards: none, search: "", visibility: shows(ListFilter(unreadOnly: true)), labels: true),
                       EmptyState.mine, "no card at all: the tab's own text, Filter changed too")
        XCTAssertEqual(Listing.emptyText(loaded: true, tab: .review, cards: none, search: " ", visibility: shows(mutedHidden), labels: true), EmptyState.review,
                       "white space is no search")
        let cards = sampleCards()
        XCTAssertEqual(
            Listing.emptyText(loaded: true, tab: .review, cards: cards, search: "", visibility: shows(ListFilter(statuses: [.closed])), labels: true),
            EmptyState.nothingMatches
        )
        XCTAssertNil(Listing.emptyText(loaded: true, tab: .review, cards: cards, search: "", visibility: shows(ListFilter(unreadOnly: true)), labels: true))
        // Muted Show alone, every card muted… none here: Mine with Only.
        XCTAssertEqual(
            Listing.emptyText(loaded: true, tab: .mine, cards: cards, search: "", visibility: shows(ListFilter(muted: .only)), labels: true),
            EmptyState.nothingMatches
        )
    }

    /// Cards the Filter hides are hidden cards: drops and ⌥↑↓ land among
    /// the cards shown (DESIGN.md, "Hidden cards and places").
    func testHiddenCardsAndPlaces() {
        // Inbox: A (open), B (merged, hidden by Status), C, D (draft, hidden), E.
        let cards = [
            card("A", placement: review(.inbox, 0)),
            card("B", state: .merged, placement: review(.inbox, 1)),
            card("C", placement: review(.inbox, 2)),
            card("D", state: .draft, placement: review(.inbox, 3)),
            card("E", placement: review(.inbox, 4)),
        ]
        let s = layout(.review, cards: cards, filter: ListFilter(statuses: [.open]))
        XCTAssertEqual(s[3].matching.map(\.id), ["A", "C", "E"])
        XCTAssertEqual(CardDrop.target(.card("A", lowerHalf: false), sections: s)?.position, .top, "above B too")
        XCTAssertEqual(CardDrop.target(.card("C", lowerHalf: false), sections: s)?.position, .before("C"), "B stays above")
        XCTAssertEqual(CardDrop.target(.card("C", lowerHalf: true), sections: s)?.position, .before("E"), "D stays above")
        XCTAssertEqual(CardDrop.target(.card("E", lowerHalf: true), sections: s)?.position, .bottom)
        XCTAssertEqual(CardDrop.reorder(cards[2], up: true, refs: s[3].matching)?.position, .top, "⌥↑ past V1")
        XCTAssertEqual(CardDrop.reorder(cards[0], up: false, refs: s[3].matching)?.position, .before("E"))
        // Move to …: `at` by default, in the whole section.
        let plan = MultiRules.plan(.move(.review(.waiting)), cards: [cards[2]])
        XCTAssertEqual(plan.moves.map(\.position), [.bottom])
        let moved = LocalChange.place(PlaceMove(card: "E", target: .review(.inbox), position: .before("C"), verb: .move)).apply(cards)
        XCTAssertEqual(Listing.ranked(moved.filter { $0.sectionKey == "review|inbox" }).map(\.id), ["A", "B", "E", "C", "D"])
    }

    /// Kept cards (`Unread only`) are shown cards: counted, places.
    func testKeptCardsAreShownCards() {
        let cards = sampleCards()
        let filter = ListFilter(unreadOnly: true)
        let kept = layout(.review, cards: cards, filter: filter, kept: ["T2"])
        XCTAssertEqual(kept[3].matching.map(\.id), ["T1", "T2"])
        XCTAssertEqual(kept[3].detail, "2 PRs")
        XCTAssertEqual(CardDrop.target(.card("T1", lowerHalf: true), sections: kept)?.position, .before("T2"))
        XCTAssertEqual(layout(.review, cards: cards, filter: ListFilter(statuses: [.merged], unreadOnly: true), kept: ["T2"]).flatMap(\.matching).map(\.id), [],
                       "kept only past Unread only: Status still hides it")
    }
}

// MARK: - `Unread only`'s wait, alone

final class UnreadLingerTests: XCTestCase {
    /// Kept while selected (no time yet).
    func held(_ id: String) -> [String: Double?] {
        var out: [String: Double?] = [:]
        out[id] = .some(nil)
        return out
    }

    func cards(read: Set<String> = []) -> [Card] {
        ["U1", "U2", "U3"].enumerated().map { i, id in
            card(id, pr: "example-org/api#\(id)", placement: review(.inbox, i),
                 rows: [row(id.lowercased(), pr: "example-org/api#\(id)", unread: !read.contains(id))])
        } + [card("R", pr: "example-org/api#R", placement: review(.inbox, 3))]
    }

    func testTheWait() {
        var linger = UnreadLinger(duration: 5)
        let filter = ListFilter(unreadOnly: true)
        XCTAssertFalse(linger.update(cards: cards(), filter: filter, selected: [], now: 0), "first: only what shows is noted")
        XCTAssertTrue(linger.update(cards: cards(read: ["U1"]), filter: filter, selected: ["U1"], now: 1))
        XCTAssertEqual(linger.kept, held("U1"), "selected: held")
        XCTAssertNil(linger.nextDeadline(now: 1))
        linger.update(cards: cards(read: ["U1"]), filter: filter, selected: ["U2"], now: 3)
        XCTAssertEqual(linger.kept, ["U1": 3], "let go at 3: counts from 3, the later one")
        XCTAssertEqual(linger.nextDeadline(now: 3)!, 7.7, accuracy: 1e-9)
        XCTAssertEqual(linger.fading(now: 7.6), [])
        XCTAssertEqual(linger.fading(now: 7.7), ["U1"], "the last 0.3 s")
        XCTAssertEqual(linger.nextDeadline(now: 7.7)!, 8, accuracy: 1e-9)
        XCTAssertEqual(linger.expire(now: 7.9, blocked: false), [])
        XCTAssertEqual(linger.expire(now: 8, blocked: true), [], "a drag or a menu holds it")
        XCTAssertEqual(linger.expire(now: 8, blocked: false), ["U1"])
        XCTAssertEqual(linger.ids, [])
        // Not kept again: it is no longer shown.
        linger.update(cards: cards(read: ["U1"]), filter: filter, selected: ["U1"], now: 9)
        XCTAssertEqual(linger.ids, [])
    }

    func testReadWhileNotSelectedCountsFromTheRead() {
        var linger = UnreadLinger(duration: 5)
        let filter = ListFilter(unreadOnly: true)
        linger.update(cards: cards(), filter: filter, selected: ["U2"], now: 0)
        linger.update(cards: cards(read: ["U1"]), filter: filter, selected: ["U2"], now: 2)
        XCTAssertEqual(linger.kept, ["U1": 2])
        // Selected again, then let go: from the start.
        linger.update(cards: cards(read: ["U1"]), filter: filter, selected: ["U1"], now: 4)
        XCTAssertEqual(linger.kept, held("U1"))
        linger.update(cards: cards(read: ["U1"]), filter: filter, selected: [], now: 6)
        XCTAssertEqual(linger.kept, ["U1": 6])
        // A new colored unread row: an ordinary card again.
        linger.update(cards: cards(), filter: filter, selected: [], now: 7)
        XCTAssertEqual(linger.ids, [])
    }

    func testOffOrResetKeepsNothing() {
        var linger = UnreadLinger(duration: 5)
        linger.update(cards: cards(), filter: ListFilter(), selected: [], now: 0)
        linger.update(cards: cards(read: ["U1"]), filter: ListFilter(), selected: [], now: 1)
        XCTAssertEqual(linger.ids, [], "Unread only off")
        let filter = ListFilter(unreadOnly: true)
        linger.update(cards: cards(), filter: filter, selected: [], now: 2)
        linger.update(cards: cards(read: ["U2"]), filter: filter, selected: [], now: 3)
        XCTAssertEqual(linger.ids, ["U2"])
        linger.reset()
        XCTAssertEqual(linger.ids, [])
        linger.update(cards: cards(read: ["U2", "U3"]), filter: filter, selected: ["U3"], now: 4)
        XCTAssertEqual(linger.ids, [], "after a reset the first update only notes what shows: U3 was read before")
    }
}

// MARK: - The Filter on the surfaces

/// The clock and the timer of `Unread only` (LingerTiming), moved by hand.
@MainActor
final class FakeLingerClock {
    var now: Double = 1000
    private var due: [(at: Double, fire: @MainActor () -> Void)] = []

    var timing: LingerTiming {
        LingerTiming(duration: 5, now: { [unowned self] in self.now }, schedule: { [unowned self] delay, fire in
            MainActor.assumeIsolated { self.due.append((self.now + delay, fire)) }
        })
    }

    /// Moves the time and fires what is due, in order.
    func advance(_ seconds: Double) {
        now += seconds
        while let index = due.indices.filter({ due[$0].at <= now + 1e-9 }).min(by: { due[$0].at < due[$1].at }) {
            let entry = due.remove(at: index)
            entry.fire()
        }
    }
}

@MainActor
final class FilterModelTests: XCTestCase {
    var defaults: UserDefaults!
    var suite = ""
    var api: FakeAPI!
    var model: AppModel!
    var clock: FakeLingerClock!

    override func setUp() async throws {
        (defaults, suite) = testDefaults()
        api = FakeAPI()
        api.appliesReads = true
        clock = FakeLingerClock()
        model = AppModel(
            api: api, store: UIStateStore(defaults: defaults), opener: FakeOpener(), notifier: FakeNotifier(), copier: FakeCopier(),
            failureDuration: 0.8, clock: { T0 }, linger: clock.timing
        )
        model.handle(.snapshot(accounts: [sampleAccount()], keychain: .known(.ok), dbUnreadable: false))
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suite)
    }

    /// Inbox: U1–U3 with a colored unread row each, R read, G with a gray
    /// unread row only; Doing: K (blue); W1 waiting, read.
    func unreadCards() -> [Card] {
        ["U1", "U2", "U3"].enumerated().map { i, id in
            card(id, pr: "example-org/api#\(i + 1)", author: "al", placement: review(.inbox, i),
                 rows: [row(id.lowercased(), pr: "example-org/api#\(i + 1)", actor: "zz", unread: true)])
        } + [
            card("R", pr: "example-org/api#9", placement: review(.inbox, 3)),
            card("G", pr: "example-org/api#8", placement: review(.inbox, 4),
                 rows: [row("g", pr: "example-org/api#8", actor: "bot", unread: true, muted: true)]),
            card("K", pr: "example-org/web#5", placement: review(.doing, 0), rows: [row("k", pr: "example-org/web#5", unread: true)]),
            card("W1", pr: "acme-corp/infra#61", owner: "o3", placement: review(.waiting, 0)),
        ]
    }

    func loaded(_ tab: ListTab, cards: [Card], surface: Surface = .popover) async -> SurfaceListModel {
        api.cards = cards
        let data = model.viewModel("1000001")
        data.reload()
        await settle()
        let list = data.list(surface)
        // Shown, as the popover or the window is while open.
        model.surfaceDisplayed(surface, account: "1000001", true, opening: true)
        list.openTab(tab)
        return list
    }

    /// Shows a surface of the account (opens it), or hides it.
    func show(_ surface: Surface, _ shown: Bool) {
        model.surfaceDisplayed(surface, account: "1000001", shown, opening: true)
    }

    func ids(_ list: SurfaceListModel) -> [String] {
        list.sections.flatMap { $0.matching.map(\.id) }
    }

    func unreadOnly() async -> SurfaceListModel {
        let list = await loaded(.review, cards: unreadCards())
        list.setUnreadOnly(true)
        XCTAssertEqual(ids(list), ["K", "U1", "U2", "U3"])
        return list
    }

    // MARK: Settings per tab, per account

    func testEachTabHasItsOwnFilterKeptPerAccount() async {
        let list = await loaded(.all, cards: sampleCards())
        list.setMuteChoice(.only)
        XCTAssertEqual(list.data.filter(.all).muted, .only)
        XCTAssertEqual(list.data.filter(.review), ListFilter(), "Review is not changed")
        XCTAssertEqual(list.data.filter(.mine), ListFilter())
        list.openTab(.review)
        XCTAssertTrue(list.filter.isDefault)
        list.toggleStatus(.open)
        XCTAssertEqual(list.filter.statuses, [.draft, .merged, .closed])
        let window = list.data.list(.window)
        window.openTab(.review)
        XCTAssertEqual(window.filter, list.filter, "the popover and the window share it")
        let saved = UIStateStore(defaults: defaults).filters(account: "1000001")
        XCTAssertEqual(saved[.all], ListFilter(muted: .only))
        XCTAssertEqual(saved[.review], ListFilter(statuses: [.draft, .merged, .closed]))
        XCTAssertEqual(UIStateStore(defaults: defaults).filters(account: "200001")[.all], ListFilter(), "another account")
        // Group by and the sort are not part of the Filter.
        list.data.setGroupBy(.status)
        list.data.setSort(.recentlyAdded)
        list.openTab(.all)
        XCTAssertEqual(list.filter, ListFilter(muted: .only))
    }

    /// DESIGN.md, "Filter", "Filter row": the controls, left to right: the
    /// statuses, the Muted segment, Unread only, ↺ only while a setting of
    /// what shows differs from its default, Group in All only. The
    /// Dismissed list's row has no Unread only and no Group.
    func testTheControlsOfTheRow() async {
        let list = await loaded(.review, cards: sampleCards())
        let base: [FilterControl] = [
            .status(.open), .status(.draft), .status(.merged), .status(.closed), .muted(.hide), .muted(.show), .muted(.only),
        ]
        XCTAssertTrue(list.showsFilterRow)
        XCTAssertEqual(list.filterControls, base + [.unreadOnly], "Review, the defaults: no ↺, no Group")
        list.setMuteChoice(.show)
        XCTAssertEqual(list.filterControls, base + [.unreadOnly, .reset])
        list.openTab(.all)
        XCTAssertEqual(list.filterControls, base + [.unreadOnly, .group], "All: Group at the end")
        list.toggleStatus(.draft)
        XCTAssertEqual(list.filterControls, base + [.unreadOnly, .reset, .group])
        list.openDismissedList()
        XCTAssertTrue(list.showsFilterRow, "the Dismissed list's row")
        XCTAssertEqual(list.filterControls, base, "no Unread only, no Group; its own Filter at the defaults")
        list.setMuteChoice(.only)
        XCTAssertEqual(list.filterControls, base + [.reset])
        XCTAssertEqual(list.hiddenUnread, .none, "never the line in the Dismissed list")
        list.closeDismissedList()
        list.openTab(.mine)
        XCTAssertEqual(list.filterControls, base + [.unreadOnly], "Mine at the defaults")
    }

    /// ↺ shows only while a setting of the tab shown differs from its
    /// default, and goes when the settings are back to the defaults by hand.
    func testResetShowsOnlyWhileASettingDiffers() async {
        let list = await loaded(.review, cards: sampleCards())
        XCTAssertFalse(list.showsReset, "all defaults: no ↺")
        list.setMuteChoice(.show)
        XCTAssertTrue(list.showsReset)
        list.openTab(.all)
        XCTAssertFalse(list.showsReset, "All's settings are the defaults")
        list.openTab(.review)
        list.setMuteChoice(.hide)
        XCTAssertFalse(list.showsReset, "back to the defaults by hand: ↺ goes")
        list.toggleStatus(.closed)
        XCTAssertTrue(list.showsReset)
        list.toggleStatus(.closed)
        XCTAssertFalse(list.showsReset)
    }

    /// `Reset`: the tab's Status, Muted and Unread only go back to the
    /// defaults. The search text, the other tabs' settings and whether
    /// `Filter` is open stay.
    func testResetReturnsTheTabsSettingsOnly() async {
        let list = await loaded(.review, cards: sampleCards())
        let window = list.data.list(.window)
        list.data.setFilter(ListFilter(muted: .only), tab: .all)
        list.data.setFilter(ListFilter(unreadOnly: true), tab: .mine)
        list.setMuteChoice(.show)
        list.toggleStatus(.merged)
        list.setUnreadOnly(true)
        list.setSearch("api")
        list.resetFilter()
        XCTAssertEqual(list.filter, ListFilter())
        XCTAssertFalse(list.showsReset, "nothing left to reset")
        XCTAssertEqual(list.search, "api", "the search text stays")
        XCTAssertEqual(list.data.filter(.all), ListFilter(muted: .only), "other tabs stay")
        XCTAssertEqual(list.data.filter(.mine), ListFilter(unreadOnly: true))
        XCTAssertEqual(UIStateStore(defaults: defaults).filters(account: "1000001")[.review], ListFilter(), "saved")
        window.openTab(.review)
        XCTAssertEqual(window.filter, ListFilter(), "the window's too")
        // With all defaults there is nothing to reset.
        list.resetFilter()
        XCTAssertEqual(list.filter, ListFilter())
        // In the Dismissed list ↺ resets the list's own Filter only.
        list.setMuteChoice(.show)
        list.openDismissedList()
        list.setMuteChoice(.only)
        XCTAssertEqual(list.data.dismissedFilter, ListFilter(muted: .only))
        list.resetFilter()
        XCTAssertEqual(list.data.dismissedFilter, ListFilter())
        XCTAssertEqual(list.data.filter(.review), ListFilter(muted: .show), "the tab's stays")
    }

    /// `Reset` is a change of the settings: the cards `Unread only` kept
    /// hide at once, and a hidden card leaves the selection.
    func testResetDropsTheKeptCardsAtOnce() async {
        let list = await unreadOnly()
        list.toggleStatus(.closed)
        list.select(.row(id: "u1", card: "U1"))
        await settle()
        list.select(.header(card: "U2"))
        await settle()
        XCTAssertEqual(list.lingering, ["U1"], "read, kept for now")
        list.resetFilter()
        XCTAssertEqual(list.lingering, [], "dropped at once")
        XCTAssertEqual(list.filter, ListFilter())
        XCTAssertTrue(ids(list).contains("R"), "the read cards show again")
        XCTAssertEqual(list.selection, .header(card: "U2"), "a card still shown keeps the selection")
        // Under Unread only again: what shows now is what may be kept next.
        list.setUnreadOnly(true)
        XCTAssertFalse(ids(list).contains("U1"))
        assertSelectionConsistent(list)
    }

    /// The line of hidden unread pull requests of the tab shown only,
    /// whatever the search.
    func testTheHiddenUnreadOfTheTabShown() async {
        let list = await loaded(.review, cards: sampleCards())
        XCTAssertEqual(list.hiddenUnread, HiddenUnread(hiders: ["Muted"]), "T7's mention, hidden")
        list.setSearch("cargo")
        XCTAssertEqual(list.hiddenUnread, HiddenUnread(hiders: ["Muted"]), "the search changes nothing")
        list.openTab(.mine)
        XCTAssertEqual(list.hiddenUnread, .none, "Mine hides nothing blue")
        list.openTab(.review)
        list.setMuteChoice(.show)
        XCTAssertEqual(list.hiddenUnread, .none)
    }

    /// `Reset` under `Nothing matches` only while the default Filter would
    /// show a card the search text matches: not with a search that matches
    /// nothing, with `Unread only` too.
    func testResetOnlyWhenItWouldShowACard() async {
        let list = await loaded(.review, cards: sampleCards())
        list.setUnreadOnly(true)
        list.setMuteChoice(.only)
        list.setSearch("zzz-no-such-text")
        XCTAssertEqual(list.emptyText, EmptyState.nothingMatches)
        XCTAssertFalse(list.offersFilterReset, "the search alone hides every card: Reset would show nothing")
        list.setSearch("")
        for status in PRStatus.allCases where list.filter.statuses.contains(status) { list.toggleStatus(status) }
        XCTAssertTrue(list.offersFilterReset, "Unread only and Muted Only with every status off")
        let none: [Card] = []
        XCTAssertFalse(Listing.resetReveals(tab: .review, cards: none, search: "", labels: true))
        XCTAssertFalse(Listing.dismissedResetReveals(cards: none, search: ""))
    }

    /// The Dismissed list with only muted cards, the default Filter and no
    /// search reads its own text, as a tab does.
    func testADismissedListOfMutedCardsReadsItsOwnText() {
        let muted = sampleCards().filter(\.isMuted).map { card -> Card in
            var card = card
            card.dismissedAt = 100
            return card
        }
        XCTAssertFalse(muted.isEmpty)
        XCTAssertEqual(Listing.dismissedEmptyText(loaded: true, cards: muted, filter: ListFilter(), search: ""), EmptyState.dismissed)
        XCTAssertEqual(Listing.dismissedEmptyText(loaded: true, cards: muted, filter: ListFilter(), search: "x"), EmptyState.nothingMatches)
        XCTAssertNil(Listing.dismissedEmptyText(loaded: true, cards: muted, filter: ListFilter(muted: .show), search: ""))
    }

    /// Every status off: the list is empty, `Nothing matches` with Reset,
    /// which resets that Filter; the same in the Dismissed list.
    func testEveryStatusOffEmptiesTheList() async {
        let list = await loaded(.review, cards: sampleCards())
        XCTAssertFalse(list.offersFilterReset)
        for status in PRStatus.allCases { list.toggleStatus(status) }
        XCTAssertEqual(list.filter.statuses, [])
        XCTAssertTrue(list.offersFilterReset)
        XCTAssertEqual(list.emptyText, EmptyState.nothingMatches)
        XCTAssertTrue(list.sections.flatMap(\.cards).isEmpty)
        list.resetFilter()
        XCTAssertEqual(list.filter, ListFilter())
        XCTAssertFalse(list.offersFilterReset)
        XCTAssertNil(list.emptyText)
    }

    /// ⇧R reads the colored rows of the cards the Filter hides too, the
    /// same whatever the Filter; gray rows stay (t6).
    func testMarkAllReadTakesWhatTheFilterHides() async {
        let list = await loaded(.review, cards: sampleCards())
        let every = ["A", "D", "t7"]
        XCTAssertEqual(list.rowsToRead, every)
        list.setMuteChoice(.only)
        XCTAssertEqual(list.rowsToRead, every, "Muted Only")
        list.setMuteChoice(.hide)
        XCTAssertEqual(list.rowsToRead, every, "Muted Hide")
        list.setUnreadOnly(true)
        XCTAssertEqual(list.rowsToRead, every, "Unread only")
    }

    /// The Dismissed list ignores the Filter.
    func testTheDismissedListIgnoresTheFilter() async {
        let list = await loaded(.review, cards: sampleCards())
        list.setMuteChoice(.only)
        list.setUnreadOnly(true)
        list.openDismissedList()
        XCTAssertEqual(list.dismissedCards.map(\.id), ["X2", "X1"])
        XCTAssertNil(list.emptyText)
        list.setSearch("zzz")
        XCTAssertEqual(list.emptyText, EmptyState.nothingMatches)
        XCTAssertEqual(list.rowsToRead, [])
    }

    // MARK: Selection

    func testAChangeOfTheFilterDeselectsWhatItHides() async {
        let list = await loaded(.review, cards: sampleCards())
        list.select(.header(card: "T1"))
        list.click(card: "T2", extent: .toggle)
        list.click(card: "D1", extent: .toggle)
        list.toggleStatus(.merged)
        XCTAssertEqual(list.selectedCards.cards, ["T1", "T2"], "D1 hidden: deselected")
        list.toggleStatus(.merged)
        XCTAssertEqual(list.selectedCards.cards, ["T1", "T2"], "shown again: not selected again")
        list.setMuteChoice(.only)
        XCTAssertEqual(list.selectedCards.cards, [])
        assertSelectionConsistent(list)
    }

    func testAPRThatChangesStatusLeavesTheSelection() async {
        let list = await loaded(.review, cards: sampleCards())
        list.toggleStatus(.merged)
        list.toggleStatus(.closed)
        list.select(.header(card: "T1"))
        list.click(card: "T2", extent: .toggle)
        api.cards = sampleCards().map { card in
            guard card.id == "T2" else { return card }
            var merged = card
            merged.stateLabel = .known(.merged)
            return merged
        }
        list.data.reload()
        await settle()
        XCTAssertEqual(list.selectedCards.cards, ["T1"])
        assertSelectionConsistent(list)
    }

    // MARK: Opening a tab to select a card

    func testANotificationChangesOnlyWhatHidesTheCard() async {
        let list = await loaded(.all, cards: sampleCards())
        list.data.setFilter(ListFilter(muted: .hide, statuses: [.merged], unreadOnly: true), tab: .review)
        model.notificationClicked(type: .single, account: "1000001", url: nil, pr: "example-org/api#402")
        XCTAssertEqual(list.tab, .review)
        XCTAssertEqual(list.filter, ListFilter(muted: .show, statuses: [.open, .merged], unreadOnly: true),
                       "Mute to Show, Open on; T7 has a blue mention: Unread only stays")
        XCTAssertEqual(list.selection, .header(card: "T7"))
        XCTAssertEqual(list.data.filter(.all), ListFilter(), "other tabs stay")
        // Only shows a muted card: it stays Only.
        list.data.setFilter(ListFilter(muted: .only), tab: .review)
        model.notificationClicked(type: .single, account: "1000001", url: nil, pr: "example-org/api#402")
        XCTAssertEqual(list.filter, ListFilter(muted: .only))
        XCTAssertEqual(list.selection, .header(card: "T7"))
        // A read card under Unread only: Unread only goes off.
        list.data.setFilter(ListFilter(unreadOnly: true), tab: .review)
        model.notificationClicked(type: .single, account: "1000001", url: nil, pr: "example-org/web#230")
        XCTAssertEqual(list.filter, ListFilter())
        XCTAssertEqual(list.selection, .header(card: "T2"))
    }

    func testThePlacementTagClearsTheSearchUnfoldsAndChangesWhatHides() async {
        let list = await loaded(.review, cards: sampleCards())
        list.setSearch("nothing")
        list.perform(.toggleSection("review|inbox"))
        list.toggleStatus(.open)
        list.openTab(.all)
        list.perform(.showInTab(card: "T5"))
        XCTAssertEqual(list.tab, .review)
        XCTAssertEqual(list.search, "")
        XCTAssertEqual(list.filter, ListFilter(), "Open on again; nothing else changed")
        XCTAssertEqual(list.selection, .header(card: "T5"))
        XCTAssertTrue(list.sections[3].cards.contains { $0.id == "T5" }, "Inbox opened")
        assertSelectionConsistent(list)
    }

    // MARK: Saved state

    func testTheFiltersStartFromTheDefaultsAndAreReadBack() {
        // The Show muted of an unreleased development build is not read.
        defaults.set(true, forKey: "v4.showMuted.1")
        let store = UIStateStore(defaults: defaults)
        XCTAssertEqual(store.filters(account: "1"), [.all: ListFilter(), .review: ListFilter(), .mine: ListFilter()])
        XCTAssertEqual(store.dismissedFilter(account: "1"), ListFilter(), "the Dismissed list's: the defaults")
        var filters = store.filters(account: "1")
        filters[.mine] = ListFilter(statuses: [.draft])
        store.setFilters(filters, account: "1")
        XCTAssertEqual(UIStateStore(defaults: defaults).filters(account: "1")[.mine], ListFilter(statuses: [.draft]))
        XCTAssertEqual(UIStateStore(defaults: defaults).filters(account: "1")[.all], ListFilter())
        XCTAssertEqual(UIStateStore(defaults: defaults).filters(account: "2")[.mine], ListFilter(), "per account")
    }

    // MARK: Unread only: a card that becomes read

    func testASelectedCardThatIsReadStaysUntilFiveSecondsAfterTheSelectionLeaves() async {
        let list = await unreadOnly()
        list.select(.row(id: "u2", card: "U2"))
        await settle()
        XCTAssertEqual(list.lingering, ["U2"], "read, selected: kept")
        XCTAssertEqual(list.selection, .row(id: "u2", card: "U2"), "the selection stays")
        clock.advance(60)
        XCTAssertEqual(ids(list), ["K", "U1", "U2", "U3"], "selected: never hides")
        XCTAssertEqual(list.sections[3].detail, "3 PRs", "counted as shown")
        // ↓ to U3's heading: U2 counts from now.
        list.press(.down)
        XCTAssertEqual(list.selection, .header(card: "U3"))
        clock.advance(4.6)
        XCTAssertEqual(list.fading, [])
        clock.advance(0.1)
        XCTAssertEqual(list.fading, ["U2"], "the last 0.3 s")
        XCTAssertTrue(list.lingering.contains("U2"))
        clock.advance(0.3)
        XCTAssertEqual(list.lingering, [])
        XCTAssertEqual(list.fading, [])
        XCTAssertEqual(ids(list), ["K", "U1", "U3"])
        XCTAssertEqual(list.selection, .header(card: "U3"), "the selection stays where it was")
        assertSelectionConsistent(list)
    }

    func testSelectingAgainStartsOverAndANewUnreadRowEndsIt() async {
        let list = await unreadOnly()
        list.select(.row(id: "u1", card: "U1"))
        await settle()
        list.select(.header(card: "U2"))
        clock.advance(3)
        list.select(.header(card: "U1"))
        clock.advance(10)
        XCTAssertEqual(list.lingering, ["U1"])
        list.select(.header(card: "U2"))
        clock.advance(4)
        XCTAssertEqual(list.lingering, ["U1"], "4 s after it was let go again")
        // A new colored unread row: an ordinary card.
        api.cards = unreadCards()
        list.data.reload()
        await settle()
        XCTAssertEqual(list.lingering, [])
        clock.advance(10)
        XCTAssertTrue(ids(list).contains("U1"))
    }

    /// Kept cards are shown: ⌘A takes them.
    func testKeptCardsAreSelectable() async {
        let list = await unreadOnly()
        list.select(.row(id: "u1", card: "U1"))
        await settle()
        list.select(.header(card: "U2"))
        list.press(.selectAll)
        XCTAssertEqual(list.selectedCards.cards, ["K", "U1", "U2", "U3"])
        list.clearSelection()
        clock.advance(5)
        XCTAssertEqual(list.lingering, [], "time counts on through ⌘A and Esc")
    }

    func testTheWholeTabReadByShiftR() async {
        let list = await unreadOnly()
        list.press(.markAllRead)
        await settle()
        XCTAssertEqual(list.lingering, ["K", "U1", "U2", "U3"])
        XCTAssertNil(list.emptyText)
        clock.advance(5)
        XCTAssertEqual(ids(list), [])
        XCTAssertEqual(list.emptyText, EmptyState.nothingMatches)
    }

    /// Read elsewhere (the other surface, the CLI): kept too, including the
    /// cards the search hides, folded or collapsed ones.
    func testCardsReadElsewhereAreKeptEvenWhenNotInView() async {
        let list = await unreadOnly()
        list.setSearch("api#1")
        list.perform(.toggleSection("review|doing"))
        api.cards = unreadCards().map { card in
            var card = card
            if ["U3", "K"].contains(card.id) { card.rows = card.rows.map { var row = $0; row.unread = false; return row } }
            return card
        }
        list.data.reload()
        await settle()
        XCTAssertEqual(list.lingering, ["U3", "K"], "U3: not matching the search; K: collapsed Doing")
        list.setSearch("")
        XCTAssertTrue(ids(list).contains("U3"), "a search change does not stop the count")
        clock.advance(5)
        XCTAssertEqual(list.lingering, [])
        XCTAssertFalse(ids(list).contains("U3"))
    }

    func testTheOtherSurfaceKeepsItsOwn() async {
        let popover = await unreadOnly()
        let window = popover.data.list(.window)
        show(.window, true)
        window.openTab(.review)
        popover.select(.row(id: "u1", card: "U1"))
        await settle()
        XCTAssertEqual(popover.lingering, ["U1"])
        XCTAssertEqual(window.lingering, ["U1"], "the window showed it too: kept there, not selected")
        clock.advance(5)
        XCTAssertEqual(window.lingering, [])
        XCTAssertEqual(popover.lingering, ["U1"], "selected in the popover")
    }

    func testATabSwitchAFilterChangeTheDismissedListAndClosingHideAtOnce() async {
        let list = await unreadOnly()
        list.select(.row(id: "u1", card: "U1"))
        await settle()
        list.openTab(.mine)
        list.openTab(.review)
        XCTAssertEqual(list.lingering, [])
        XCTAssertFalse(ids(list).contains("U1"), "hidden although it was selected")
        XCTAssertNil(list.selection)
        // A Filter change.
        list.select(.row(id: "u2", card: "U2"))
        await settle()
        XCTAssertEqual(list.lingering, ["U2"])
        list.setMuteChoice(.show)
        XCTAssertEqual(list.lingering, [])
        XCTAssertNil(list.selection, "the hidden card's selection goes")
        // The Dismissed list.
        list.select(.row(id: "u3", card: "U3"))
        await settle()
        XCTAssertEqual(list.lingering, ["U3"])
        list.openDismissedList()
        list.closeDismissedList()
        XCTAssertEqual(list.lingering, [])
        XCTAssertEqual(ids(list), ["K"])
        // Closing the popover.
        list.select(.row(id: "k", card: "K"))
        await settle()
        XCTAssertEqual(list.lingering, ["K"])
        model.surfaceOpened(.popover, account: "1000001")
        model.surfaceClosed(.popover, account: "1000001")
        XCTAssertEqual(list.lingering, [])
        XCTAssertEqual(ids(list), [])
        assertSelectionConsistent(list)
    }

    /// Turned on: a card without a colored unread row does not show, selected
    /// or not.
    func testTurningUnreadOnlyOnHidesTheReadCardsAtOnce() async {
        let list = await loaded(.review, cards: unreadCards())
        list.select(.header(card: "R"))
        list.setUnreadOnly(true)
        XCTAssertFalse(ids(list).contains("R"))
        XCTAssertFalse(ids(list).contains("G"), "a gray unread row only")
        XCTAssertNil(list.selection)
        XCTAssertEqual(list.lingering, [])
    }

    func testADragAndAMenuHoldTheKeptCards() async {
        let list = await unreadOnly()
        list.select(.row(id: "u1", card: "U1"))
        await settle()
        list.select(.header(card: "U3"))
        list.beginDrag("U3")
        clock.advance(10)
        XCTAssertEqual(list.lingering, ["U1"], "not during a drag")
        list.endDrag()
        XCTAssertEqual(list.lingering, [], "the drag ended: hidden")
        // A right-click menu.
        list.select(.row(id: "u2", card: "U2"))
        await settle()
        _ = list.rightClick(.header(card: "U3"))
        list.menuOpened()
        clock.advance(10)
        XCTAssertEqual(list.lingering, ["U2"])
        list.menuClosed()
        XCTAssertEqual(list.lingering, [])
    }

    /// A Mute that turns the last blue row gray keeps the card (Muted Show).
    func testAMuteThatGraysTheRowKeepsTheCard() async {
        let list = await loaded(.review, cards: unreadCards())
        list.setMuteChoice(.show)
        list.setUnreadOnly(true)
        list.perform(.mute(.user, "zz"))
        XCTAssertEqual(list.lingering, ["U1", "U2", "U3"], "their rows are gray now")
        clock.advance(5)
        XCTAssertEqual(ids(list), ["K"])
    }

    // MARK: Stage 3 and 4 findings

    /// A popover or window not shown keeps nothing: a card read while it is
    /// closed (on the other surface, or by the CLI) does not show when it
    /// opens, even within the 5 seconds (DESIGN.md, "Filter").
    func testAClosedSurfaceKeepsNothingAndOpensWithoutTheCardsReadMeanwhile() async {
        let popover = await unreadOnly()
        let window = popover.data.list(.window)
        show(.window, true)
        window.openTab(.review)
        // The popover closed; U1 read in the window.
        model.surfaceOpened(.popover, account: "1000001")
        model.surfaceClosed(.popover, account: "1000001")
        show(.popover, false)
        window.select(.row(id: "u1", card: "U1"))
        await settle()
        XCTAssertEqual(window.lingering, ["U1"], "the window shows it: kept there")
        XCTAssertEqual(popover.lingering, [], "the closed popover keeps nothing")
        window.select(.header(card: "U2"))
        clock.advance(1)
        show(.popover, true)
        XCTAssertFalse(ids(popover).contains("U1"), "opened within the 5 s: not shown")
        XCTAssertTrue(ids(window).contains("U1"), "the window still counts")
        // The reverse: the window closed, U2 read in the popover.
        show(.window, false)
        popover.select(.row(id: "u2", card: "U2"))
        await settle()
        XCTAssertEqual(popover.lingering, ["U2"])
        XCTAssertEqual(window.lingering, [])
        popover.select(.header(card: "U3"))
        show(.window, true)
        window.openTab(.review)
        XCTAssertFalse(ids(window).contains("U2"))
        // Read by the CLI (the list read again) while the popover is closed.
        show(.popover, false)
        api.cards = unreadCards().map { card in
            var card = card
            card.rows = card.rows.map { var row = $0; row.unread = false; return row }
            return card
        }
        popover.data.reload()
        await settle()
        XCTAssertEqual(popover.lingering, [])
        show(.popover, true)
        XCTAssertEqual(ids(popover), [], "nothing read meanwhile shows")
        XCTAssertEqual(window.lingering, ["K", "U3"], "the shown window keeps what it showed (U1 and U2 were read before it opened)")
    }

    /// Group by, Then by and the sort do not stop the count; only the
    /// filtering settings hide kept cards at once.
    func testGroupingAndSortKeepCounting() async {
        let list = await loaded(.all, cards: unreadCards())
        list.setUnreadOnly(true)
        list.select(.row(id: "u1", card: "U1"))
        await settle()
        list.select(.header(card: "U2"))
        list.data.setGroupBy(.status)
        list.data.setThenBy(.owner)
        list.data.setSort(.recentlyAdded)
        XCTAssertEqual(list.lingering, ["U1"])
        clock.advance(4.9)
        XCTAssertEqual(list.lingering, ["U1"])
        clock.advance(0.1)
        XCTAssertEqual(list.lingering, [])
        // A filtering setting: at once.
        list.select(.row(id: "u2", card: "U2"))
        await settle()
        XCTAssertEqual(list.lingering, ["U2"])
        list.toggleStatus(.closed)
        XCTAssertEqual(list.lingering, [])
    }

    /// A notification that opens the tab already shown is not a tab switch.
    func testANotificationToTheTabShownKeepsCounting() async {
        let list = await unreadOnly()
        list.select(.row(id: "u1", card: "U1"))
        await settle()
        list.select(.header(card: "U3"))
        clock.advance(2)
        model.notificationClicked(type: .single, account: "1000001", url: nil, pr: "example-org/api#2")
        XCTAssertEqual(list.selection, .header(card: "U2"))
        XCTAssertEqual(list.lingering, ["U1"], "still kept, still counting")
        clock.advance(3)
        XCTAssertEqual(list.lingering, [])
    }

    /// The scroll position is kept only when a card hides after its wait
    /// (also at the end of a drag or a menu): `lingerHides` is sent then,
    /// not on a tab switch or a Filter change.
    func testOnlyTheTimedHideKeepsThePlace() async {
        let list = await unreadOnly()
        var sent: [Set<String>] = []
        let watch = list.lingerHides.sink { sent.append($0) }
        defer { watch.cancel() }
        list.select(.row(id: "u1", card: "U1"))
        await settle()
        list.setMuteChoice(.show)
        XCTAssertEqual(sent, [], "a Filter change hides at once, nothing kept in place")
        list.select(.row(id: "u2", card: "U2"))
        await settle()
        list.openTab(.mine)
        list.openTab(.review)
        XCTAssertEqual(sent, [], "a tab switch: the same")
        list.select(.row(id: "u3", card: "U3"))
        await settle()
        list.select(.header(card: "K"))
        clock.advance(5)
        XCTAssertEqual(sent, [["U3"]], "after the 5 s")
        list.select(.row(id: "k", card: "K"))
        await settle()
        list.clearSelection()
        list.beginDrag("K")
        clock.advance(6)
        list.endDrag()
        XCTAssertEqual(sent, [["U3"], ["K"]], "at the end of a drag")
    }

    /// 0.10's open `Filter` tabs are deleted, never read (DESIGN.md,
    /// "Updating from 0.10"); the tabs' Filters are read as they are.
    func testTheOpenStateOf010IsDeleted() {
        defaults.set(["all", "review"], forKey: "v4.filtersOpen.1")
        let saved = try? JSONEncoder().encode(["review": ListFilter(muted: .show)])
        defaults.set(saved, forKey: "v4.filters.1")
        let filters = UIStateStore(defaults: defaults).filters(account: "1")
        XCTAssertEqual(filters[.review], ListFilter(muted: .show), "read as it is")
        XCTAssertNil(defaults.object(forKey: "v4.filtersOpen.1"), "deleted")
    }

    /// The Dismissed list's Filter (DESIGN.md, "Dismissed list"): one for
    /// the list, apart from the tabs', kept per account; the default hides
    /// the muted cards; the count of the Dismissed button stays.
    func testTheDismissedListHasItsOwnFilter() async {
        var cards = sampleCards()
        var mutedDismissed = card("XM", pr: "example-org/api#77", author: "example-bot", muted: [.author])
        mutedDismissed.dismissedAt = T0 + 5
        mutedDismissed.dismissExpiresAt = T0 + 100
        cards.append(mutedDismissed)
        let list = await loaded(.review, cards: cards)
        list.setMuteChoice(.show)
        list.openDismissedList()
        XCTAssertEqual(list.rowFilter, ListFilter(), "its own, at the defaults")
        XCTAssertFalse(list.dismissedCards.contains { $0.id == "XM" }, "Hide: the muted card hides")
        let count = list.dismissedCount
        list.setMuteChoice(.show)
        XCTAssertTrue(list.dismissedCards.contains { $0.id == "XM" })
        XCTAssertEqual(list.dismissedCount, count, "the Dismissed button's count ignores the Filter")
        list.setMuteChoice(.only)
        XCTAssertEqual(list.dismissedCards.map(\.id), ["XM"])
        XCTAssertEqual(list.data.filter(.review), ListFilter(muted: .show), "the tab's is not changed")
        XCTAssertEqual(UIStateStore(defaults: defaults).dismissedFilter(account: "1000001"), ListFilter(muted: .only), "kept")
        list.setUnreadOnly(true)
        XCTAssertFalse(list.data.dismissedFilter.unreadOnly, "no Unread only there")
        list.closeDismissedList()
        XCTAssertEqual(list.filter, ListFilter(muted: .show))
    }

    /// The Group button shows in All only, not while the Dismissed list
    /// shows; it changes no setting of the Filter (it opens the Group
    /// menu).
    func testTheGroupButtonShowsInAllOnly() async {
        let list = await loaded(.review, cards: sampleCards())
        XCTAssertFalse(list.showsGroupButton, "Review")
        list.openTab(.mine)
        XCTAssertFalse(list.showsGroupButton, "Mine")
        list.openTab(.all)
        XCTAssertTrue(list.showsGroupButton, "All")
        list.openDismissedList()
        XCTAssertFalse(list.showsGroupButton, "the Dismissed list")
        list.closeDismissedList()
        let before = list.filter
        list.pressFilter(.group)
        XCTAssertEqual(list.filter, before)
    }

    /// Sort, in the Group menu, orders All at once and is kept per account.
    func testSortFromTheGroupMenuOrdersAll() async {
        let cards = [
            card("A", pr: "example-org/api#1", added: T0 + 30, updated: T0 + 90,
                 rows: [row("a", pr: "example-org/api#1", at: T0 + 35)]),
            card("B", pr: "example-org/api#2", added: T0 + 20, updated: T0 + 30,
                 rows: [row("b", pr: "example-org/api#2", at: T0 + 50)]),
            card("C", pr: "example-org/api#3", added: T0 + 40, updated: T0 + 20),
        ]
        let list = await loaded(.all, cards: cards)
        list.data.setGroupBy(.none)
        XCTAssertEqual(list.shownCards, ["B", "C", "A"], "Recent activity: the default; `updatedAt` does not count")
        list.data.setSort(.recentlyAdded)
        XCTAssertEqual(list.shownCards, ["C", "A", "B"], "applied at once")
        XCTAssertEqual(UIStateStore(defaults: defaults).options(account: "1000001").sort, .recentlyAdded)
        XCTAssertTrue(list.filter.isDefault, "not part of the Filter")
        list.data.setSort(.recentActivity)
        XCTAssertEqual(list.shownCards, ["B", "C", "A"])
    }

    /// A card folded into "+ N more PRs" is kept too.
    func testAFoldedCardIsKept() async {
        let cards = (0..<7).map { i in
            card("F\(i)", pr: "example-org/api#\(10 + i)", placement: review(.inbox, i),
                 rows: [row("f\(i)", pr: "example-org/api#\(10 + i)", unread: true)])
        }
        let list = await loaded(.review, cards: cards)
        list.setUnreadOnly(true)
        let inbox = list.sections.first { $0.key == "review|inbox" }
        XCTAssertEqual(inbox?.more, 2)
        api.cards = cards.map { card in
            guard card.id == "F6" else { return card }
            var read = card
            read.rows[0].unread = false
            return read
        }
        list.data.reload()
        await settle()
        XCTAssertEqual(list.lingering, ["F6"])
        XCTAssertEqual(list.sections.first { $0.key == "review|inbox" }?.detail, "7 PRs")
        clock.advance(5)
        XCTAssertEqual(list.sections.first { $0.key == "review|inbox" }?.detail, "6 PRs")
    }

    /// The tab's unread count does not follow the search text.
    func testTheUnreadCountIgnoresTheSearch() async {
        let list = await loaded(.review, cards: sampleCards())
        let before = ListTab.allCases.map { list.unreadCount($0) }
        list.setSearch("zzz-nothing")
        XCTAssertEqual(ListTab.allCases.map { list.unreadCount($0) }, before)
        list.setUnreadOnly(true)
        list.setMuteChoice(.only)
        XCTAssertEqual(ListTab.allCases.map { list.unreadCount($0) }, before, "nor the Filter")
    }

    /// The development switch of the 5 seconds.
    func testTheWaitSwitch() {
        let key = LingerTiming.environmentKey
        XCTAssertEqual(key, "SHIIBAR_GH_UNREAD_ONLY_SECONDS")
        XCTAssertEqual(LingerTiming.duration(environment: [:]), 5)
        XCTAssertEqual(LingerTiming.duration(environment: [key: "10"]), 10)
        XCTAssertEqual(LingerTiming.duration(environment: [key: "1.5"]), 1.5)
        for bad in ["0", "-3", "abc", "", "inf", "nan"] {
            XCTAssertEqual(LingerTiming.duration(environment: [key: bad]), 5, bad)
        }
        XCTAssertEqual(LingerTiming().duration, 5)
    }
}
