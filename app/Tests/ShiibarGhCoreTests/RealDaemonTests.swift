// The supervisor and the client against the real daemon. The daemon binary
// comes from `SHIIBAR_GH_TEST_DAEMON` (a `dev-ingest` build, which never
// reaches the real Keychain or GitHub); without it these tests are skipped.
// The state directory is a temporary one, passed as `SHIIBAR_GH_STATE_DIR`
// through the launcher's environment.

import Foundation
@testable import ShiibarGhCore
import XCTest

final class RealDaemonTests: XCTestCase {
    var dir = ""
    var binary: URL!
    /// The supervisors and launchers a test started: stopped and their
    /// daemons ended in `tearDown`, so no daemon outlives its test (a
    /// supervisor left running starts its daemon again after `shutdown`).
    var supervisors: [DaemonSupervisor] = []
    var launchers: [TestLauncher] = []

    override func setUpWithError() throws {
        guard let path = ProcessInfo.processInfo.environment["SHIIBAR_GH_TEST_DAEMON"], !path.isEmpty else {
            throw XCTSkip("SHIIBAR_GH_TEST_DAEMON is not set")
        }
        binary = URL(fileURLWithPath: path)
        dir = temporaryDirectory()
    }

    override func tearDown() {
        for supervisor in supervisors {
            let stopped = expectation(description: "supervisor stopped")
            supervisor.shutdown(timeout: 2) { stopped.fulfill() }
            wait(for: [stopped], timeout: 5)
        }
        supervisors = []
        if !dir.isEmpty {
            let socket = StateDirectory.socket(root: dir)
            let api = SocketDaemonAPI(socketPath: socket, timeout: 1)
            let done = expectation(description: "shutdown")
            Task {
                try? await api.shutdown()
                done.fulfill()
            }
            wait(for: [done], timeout: 5)
            for launcher in launchers {
                launcher.kill()
                launcher.waitUntilExit(timeout: 5)
            }
            launchers = []
            try? FileManager.default.removeItem(atPath: dir)
        }
    }

    private func launcher() -> TestLauncher {
        let launcher = TestLauncher(executable: binary, stateRoot: dir)
        launchers.append(launcher)
        return launcher
    }

