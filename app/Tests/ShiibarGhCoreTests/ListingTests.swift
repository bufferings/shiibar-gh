// The lists of the popover worked out without a screen: tabs, sections,
// groups, "+ N more PRs", the Dismissed list, the selection, the keys and
// their hints, the menus, and moving cards (DESIGN.md, "Tabs" to "Selection
// and keys").

import Foundation
@testable import ShiibarGhCore
import XCTest

final class SearchTests: XCTestCase {
    /// The example table of DESIGN.md, "What the filters mean", shared with
    /// the daemon's `search_follows_the_examples_of_the_design`.
    func testTheDesignExamples() {
        let card = sampleCards()[1]
        XCTAssertEqual(card.pr, "example-org/api#407")
        for text in ["api 407", "#407", "api #407", "API", "example-org/api#407"] {
            XCTAssertTrue(Search.matches(card, words: Search.words(text), labels: true), text)
        }
        XCTAssertFalse(Search.matches(card, words: Search.words("api #408"), labels: true))
    }

    func testEveryWordMatchesSomeField() {
        let card = sampleCards()[1]
        XCTAssertTrue(Search.matches(card, words: Search.words("al retry"), labels: true), "author and a row's text")
        XCTAssertTrue(Search.matches(card, words: Search.words("rk"), labels: true), "a row's actor")
        XCTAssertFalse(Search.matches(card, words: Search.words("al nothing"), labels: true))
        XCTAssertEqual(Search.words("  A\u{3000}b\n"), ["a", "b"], "Unicode white space splits")
    }
}

/// DESIGN.md, "Showing what matched": the ranges of the displayed strings
/// that get the yellow background.
final class HighlightTests: XCTestCase {
    func testEveryOccurrenceOfEveryWordCaseInsensitive() {
        let words = Search.words("RE fix")
        XCTAssertEqual(Highlight.ranges(words, in: "Fix retry: re-read and FIX"), [0..<3, 4..<6, 11..<13, 14..<16, 23..<26])
        XCTAssertEqual(Highlight.ranges(Search.words("aa"), in: "aaa"), [0..<3], "overlapping occurrences merge")
        XCTAssertEqual(Highlight.ranges(Search.words("é"), in: "👍 Café"), [6..<7], "UTF-16 offsets")
    }

    func testNoSearchTextMarksNothing() {
        let words = Search.words("  ")
        XCTAssertEqual(words, [])
        XCTAssertEqual(Highlight.ranges(words, in: "anything"), [])
        XCTAssertEqual(Highlight.prLabel(words, pr: "example-org/api#407"), [])
        let card = card("1", rows: (0..<5).map { row("r\($0)", pr: "example-org/api#1", text: "text") })
        XCTAssertFalse(Highlight.marksMoreRows(card, words: words, expanded: false))
        XCTAssertEqual(Highlight.row(words, card.rows[0], RowPresentation(card.rows[0], now: 0)), Highlight.RowMatches())
    }

    /// `owner/repo #number` shows a space before `#`: a word across the
    /// `#` marks the characters on both sides of it.
    func testTheNumberAcrossTheHash() {
        XCTAssertEqual(Warnings.prLabel("example-org/api#407"), "example-org/api #407")
        XCTAssertEqual(Highlight.prLabel(Search.words("api#407"), pr: "example-org/api#407"), [12..<15, 16..<20])
        XCTAssertEqual(Highlight.prLabel(Search.words("#407"), pr: "example-org/api#407"), [16..<20])
        XCTAssertEqual(Highlight.prLabel(Search.words("ORG 40"), pr: "example-org/api#407"), [8..<11, 17..<19])
        XCTAssertEqual(Highlight.baseHead(Search.words("ma fix"), base: "main", head: "fix/main"), [0..<2, 7..<10, 11..<13])
    }

    /// The row's displayed strings: the actor's name on line 1 (not the
    /// time), the body, a reaction's quoted text; the author in line 3's
    /// times. No row has a `by <actor>` body.
    func testTheFieldsAsDisplayed() {
        let words = Search.words("al min")
        let comment = row("c", pr: "p#1", kind: .comment, text: "Mini  change\nfor all", actor: "alice", at: 0)
        let p = RowPresentation(comment, now: 120)
        XCTAssertEqual(p.actor, "alice")
        XCTAssertEqual(p.time, "2m ago")
        XCTAssertEqual(Highlight.row(words, comment, p), Highlight.RowMatches(actor: [0..<2], body: [0..<3, 16..<18]),
                       "not the `min` of the time; the body as normalized")
        let merged = row("m", pr: "p#1", kind: .merged, actor: "alice")
        let mp = RowPresentation(merged, now: 0)
        XCTAssertNil(mp.body)
        XCTAssertEqual(Highlight.row(words, merged, mp), Highlight.RowMatches(actor: [0..<2]), "the name on line 1")
        let checks = row("k", pr: "p#1", kind: .checksFailed, text: "build", actor: "alice")
        XCTAssertEqual(Highlight.row(words, checks, RowPresentation(checks, now: 0)).actor, [], "no name on a state change")
        let author = Highlight.author(words, author: "alice", times: "opened 3d ago by alice · updated 2m ago")
        XCTAssertEqual(author, [17..<19], "the login only")
    }

    /// A match in a hidden part marks what hides it, whether or not another
    /// match shows. Nothing expands.
    func testHiddenMatchesAreMarkedWhateverShows() {
        XCTAssertTrue(Highlight.hidesMatch([40..<44], shownEnd: 30))
        XCTAssertTrue(Highlight.hidesMatch([10..<14, 40..<44], shownEnd: 30), "a match shows too")
        XCTAssertTrue(Highlight.hidesMatch([28..<34], shownEnd: 30), "partly cut")
        XCTAssertFalse(Highlight.hidesMatch([10..<14], shownEnd: 30))
        XCTAssertFalse(Highlight.hidesMatch([40..<44], shownEnd: nil), "all shown")

        let rows = (0..<5).map { row("r\($0)", pr: "example-org/api#1", text: $0 == 4 ? "the flaky test" : "lgtm", actor: $0 == 3 ? "zed" : "bo") }
        let folded = card("1", rows: rows)
        XCTAssertTrue(Highlight.marksMoreRows(folded, words: Search.words("FLAKY"), expanded: false), "a folded row's text")
        XCTAssertTrue(Highlight.marksMoreRows(folded, words: Search.words("zed"), expanded: false), "a folded row's actor")
        XCTAssertTrue(Highlight.marksMoreRows(folded, words: Search.words("flaky lgtm"), expanded: false), "a row shown matches too")
        XCTAssertFalse(Highlight.marksMoreRows(folded, words: Search.words("flaky"), expanded: true), "expanded: no + N more")
        XCTAssertFalse(Highlight.marksMoreRows(folded, words: Search.words("title"), expanded: false), "no row matches")
    }

    /// Every card shown with search text has a yellow background somewhere
    /// (the cases of the edge-cases data of `make-data.py`): a laid-out text
    /// shows 40 characters a line here.
    func testEveryCardShownHasAYellowBackground() {
        let long = "A single long line: Could you take a look at the migration plan before Friday? The second step rewrites "
            + "the index of the events table. I am not sure whether we want to keep the old column around for one more release, "
            + "because the CLI of 0.4 still reads it when it lists the rows of a PR."
        let rows = [
            row("long", pr: "org/repo-19#198", kind: .comment, text: long, actor: "user04"),
            row("reply", pr: "org/repo-19#198", kind: .reply, text: "Could you take a look at the migration plan before Friday?", actor: "user04"),
            row("f1", pr: "org/repo-19#198", kind: .comment, text: "Follow-up 1: The second step rewrites the index.", actor: "user04"),
            row("f2", pr: "org/repo-19#198", kind: .comment, text: "Follow-up 2: I am not sure whether we want to keep it,", actor: "user04"),
            row("f3", pr: "org/repo-19#198", kind: .comment, text: "Follow-up 3: because the CLI of 0.4 still reads it.", actor: "user04"),
        ]
        let demo = card("198", rows: rows)
        func marks(_ text: String, expanded: Bool = false, bodies: Set<String> = [], compact: Bool = false) -> Highlight.CardMarks {
            Highlight.card(demo, words: Search.words(text), now: 0, expanded: expanded, expandedBodies: bodies, compact: compact, labels: true) { cut, text in
                let lines: Int
                if case .body(let id) = cut { lines = bodies.contains(id) ? 5 : 1 } else { lines = 1 }
                let length = (text as NSString).length
                return length > lines * 40 ? lines * 40 - 2 : nil
            }
        }
        // `Follow`: a row shown matches, and so do the two folded ones.
        let follow = marks("Follow")
        XCTAssertTrue(follow.moreRows)
        XCTAssertTrue(follow.rows["f1"]?.body.shows == true)
        // `because`: only behind `more` and in a folded row.
        let because = marks("because")
        XCTAssertEqual(because.rows["long"]?.more, true)
        XCTAssertEqual(because.rows["long"]?.body.ellipsis, true)
        XCTAssertTrue(because.moreRows)
        // `more` pressed: the match is past the 5 lines, under the "…".
        let expanded = marks("because", bodies: ["long"])
        XCTAssertEqual(expanded.rows["long"]?.more, false)
        XCTAssertEqual(expanded.rows["long"]?.body.ellipsis, true)
        for (text, rowsOpen, bodies) in [("because", true, Set<String>()), ("because", true, ["long"]), ("Follow", true, []), ("CLI", false, [])] {
            XCTAssertTrue(marks(text, expanded: rowsOpen, bodies: bodies).anyYellow, "\(text) \(rowsOpen) \(bodies)")
        }
        // The exception: Compact, matched by rows only.
        XCTAssertFalse(marks("because", compact: true).anyYellow)
    }
}