    /// One request line as it is, for the dev-ingest requests.
    @discardableResult
    func dev(_ api: SocketDaemonAPI, _ fields: [String: Any]) async throws -> [String: Any] {
        let data = try await api.call(fields)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    func pr(_ id: String, number: Int, requested: Bool = false, assignees: [String] = []) -> [String: Any] {
        [
            "id": id, "owner": "example-org", "repo": "api", "number": number,
            "url": "https://github.example/\(id)", "title": "Title \(id)", "author": "alice",
            "base": "main", "head": "topic", "state": "open", "is_draft": false, "review": "none",
            "checks": "none", "base_status": "none", "mergeable": false, "failed_check": NSNull(),
            "changes_requested_by": NSNull(), "updated_at": T0, "created_at": T0 - 3 * 86_400, "is_private": false,
            "requested_me": requested, "assignees": assignees,
            "links": ["review": "https://github.example/r", "checks": "https://github.example/c", "base": "https://github.example/b"],
        ]
    }

    func event(_ id: String, pr: String, kind: String, at: Int64) -> [String: Any] {
        ["id": id, "pr_id": pr, "kind": kind, "occurred_at": at, "url": "https://github.example/\(id)",
         "actor": "bob", "text": "text \(id)", "comment_id": NSNull()]
    }

    /// The app's model on the real daemon: accounts and owners made with the
    /// dev-ingest requests, then the popover's lists, keys, Settings
    /// requests and the events that come back.
    @MainActor
    func testTheAppRunsAgainstTheRealDaemon() async throws {
        let launcher = launcher()
        // Launched at the daemon's fixed clock: the events below come after.
        let supervisor = DaemonSupervisor(
            socketPath: StateDirectory.socket(root: dir), appVersion: "0.1.0", launcher: launcher,
            callbackQueue: .main, backoff: { _ in 0.1 }, launchedAt: Int(T0)
        )
        supervisors.append(supervisor)
        let (defaults, suite) = testDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let api = SocketDaemonAPI(socketPath: StateDirectory.socket(root: dir))
        let notifier = FakeNotifier()
        let model = AppModel(api: api, store: UIStateStore(defaults: defaults), opener: FakeOpener(), notifier: notifier)
        var snapshots = 0
        supervisor.onEvent = { event in
            if case .snapshot = event { snapshots += 1 }
            model.handle(event)
        }
        supervisor.onConnectionChange = { model.connectionChanged($0) }
        supervisor.start()
        try await wait { snapshots == 1 }
        XCTAssertEqual(launcher.launches, 1)
        XCTAssertEqual(model.accounts, [])
        XCTAssertEqual(model.keychain, .ok)
        let log = (try? String(contentsOfFile: StateDirectory.daemonLog(root: dir), encoding: .utf8)) ?? ""
        guard log.contains("dev-ingest: no GitHub") else {
            return XCTFail("SHIIBAR_GH_TEST_DAEMON must be a dev-ingest build (cargo build -p shiibar-ghd --features dev-ingest)")
        }

        try await dev(api, ["cmd": "dev_clock_set", "now": T0, "tz": "UTC"])
        try await dev(api, ["cmd": "dev_account_add", "id": "1000001", "login": "me", "token": "t1"])
        try await dev(api, ["cmd": "dev_owner_add", "account": "me", "owner": "example-org", "kind": "org", "github_id": 100])
        _ = try await api.ownerAdd(account: "me", owner: "public")
        try await wait { model.account("1000001")?.owners.count == 2 }
        let account = try XCTUnwrap(model.account("1000001"))
        XCTAssertEqual(account.owners.map(\.displayName), ["example-org", "Public"])
        XCTAssertEqual(account.owners.first?.githubId, 100)
        XCTAssertEqual(account.accountColor, .none, "the first account has no color")
        XCTAssertTrue(account.token.registered)

        try await dev(api, ["cmd": "dev_ingest", "account": "me", "ingest": [
            "prs": [pr("PR_1", number: 1, requested: true), pr("PR_2", number: 2, assignees: ["me"])],
            "events": [
                event("RR_1", pr: "PR_1", kind: "review_requested", at: T0 + 10),
                event("M_2", pr: "PR_2", kind: "merged", at: T0 + 20),
            ],
            "succeeded_owners": ["example-org"],
        ]])
        try await wait { model.dots.contains("1000001") }
        XCTAssertEqual(MenuBarMarks.accessibilityLabel(try XCTUnwrap(model.account("1000001")), dot: true), "Shiibar GH, me, unread")
        try await wait { !notifier.shown.isEmpty }
        XCTAssertEqual(notifier.shown.first?.title, "me · Review requested")
        XCTAssertEqual(notifier.shown.first?.account, "1000001")

        let data = model.viewModel("1000001")
        let view = data.list(.popover)
        model.surfaceDisplayed(.popover, account: "1000001", true)
        model.surfaceOpened(.popover, account: "1000001")
        try await wait { data.cards.count == 2 }
        XCTAssertEqual(data.options.groupBy, .none, "Group by None at first")
        XCTAssertEqual(view.sections.count, 1, "one list")
        XCTAssertFalse(try XCTUnwrap(view.sections.first).showsHeader, "no heading")
        data.setGroupBy(.repository)
        let section = try XCTUnwrap(view.sections.first)
        XCTAssertEqual(section.title, "example-org/api")
        XCTAssertEqual(section.detail, "2 PRs")
        let first = try XCTUnwrap(data.cards.first { $0.pr == "example-org/api#1" })
        XCTAssertTrue(first.awaitingReview)
        XCTAssertTrue(first.reviewRequested)
        XCTAssertEqual(first.placement, Placement(tab: .review, section: .inbox, position: 0), "a review request adds it to Inbox")
        XCTAssertEqual(first.createdAt, T0 - 3 * 86_400)
        XCTAssertEqual(first.updatedAt, T0)
        XCTAssertEqual(data.cards.first { $0.pr == "example-org/api#2" }?.assignedToMe, true)
        XCTAssertEqual(view.unreadCount(.review), 1)

        // Group by and the search are the app's own.
        data.setGroupBy(.involvement)
        XCTAssertEqual(view.sections.map(\.title), ["Review requested", "Assigned to me"])
        view.setSearch("api #1")
        XCTAssertEqual(view.sections.first?.cards.map(\.pr), ["example-org/api#1"])
        view.setSearch("")

        // Selecting the request reads it; the PR still waits for a review.
        view.select(.row(id: "1000001:RR_1", card: "1000001:PR_1"))
        try await wait {
            data.cards.flatMap(\.rows).first { $0.id == "1000001:RR_1" }?.unread == false
        }
        var afterRead: [Card] = []
        for _ in 0..<100 {
            afterRead = try await api.list(ListQuery(account: "me"))
            if afterRead.flatMap(\.rows).first(where: { $0.id == "1000001:RR_1" })?.unread == false { break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertEqual(afterRead.flatMap(\.rows).first { $0.id == "1000001:RR_1" }?.unread, false, "the daemon has it read")
        XCTAssertEqual(afterRead.first { $0.pr == "example-org/api#1" }?.awaitingReview, true, "the mark stays")

        // ⇧R reads the rest of the tab with `read`.
        view.press(.markAllRead)
        try await wait { data.cards.flatMap(\.rows).allSatisfy { !$0.unread } }
        var allRead: [Card] = []
        for _ in 0..<100 {
            allRead = try await api.list(ListQuery(account: "me"))
            if allRead.flatMap(\.rows).allSatisfy({ !$0.unread }) { break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertTrue(allRead.flatMap(\.rows).allSatisfy { !$0.unread }, "the daemon has every row read")

        // ⌫ dismisses; the Dismissed list has it and Restore brings it back.
        view.select(.header(card: "1000001:PR_2"))
        view.press(.delete)
        // The card leaves at once, before the daemon answers: ask the daemon
        // until it has it.
        XCTAssertNotNil(data.cards.first { $0.pr == "example-org/api#2" }?.dismissedAt)
        var only: [Card] = []
        for _ in 0..<100 {
            only = try await api.list(ListQuery(account: "me", dismissed: .only))
            if !only.isEmpty { break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertNil(data.failure)
        XCTAssertEqual(only.map(\.pr), ["example-org/api#2"])
        view.openDismissedList()
        XCTAssertEqual(view.dismissedCards.map(\.pr), ["example-org/api#2"])
        view.select(.header(card: "1000001:PR_2"))
        view.press(.delete)
        XCTAssertNil(data.cards.first { $0.pr == "example-org/api#2" }?.dismissedAt, "back at once")
        for _ in 0..<100 {
            if try await api.list(ListQuery(account: "me", dismissed: .only)).isEmpty { break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        let restored = try await api.list(ListQuery(account: "me", dismissed: .only))
        XCTAssertEqual(restored, [], "the daemon has it restored")
        view.press(.back)
        // A move in Review goes through `place`.
        view.openTab(.review)
        view.select(.header(card: "1000001:PR_1"))
        view.press(.moveTo(.doing))
        var placed: [Card] = []
        for _ in 0..<100 {
            placed = try await api.list(ListQuery(account: "me"))
            if placed.first(where: { $0.pr == "example-org/api#1" })?.placement?.section == .known(.doing) { break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertEqual(placed.first { $0.pr == "example-org/api#1" }?.placement?.section, .known(.doing), "the daemon moved it")
        XCTAssertNil(data.failure)

        // Mine has Review's sections: `Add to Mine` sends `section: inbox`,
        // D moves within Mine, `Move to Done`, and `Dismiss all` dismisses
        // Done's cards one `dismiss` each.
        func daemonCard(_ pr: String, _ done: (Card) -> Bool) async throws -> Card? {
            var card: Card?
            for _ in 0..<100 {
                card = try await api.list(ListQuery(account: "me", dismissed: .include)).first { $0.pr == pr }
                if let card, done(card) { break }
                try await Task.sleep(nanoseconds: 50_000_000)
            }
            return card
        }
        try await dev(api, ["cmd": "dev_ingest", "account": "me", "ingest": [
            "prs": [pr("PR_3", number: 3, assignees: ["me"])], "events": [], "succeeded_owners": ["example-org"],
        ]])
        try await wait { data.cards.count == 3 }
        view.openTab(.all)
        let add = try XCTUnwrap(view.rightClick(.header(card: "1000001:PR_3")).compactMap { $0 }.first { $0.title == "Add to Mine" })
        view.perform(add.action)
        var mine = try await daemonCard("example-org/api#3") { $0.placement?.tab == .known(.mine) }
        XCTAssertEqual(mine?.placement, Placement(tab: .mine, section: .inbox, position: 0), "Add to Mine: Inbox")
        view.openTab(.mine)
        XCTAssertEqual(view.sections.map(\.key), ["mine|done", "mine|waiting", "mine|doing", "mine|inbox"])
        view.select(.header(card: "1000001:PR_3"))
        view.press(.moveTo(.doing))
        mine = try await daemonCard("example-org/api#3") { $0.placement?.section == .known(.doing) }
        XCTAssertEqual(mine?.placement, Placement(tab: .mine, section: .doing, position: 0), "D in Mine")
        // Back to back: the daemon gets them in their order and ends where
        // the screen shows the card.
        view.press(.moveTo(.waiting))
        view.press(.moveTo(.inbox))
        view.press(.moveTo(.doing))
        try await Task.sleep(nanoseconds: 1_000_000_000)
        mine = try await daemonCard("example-org/api#3") { $0.placement?.section == .known(.doing) }
        XCTAssertEqual(mine?.placement?.section, .known(.doing), "the last press wins at the daemon")
        XCTAssertEqual(data.cards.first { $0.pr == "example-org/api#3" }?.placement?.section, .known(.doing))
        view.perform(.place(PlaceMove(card: "1000001:PR_2", target: .mine(.inbox), position: .byDefault, verb: .add)))
        mine = try await daemonCard("example-org/api#2") { $0.placement?.tab == .known(.mine) }
        XCTAssertEqual(mine?.placement, Placement(tab: .mine, section: .inbox, position: 0))
        try await wait { data.cards.first { $0.pr == "example-org/api#2" }?.placement?.tab == .known(.mine) }
        let toDone = try XCTUnwrap(view.rightClick(.header(card: "1000001:PR_2")).compactMap { $0 }.first { $0.title == "Move to Done" })
        view.perform(toDone.action)
        mine = try await daemonCard("example-org/api#2") { $0.placement?.section == .known(.done) }
        XCTAssertEqual(mine?.placement?.section, .known(.done), "Move to Done in Mine")
        try await wait { view.sections.first { $0.key == "mine|done" }?.matching.map(\.pr) == ["example-org/api#2"] }
        XCTAssertNil(view.sections.first { $0.key == "mine|done" }?.dismissAllCards, "one card: no Dismiss all")
        view.perform(.place(PlaceMove(card: "1000001:PR_3", target: .mine(.done), position: .byDefault, verb: .move)))
        mine = try await daemonCard("example-org/api#3") { $0.placement?.section == .known(.done) }
        try await wait { view.sections.first { $0.key == "mine|done" }?.dismissAllCards?.count == 2 }
        view.perform(.dismissAll(section: "mine|done"))
        XCTAssertEqual(view.confirmingDismiss?.title, "Dismiss 2 pull requests?")
        view.answerDismiss(true)
        mine = try await daemonCard("example-org/api#2") { $0.dismissedAt != nil }
        XCTAssertNotNil(mine?.dismissedAt, "the daemon has it dismissed")
        mine = try await daemonCard("example-org/api#3") { $0.dismissedAt != nil }
        XCTAssertNotNil(mine?.dismissedAt)
        XCTAssertNil(data.failure)
        view.openTab(.review)

        // 0.5's Mute: a repository Mute, then `Unmute this pull request` on
        // one of its PRs keeps that PR out of Mute (`pr_mute` unmute), shown
        // at once and by the daemon.
        _ = try await api.mute(account: "me", kind: .repo, name: "example-org/api")
        var muted: [Card] = []
        for _ in 0..<100 {
            muted = try await api.list(ListQuery(account: "me"))
            if muted.allSatisfy(\.isMuted) { break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertEqual(muted.first { $0.pr == "example-org/api#1" }?.muted, [.known(.repo)])
        XCTAssertEqual(muted.first { $0.pr == "example-org/api#1" }?.prMute, .known(.none))
        try await wait { data.cards.first { $0.pr == "example-org/api#1" }?.isMuted == true }
        XCTAssertFalse(view.sections.contains { $0.matching.contains { $0.pr == "example-org/api#1" } }, "hidden while the Filter hides muted cards")
        view.setMuteChoice(.show)
        let menu = view.rightClick(.header(card: "1000001:PR_1"))
        XCTAssertTrue(menu.contains { $0?.title == "Unmute this pull request" })
        view.perform(.unmute(.pr, "example-org/api#1"))
        XCTAssertEqual(data.cards.first { $0.pr == "example-org/api#1" }?.isMuted, false, "shown at once")
        var unmuted: [Card] = []
        for _ in 0..<100 {
            unmuted = try await api.list(ListQuery(account: "me"))
            if unmuted.first(where: { $0.pr == "example-org/api#1" })?.prMute == .known(.unmute) { break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertEqual(unmuted.first { $0.pr == "example-org/api#1" }?.prMute, .known(.unmute))
        XCTAssertEqual(unmuted.first { $0.pr == "example-org/api#1" }?.muted, [])
        XCTAssertNil(data.failure)
        _ = try await api.unmute(account: "me", kind: .repo, name: "example-org/api")
        model.surfaceClosed(.popover, account: "1000001")

        // Text size goes through the daemon and comes back as config_changed.
        _ = try await api.configSet("text_size", .int(13))
        try await wait { model.textSize == 13 }
        do {
            _ = try await api.configSet("text_size", .int(19))
            XCTFail("expected invalid")
        } catch let error as DaemonError {
            XCTAssertEqual(error.code, .known(.invalid))
        }
        let saved = try await api.configGet("text_size")
        XCTAssertEqual(saved, .int(13))

        // Settings requests.
        try await api.accountColor("me", .purple)
        try await wait { model.account("1000001")?.accountColor == .purple }
        let org = try XCTUnwrap(model.account("1000001")?.owners.first)
        let table = try await api.ownerEventsSet(account: "me", owner: org.argument, event: .reviewRequested, column: .list, on: false)
        XCTAssertEqual(table["review_requested"], EventCell(list: false, notify: false), "List off turns Notify off")
        XCTAssertEqual(table.count, EventKind.allCases.count)
        let copied = try await api.ownerEventsCopy(account: "me", from: "public", to: org.argument)
        XCTAssertEqual(copied["review_requested"]?.list, true)
        var mutes = try await api.mute(account: "me", kind: .repo, name: "example-org/legacy")
        XCTAssertEqual(mutes.repos, ["example-org/legacy"])
        mutes = try await api.unmute(account: "me", kind: .repo, name: "example-org/legacy")
        XCTAssertEqual(mutes.repos, [])
        let fetched = try await api.mutes(account: "me")
        XCTAssertEqual(fetched, Mutes())
        try await api.ownerNotify(account: "me", owner: org.argument, on: false)
        try await api.ownerSkipDrafts(account: "me", owner: org.argument, on: false)
        try await api.ownerEnabled(account: "me", owner: "public", on: false)
        try await wait {
            let owners = model.account("1000001")?.owners ?? []
            return owners.first?.notify == false && owners.first?.skipDrafts == false && owners.last?.enabled == false
        }
        let keep = try await api.configGet("dismissed_keep_days")
        XCTAssertEqual(keep, .int(7))
        do {
            _ = try await api.configSet("status_interval_minutes", .int(0))
            XCTFail("expected invalid")
        } catch let error as DaemonError {
            XCTAssertEqual(error.code, .known(.invalid))
        }
        // No GitHub in this build: a lookup cannot reach it.
        do {
            _ = try await api.ownerAdd(account: "me", owner: "rust-lang")
            XCTFail("expected an error")
        } catch let error as DaemonError {
            XCTAssertNotNil(error.code)
        }
        let removed = try await api.ownerRemove(account: "me", owner: "public")
        XCTAssertEqual(removed.owners.map(\.name), ["example-org"])

        try await api.accountRemove("me")
        try await wait { model.accounts.isEmpty }

        let stopped = expectation(description: "stopped")
        supervisor.shutdown { stopped.fulfill() }
        await fulfillment(of: [stopped], timeout: 10)
        let gone = Date().addingTimeInterval(10)
        while launcher.isRunning && Date() < gone {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertFalse(launcher.isRunning, "Quit stops the daemon")
    }

    /// An unreadable test Keychain shows the dialog, and Reset tokens clears
    /// it.
    /// 0.8 on the real daemon: the labels of a card come as the daemon
    /// sends them, `show_labels` is read and followed through
    /// `config_changed`, and the Ready for review and Converted to draft
    /// rows come with their kinds and the event's URL.
    @MainActor
    func testLabelsAndDraftRowsFromTheRealDaemon() async throws {
        let launcher = launcher()
        let supervisor = DaemonSupervisor(
            socketPath: StateDirectory.socket(root: dir), appVersion: "0.1.0", launcher: launcher,
            callbackQueue: .main, backoff: { _ in 0.1 }
        )
        supervisors.append(supervisor)
        let (defaults, suite) = testDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let api = SocketDaemonAPI(socketPath: StateDirectory.socket(root: dir))
        let model = AppModel(api: api, store: UIStateStore(defaults: defaults), opener: FakeOpener(), notifier: FakeNotifier())
        var snapshots = 0
        supervisor.onEvent = { event in
            if case .snapshot = event { snapshots += 1 }
            model.handle(event)
        }
        supervisor.onConnectionChange = { model.connectionChanged($0) }
        supervisor.start()
        try await wait { snapshots == 1 }
        await model.loadConfig()
        XCTAssertTrue(model.showLabels, "on by default")

        try await dev(api, ["cmd": "dev_clock_set", "now": T0, "tz": "UTC"])
        try await dev(api, [
            "cmd": "dev_account_add", "id": "1000001", "login": "me", "token": "t1", "avatar_url": "https://example.test/me.png",
        ])
        try await dev(api, ["cmd": "dev_owner_add", "account": "me", "owner": "example-org", "kind": "org", "github_id": 100])
        var labelled = pr("PR_1", number: 1)
        labelled["labels"] = [["name": "bug", "color": "d73a4a"], ["name": "Needs Triage", "color": "FBCA04"]]
        labelled["labels_more"] = 2
        // My review: approved by the account, not waiting.
        var reviewed = pr("PR_2", number: 2)
        reviewed["my_review"] = "approved"
        try await dev(api, ["cmd": "dev_ingest", "account": "me", "ingest": [
            "prs": [labelled, reviewed],
            "events": [
                ["id": "RFR_1", "pr_id": "PR_1", "kind": "ready_for_review", "occurred_at": T0 + 10,
                 "url": "https://github.example/example-org/api/pull/1#event-11", "actor": "bob", "text": NSNull(), "comment_id": NSNull()],
                ["id": "CTD_1", "pr_id": "PR_1", "kind": "converted_to_draft", "occurred_at": T0 + 5,
                 "url": "https://github.example/example-org/api/pull/1#event-10", "actor": NSNull(), "text": NSNull(), "comment_id": NSNull()],
            ],
            "succeeded_owners": ["example-org"],
        ]])
        let data = model.viewModel("1000001")
        let view = data.list(.popover)
        model.surfaceDisplayed(.popover, account: "1000001", true)
        model.surfaceOpened(.popover, account: "1000001")
        try await wait { data.cards.count == 2 }
        let card = try XCTUnwrap(data.cards.first { $0.pr == "example-org/api#1" })
        XCTAssertEqual(card.labels, [PRLabel(name: "bug", color: "d73a4a"), PRLabel(name: "Needs Triage", color: "FBCA04")])
        XCTAssertEqual(card.labelsMore, 2)
        XCTAssertEqual(data.cards.first { $0.pr == "example-org/api#2" }?.labels, [], "a PR without labels")
        XCTAssertEqual(data.cards.first { $0.pr == "example-org/api#2" }?.myReview, .known(.approved))
        XCTAssertNil(card.myReview)
        XCTAssertEqual(model.account("1000001")?.avatarUrl, "https://example.test/me.png")
        let rows = card.rows.filter { $0.kind == .known(.readyForReview) || $0.kind == .known(.convertedToDraft) }
        XCTAssertEqual(rows.map(\.kind), [.known(.readyForReview), .known(.convertedToDraft)], "newest first")
        XCTAssertEqual(rows.map(\.url), [
            "https://github.example/example-org/api/pull/1#event-11", "https://github.example/example-org/api/pull/1#event-10",
        ])
        XCTAssertEqual(rows.map(\.actor), ["bob", nil])
        XCTAssertEqual(rows.map { RowText.label($0.kind) }, ["Ready for review", "Converted to draft"])

        // The search of the tabs looks at label names while Show labels is on.
        view.setSearch("triage")
        XCTAssertEqual(view.sections.flatMap(\.cards).map(\.pr), ["example-org/api#1"])
        let value = try await api.configSet("show_labels", .bool(false))
        XCTAssertEqual(value, .bool(false))
        try await wait { !model.showLabels }
        XCTAssertEqual(view.sections, [], "off: label names are not searched")
        XCTAssertEqual(view.emptyText, "Nothing matches")
        let readBack = try await api.configGet("show_labels")
        XCTAssertEqual(readBack, .bool(false))
        _ = try await api.configSet("show_labels", .bool(true))
        try await wait { model.showLabels }
        XCTAssertEqual(view.sections.flatMap(\.cards).map(\.pr), ["example-org/api#1"])
        view.setSearch("")
    }

    /// DESIGN.md, "Row kinds and states", "Wire format", "Dismissed list":
    /// the rows Auto-merge enabled and Auto-merge disabled (its `reason` as
    /// the text) come from the daemon with their kinds (Conflicts resolved
    /// is a state change, not an ingested event); the Dismissed list's
    /// Remove from Dismissed sends `dismissed_remove` and the card goes; a
    /// second `dismissed_remove` of it is `not_found`.
    @MainActor
    func testNewRowKindsAndRemoveFromDismissedFromTheRealDaemon() async throws {
        let launcher = launcher()
        let supervisor = DaemonSupervisor(
            socketPath: StateDirectory.socket(root: dir), appVersion: "0.1.0", launcher: launcher,
            callbackQueue: .main, backoff: { _ in 0.1 }
        )
        supervisors.append(supervisor)
        let (defaults, suite) = testDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let api = SocketDaemonAPI(socketPath: StateDirectory.socket(root: dir))
        let model = AppModel(api: api, store: UIStateStore(defaults: defaults), opener: FakeOpener(), notifier: FakeNotifier())
        var snapshots = 0
        supervisor.onEvent = { event in
            if case .snapshot = event { snapshots += 1 }
            model.handle(event)
        }
        supervisor.onConnectionChange = { model.connectionChanged($0) }
        supervisor.start()
        try await wait { snapshots == 1 }
        try await dev(api, ["cmd": "dev_clock_set", "now": T0, "tz": "UTC"])
        try await dev(api, ["cmd": "dev_account_add", "id": "1000001", "login": "me", "token": "t1"])
        try await dev(api, ["cmd": "dev_owner_add", "account": "me", "owner": "example-org", "kind": "org", "github_id": 100])
        func row(_ id: String, _ kind: String, at: Int64, text: Any = NSNull()) -> [String: Any] {
            ["id": id, "pr_id": "PR_1", "kind": kind, "occurred_at": at, "url": "https://github.example/example-org/api/pull/1",
             "actor": "bob", "text": text, "comment_id": NSNull()]
        }
        try await dev(api, ["cmd": "dev_ingest", "account": "me", "ingest": [
            "prs": [pr("PR_1", number: 1), pr("PR_2", number: 2)],
            "events": [
                row("AME_1", "auto_merge_enabled", at: T0 + 10),
                row("AMD_1", "auto_merge_disabled", at: T0 + 20, text: "Pull request was converted to draft"),
            ],
            "succeeded_owners": ["example-org"],
        ]])
        let data = model.viewModel("1000001")
        let list = data.list(.popover)
        model.surfaceDisplayed(.popover, account: "1000001", true)
        model.surfaceOpened(.popover, account: "1000001")
        try await wait { data.cards.count == 2 }
        let card = try XCTUnwrap(data.cards.first { $0.pr == "example-org/api#1" })
        XCTAssertEqual(card.rows.map(\.kind), [.known(.autoMergeDisabled), .known(.autoMergeEnabled)], "newest first")
        XCTAssertEqual(card.rows.map { RowText.label($0.kind) }, ["Auto-merge disabled", "Auto-merge enabled"])
        XCTAssertEqual(card.rows.map(\.actor), ["bob", "bob"])
        XCTAssertEqual(card.rows.first { $0.kind == .known(.autoMergeDisabled) }?.text, "Pull request was converted to draft")

        // Dismiss PR_2, then remove it from the Dismissed list.
        try await api.dismiss(account: "me", pr: "example-org/api#2")
        try await wait { data.cards.contains { $0.pr == "example-org/api#2" && $0.isDismissed } }
        list.openDismissedList()
        let dismissed = try XCTUnwrap(list.dismissedCards.first { $0.pr == "example-org/api#2" })
        list.select(.header(card: dismissed.id))
        list.press(.removeFromDismissed)
        XCTAssertEqual(list.confirmingRemove?.title, "Remove example-org/api #2 from Dismissed?")
        list.answerConfirmation(true)
        // Shown at once; then the daemon's list has it no more.
        XCTAssertFalse(data.cards.contains { $0.pr == "example-org/api#2" })
        var gone = false
        for _ in 0..<100 where !gone {
            gone = !(try await api.list(.app("me"))).contains { $0.pr == "example-org/api#2" }
            if !gone { try await Task.sleep(nanoseconds: 50_000_000) }
        }
        XCTAssertTrue(gone, "removed by the daemon")
        XCTAssertNil(data.failure)
        // The Remove record of an open PR stays: a second
        // `dismissed_remove` finds the PR not in the Dismissed list.
        do {
            _ = try await api.dismissedRemove(account: "me", prs: ["example-org/api#2"])
            XCTFail("a PR not in the Dismissed list")
        } catch let error as DaemonError {
            XCTAssertEqual(error.code?.value, .notFound, "\(error)")
            XCTAssertEqual(error.message, "example-org/api#2 is not in the Dismissed list")
        }
        do {
            _ = try await api.dismissedRemove(account: "me", prs: ["example-org/api#999"])
            XCTFail("an unknown PR")
        } catch let error as DaemonError {
            XCTAssertEqual(error.code?.value, .notFound, "\(error)")
        }
        // The models outlive the requests still on their way.
        try await Task.sleep(nanoseconds: 300_000_000)
        withExtendedLifetime((model, data, list)) {}
    }

    @MainActor
    func testTheKeychainDialogFollowsTheDaemon() async throws {
        try "not json".write(toFile: (dir as NSString).appendingPathComponent("keychain.json"), atomically: true, encoding: .utf8)
        let launcher = launcher()
        let supervisor = DaemonSupervisor(
            socketPath: StateDirectory.socket(root: dir), appVersion: "0.1.0", launcher: launcher,
            callbackQueue: .main, backoff: { _ in 0.1 }
        )
        supervisors.append(supervisor)
        let (defaults, suite) = testDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let api = SocketDaemonAPI(socketPath: StateDirectory.socket(root: dir))
        let model = AppModel(api: api, store: UIStateStore(defaults: defaults), opener: FakeOpener(), notifier: FakeNotifier())
        var dialogs: [KeychainDialog] = []
        model.onKeychainDialog = { dialogs.append($0) }
        var connected = false
        supervisor.onEvent = { model.handle($0) }
        supervisor.onConnectionChange = { connected = $0 }
        supervisor.start()
        try await wait { connected }
        try await dev(api, ["cmd": "dev_account_add", "id": "1000001", "login": "me"])
        model.refresh(nil)
        try await wait { model.keychain == .unreadable }
        XCTAssertEqual(dialogs, [.unreadable])
        XCTAssertTrue(model.account("1000001")?.warnings.contains { $0.kind.value == .tokensUnreadable } ?? false)
        XCTAssertEqual(TokenState.label(account: try XCTUnwrap(model.account("1000001")), keychain: model.keychain, checking: false, now: 0)?.text, "Keychain unavailable")
        model.keychainAction(.unreadable)
        try await wait { model.keychain == .ok }
        try await wait { model.account("1000001")?.warnings.contains { $0.kind.value == .noToken } ?? false }
        XCTAssertEqual(dialogs, [.unreadable])
        let stopped = expectation(description: "stopped")
        supervisor.shutdown { stopped.fulfill() }
        await fulfillment(of: [stopped], timeout: 10)
    }

    /// Poll the main actor until the condition holds.
    @MainActor
    func wait(_ timeout: TimeInterval = 20, file: StaticString = #filePath, line: UInt = #line, _ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() > deadline {
                XCTFail("condition not met in \(timeout) s", file: file, line: line)
                throw CancellationError()
            }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
    }

    /// DESIGN.md, "Notification decisions": an event before the app's
    /// launch is not notified; one after it is, once, also when the daemon
    /// dies and the app subscribes again naming what it showed.
    @MainActor
    func testNotificationsStartAtTheLaunchAndComeOnceAcrossARestart() async throws {
        let launcher = launcher()
        let supervisor = DaemonSupervisor(
            socketPath: StateDirectory.socket(root: dir), appVersion: "0.1.0", launcher: launcher,
            callbackQueue: .main, backoff: { _ in 0.1 }, launchedAt: Int(T0) + 100
        )
        supervisors.append(supervisor)
        let api = SocketDaemonAPI(socketPath: StateDirectory.socket(root: dir))
        var snapshots = 0
        var notified: [[String]] = []
        supervisor.onEvent = { event in
            if case .snapshot = event { snapshots += 1 }
            if case .notify(let notification) = event { notified.append(notification.rows) }
        }
        supervisor.start()
        try await wait { snapshots == 1 }
        // The owner's watch starts at T0, before both events.
        try await dev(api, ["cmd": "dev_clock_set", "now": T0, "tz": "UTC"])
        try await dev(api, ["cmd": "dev_account_add", "id": "1000001", "login": "me", "token": "t1"])
        try await dev(api, ["cmd": "dev_owner_add", "account": "me", "owner": "example-org", "kind": "org", "github_id": 100])
        try await dev(api, ["cmd": "dev_ingest", "account": "me", "ingest": [
            "prs": [pr("PR_1", number: 1)],
            "events": [
                event("E_OLD", pr: "PR_1", kind: "mentioned", at: T0 + 10),
                event("E_NEW", pr: "PR_1", kind: "mentioned", at: T0 + 150),
            ],
            "succeeded_owners": ["example-org"],
        ]])
        try await wait { !notified.isEmpty }
        XCTAssertEqual(notified, [["1000001:E_NEW"]])

        launcher.kill()
        try await wait { snapshots == 2 }
        try await dev(api, ["cmd": "dev_ingest", "account": "me", "ingest": [
            "events": [event("E_LATER", pr: "PR_1", kind: "mentioned", at: T0 + 300)],
            "succeeded_owners": ["example-org"],
        ]])
        try await wait { notified.count == 2 }
        XCTAssertEqual(notified, [["1000001:E_NEW"], ["1000001:E_LATER"]])
    }

    func testADaemonThatDiesIsStartedAgain() async throws {
        let launcher = launcher()
        let supervisor = DaemonSupervisor(
            socketPath: StateDirectory.socket(root: dir), appVersion: "0.1.0", launcher: launcher,
            callbackQueue: .main, backoff: { _ in 0.1 }
        )
        supervisors.append(supervisor)
        var snapshots = 0
        supervisor.onEvent = { if case .snapshot = $0 { snapshots += 1 } }
        supervisor.start()
        let deadline = Date().addingTimeInterval(20)
        while snapshots < 1 && Date() < deadline {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertEqual(snapshots, 1)
        launcher.kill()
        let again = Date().addingTimeInterval(30)
        while snapshots < 2 && Date() < again {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertEqual(snapshots, 2)
        XCTAssertEqual(launcher.launches, 2)
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: StateDirectory.previousDaemonLog(root: dir)),
            "the log of the run that died is kept"
        )
        let stopped = expectation(description: "stopped")
        supervisor.shutdown { stopped.fulfill() }
        await fulfillment(of: [stopped], timeout: 10)
    }
}

/// The real launcher with the test's state directory in the environment.
final class TestLauncher: DaemonLauncher {
    private let inner: ProcessDaemonLauncher
    private(set) var launches = 0

    init(executable: URL, stateRoot: String) {
        inner = ProcessDaemonLauncher(
            executable: executable, stateRoot: stateRoot,
            environment: [
                "SHIIBAR_GH_STATE_DIR": stateRoot,
                // The test Keychain: a file in the state directory, never the
                // real Keychain.
                "SHIIBAR_GH_DEV_KEYCHAIN": (stateRoot as NSString).appendingPathComponent("keychain.json"),
                "SHIIBAR_GH_LOG": "info",
                "PATH": "/usr/bin:/bin",
            ]
        )
    }

    var isRunning: Bool { inner.isRunning }

    func launch() throws {
        launches += 1
        try inner.launch()
    }

    func kill() {
        inner.terminate()
    }

    /// Waits for the process this launcher started last to end, at most
    /// `timeout` seconds (the launcher keeps only that one; the
    /// supervisors are stopped first, so no later one is started).
    func waitUntilExit(timeout: TimeInterval) {
        let deadline = Date().addingTimeInterval(timeout)
        while inner.isRunning, Date() < deadline {
            Thread.sleep(forTimeInterval: 0.02)
        }
    }
}