final class OptionsTests: XCTestCase {
    /// DESIGN.md, "All", "Group by": both levels start at None; the values
    /// list None first.
    func testGroupByStartsAtNoneAndTheTwoLevelsDiffer() {
        XCTAssertEqual(ListOptions().groupBy, .none)
        XCTAssertEqual(ListOptions().thenBy, .none)
        XCTAssertEqual(GroupBy.allCases, [.none, .owner, .repository, .status, .involvement])
        let missing = try? JSONDecoder().decode(ListOptions.self, from: Data("{}".utf8))
        XCTAssertEqual(missing?.groupBy, GroupBy.none, "nothing saved: None")
        var options = ListOptions(groupBy: .repository)
        XCTAssertEqual(options.thenBy, .none)
        XCTAssertEqual(options.thenByTitle, "None", "the value, None included")
        options.setThenBy(.status)
        XCTAssertEqual(options.thenBy, .status)
        XCTAssertEqual(options.thenByTitle, "Status")
        XCTAssertEqual(options.thenByChoices, [.none, .owner, .status, .involvement], "Group by's value is not offered")
        options.setGroupBy(.status)
        XCTAssertEqual(options.thenBy, .none, "Then by's value chosen in Group by turns Then by to None")
        options.setThenBy(.status)
        XCTAssertEqual(options.thenBy, .none, "the same value is refused")
        options.setThenBy(.owner)
        options.setGroupBy(.none)
        XCTAssertEqual(options.thenBy, .none, "Group by None turns Then by off")
        options.setThenBy(.owner)
        XCTAssertEqual(options.thenBy, .none)
    }

    func testOptionsRoundTripAndBadValuesFallBack() throws {
        let options = ListOptions(groupBy: .owner, thenBy: .involvement, sort: .recentlyAdded)
        let data = try JSONEncoder().encode(options)
        XCTAssertEqual(try JSONDecoder().decode(ListOptions.self, from: data), options)
        let odd = try JSONDecoder().decode(ListOptions.self, from: Data(#"{"groupBy":"owner","thenBy":"owner","sort":"x"}"#.utf8))
        XCTAssertEqual(odd, ListOptions(groupBy: .owner))
        XCTAssertEqual(try JSONDecoder().decode(ListOptions.self, from: Data("{}".utf8)), ListOptions())
    }
}

final class TabTests: XCTestCase {
    func testTheCardsOfEachTabLeaveTheDismissedOut() {
        let cards = sampleCards()
        XCTAssertEqual(Listing.cards(cards, tab: .all).count, 14)
        XCTAssertEqual(Listing.cards(cards, tab: .review).map(\.id), ["R1", "T1", "T2", "T3", "T4", "T5", "T6", "T7", "W1", "D1"])
        XCTAssertEqual(Listing.cards(cards, tab: .mine).map(\.id), ["M1", "M2", "M3"])
        XCTAssertEqual(Listing.dismissed(cards).map(\.id), ["X2", "X1"], "newest dismissal first")
    }

    /// Cards with a colored unread row; a gray muted row does not count, a
    /// mention in a muted card does (DESIGN.md, "Tabs").
    func testUnreadCountsCountCardsWithABlueRow() {
        let cards = sampleCards()
        XCTAssertEqual(Listing.unreadCount(cards, tab: .all), 3, "T1, T7 and M1; not T6 or N1")
        XCTAssertEqual(Listing.unreadCount(cards, tab: .review), 2)
        XCTAssertEqual(Listing.unreadCount(cards, tab: .mine), 1)
        XCTAssertEqual(Listing.unreadCount([], tab: .all), 0)
    }

    func testThePlacementTag() {
        let cards = sampleCards()
        let tags = Dictionary(uniqueKeysWithValues: cards.map { ($0.id, $0.placementTag ?? "-") })
        XCTAssertEqual(tags["R1"], "Review · Doing")
        XCTAssertEqual(tags["T1"], "Review · Inbox")
        XCTAssertEqual(tags["W1"], "Review · Waiting")
        XCTAssertEqual(tags["D1"], "Review · Done")
        XCTAssertEqual(tags["M1"], "Mine · Inbox", "the tab and the section, as Review's")
        XCTAssertEqual(tags["M3"], "Mine · Done")
        XCTAssertEqual(card("x", placement: mine(.doing, 0)).placementTag, "Mine · Doing")
        XCTAssertEqual(card("x", placement: mine(.waiting, 0)).placementTag, "Mine · Waiting")
        XCTAssertEqual(tags["N1"], "-")
    }

    func testEmptyTexts() {
        let plain = shows(mutedHidden)
        XCTAssertNil(Listing.emptyText(loaded: false, tab: .all, cards: [], search: "", visibility: plain, labels: true))
        XCTAssertEqual(Listing.emptyText(loaded: true, tab: .all, cards: [], search: "", visibility: plain, labels: true), "No pull requests")
        XCTAssertEqual(Listing.emptyText(loaded: true, tab: .review, cards: [], search: "", visibility: plain, labels: true), "No pull requests to review")
        XCTAssertEqual(Listing.emptyText(loaded: true, tab: .mine, cards: [], search: "", visibility: plain, labels: true), "No pull requests of yours")
        XCTAssertEqual(Listing.dismissedEmptyText(loaded: true, cards: [], filter: mutedShown, search: ""), "No dismissed pull requests")
        XCTAssertNil(Listing.dismissedEmptyText(loaded: false, cards: [], filter: mutedShown, search: ""))
        XCTAssertEqual(
            Listing.emptyText(loaded: true, tab: .review, cards: sampleCards(), search: "retry timeout", visibility: plain, labels: true), "Nothing matches"
        )
        XCTAssertEqual(Listing.dismissedEmptyText(loaded: true, cards: sampleCards(), filter: mutedShown, search: "zzz"), "Nothing matches")
        XCTAssertNil(Listing.emptyText(loaded: true, tab: .review, cards: sampleCards(), search: "retry", visibility: plain, labels: true))
    }
}

final class SectionTests: XCTestCase {
    /// Empty sections, Done included, stay as places to drop a card, also
    /// while searching; not while no card of the tab is shown after the
    /// search (DESIGN.md, "Review" and "Mine").
    func testReviewKeepsItsEmptySectionsAsDropPlaces() {
        let one = sampleCards().filter { $0.id == "T1" }
        let sections = layout(.review, cards: one)
        XCTAssertEqual(sections.map(\.title), ["Done", "Waiting", "Doing", "Inbox"])
        XCTAssertEqual(sections.map(\.detail), ["0 PRs", "0 PRs", "0 PRs", "1 PR"])
        XCTAssertEqual(
            CardDrop.target(.header("review|doing"), sections: sections),
            DropTarget(section: "review|doing", position: .top)
        )
        XCTAssertEqual(
            CardDrop.target(.header("review|done"), sections: sections),
            DropTarget(section: "review|done", position: .byDefault)
        )
        // While searching: the four sections stay, each section without a
        // match has its frame (no card matches there).
        let searched = layout(.review, cards: one, search: "retry")
        XCTAssertEqual(searched.map(\.title), ["Done", "Waiting", "Doing", "Inbox"])
        XCTAssertEqual(searched.map(\.matching.count), [0, 0, 0, 1])
        XCTAssertEqual(searched.map(\.detail), sections.map(\.detail), "the counts do not depend on the search")
        XCTAssertEqual(
            CardDrop.target(.header("review|waiting"), sections: searched),
            DropTarget(section: "review|waiting", position: .top),
            "a drop on the frame is a drop on the heading"
        )
        // No card of the tab matches: no section, and Nothing matches.
        XCTAssertEqual(layout(.review, cards: one, search: "zzz").map(\.title), [])
        XCTAssertEqual(
            Listing.emptyText(loaded: true, tab: .review, cards: one, search: "zzz", visibility: shows(mutedHidden), labels: true),
            "Nothing matches"
        )
        XCTAssertNil(Listing.emptyText(loaded: true, tab: .review, cards: one, search: "retry", visibility: shows(mutedHidden), labels: true))
        XCTAssertEqual(layout(.review, cards: []).map(\.title), [])
        XCTAssertEqual(layout(.mine, cards: one).map(\.title), [])
    }

    /// Mine keeps its empty sections, as Review does, while some card of it
    /// is shown after the search (DESIGN.md, "Mine").
    func testMineKeepsItsEmptySectionsAsDropPlaces() {
        let m1 = sampleCards().filter { $0.id == "M1" }
        XCTAssertEqual(layout(.mine, cards: m1).map(\.key), ["mine|done", "mine|waiting", "mine|doing", "mine|inbox"])
        XCTAssertEqual(layout(.mine, cards: m1).map(\.detail), ["0 PRs", "0 PRs", "0 PRs", "1 PR"])
        XCTAssertEqual(layout(.mine, cards: m1).map(\.level), [1, 1, 1, 1], "every section has its heading")
        let m3 = sampleCards().filter { $0.id == "M3" }
        XCTAssertEqual(layout(.mine, cards: m3).map(\.key), ["mine|done", "mine|waiting", "mine|doing", "mine|inbox"])
        XCTAssertEqual(layout(.mine, cards: m1, search: "zzz").map(\.key), [])
        XCTAssertEqual(
            layout(.mine, cards: m1 + m3, search: m1[0].title).map(\.key), ["mine|done", "mine|waiting", "mine|doing", "mine|inbox"],
            "a search that matches a card keeps every section"
        )
        XCTAssertEqual(layout(.mine, cards: []).map(\.key), [])
    }

    func testReviewHasItsFourSectionsAndFoldsPastFive() {
        let sections = layout(.review)
        XCTAssertEqual(sections.map(\.title), ["Done", "Waiting", "Doing", "Inbox"])
        XCTAssertEqual(sections.map(\.key), ["review|done", "review|waiting", "review|doing", "review|inbox"])
        XCTAssertEqual(sections.map(\.accepts), [true, true, true, true])
        XCTAssertEqual(sections.map(\.isDone), [true, false, false, false])
        let inbox = sections[3]
        XCTAssertEqual(inbox.cards.map(\.id), ["T1", "T2", "T3", "T4", "T5"])
        XCTAssertEqual(inbox.more, 2)
        XCTAssertEqual(inbox.foldLine, "+ 2 more PRs")
        XCTAssertEqual(inbox.moreMark, .blue, "T7's mention is blue though T7 is muted")
        XCTAssertEqual(inbox.detail, "7 PRs")
        XCTAssertEqual(sections[2].detail, "1 PR", "Doing")
        XCTAssertNil(sections[2].foldLine)
    }

    /// 0.5: a muted card the Filter shows is at its own rank, not
    /// last (DESIGN.md, "Review").
    func testMutedCardsShowAtTheirRankAndAGrayFoldGetsTheRing() {
        var ranked = sampleCards()
        ranked[6].placement?.position = -1
        XCTAssertEqual(layout(.review, cards: ranked)[3].matching.map(\.id), ["T6", "T1", "T2", "T3", "T4", "T5", "T7"])
        var cards = sampleCards()
        cards[7].rows[0].unread = false
        XCTAssertEqual(layout(.review, cards: cards)[3].moreMark, .ring, "only gray unread left in the fold")
        cards[6].rows[0].unread = false
        XCTAssertEqual(layout(.review, cards: cards)[3].moreMark, .none)
        XCTAssertEqual(layout(.review, cards: cards)[3].foldLine, "+ 2 more PRs")
    }

    func testOneMorePRAndExpandingAndTheSearch() {
        let cards = sampleCards().filter { $0.id != "T7" }
        XCTAssertEqual(layout(.review, cards: cards)[3].foldLine, "+ 1 more PR")
        let open = layout(.review, expanded: ["review|inbox"])[3]
        XCTAssertEqual(open.cards.count, 7)
        XCTAssertTrue(open.showLess)
        XCTAssertEqual(open.foldLine, "Show less")
        let searched = layout(.review, expanded: [], search: "Title")[3]
        XCTAssertEqual(searched.cards.count, 7, "no fold with a search")
        XCTAssertNil(searched.foldLine)
        let bot = layout(.review, search: "example-bot")
        XCTAssertEqual(bot.map(\.title), ["Done", "Waiting", "Doing", "Inbox"], "sections without a match stay, with their frame")
        XCTAssertEqual(bot.map(\.matching.isEmpty), [true, true, true, false])
        XCTAssertEqual(bot[3].detail, "7 PRs", "counts ignore the search")
        XCTAssertEqual(bot[2].detail, "1 PR", "a section without a match keeps its count")
        // A collapsed section shows its heading only, as without search.
        let folded = layout(.review, collapsed: ["review|doing"], search: "example-bot")[2]
        XCTAssertTrue(folded.collapsed)
        XCTAssertEqual(folded.cards, [])
        let collapsed = layout(.review, collapsed: ["review|inbox"])[3]
        XCTAssertTrue(collapsed.collapsed)
        XCTAssertEqual(collapsed.cards, [])
        XCTAssertNil(collapsed.foldLine)
        XCTAssertEqual(collapsed.matching.count, 7)
    }

    func testMineHasReviewsFourSections() {
        let sections = layout(.mine)
        XCTAssertEqual(sections.map(\.title), ["Done", "Waiting", "Doing", "Inbox"])
        XCTAssertEqual(sections.map(\.key), ["mine|done", "mine|waiting", "mine|doing", "mine|inbox"])
        XCTAssertEqual(sections.map(\.showsHeader), [true, true, true, true])
        XCTAssertEqual(sections.map(\.accepts), [true, true, true, true])
        XCTAssertEqual(sections.map(\.isDone), [true, false, false, false])
        XCTAssertEqual(sections[3].cards.map(\.id), ["M1", "M2"])
        XCTAssertEqual(sections[0].cards.map(\.id), ["M3"])
    }

    /// "+ N more PRs" and the collapse of Mine's sections, each by its own
    /// key (DESIGN.md, "Section size").
    func testMineFoldsPastFiveAndCollapsesBySection() {
        let inbox = (0..<7).map { card("Q\($0)", authored: true, placement: mine(.inbox, $0)) }
        let waiting = (0..<2).map { card("V\($0)", placement: mine(.waiting, $0)) }
        let sections = layout(.mine, cards: inbox + waiting, collapsed: ["mine|waiting"])
        XCTAssertEqual(sections[3].cards.count, 5)
        XCTAssertEqual(sections[3].foldLine, "+ 2 more PRs")
        XCTAssertTrue(sections[1].collapsed)
        XCTAssertEqual(sections[1].cards, [])
        let open = layout(.mine, cards: inbox + waiting, expanded: ["mine|inbox"])
        XCTAssertEqual(open[3].cards.count, 7)
        XCTAssertEqual(open[3].foldLine, "Show less")
    }

    /// `Recent activity`, open or not; muted cards the Filter shows by the
    /// same rule (DESIGN.md, "All").
    func testAllGroupsByRepositoryInRecentActivityOrder() {
        let sections = layout(.all)
        XCTAssertEqual(sections.map(\.title), ["acme-corp/infra", "acme-corp/web", "example-org/api", "example-org/docs", "example-org/web"])
        XCTAssertEqual(sections.map(\.level), [1, 1, 1, 1, 1])
        XCTAssertEqual(sections[2].cards.map(\.id), ["T7", "T4", "T1", "M1", "M3"])
        XCTAssertEqual(sections[4].cards.map(\.id), ["T6", "T5", "T2", "R1"])
        XCTAssertEqual(sections[0].cards.map(\.id), ["W1", "D1"])
        XCTAssertEqual(sections[2].key, "all|repository|none|example-org/api|")
        XCTAssertTrue(sections.allSatisfy { !$0.accepts })
        // A closed card with the newest row goes first.
        let cards = sampleCards().map { card -> Card in
            guard card.id == "M3" else { return card }
            var closed = card
            closed.rows = [row("m3", pr: card.pr, kind: .closed, actor: "rk", at: T0)]
            return closed
        }
        XCTAssertEqual(layout(.all, cards: cards)[2].cards.map(\.id), ["M3", "T7", "T4", "T1", "M1"])
        let added = layout(.all, options: ListOptions(groupBy: .none, sort: .recentlyAdded))
        XCTAssertEqual(added.count, 1)
        XCTAssertFalse(added[0].showsHeader)
        XCTAssertEqual(added[0].cards.count, 5, "the one list folds too")
        XCTAssertEqual(added[0].more, 9)
    }

    func testTwoLevelsAndTheirKeys() {
        let options = ListOptions(groupBy: .repository, thenBy: .status)
        let sections = layout(.all, options: options)
        let api = sections.filter { $0.key.hasPrefix("all|repository|status|example-org/api|") }
        // Status in its default order: Merged, Closed, Open, Draft.
        XCTAssertEqual(api.map(\.title), ["example-org/api", "Closed", "Open"])
        XCTAssertEqual(api.map(\.level), [1, 2, 2])
        XCTAssertEqual(api.map(\.isLeaf), [false, true, true])
        XCTAssertEqual(api[0].detail, "5 PRs")
        XCTAssertEqual(api[2].cards.map(\.id), ["T7", "T4", "T1", "M1"])
        XCTAssertEqual(api[1].key, "all|repository|status|example-org/api|closed")
        // Folding the first level hides its groups; the key has no second
        // part.
        let folded = layout(.all, options: options, collapsed: ["all|repository|status|example-org/api|"])
        XCTAssertEqual(folded.filter { $0.key.hasPrefix("all|repository|status|example-org/api|") }.map(\.title), ["example-org/api"])
        XCTAssertTrue(folded.first { $0.title == "example-org/api" }!.collapsed)
    }

    func testGroupOrdersAndNewRepositoriesAtTheEnd() {
        let known = Listing.knownRepositories(["z/last", "example-org/api"], cards: sampleCards())
        XCTAssertEqual(known, ["z/last", "example-org/api", "acme-corp/infra", "acme-corp/web", "example-org/docs", "example-org/web"])
        let ordered = layout(.all, repositories: known)
        XCTAssertEqual(ordered.map(\.title), ["example-org/api", "acme-corp/infra", "acme-corp/web", "example-org/docs", "example-org/web"])
        let status = layout(.all, options: ListOptions(groupBy: .status), orders: [.status: ["closed", "open"]])
        XCTAssertEqual(status.map(\.title), ["Closed", "Open", "Merged"], "saved first, the rest in default order")
        let owners = Listing.orderedGroups(.owner, account: sampleAccount(disabled: ["o3"]), repositories: [], orders: [.owner: ["o4", "gone", "o2"]])
        XCTAssertEqual(owners.map(\.title), ["Public", "example-org"], "enabled owners only; removed ones drop")
        XCTAssertEqual(Listing.defaultGroups(.owner, account: sampleAccount(), repositories: []).map(\.title), ["example-org", "acme-corp", "Public"])
    }

    func testInvolvementPutsYourOwnPRUnderAuthoredByMe() {
        let cards = [
            card("a", authored: true, reviewRequested: true),
            card("b", assigned: true, reviewRequested: true),
            card("c", assigned: true),
            card("d"),
        ]
        XCTAssertEqual(cards.map { Listing.groupKey($0, .involvement) }, ["authored", "review_requested", "assigned", "others"])
        let sections = layout(.all, options: ListOptions(groupBy: .involvement), cards: cards)
        XCTAssertEqual(sections.map(\.title), ["Review requested", "Authored by me", "Assigned to me", "Others"])
    }

    /// ⇧R: every colored unread row of the tab's cards, a mention on a
    /// muted card included, gray rows not (what the tab's unread count
    /// counts); dismissed cards and other tabs' cards are not the tab's
    /// (DESIGN.md, "How unread clears").
    func testMarkAllReadTakesEveryColoredUnreadRowOfTheTab() {
        let cards = sampleCards()
        XCTAssertEqual(Listing.rowsToRead(tab: .review, cards: cards), ["A", "D", "t7"], "t6 is gray, t7 a mention on a muted card")
        let all = Listing.rowsToRead(tab: .all, cards: cards)
        XCTAssertEqual(all, Listing.cards(cards, tab: .all).flatMap(\.rows).filter(\.isBlueUnread).map(\.id))
        XCTAssertFalse(all.isEmpty)
        XCTAssertTrue(Listing.cards(cards, tab: .all).flatMap(\.rows).contains(where: \.isGrayUnread), "gray rows exist and stay")
    }

    func testTheRowsOfACard() {
        let t1 = sampleCards()[1]
        XCTAssertEqual(Listing.visibleRows(t1, expanded: false).map(\.id), ["A", "B", "C"])
        XCTAssertEqual(Listing.moreRows(t1, expanded: false), 2)
        XCTAssertEqual(Listing.moreRowsText(2), "+ 2 more")
        XCTAssertEqual(Listing.moreRowsMark(t1), .blue, "D is unread")
        XCTAssertNil(Listing.moreRows(t1, expanded: true))
        XCTAssertFalse(Listing.showsOlderActivity(t1, expanded: false))
        XCTAssertTrue(Listing.showsOlderActivity(t1, expanded: true))
        XCTAssertFalse(Listing.showsOlderActivity(sampleCards()[0], expanded: true))
        XCTAssertNil(Listing.moreRows(sampleCards()[0], expanded: false))
    }
}

final class SelectionAndHintTests: XCTestCase {
    func testTheSelectionWalksHeadingsCardsRowsAndFoldLines() {
        let items = PopoverLogic.items(view(.review))
        // From the top: Done, Waiting, Doing, Inbox.
        XCTAssertEqual(Array(items.prefix(13)), [
            .section("review|done"), .header(card: "D1"),
            .section("review|waiting"), .header(card: "W1"),
            .section("review|doing"), .header(card: "R1"), .row(id: "r1", card: "R1"),
            .section("review|inbox"), .header(card: "T1"), .row(id: "A", card: "T1"), .row(id: "B", card: "T1"),
            .row(id: "C", card: "T1"), .moreRows(card: "T1"),
        ])
        XCTAssertTrue(items.contains(.more("review|inbox")))
        let expanded = PopoverLogic.items(view(.review, expandedRows: ["T1"]))
        XCTAssertTrue(expanded.contains(.row(id: "E", card: "T1")))
        XCTAssertTrue(expanded.contains(.olderActivity(card: "T1")))
        XCTAssertFalse(expanded.contains(.moreRows(card: "T1")))
        XCTAssertEqual(Array(PopoverLogic.items(view(.mine)).prefix(5)),
                       [.section("mine|done"), .header(card: "M3"), .section("mine|waiting"), .section("mine|doing"), .section("mine|inbox")],
                       "every section of Mine has its heading")
        XCTAssertEqual(PopoverLogic.items(view(nil)), [.header(card: "X2"), .header(card: "X1")], "card headers only, no repository")
        XCTAssertEqual(PopoverLogic.move(nil, up: false, in: items), items.first)
        XCTAssertEqual(PopoverLogic.move(nil, up: true, in: items), items.last)
        XCTAssertEqual(PopoverLogic.move(items[0], up: true, in: items), items[0])
        XCTAssertEqual(PopoverLogic.keep(.row(id: "A", card: "gone"), in: items), .row(id: "A", card: "T1"))
        XCTAssertNil(PopoverLogic.keep(.header(card: "gone"), in: items))
    }

    func hint(_ selection: SelectionItem?, _ view: ListView) -> String {
        PopoverLogic.hints(selection: selection, view: view).map { "\($0.key) \($0.text)" }.joined(separator: "  ")
    }

    /// Every line of the hint table of DESIGN.md, "Keyboard".
    func testTheHintTable() {
        let review = view(.review)
        XCTAssertEqual(hint(.header(card: "T1"), review), "↑↓ Move  ⏎ Open  ← Hide activity  ⌥↑↓ Reorder  I D W Move to  ⌫ Dismiss  ⇧R Mark tab read  ⌘F Search")
        XCTAssertEqual(hint(.header(card: "T7"), review), "↑↓ Move  ⏎ Open  ← Hide activity  ⌥↑↓ Reorder  I D W Move to  ⌫ Dismiss  ⇧R Mark tab read  ⌘F Search", "a muted card shown moves like the others")
        let closed = view(.review)
        let compact = ListView(tab: .review, sections: closed.sections, cards: closed.cards, compact: true)
        XCTAssertEqual(hint(.header(card: "T1"), compact), "↑↓ Move  ⏎ Open  → Show activity  ⌥↑↓ Reorder  I D W Move to  ⌫ Dismiss  ⇧R Mark tab read  ⌘F Search", "a closed card")
        XCTAssertEqual(hint(.header(card: "D1"), review), "↑↓ Move  ⏎ Open  I D W Move to  ⌫ Dismiss  ⇧R Mark tab read  ⌘F Search",
                       "Done: no Reorder")
        XCTAssertEqual(hint(.header(card: "M1"), view(.mine)), "↑↓ Move  ⏎ Open  ← Hide activity  ⌥↑↓ Reorder  I D W Move to  ⌫ Dismiss  ⇧R Mark tab read  ⌘F Search",
                       "Mine as Review")
        XCTAssertEqual(hint(.header(card: "M3"), view(.mine)), "↑↓ Move  ⏎ Open  I D W Move to  ⌫ Dismiss  ⇧R Mark tab read  ⌘F Search",
                       "Mine's Done as Review's")
        XCTAssertEqual(hint(.section("mine|doing"), view(.mine)), "↑↓ Move  ⏎ Collapse  ⇧R Mark tab read  ⌘F Search")
        XCTAssertEqual(hint(.header(card: "T1"), view(.all)), "↑↓ Move  ⏎ Open  ← Hide activity  ⌫ Dismiss  ⇧R Mark tab read  ⌘F Search")
        XCTAssertEqual(hint(.header(card: "X1"), view(nil)), "↑↓ Move  ⏎ Open  ⌫ Restore  ⌘⌫ Remove  esc Back  ⌘F Search")
        XCTAssertEqual(PopoverLogic.multipleDismissedHints.map { "\($0.key) \($0.text)" }.joined(separator: "  "),
                       "↑↓ Move  ⌫ Restore  ⌘⌫ Remove  esc Back  ⌘F Search", "several cards of the Dismissed list")
        XCTAssertEqual(PopoverLogic.multipleHints(tab: .review, canReorder: true, canToggle: true).map { "\($0.key) \($0.text)" }.joined(separator: "  "),
                       "↑↓ Move  ←→ Hide/Show activity  ⌥↑↓ Reorder  I D W Move to  ⌫ Dismiss  esc Clear  ⇧R Mark tab read  ⌘F Search")
        XCTAssertEqual(PopoverLogic.multipleHints(tab: .all, canReorder: false, canToggle: false).map { "\($0.key) \($0.text)" }.joined(separator: "  "),
                       "↑↓ Move  ⌫ Dismiss  esc Clear  ⇧R Mark tab read  ⌘F Search", "no card with rows: no ←→")
        XCTAssertEqual(hint(nil, view(nil)), "↑↓ Move  esc Back  ⌘F Search", "nothing selected, with items")
        XCTAssertEqual(hint(nil, view(nil, cards: [])), "esc Back  ⌘F Search")
        XCTAssertEqual(hint(.row(id: "A", card: "T1"), review), "↑↓ Move  ⏎ Open  ← Hide activity  ⇧R Mark tab read  ⌘F Search")
        XCTAssertEqual(hint(nil, review), "↑↓ Move  ⇧R Mark tab read  ⌘F Search")
        XCTAssertEqual(hint(.section("review|inbox"), review), "↑↓ Move  ⏎ Collapse  ⇧R Mark tab read  ⌘F Search")
        let collapsed = ListView(tab: .review, sections: layout(.review, collapsed: ["review|inbox"]), cards: sampleCards())
        XCTAssertEqual(hint(.section("review|inbox"), collapsed), "↑↓ Move  ⏎ Expand  ⇧R Mark tab read  ⌘F Search")
        XCTAssertEqual(hint(.more("review|inbox"), review), "↑↓ Move  ⏎ Expand  ⇧R Mark tab read  ⌘F Search")
        let expanded = ListView(tab: .review, sections: layout(.review, expanded: ["review|inbox"]), cards: sampleCards())
        XCTAssertEqual(hint(.more("review|inbox"), expanded), "↑↓ Move  ⏎ Show less  ⇧R Mark tab read  ⌘F Search")
        XCTAssertEqual(hint(.moreRows(card: "T1"), review), "↑↓ Move  ⏎ Expand  ← Hide activity  ⇧R Mark tab read  ⌘F Search")
        XCTAssertEqual(hint(.olderActivity(card: "T1"), review), "↑↓ Move  ⏎ Open  ← Hide activity  ⇧R Mark tab read  ⌘F Search")
        XCTAssertEqual(hint(.lessRows(card: "T1"), view(.review, expandedRows: ["T1"])), "↑↓ Move  ⏎ Show less  ← Hide activity  ⇧R Mark tab read  ⌘F Search")
    }

    /// The hint line keeps the height of the reserved lists (DESIGN.md,
    /// "Keyboard"): every list the builders make is one of them with some
    /// hints left out, in their order, so it never wraps to more lines.
    func testEveryHintListFitsInAReservedOne() {
        func fits(_ hints: [KeyHint]) -> Bool {
            PopoverLogic.reservedHintSets.contains { reserved in
                var rest = reserved[...]
                for hint in hints {
                    guard let at = rest.firstIndex(of: hint) else { return false }
                    rest = rest[rest.index(after: at)...]
                }
                return true
            }
        }
        let closed = view(.review)
        let views = [
            view(.review), view(.mine), view(.all), view(nil), view(nil, cards: []), view(.review, cards: []),
            ListView(tab: .review, sections: closed.sections, cards: closed.cards, compact: true),
            ListView(tab: .review, sections: layout(.review, collapsed: ["review|inbox"]), cards: sampleCards()),
            ListView(tab: .review, sections: layout(.review, expanded: ["review|inbox"]), cards: sampleCards()),
            view(.review, expandedRows: ["T1"]),
        ]
        var checked = 0
        for v in views {
            for selection in [nil] + PopoverLogic.items(v).map(Optional.some) {
                let hints = PopoverLogic.hints(selection: selection, view: v)
                XCTAssertTrue(fits(hints), "\(String(describing: selection)): \(hints.map(\.text))")
                checked += 1
            }
        }
        XCTAssertGreaterThan(checked, 30)
        for tab in [ListTab.all, .review, .mine] {
            for reorder in [false, true] {
                for toggle in [false, true] {
                    XCTAssertTrue(fits(PopoverLogic.multipleHints(tab: tab, canReorder: reorder, canToggle: toggle)))
                }
            }
        }
        for text in [false, true] {
            for items in [false, true] { XCTAssertTrue(fits(PopoverLogic.searchHints(hasText: text, hasItems: items))) }
        }
        XCTAssertTrue(fits(PopoverLogic.multipleDismissedHints))
        XCTAssertTrue(fits([]), "a confirmation sheet shows")
        XCTAssertFalse(fits([PopoverLogic.searchHint, PopoverLogic.moveHint]), "out of order: the check is not vacuous")
    }

    func testWhatTheKeysAskFor() {
        let review = view(.review)
        func act(_ key: Key, _ selection: SelectionItem?, _ view: ListView = review) -> PopoverAction? {
            PopoverLogic.action(for: key, selection: selection, view: view)
        }
        XCTAssertEqual(act(.open, .header(card: "T1")), .open("https://github.com/p/T1", read: nil))
        XCTAssertEqual(act(.open, .row(id: "A", card: "T1")), .open("https://github.com/c/A", read: "A"))
        XCTAssertEqual(act(.open, .section("review|inbox")), .toggleSection("review|inbox"))
        XCTAssertEqual(act(.open, .more("review|inbox")), .toggleMore("review|inbox"))
        XCTAssertEqual(act(.open, .moreRows(card: "T1")), .expandRows(card: "T1"))
        XCTAssertEqual(act(.open, .olderActivity(card: "T1")), .open("https://github.com/p/T1", read: nil))
        XCTAssertEqual(act(.open, .lessRows(card: "T1")), .collapseRows(card: "T1"))
        XCTAssertEqual(act(.markAllRead, nil), .markAllRead)
        XCTAssertNil(act(.markAllRead, nil, view(nil)), "no rows in the Dismissed list")
        // ⌫: the card of the header or the row; Restore in Dismissed.
        XCTAssertEqual(act(.delete, .row(id: "A", card: "T1")), .dismiss(card: "T1"))
        XCTAssertEqual(act(.delete, .header(card: "X1"), view(nil)), .restore(card: "X1"))
        XCTAssertNil(act(.delete, .section("review|inbox")))
        // ⌥↑↓ past the previous or next reference card; past V1, the top.
        XCTAssertEqual(act(.reorder(up: true), .header(card: "T2")),
                       .place(PlaceMove(card: "T2", target: .review(.inbox), position: .top, verb: .move)))
        XCTAssertEqual(act(.reorder(up: true), .header(card: "T3")),
                       .place(PlaceMove(card: "T3", target: .review(.inbox), position: .before("T2"), verb: .move)))
        XCTAssertEqual(act(.reorder(up: false), .row(id: "A", card: "T1")),
                       .place(PlaceMove(card: "T1", target: .review(.inbox), position: .before("T3"), verb: .move)))
        XCTAssertNil(act(.reorder(up: true), .header(card: "T1")), "the top")
        XCTAssertEqual(act(.reorder(up: false), .header(card: "T5")),
                       .place(PlaceMove(card: "T5", target: .review(.inbox), position: .before("T7"), verb: .move)), "past muted T6, shown")
        XCTAssertEqual(act(.reorder(up: true), .header(card: "T7")),
                       .place(PlaceMove(card: "T7", target: .review(.inbox), position: .before("T6"), verb: .move)), "a muted card shown moves")
        XCTAssertNil(act(.reorder(up: false), .header(card: "T7")), "the last")
        XCTAssertNil(act(.reorder(up: true), .header(card: "D1")), "Done")
        XCTAssertNil(act(.reorder(up: true), .header(card: "T2"), view(.all)), "All")
        XCTAssertEqual(act(.reorder(up: false), .header(card: "M1"), view(.mine)),
                       .place(PlaceMove(card: "M1", target: .mine(.inbox), position: .bottom, verb: .move)))
        XCTAssertEqual(act(.reorder(up: true), .header(card: "M2"), view(.mine)),
                       .place(PlaceMove(card: "M2", target: .mine(.inbox), position: .top, verb: .move)))
        // I / D / W in Review and Mine, also for a muted card.
        XCTAssertEqual(act(.moveTo(.doing), .header(card: "T1")),
                       .place(PlaceMove(card: "T1", target: .review(.doing), position: .byDefault, verb: .move)))
        XCTAssertEqual(act(.moveTo(.waiting), .header(card: "T7")),
                       .place(PlaceMove(card: "T7", target: .review(.waiting), position: .byDefault, verb: .move)))
        XCTAssertNil(act(.moveTo(.inbox), .header(card: "T1")), "already there")
        XCTAssertEqual(act(.moveTo(.inbox), .header(card: "D1")),
                       .place(PlaceMove(card: "D1", target: .review(.inbox), position: .byDefault, verb: .move)), "out of Done")
        XCTAssertNil(act(.reorder(up: false), .header(card: "M3"), view(.mine)), "Mine's Done")
        XCTAssertEqual(act(.moveTo(.doing), .header(card: "M1"), view(.mine)),
                       .place(PlaceMove(card: "M1", target: .mine(.doing), position: .byDefault, verb: .move)), "Mine")
        XCTAssertEqual(act(.moveTo(.waiting), .row(id: "m1", card: "M1"), view(.mine)),
                       .place(PlaceMove(card: "M1", target: .mine(.waiting), position: .byDefault, verb: .move)), "a row's card")
        XCTAssertNil(act(.moveTo(.inbox), .header(card: "M1"), view(.mine)), "already there")
        XCTAssertEqual(act(.moveTo(.inbox), .header(card: "M3"), view(.mine)),
                       .place(PlaceMove(card: "M3", target: .mine(.inbox), position: .byDefault, verb: .move)), "out of Mine's Done")
        XCTAssertNil(act(.moveTo(.inbox), .header(card: "N1"), view(.all)), "All")
        XCTAssertNil(act(.moveTo(.doing), .header(card: "M1"), view(.all)), "All, a card placed in Mine")
        XCTAssertNil(act(.moveTo(.doing), .header(card: "T1"), view(.all)), "All, a card placed in Review")
    }

    func testTheLinkCommandCCopies() {
        let review = view(.review)
        XCTAssertEqual(PopoverLogic.link(for: .header(card: "T1"), view: review), "https://github.com/p/T1")
        XCTAssertEqual(PopoverLogic.link(for: .row(id: "A", card: "T1"), view: review), "https://github.com/c/A")
        XCTAssertNil(PopoverLogic.link(for: .section("review|inbox"), view: review))
        XCTAssertNil(PopoverLogic.link(for: nil, view: review))
    }
}

final class MenuTests: XCTestCase {
    func titles(_ entries: [MenuEntry?]) -> [String] {
        entries.map { $0?.title ?? "-" }
    }

    /// Main.html, "Right-click on a card header in Review › Inbox".
    func testACardInInbox() {
        let menu = PopoverLogic.menu(for: .header(card: "T1"), view: view(.review), login: "example-work")
        XCTAssertEqual(titles(menu), [
            "Open on GitHub", "Copy link", "-", "Move to Doing", "Move to Waiting", "Move to Done", "Remove from Review", "-",
            "Mute this pull request", "Mute example-org/api", "Mute @al", "-", "Dismiss", "-", "Mark this pull request as read", "Mark tab as read",
        ])
        // Nothing unread in the tab: neither item, nor their separator.
        let read = PopoverLogic.menu(for: .header(card: "T1"), view: view(.review), login: "example-work", canMarkAllRead: false)
        XCTAssertEqual(Array(titles(read).suffix(3)), ["Dismiss", "-", "Mark this pull request as read"], "no Mark tab as read")
        XCTAssertEqual(titles(PopoverLogic.readEntries([], selected: false, canMarkAllRead: false)), [], "no card with an unread row, nothing in the tab")
        XCTAssertEqual(titles(PopoverLogic.readEntries([], selected: false, canMarkAllRead: true)), ["-", "Mark tab as read"])
        XCTAssertEqual(menu[3]?.action, .place(PlaceMove(card: "T1", target: .review(.doing), position: .byDefault, verb: .move)))
        XCTAssertEqual(menu[5]?.action, .place(PlaceMove(card: "T1", target: .review(.done), position: .byDefault, verb: .move)))
        XCTAssertEqual(menu[6]?.action, .place(PlaceMove(card: "T1", target: .none, position: .byDefault, verb: .remove)))
        XCTAssertEqual(menu[9]?.action, .mute(.repo, "example-org/api"))
    }

    /// An assigned card in Mine: no `Copy` item (no text can be selected).
    func testAnAssignedCardInMine() {
        let menu = PopoverLogic.menu(for: .header(card: "M2"), view: view(.all), login: "example-work")
        XCTAssertEqual(titles(menu), [
            "Open on GitHub", "Copy link", "-", "Move to Doing", "Move to Waiting", "Move to Done", "Remove from Mine", "-",
            "Mute this pull request", "Mute acme-corp/web", "Mute @mk", "-", "Dismiss", "-", "Mark tab as read",
        ])
        XCTAssertEqual(menu[3]?.action, .place(PlaceMove(card: "M2", target: .mine(.doing), position: .byDefault, verb: .move)))
        XCTAssertEqual(menu[4]?.action, .place(PlaceMove(card: "M2", target: .mine(.waiting), position: .byDefault, verb: .move)))
        XCTAssertEqual(menu[5]?.action, .place(PlaceMove(card: "M2", target: .mine(.done), position: .byDefault, verb: .move)))
        XCTAssertFalse(titles(menu).contains("Move to Mine"))
    }

    /// A card in Done moves out and is removed like any other (DESIGN.md,
    /// "Review" and the mouse table of "Keyboard").
    func testACardInDone() {
        let all = view(.all)
        func items(_ id: String) -> [MenuEntry?] {
            PopoverLogic.menu(for: .header(card: id), view: all, login: "example-work")
        }
        let d1 = items("D1")
        XCTAssertEqual(Array(titles(d1)[2...7]), ["-", "Move to Inbox", "Move to Doing", "Move to Waiting", "Remove from Review", "-"])
        XCTAssertEqual(d1[3]?.action, .place(PlaceMove(card: "D1", target: .review(.inbox), position: .byDefault, verb: .move)), "Inbox first")
        XCTAssertEqual(d1[4]?.action, .place(PlaceMove(card: "D1", target: .review(.doing), position: .byDefault, verb: .move)))
        let m3 = items("M3")
        XCTAssertEqual(Array(titles(m3)[2...6]), ["-", "Move to Inbox", "Move to Doing", "Move to Waiting", "-"], "your own PR stays in Mine")
        XCTAssertEqual(m3[3]?.action, .place(PlaceMove(card: "M3", target: .mine(.inbox), position: .byDefault, verb: .move)))
        XCTAssertEqual(m3[4]?.action, .place(PlaceMove(card: "M3", target: .mine(.doing), position: .byDefault, verb: .move)))
    }

    func testPlacementItemsLeaveOutWhatDoesNotApply() {
        let all = view(.all)
        func items(_ id: String) -> [String] {
            titles(PopoverLogic.menu(for: .header(card: id), view: all, login: "example-work"))
        }
        XCTAssertFalse(items("M1").contains("Remove from Mine"), "your own PR stays in Mine")
        XCTAssertFalse(items("M1").contains { $0.hasPrefix("Mute @") }, "no Mute @<your login>")
        XCTAssertTrue(items("M1").contains("Mute example-org/api"))
        XCTAssertTrue(items("N1").contains("Add to Review"))
        XCTAssertTrue(items("N1").contains("Add to Mine"))
        let menu = PopoverLogic.menu(for: .header(card: "N1"), view: all, login: "x")
        XCTAssertEqual(menu[3]?.action, .place(PlaceMove(card: "N1", target: .review(.inbox), position: .byDefault, verb: .add)))
        XCTAssertEqual(menu[4]?.action, .place(PlaceMove(card: "N1", target: .mine(.inbox), position: .byDefault, verb: .add)))
        let own = card("O", authored: true)
        let ownMenu = titles(PopoverLogic.menu(for: .header(card: "O"), view: view(.all, cards: [own]), login: "x"))
        XCTAssertFalse(ownMenu.contains("Add to Review"), "your own PR is never in Review")
        XCTAssertTrue(ownMenu.contains("Add to Mine"))
        let t7 = titles(PopoverLogic.menu(for: .header(card: "T7"), view: view(.review), login: "x"))
        XCTAssertTrue(t7.contains("Unmute this pull request"))
        XCTAssertTrue(t7.contains("Mute example-org/api"))
        XCTAssertTrue(t7.contains("Unmute @example-bot"))
    }

    /// Main.html, "Right-click on a row".
    func testARowMenu() {
        let review = view(.review)
        let menu = PopoverLogic.menu(for: .row(id: "A", card: "T1"), view: review, login: "example-work")
        XCTAssertEqual(titles(menu), ["Open on GitHub", "Copy link", "-", "Mute @al", "-", "Mark this pull request as read", "Mark tab as read"])
        XCTAssertEqual(menu[5]?.action, .markRead(cards: ["T1"]), "the row's pull request")
        XCTAssertEqual(menu[0]?.action, .open("https://github.com/c/A", read: "A"))
        XCTAssertEqual(titles(PopoverLogic.menu(for: .row(id: "A", card: "T1"), view: review, login: "AL")),
                       ["Open on GitHub", "Copy link", "-", "Mark this pull request as read", "Mark tab as read"], "your own row")
        XCTAssertEqual(titles(PopoverLogic.menu(for: .row(id: "r1", card: "R1"), view: review, login: "x")),
                       ["Open on GitHub", "Copy link", "-", "Mark tab as read"], "no actor, and no unread row on the card")
        XCTAssertEqual(PopoverLogic.menu(for: .row(id: "A", card: "T1"), view: review, login: "x", mutes: Mutes(users: ["Al"]))[3]?.action,
                       .unmute(.user, "al"))
        XCTAssertEqual(PopoverLogic.menu(for: .section("review|inbox"), view: review, login: "x"), [])
    }

    func testADismissedCardMenu() {
        let menu = PopoverLogic.menu(for: .header(card: "X1"), view: view(nil), login: "x")
        XCTAssertEqual(titles(menu), ["Open on GitHub", "Copy link", "Restore", "-", "Remove from Dismissed\u{2026}"])
        XCTAssertEqual(menu[2]?.action, .restore(card: "X1"))
        XCTAssertEqual(menu[4]?.action, .confirmRemove(cards: ["X1"]))
    }
}

final class CardMoveTests: XCTestCase {
    func testWhereADropLands() {
        let sections = layout(.review)
        XCTAssertEqual(CardDrop.target(.card("T3", lowerHalf: false), sections: sections), DropTarget(section: "review|inbox", position: .before("T3")))
        XCTAssertEqual(CardDrop.target(.card("T3", lowerHalf: true), sections: sections), DropTarget(section: "review|inbox", position: .before("T4")))
        XCTAssertEqual(CardDrop.target(.card("T5", lowerHalf: true), sections: sections), DropTarget(section: "review|inbox", position: .before("T6")),
                       "the lower half of the last shown: before the first folded")
        XCTAssertEqual(CardDrop.target(.card("T6", lowerHalf: false), sections: sections), DropTarget(section: "review|inbox", position: .before("T6")),
                       "a muted card shown is a place like the others")
        XCTAssertEqual(CardDrop.target(.card("T7", lowerHalf: true), sections: sections), DropTarget(section: "review|inbox", position: .bottom))
        XCTAssertEqual(CardDrop.target(.header("review|doing"), sections: sections), DropTarget(section: "review|doing", position: .top),
                       "a heading: the top")
        let first = sections[3].matching[0].id
        XCTAssertEqual(CardDrop.target(.card(first, lowerHalf: false), sections: sections), DropTarget(section: "review|inbox", position: .top),
                       "the first card's upper half: the top")
        XCTAssertEqual(CardDrop.target(.more("review|inbox"), sections: sections), DropTarget(section: "review|inbox", position: .before("T6")),
                       "+ N more PRs: right after the last card shown")
        let collapsed = layout(.review, collapsed: ["review|waiting"])
        XCTAssertEqual(CardDrop.target(.header("review|waiting"), sections: collapsed), DropTarget(section: "review|waiting", position: .top))
        XCTAssertEqual(CardDrop.target(.header("review|done"), sections: sections), DropTarget(section: "review|done", position: .byDefault),
                       "Done by its own order")
        XCTAssertEqual(CardDrop.target(.card("D1", lowerHalf: false), sections: sections), DropTarget(section: "review|done", position: .byDefault))
        XCTAssertEqual(CardDrop.target(.card("M3", lowerHalf: true), sections: layout(.mine)), DropTarget(section: "mine|done", position: .byDefault))
        XCTAssertNil(CardDrop.target(.card("T1", lowerHalf: false), sections: layout(.all)), "no drag in All")
        XCTAssertEqual(CardDrop.target(.card("M2", lowerHalf: false), sections: layout(.mine)), DropTarget(section: "mine|inbox", position: .before("M2")))
        XCTAssertEqual(CardDrop.target(.card("M1", lowerHalf: false), sections: layout(.mine)), DropTarget(section: "mine|inbox", position: .top))
        XCTAssertEqual(CardDrop.target(.header("mine|doing"), sections: layout(.mine)), DropTarget(section: "mine|doing", position: .top),
                       "an empty section of Mine")
        XCTAssertEqual(CardDrop.target(.header("mine|waiting"), sections: layout(.mine)), DropTarget(section: "mine|waiting", position: .top))
        XCTAssertEqual(CardDrop.target(.header("mine|done"), sections: layout(.mine)), DropTarget(section: "mine|done", position: .byDefault))
    }

    func testTheLine() {
        let inbox = layout(.review)[3]
        XCTAssertEqual(CardDrop.lineAbove(DropTarget(section: inbox.key, position: .before("T3")), in: inbox), "T3")
        XCTAssertNil(CardDrop.lineAbove(DropTarget(section: inbox.key, position: .bottom), in: inbox), "above + 2 more PRs")
        XCTAssertEqual(CardDrop.lineAbove(DropTarget(section: inbox.key, position: .top), in: inbox), inbox.cards.first?.id, "the top")
        let open = layout(.review, expanded: ["review|inbox"])[3]
        XCTAssertNil(CardDrop.lineAbove(DropTarget(section: open.key, position: .bottom), in: open), "below the last card")
        XCTAssertEqual(CardDrop.lineAbove(DropTarget(section: open.key, position: .before("T6")), in: open), "T6")
        XCTAssertNil(CardDrop.lineAbove(DropTarget(section: inbox.key, position: .before("T6")), in: inbox), "a folded card: the end")
        let done = layout(.review)[0]
        XCTAssertEqual(CardDrop.lineAbove(DropTarget(section: done.key, position: .byDefault), in: done), "D1", "Done: the top")
    }

    func testADropBecomesAPlaceAndTheSameSpotNothing() {
        let cards = sampleCards()
        let t2 = cards[2]
        XCTAssertNil(CardDrop.move(t2, to: DropTarget(section: "review|inbox", position: .before("T3")), cards: cards))
        XCTAssertEqual(CardDrop.move(t2, to: DropTarget(section: "review|inbox", position: .before("T5")), cards: cards),
                       PlaceMove(card: "T2", target: .review(.inbox), position: .before("T5"), verb: .move))
        XCTAssertNil(CardDrop.move(cards[7], to: DropTarget(section: "review|inbox", position: .bottom), cards: cards), "T7 is the last already")
        XCTAssertEqual(CardDrop.move(cards[5], to: DropTarget(section: "review|inbox", position: .bottom), cards: cards),
                       PlaceMove(card: "T5", target: .review(.inbox), position: .bottom, verb: .move), "past the muted cards")
        XCTAssertEqual(CardDrop.move(cards[0], to: DropTarget(section: "review|inbox", position: .bottom), cards: cards),
                       PlaceMove(card: "R1", target: .review(.inbox), position: .bottom, verb: .move))
        XCTAssertEqual(CardDrop.move(cards[11], to: DropTarget(section: "mine|inbox", position: .before("M1")), cards: cards),
                       PlaceMove(card: "M2", target: .mine(.inbox), position: .before("M1"), verb: .move))
        XCTAssertEqual(CardDrop.move(cards[11], to: DropTarget(section: "mine|doing", position: .top), cards: cards),
                       PlaceMove(card: "M2", target: .mine(.doing), position: .top, verb: .move))
        XCTAssertEqual(CardDrop.move(cards[11], to: DropTarget(section: "mine|waiting", position: .top), cards: cards),
                       PlaceMove(card: "M2", target: .mine(.waiting), position: .top, verb: .move))
        // Into Done: no position; a card in Done stays where Done puts it.
        XCTAssertEqual(CardDrop.move(t2, to: DropTarget(section: "review|done", position: .byDefault), cards: cards),
                       PlaceMove(card: "T2", target: .review(.done), position: .byDefault, verb: .move))
        XCTAssertEqual(CardDrop.move(cards[11], to: DropTarget(section: "mine|done", position: .byDefault), cards: cards),
                       PlaceMove(card: "M2", target: .mine(.done), position: .byDefault, verb: .move))
        let d1 = cards.first { $0.id == "D1" }!
        XCTAssertNil(CardDrop.move(d1, to: DropTarget(section: "review|done", position: .byDefault), cards: cards))
        XCTAssertEqual(CardDrop.move(d1, to: DropTarget(section: "review|doing", position: .bottom), cards: cards),
                       PlaceMove(card: "D1", target: .review(.doing), position: .bottom, verb: .move), "a merged card moves out")
    }

    func order(_ cards: [Card], _ key: String) -> [String] {
        Listing.ranked(cards.filter { $0.sectionKey == key && !$0.isDismissed }).map(\.id)
    }

    /// Moves shown before the daemon answers follow its rules (DESIGN.md,
    /// "Review" and "Wire format", `place`).
    func testAMoveShownAtOnceFollowsThePlaceRules() {
        let cards = sampleCards()
        func place(_ id: String, _ target: PlaceTarget, _ position: PlacePosition = .byDefault) -> [Card] {
            LocalChange.place(PlaceMove(card: id, target: target, position: position, verb: .move)).apply(cards)
        }
        // To Inbox from Doing or Waiting: the top.
        var moved = place("R1", .review(.inbox))
        XCTAssertEqual(order(moved, "review|inbox"), ["R1", "T1", "T2", "T3", "T4", "T5", "T6", "T7"])
        XCTAssertEqual(order(moved, "review|doing"), [])
        XCTAssertEqual(moved.first { $0.id == "T7" }?.placement?.position, 7)
        moved = place("W1", .review(.inbox))
        XCTAssertEqual(order(moved, "review|inbox").first, "W1")
        // From elsewhere: the bottom, muted cards or not.
        moved = place("N1", .review(.inbox))
        XCTAssertEqual(order(moved, "review|inbox"), ["T1", "T2", "T3", "T4", "T5", "T6", "T7", "N1"])
        // A muted card moves like the others.
        moved = place("T6", .review(.doing))
        XCTAssertEqual(order(moved, "review|doing"), ["R1", "T6"])
        moved = place("T1", .review(.inbox), .before("T4"))
        XCTAssertEqual(order(moved, "review|inbox"), ["T2", "T3", "T1", "T4", "T5", "T6", "T7"])
        moved = place("T5", .review(.inbox), .top)
        XCTAssertEqual(order(moved, "review|inbox"), ["T5", "T1", "T2", "T3", "T4", "T6", "T7"])
        // Remove from …: no placement; the rest numbered again.
        moved = place("M1", .none)
        XCTAssertNil(moved.first { $0.id == "M1" }?.placement)
        XCTAssertEqual(moved.first { $0.id == "M2" }?.placement?.position, 0)
        // A closed PR without a placement goes straight to Done.
        let closed = card("Z", state: .closed)
        let added = LocalChange.place(PlaceMove(card: "Z", target: .mine(.inbox), position: .byDefault, verb: .add)).apply(cards + [closed])
        XCTAssertEqual(order(added, "mine|done"), ["Z", "M3"])
        // Into Done: the top, newest entry first; out of Done: no automatic
        // Dismiss any more.
        moved = place("T3", .review(.done))
        XCTAssertEqual(order(moved, "review|done"), ["T3", "D1"])
        XCTAssertEqual(order(moved, "review|inbox"), ["T1", "T2", "T4", "T5", "T6", "T7"])
        moved = place("M2", .mine(.done))
        XCTAssertEqual(order(moved, "mine|done"), ["M2", "M3"])
        var due = cards
        due[due.firstIndex { $0.id == "D1" }!].autoDismissAt = T0 + 86_400
        moved = LocalChange.place(PlaceMove(card: "D1", target: .review(.inbox), position: .byDefault, verb: .move)).apply(due)
        XCTAssertEqual(order(moved, "review|inbox"), ["T1", "T2", "T3", "T4", "T5", "T6", "T7", "D1"], "from Done: the bottom")
        XCTAssertNil(moved.first { $0.id == "D1" }?.autoDismissAt)
    }

    /// Mine's moves shown at once follow the same rules as Review's: to
    /// Inbox at the top from Doing or Waiting of the same tab, else at the
    /// bottom (DESIGN.md, "Mine", "Wire format").
    func testAMoveInMineShownAtOnceFollowsThePlaceRules() {
        var cards = sampleCards()
        cards.append(card("MD", pr: "example-org/api#430", authored: true, placement: mine(.doing, 0)))
        cards.append(card("MW", pr: "example-org/api#431", authored: true, placement: mine(.waiting, 0)))
        func place(_ id: String, _ target: PlaceTarget, _ position: PlacePosition = .byDefault) -> [Card] {
            LocalChange.place(PlaceMove(card: id, target: target, position: position, verb: .move)).apply(cards)
        }
        XCTAssertEqual(order(place("MD", .mine(.inbox)), "mine|inbox"), ["MD", "M1", "M2"], "from Mine's Doing: the top")
        XCTAssertEqual(order(place("MW", .mine(.inbox)), "mine|inbox"), ["MW", "M1", "M2"], "from Mine's Waiting: the top")
        XCTAssertEqual(order(place("M3", .mine(.inbox)), "mine|inbox"), ["M1", "M2", "M3"], "from Done: the bottom")
        XCTAssertEqual(order(place("R1", .mine(.inbox)), "mine|inbox"), ["M1", "M2", "R1"], "from Review's Doing: the bottom")
        XCTAssertEqual(order(place("N1", .mine(.inbox)), "mine|inbox"), ["M1", "M2", "N1"], "without a placement: the bottom")
        XCTAssertEqual(order(place("MW", .review(.inbox)), "review|inbox").last, "MW", "from Mine's Waiting to Review: the bottom")
        XCTAssertEqual(order(place("M1", .mine(.doing)), "mine|doing"), ["MD", "M1"], "to Doing: the bottom")
        XCTAssertEqual(order(place("M2", .mine(.waiting), .top), "mine|waiting"), ["M2", "MW"])
        let done = place("M1", .mine(.done))
        XCTAssertEqual(order(done, "mine|done"), ["M1", "M3"])
        XCTAssertEqual(done.first { $0.id == "M1" }?.placement?.section.value, .done)
    }

    func testDismissRestoreReadAndMuteShownAtOnce() {
        let cards = sampleCards()
        let dismissed = LocalChange.dismiss(card: "T1", at: T0, expiresAt: T0 + 7 * 86_400).apply(cards)
        XCTAssertEqual(Listing.dismissed(dismissed).first?.id, "T1")
        XCTAssertFalse(Listing.cards(dismissed, tab: .review).contains { $0.id == "T1" })
        XCTAssertEqual(dismissed.first { $0.id == "T1" }?.placement, cards[1].placement, "the placement stays")
        let restored = LocalChange.restore(card: "X1").apply(cards)
        XCTAssertNil(restored.first { $0.id == "X1" }?.dismissedAt)
        let read = LocalChange.read(["A", "t7"]).apply(cards)
        XCTAssertEqual(read[1].rows[0].unread, false)
        XCTAssertEqual(read[7].rows[0].unread, false)

        let repo = LocalChange.mute(.repo, "Example-Org/Web").apply(cards)
        let r1 = repo[0]
        XCTAssertEqual(r1.muted, [.known(.repo)])
        XCTAssertEqual(r1.rows[0].muted, true)
        XCTAssertEqual(order(repo, "review|doing"), ["R1"])
        XCTAssertEqual(order(repo, "review|inbox"), ["T1", "T2", "T3", "T4", "T5", "T6", "T7"], "a mute moves no card")
        // A user's rows in other PRs, but not mentions, state changes or
        // reactions.
        var mixed = cards
        mixed[1].rows.append(row("S", pr: "example-org/api#407", kind: .checksFailed, actor: "al"))
        let user = LocalChange.mute(.user, "AL").apply(mixed)
        XCTAssertEqual(user[1].muted, [.known(.author)], "al wrote T1")
        XCTAssertEqual(user[1].rows.map(\.muted), [false, true, true, true, true, true], "the mention stays blue")
        let other = LocalChange.mute(.user, "rk").apply(mixed)
        XCTAssertEqual(other[1].muted, [], "rk did not write T1")
        XCTAssertEqual(other[1].rows.map(\.muted), [false, false, false, true, false, false], "only rk's reply")
        let unmuted = LocalChange.unmute(.user, "example-bot").apply(cards)
        XCTAssertEqual(unmuted[6].muted, [])
        XCTAssertEqual(unmuted[6].rows[0].muted, false)
        XCTAssertEqual(unmuted[7].muted, [.known(.pr)], "still muted by itself")
        let pr = LocalChange.mute(.pr, "acme-corp/web#80").apply(cards)
        XCTAssertEqual(pr[13].muted, [.known(.pr)])
        XCTAssertEqual(pr[13].prMute, .known(.mute))
        XCTAssertEqual(LocalChange.mute(.pr, "x").verb, .mute)
        XCTAssertEqual(LocalChange.read([]).verb, .markAsRead)
    }

    /// A local mute touches only what it targets: a row the daemon sent
    /// muted (by a user mute the app has not read) stays muted when another
    /// card is muted or unmuted.
    func testALocalMuteLeavesOtherCardsAsTheDaemonSentThem() {
        var cards = sampleCards()
        cards[1].rows[1].muted = true
        let muted = LocalChange.mute(.pr, "acme-corp/web#80").apply(cards)
        XCTAssertEqual(muted[1].rows[1].muted, true, "another card")
        XCTAssertEqual(muted[1], cards[1])
        let unmuted = LocalChange.unmute(.repo, "example-org/web").apply(cards)
        XCTAssertEqual(unmuted[1], cards[1], "another card")
        let user = LocalChange.mute(.user, "nobody-here").apply(cards)
        XCTAssertEqual(user, cards, "no card or row of that user")
    }
}

/// `Dismiss all` on the heading of Done (DESIGN.md, "Dismiss", "`Dismiss
/// all`"; "Section size").
final class DismissAllTargetTests: XCTestCase {
    /// Review's Done: D1 and E1–E5 merged, E6 merged and muted (its author
    /// muted).
    func doneCards() -> [Card] {
        var cards = sampleCards()
        for n in 1...6 {
            cards.append(card("E\(n)", pr: "example-org/web#\(300 + n)", author: n == 6 ? "example-bot" : "ts", state: .merged,
                              placement: review(.done, n), muted: n == 6 ? [.author] : []))
        }
        return cards
    }

    func done(_ tab: ListTab = .review, cards: [Card]? = nil, filter: ListFilter = mutedHidden, search: String = "",
              collapsed: Set<String> = [], expanded: Set<String> = []) -> SectionLayout? {
        layout(tab, cards: cards ?? doneCards(), collapsed: collapsed, expanded: expanded, search: search, filter: filter).first { $0.isDone }
    }

    func testTheCardsAreThoseTheFilterAndTheSearchLeaveFoldedOnesIncluded() {
        let section = done()!
        XCTAssertEqual(section.cards.count, 5, "five shown, one folded")
        XCTAssertEqual(section.more, 1)
        XCTAssertEqual(section.dismissAllCards?.map(\.id), ["D1", "E1", "E2", "E3", "E4", "E5"], "the folded one too, not muted E6")
        XCTAssertEqual(section.detail, "6 PRs")
        XCTAssertEqual(done(filter: mutedShown)?.dismissAllCards?.count, 7, "the Filter shows the muted one")
        // The search leaves fewer cards than the heading counts.
        let searched = done(search: "web#30")!
        XCTAssertEqual(searched.dismissAllCards?.map(\.id), ["E1", "E2", "E3", "E4", "E5"])
        XCTAssertEqual(searched.detail, "6 PRs", "the count ignores the search")
        // `Unread only` keeping read cards: they are shown, so they are taken.
        let kept = layout(.review, cards: doneCards(), filter: ListFilter(unreadOnly: true), kept: ["E2", "E3"]).first { $0.isDone }
        XCTAssertEqual(kept?.dismissAllCards?.map(\.id), ["E2", "E3"])
    }

    /// Two or more cards: one card has its own ×, which does the same.
    func testItShowsForTwoCardsOrMore() {
        let one = sampleCards().filter { $0.id == "D1" }
        let two = one + [card("E1", pr: "example-org/web#301", state: .merged, placement: review(.done, 1))]
        XCTAssertNil(done(cards: one)?.dismissAllCards, "one card")
        XCTAssertEqual(done(cards: two)?.dismissAllCards?.map(\.id), ["D1", "E1"], "two cards")
        XCTAssertNil(done(search: "web#303")?.dismissAllCards, "the search leaves one")
        XCTAssertNil(done(filter: ListFilter(statuses: [.closed]))?.dismissAllCards, "the Filter leaves none")
        var closed = doneCards()
        closed[closed.firstIndex { $0.id == "E1" }!].stateLabel = .known(.closed)
        XCTAssertNil(done(cards: closed, filter: ListFilter(statuses: [.closed]))?.dismissAllCards, "the Filter leaves one")
        // Folded cards count: five shown, one folded behind "+ 1 more PR".
        let six = done()!
        XCTAssertEqual(six.cards.count, 5)
        XCTAssertEqual(six.dismissAllCards?.count, 6)
    }

    func testItShowsOnlyOnAnOpenDoneWithCards() {
        XCTAssertNil(done(collapsed: ["review|done"])?.dismissAllCards, "collapsed")
        XCTAssertNil(done(filter: ListFilter(statuses: [.open]))?.dismissAllCards, "the Filter leaves no card: an empty Done")
        XCTAssertNotNil(done(filter: ListFilter(statuses: [.open])), "the empty Done still shows")
        XCTAssertNil(done(search: "zzz"), "no match: no section")
        let sections = layout(.review, cards: doneCards())
        XCTAssertEqual(sections.map { $0.dismissAllCards != nil }, [true, false, false, false], "Done only")
        XCTAssertNil(layout(.all, cards: doneCards()).first { $0.dismissAllCards != nil }, "not in All")
        XCTAssertNil(done(.mine, cards: sampleCards())?.dismissAllCards, "Mine's Done with one card")
        let m4 = card("M4", authored: true, state: .merged, placement: mine(.done, 1))
        XCTAssertEqual(done(.mine, cards: sampleCards() + [m4])?.dismissAllCards?.map(\.id), ["M3", "M4"], "Mine's Done too")
        XCTAssertEqual(done(expanded: ["review|done"])?.dismissAllCards?.count, 6, "expanded: the same cards")
    }

    func testTheConfirmationTexts() {
        XCTAssertEqual(DismissedText.confirmAllTitle(count: 12), "Dismiss 12 pull requests?")
        XCTAssertEqual(DismissedText.confirmAllTitle(count: 2), "Dismiss 2 pull requests?")
        XCTAssertEqual(DismissedText.confirmAllText(keepDays: 7),
                       "They move to the Dismissed list and are removed after 7 days. You can restore them from there.")
        XCTAssertEqual(DismissedText.confirmAllText(keepDays: 1),
                       "They move to the Dismissed list and are removed after 1 day. You can restore them from there.")
        XCTAssertEqual(DismissConfirmation.all(section: "review|done", cards: ["a", "b"]).title, "Dismiss 2 pull requests?")
        XCTAssertEqual(DismissConfirmation.card("a").title, "Dismiss this pull request?")
        XCTAssertEqual(DismissConfirmation.card("a").text(keepDays: 7), DismissedText.confirmText(keepDays: 7))
        XCTAssertEqual(DismissedText.dismissAll, "Dismiss all")
        XCTAssertEqual(SettingsText.confirmDismissDetail, "Asks when you press × on a card or Dismiss all")
    }
}

/// The Dismissed list by repository (DESIGN.md, "Dismissed list").
final class DismissedGroupTests: XCTestCase {
    func dismissed(_ id: String, _ pr: String, at: Int64) -> Card {
        card(id, pr: pr, dismissedAt: at, expires: at + 7 * 86_400)
    }

    func testTheGroupsAndTheirOrder() {
        let cards = [
            dismissed("a1", "example-org/api#1", at: 100),
            dismissed("w1", "example-org/web#1", at: 300),
            dismissed("a2", "example-org/api#2", at: 200),
            dismissed("i1", "acme-corp/infra#1", at: 50),
            dismissed("w2", "example-org/web#2", at: 10),
            card("open", pr: "example-org/api#9"),
        ]
        let groups = Listing.dismissedGroups(cards, filter: mutedShown, search: "")
        XCTAssertEqual(groups.map(\.repository), ["example-org/web", "example-org/api", "acme-corp/infra"], "by the newest dismissal in each")
        XCTAssertEqual(groups.map(\.detail), ["2 PRs", "2 PRs", "1 PR"])
        XCTAssertEqual(groups.map { $0.cards.map(\.id) }, [["w1", "w2"], ["a2", "a1"], ["i1"]], "newest first inside")
    }

    func testTheSameTimeGoesByNameIgnoringCase() {
        let cards = [
            dismissed("b", "Beta/app#1", at: 100),
            dismissed("a", "alpha/app#1", at: 100),
            dismissed("c", "charlie/app#1", at: 100),
            dismissed("c2", "charlie/app#2", at: 100),
            dismissed("c1", "charlie/app#3", at: 100),
        ]
        let groups = Listing.dismissedGroups(cards, filter: mutedShown, search: "")
        XCTAssertEqual(groups.map(\.repository), ["alpha/app", "Beta/app", "charlie/app"])
        XCTAssertEqual(groups[2].cards.map(\.id), ["c", "c1", "c2"], "the same time: by id, as 0.5")
    }

    func testTheSearchLeavesOutGroupsButNotTheCountsNorTheOrder() {
        let cards = [
            dismissed("w1", "example-org/web#1", at: 300),
            dismissed("a1", "example-org/api#1", at: 200),
            dismissed("a2", "example-org/api#2", at: 100),
        ]
        var titled = cards
        titled[2].title = "Fix the retry"
        let groups = Listing.dismissedGroups(titled, filter: mutedShown, search: "retry")
        XCTAssertEqual(groups.map(\.repository), ["example-org/api"], "a group with no match is left out")
        XCTAssertEqual(groups[0].detail, "2 PRs", "the count ignores the search")
        XCTAssertEqual(groups[0].cards.map(\.id), ["a2"])
        // The order comes from every card: a1 keeps api's place.
        let both = Listing.dismissedGroups(titled, filter: mutedShown, search: "example-org")
        XCTAssertEqual(both.map(\.repository), ["example-org/web", "example-org/api"])
        XCTAssertEqual(Listing.dismissedGroups([], filter: mutedShown, search: ""), [])
    }

    /// ↑↓ go from card to card across the groups; the headings are not
    /// items (DESIGN.md, "Selection and keys").
    func testTheArrowsSkipTheHeadings() {
        let cards = [
            dismissed("w1", "example-org/web#1", at: 300),
            dismissed("a1", "example-org/api#1", at: 200),
            dismissed("w2", "example-org/web#2", at: 100),
        ]
        let items = PopoverLogic.items(view(nil, cards: cards))
        XCTAssertEqual(items, [.header(card: "w1"), .header(card: "w2"), .header(card: "a1")])
        XCTAssertEqual(PopoverLogic.move(.header(card: "w2"), up: false, in: items), .header(card: "a1"))
        XCTAssertEqual(PopoverLogic.move(.header(card: "a1"), up: true, in: items), .header(card: "w2"))
    }
}

/// DESIGN.md, "Review", "Mine", "Keyboard", "Mouse": the section Todo is
/// Inbox, with the key I and `Move to …` in the order of the flow.
final class InboxTests: XCTestCase {
    func titles(_ entries: [MenuEntry?]) -> [String] {
        entries.map { $0?.title ?? "-" }
    }

    func testTheSectionIsInboxOnTheWireAndOnScreen() throws {
        XCTAssertEqual(PlacementSection.inbox.rawValue, "inbox")
        XCTAssertEqual(PlacementSection.inbox.title, "Inbox")
        XCTAssertNil(PlacementSection(rawValue: "todo"), "0.7's value is no section")
        let json = #"{"tab":"review","section":"inbox","position":2}"#
        XCTAssertEqual(try JSONDecoder().decode(Placement.self, from: Data(json.utf8)), Placement(tab: .review, section: .inbox, position: 2))
        XCTAssertEqual(layout(.review).last?.title, "Inbox", "still the last section")
        XCTAssertEqual(card("x", placement: review(.inbox, 0)).placementTag, "Review · Inbox")
        XCTAssertEqual(card("x", placement: mine(.inbox, 0)).placementTag, "Mine · Inbox")
    }

    func testTheKeyHintsReadIDW() {
        let shown = view(.review)
        let hints = PopoverLogic.hints(selection: .header(card: "T1"), view: shown).map(\.key)
        XCTAssertTrue(hints.contains("I D W"))
        XCTAssertFalse(hints.contains("D T W"))
        XCTAssertTrue(PopoverLogic.multipleHints(tab: .mine, canReorder: false).map(\.key).contains("I D W"))
    }

    /// One card's menu: Inbox, Doing, Waiting, Done, the card's own section
    /// left out; Add to Review and Add to Mine put the card in Inbox.
    func testTheMenusFollowTheFlow() {
        let all = view(.all)
        let doing = titles(PopoverLogic.menu(for: .header(card: "R1"), view: all, login: "example-user"))
        XCTAssertEqual(doing.filter { $0.hasPrefix("Move to") }, ["Move to Inbox", "Move to Waiting", "Move to Done"])
        let inbox = titles(PopoverLogic.menu(for: .header(card: "T1"), view: all, login: "example-user"))
        XCTAssertEqual(inbox.filter { $0.hasPrefix("Move to") }, ["Move to Doing", "Move to Waiting", "Move to Done"])
        let add = PopoverLogic.menu(for: .header(card: "N1"), view: all, login: "example-user").compactMap { $0 }
        XCTAssertEqual(
            add.first { $0.title == "Add to Review" }?.action,
            .place(PlaceMove(card: "N1", target: .review(.inbox), position: .byDefault, verb: .add))
        )
        XCTAssertEqual(MultiRules.operations(.all).map(\.title), ["Add to Review", "Add to Mine"])
    }
}
