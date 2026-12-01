import AppKit
import Foundation
@testable import ShiibarGhCore
import XCTest

final class StoreTests: XCTestCase {
    func testTheUIStateIsKeptPerAccount() {
        let (defaults, suite) = testDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = UIStateStore(defaults: defaults)
        XCTAssertNil(store.windowFrame(account: "1001"))
        XCTAssertEqual(store.options(account: "1001"), ListOptions())
        XCTAssertTrue(store.keepOnTop(account: "1001"), "Keep on top is on by default")
        XCTAssertEqual(store.collapsed(account: "1001"), [])
        XCTAssertEqual(store.expanded(account: "1001"), [])
        XCTAssertEqual(store.groupOrders(account: "1001"), [:])
        XCTAssertEqual(store.lastTab(account: "1001", surface: .popover), .all)
        store.setWindowFrame("{{10, 20}, {460, 620}}", account: "1001")
        store.setOptions(ListOptions(groupBy: .status, thenBy: .owner, sort: .recentlyAdded), account: "1001")
        store.setKeepOnTop(false, account: "1001")
        store.setCollapsed(["review|inbox"], account: "1001")
        store.setExpanded(["mine|done"], account: "1001")
        store.setGroupOrders([.status: ["closed", "open"]], account: "1001")
        store.setRepositories(["o/b", "o/a"], account: "1001")
        store.setLastTab(.review, account: "1001", surface: .popover)
        store.setLastTab(.mine, account: "1001", surface: .window)
        let again = UIStateStore(defaults: defaults)
        XCTAssertEqual(again.windowFrame(account: "1001"), "{{10, 20}, {460, 620}}")
        XCTAssertEqual(again.options(account: "1001"), ListOptions(groupBy: .status, thenBy: .owner, sort: .recentlyAdded))
        XCTAssertFalse(again.keepOnTop(account: "1001"))
        XCTAssertTrue(again.keepOnTop(account: "200001"))
        XCTAssertEqual(again.collapsed(account: "1001"), ["review|inbox"])
        XCTAssertEqual(again.expanded(account: "1001"), ["mine|done"])
        XCTAssertEqual(again.groupOrders(account: "1001"), [.status: ["closed", "open"]])
        XCTAssertEqual(again.repositories(account: "1001"), ["o/b", "o/a"])
        XCTAssertEqual(again.lastTab(account: "1001", surface: .popover), .review)
        XCTAssertEqual(again.lastTab(account: "1001", surface: .window), .mine)
        XCTAssertNil(again.windowFrame(account: "200001"), "another account has its own")
        XCTAssertEqual(again.options(account: "200001"), ListOptions())
        XCTAssertTrue(defaults.dictionaryRepresentation().keys.filter { $0.contains("1001") }.allSatisfy { $0.hasPrefix("v4.") })
    }

    /// DESIGN.md, "Updating from 0.5": the collapsed and expanded state of
    /// 0.5's one list of Mine (`mine|main`) is dropped the first time each
    /// account's state is read; Mine's Done and the rest stay.
    func testZeroFivesOneListOfMineIsForgotten() {
        let (defaults, suite) = testDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(["mine|done", "mine|main", "review|todo"], forKey: "v4.collapsed.1001")
        defaults.set(["mine|main"], forKey: "v4.expanded.1001")
        defaults.set(["mine|main", "mine|done"], forKey: "v4.expanded.200001")
        let store = UIStateStore(defaults: defaults)
        XCTAssertEqual(store.collapsed(account: "1001"), ["mine|done", "review|inbox"], "Todo's key read as Inbox's")
        XCTAssertEqual(defaults.stringArray(forKey: "v4.collapsed.1001"), ["mine|done", "review|inbox"], "saved without it")
        XCTAssertEqual(store.expanded(account: "1001"), [])
        XCTAssertEqual(defaults.stringArray(forKey: "v4.expanded.1001"), [])
        XCTAssertEqual(defaults.stringArray(forKey: "v4.expanded.200001"), ["mine|main", "mine|done"], "another account until it is read")
        XCTAssertEqual(store.expanded(account: "200001"), ["mine|done"])
        // Mine's new sections start from the defaults.
        let sections = layout(.mine, collapsed: store.collapsed(account: "1001"), expanded: store.expanded(account: "1001"))
        XCTAssertEqual(sections.map(\.collapsed), [true, false, false, false], "Done, at the top, stays collapsed")
    }

    /// DESIGN.md, "Updating from 0.7": the section Todo is Inbox now. The
    /// collapsed sections and the expanded "+ N more PRs" saved under
    /// Todo's keys carry over to Inbox's, saved again under the new keys;
    /// every other key stays.
    func testTodosSavedStateCarriesOverToInbox() {
        let (defaults, suite) = testDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(["review|todo", "mine|done"], forKey: "v4.collapsed.1001")
        defaults.set(["mine|todo", "review|todo", "repository|none|example-org/api|"], forKey: "v4.expanded.1001")
        defaults.set(["review|todo", "review|inbox"], forKey: "v4.expanded.200001")
        let store = UIStateStore(defaults: defaults)
        XCTAssertEqual(store.collapsed(account: "1001"), ["review|inbox", "mine|done"])
        XCTAssertEqual(defaults.stringArray(forKey: "v4.collapsed.1001"), ["mine|done", "review|inbox"])
        XCTAssertEqual(store.expanded(account: "1001"), ["mine|inbox", "review|inbox", "repository|none|example-org/api|"])
        XCTAssertEqual(store.expanded(account: "200001"), ["review|inbox"], "both keys: one Inbox")
        XCTAssertEqual(defaults.stringArray(forKey: "v4.expanded.200001"), ["review|inbox"])
        let sections = layout(.review, collapsed: store.collapsed(account: "1001"), expanded: store.expanded(account: "1001"))
        XCTAssertEqual(sections.last?.key, "review|inbox")
        XCTAssertEqual(sections.last?.collapsed, true, "Inbox stays collapsed as Todo was")
        let open = layout(.review, expanded: store.expanded(account: "1001"))
        XCTAssertEqual(open.last?.showLess, true, "Inbox stays expanded as Todo was")
    }

    /// DESIGN.md, "Account color": no dot (nor its room) for None.
    func testOnlyAColoredAccountHasItsDot() {
        XCTAssertFalse(AccountColor.none.showsDot)
        for color in AccountColor.allCases where color != .none {
            XCTAssertTrue(color.showsDot, "\(color)")
        }
    }

    func testFixedColorsHaveDarkVariants() {
        XCTAssertLessThan(Palette.purpleBackground.dark.red, Palette.purpleBackground.light.red)
        XCTAssertEqual(Palette.green.resolve(dark: false), RGB(hex: 0x1F8A3E))
        XCTAssertEqual(Palette.green.resolve(dark: true), RGB(hex: 0x2FA352))
    }

    /// The grounds follow the system colors with shiibar-cc's expressions:
    /// the list's ground is darker than the card on dark and grayer on
    /// light, and the card on dark is white at 0.10 over the ground, opaque.
    func testGroundsFollowTheSystemColors() {
        for dark in [false, true] {
            let ground = Palette.background.resolved(dark: dark)
            let card = Palette.surface.resolved(dark: dark)
            XCTAssertEqual(ground.alphaComponent, 1, "dark=\(dark)")
            XCTAssertEqual(card.alphaComponent, 1, "dark=\(dark)")
            XCTAssertNotEqual(ground.redComponent, card.redComponent, accuracy: 0.01, "dark=\(dark)")
        }
        let ground = Palette.background.resolved(dark: true)
        let card = Palette.surface.resolved(dark: true)
        XCTAssertEqual(card.redComponent, ground.redComponent * 0.90 + 0.10, accuracy: 0.01)
        let light = Palette.surface.resolved(dark: false)
        let control = Tone(.controlBackgroundColor).resolved(dark: false)
        XCTAssertEqual(light.redComponent, control.redComponent, accuracy: 0.001)
    }

    /// DESIGN.md, "Colors": on light the list's ground is the control
    /// background with 10% system gray and the band system gray at 0.12; on
    /// dark the ground is the window background with 30% black and the band
    /// system gray at 0.08.
    func testTheGroundAndTheBandValues() {
        XCTAssertEqual(Palette.lightGroundGray, 0.10)
        let light = Palette.background.resolved(dark: false)
        let mixed = Tone(light: { NSColor.controlBackgroundColor.blended(withFraction: 0.10, of: .systemGray)! }, dark: { .black })
            .resolved(dark: false)
        XCTAssertEqual(light.redComponent, mixed.redComponent, accuracy: 0.001)
        XCTAssertEqual(light.blueComponent, mixed.blueComponent, accuracy: 0.001)
        let dark = Palette.background.resolved(dark: true)
        let darkWant = Tone(light: { .white }, dark: { NSColor.windowBackgroundColor.blended(withFraction: 0.3, of: .black)! })
            .resolved(dark: true)
        XCTAssertEqual(dark.redComponent, darkWant.redComponent, accuracy: 0.001, "dark ground unchanged")
        XCTAssertEqual(Palette.band.resolved(dark: false).alphaComponent, 0.12, accuracy: 0.001)
        XCTAssertEqual(Palette.band.resolved(dark: true).alphaComponent, 0.08, accuracy: 0.001)
        let gray = Tone(.systemGray)
        for dark in [false, true] {
            let band = Palette.band.resolved(dark: dark)
            XCTAssertEqual(band.redComponent, gray.resolved(dark: dark).redComponent, accuracy: 0.001, "dark=\(dark)")
        }
        // The hover ground (DESIGN.md, "Colors"): system gray at 0.16; the
        // ground of a button that is on: the accent color under a white
        // glyph, system gray at 0.32 under the label color in a window that
        // is not key; a card's outer border black at 0.20 on light, white
        // at 0.24 on dark.
        XCTAssertEqual(Palette.fill.resolved(dark: false).alphaComponent, 0.16, accuracy: 0.001)
        XCTAssertEqual(Palette.fill.resolved(dark: false).redComponent, gray.resolved(dark: false).redComponent, accuracy: 0.001)
        for dark in [false, true] {
            let accent = Tone(.controlAccentColor).resolved(dark: dark)
            XCTAssertEqual(Palette.onFill(key: true).resolved(dark: dark), accent, "dark=\(dark)")
            XCTAssertEqual(Palette.onGlyph(key: true).resolved(dark: dark), Tone(.white).resolved(dark: dark), "dark=\(dark)")
            XCTAssertEqual(Palette.onFill(key: false).resolved(dark: dark).alphaComponent, 0.32, accuracy: 0.001, "dark=\(dark)")
            XCTAssertEqual(Palette.onFill(key: false).resolved(dark: dark).redComponent, gray.resolved(dark: dark).redComponent, accuracy: 0.001)
            XCTAssertEqual(Palette.onGlyph(key: false).resolved(dark: dark), Palette.text.resolved(dark: dark), "dark=\(dark)")
            XCTAssertEqual(Palette.tabLine(key: true).resolved(dark: dark), accent, "dark=\(dark)")
            XCTAssertEqual(Palette.tabLine(key: false).resolved(dark: dark), gray.resolved(dark: dark), "dark=\(dark)")
        }
        let lightBorder = Palette.cardBorder.resolved(dark: false)
        XCTAssertEqual(lightBorder.alphaComponent, 0.20, accuracy: 0.001)
        XCTAssertEqual(lightBorder.redComponent, 0, accuracy: 0.001)
        let darkBorder = Palette.cardBorder.resolved(dark: true)
        XCTAssertEqual(darkBorder.alphaComponent, 0.24, accuracy: 0.001)
        XCTAssertEqual(darkBorder.redComponent, 1, accuracy: 0.001)
    }

    /// Text grays are the label colors. The app's controls are in the
    /// accent color; the list's selection is the accent color at 0.16 while
    /// the list takes the keys and the unemphasized selection color
    /// otherwise. The unread marks are systemBlue.
    func testTextAndSelectionFollowTheSystemColors() {
        for dark in [false, true] {
            XCTAssertEqual(Palette.text.resolved(dark: dark), Tone(.labelColor).resolved(dark: dark), "dark=\(dark)")
            XCTAssertEqual(Palette.secondary.resolved(dark: dark), Tone(.secondaryLabelColor).resolved(dark: dark))
            XCTAssertEqual(Palette.border.resolved(dark: dark), Tone(.separatorColor).resolved(dark: dark))
            // The unread marks are systemBlue; the app's controls take the
            // user's accent color.
            let accent = Tone(.controlAccentColor).resolved(dark: dark)
            XCTAssertEqual(Palette.accent.resolved(dark: dark), accent)
            XCTAssertEqual(Palette.selection.resolved(dark: dark).alphaComponent, 0.16, accuracy: 0.001)
            XCTAssertEqual(Palette.selection.resolved(dark: dark).redComponent, accent.redComponent, accuracy: 0.001)
            XCTAssertEqual(Palette.unread.resolved(dark: dark), Tone(.systemBlue).resolved(dark: dark))
            XCTAssertEqual(Palette.control.resolved(dark: dark), accent)
            let unemphasized = Tone(.unemphasizedSelectedContentBackgroundColor).resolved(dark: dark)
            for tone in [Palette.cardSelection, Palette.rowSelection] {
                let color = tone(true).resolved(dark: dark)
                XCTAssertEqual(color.alphaComponent, 0.16, accuracy: 0.001, "dark=\(dark)")
                XCTAssertEqual(color.redComponent, accent.redComponent, accuracy: 0.001, "dark=\(dark)")
                XCTAssertEqual(tone(false).resolved(dark: dark), unemphasized, "dark=\(dark)")
            }
        }
    }
}

@MainActor
final class SettingsModelTests: XCTestCase {
    var defaults: UserDefaults!
    var suite = ""
    var api: FakeAPI!
    var app: AppModel!

    override func setUp() async throws {
        (defaults, suite) = testDefaults()
        api = FakeAPI()
        app = AppModel(api: api, store: UIStateStore(defaults: defaults), opener: FakeOpener(), notifier: FakeNotifier(), clock: { T0 })
        app.handle(.snapshot(accounts: [sampleAccount(), Account(id: "200001", login: "example-user")], keychain: .known(.ok), dbUnreadable: false))
        // The snapshot reads every account's list (the menu bar dot).
        await settle()
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suite)
    }

    func testAnInvalidValueShowsTheErrorAndKeepsTheSavedValue() async {
        let settings = SettingsModel(app: app, launch: nil)
        api.config["status_interval_minutes"] = .int(1)
        api.failNext = DaemonError(code: .invalid, message: "status_interval_minutes must be 1 or more")
        settings.set("status_interval_minutes", .int(0))
        await settle()
        XCTAssertEqual(settings.errors["status_interval_minutes"], "status_interval_minutes must be 1 or more")
        XCTAssertEqual(settings.config["status_interval_minutes"], .int(1), "the saved value returns")
        XCTAssertEqual(api.config["status_interval_minutes"], .int(1))
        settings.set("status_interval_minutes", .int(2))
        await settle()
        XCTAssertNil(settings.errors["status_interval_minutes"])
        XCTAssertEqual(settings.config["status_interval_minutes"], .int(2))
    }

    func testDestinationsAndSelection() async {
        let settings = SettingsModel(app: app, launch: nil)
        settings.show(.account("200001"))
        XCTAssertEqual(settings.tab, .accounts)
        XCTAssertEqual(settings.selection, .account("200001"))
        settings.show(.general)
        XCTAssertEqual(settings.tab, .general)
        // An owner is one page without tabs (DESIGN.md, "Settings rules" 7).
        settings.select(.owner(account: "1000001", owner: "o2"))
        XCTAssertEqual(settings.selection, .owner(account: "1000001", owner: "o2"))
        XCTAssertEqual(SettingsTab.allCases.map(\.rawValue), ["General", "Accounts", "Dismissed"])
        settings.select(.owner(account: "1000001", owner: "o3"))
        XCTAssertEqual(settings.selectedOwner?.name, "acme-corp")
        await settle()
        XCTAssertTrue(api.calls.contains("owner_events_get example-work acme-corp"))
        app.handle(.accountRemoved("1000001"))
        settings.ensureSelection()
        XCTAssertEqual(settings.selection, .account("200001"), "a removed account moves the selection")
        settings.select(.owner(account: "200001", owner: "gone"))
        settings.ensureSelection()
        XCTAssertEqual(settings.selection, .account("200001"))
    }

    /// My review has no Notify column: the dash sends nothing; its List
    /// is sent as any other.
    func testMyReviewNotifyIsNoControl() async {
        let settings = SettingsModel(app: app, launch: nil)
        let account = Account(id: "7001", login: "example-reviewer", owners: [Owner(id: "o9", name: "example-team")])
        let org = account.owners[0]
        api.clearCalls()
        settings.setEvent(org, of: account, .myReview, .notify, true)
        await settle()
        XCTAssertEqual(api.calls.filter { $0.hasPrefix("owner_events_set") }, [])
        settings.setEvent(org, of: account, .myReview, .list, false)
        await settle()
        XCTAssertEqual(api.calls.filter { $0.hasPrefix("owner_events_set") }, ["owner_events_set example-reviewer example-team my_review list false"])
    }

    func testOwnerControlsSendTheLoginAndPublic() async {
        let settings = SettingsModel(app: app, launch: nil)
        let account = sampleAccount()
        let org = account.owners[0]
        let pub = account.owners[2]
        settings.setColor(account, .blue)
        settings.setOwnerEnabled(pub, of: account, false)
        settings.setOwnerNotify(org, of: account, false)
        settings.setSkipDrafts(org, of: account, true)
        settings.setEvent(org, of: account, .teamReviewRequested, .list, false)
        XCTAssertTrue(settings.addMute(.repo, " example-org/legacy ", of: account))
        XCTAssertFalse(settings.addMute(.user, "  ", of: account), "an empty name is not taken")
        settings.removeMute(.user, "example-bot", of: account)
        settings.removeOwner(pub, of: account)
        settings.removeAccount(account)
        await settle()
        for call in [
            "account_color example-work blue", "owner_enabled example-work public false",
            "owner_notify example-work example-org false", "owner_skip_drafts example-work example-org true",
            "owner_events_set example-work example-org team_review_requested list false",
            "mute example-work repo example-org/legacy",
            "unmute example-work user example-bot",
            "owner_remove example-work public", "account_remove example-work",
        ] {
            XCTAssertTrue(api.calls.contains(call), call)
        }
        XCTAssertFalse(api.calls.contains { $0.contains("user  ") }, "an empty name is not sent")
        _ = org
        XCTAssertEqual(settings.selection, .account("1000001"), "removing an owner selects its account")
    }

    func testAReadStartedBeforeAChangeDoesNotUndoIt() async {
        let settings = SettingsModel(app: app, launch: nil)
        let account = sampleAccount()
        let org = account.owners[0]
        api.events = ["mentioned": EventCell(list: true, notify: true)]
        api.eventsDelay = 200_000_000
        settings.select(.owner(account: "1000001", owner: "o2"))
        await settle()
        // The user unticks Notify while the read is still on its way.
        api.events = ["mentioned": EventCell(list: true, notify: false)]
        settings.setEvent(org, of: account, .mentioned, .notify, false)
        try? await Task.sleep(nanoseconds: 400_000_000)
        await settle()
        XCTAssertEqual(settings.cell("o2", .mentioned), EventCell(list: true, notify: false), "the late read is dropped")
        // A read started after the change is kept.
        api.eventsDelay = 0
        api.events = ["mentioned": EventCell(list: false, notify: false)]
        settings.loadOwner(account: "1000001", owner: "o2")
        await settle()
        XCTAssertEqual(settings.cell("o2", .mentioned), EventCell(list: false, notify: false))
    }

    func testAFailedEditReadsTheTableAgain() async {
        let settings = SettingsModel(app: app, launch: nil)
        let account = sampleAccount()
        let org = account.owners[0]
        let saved = ["mentioned": EventCell(list: true, notify: true)]
        api.events = saved
        api.eventsDelay = 200_000_000
        settings.select(.owner(account: "1000001", owner: "o2"))
        await settle()
        // The edit is refused while the first read is still on its way.
        api.failNext = DaemonError(code: .invalid, message: "invalid: refused")
        settings.setEvent(org, of: account, .mentioned, .notify, false)
        api.eventsDelay = 0
        try? await Task.sleep(nanoseconds: 400_000_000)
        await settle()
        XCTAssertEqual(settings.errors["events:o2"], "invalid: refused")
        XCTAssertEqual(settings.cell("o2", .mentioned), saved["mentioned"], "the daemon's table is read again")
        XCTAssertEqual(api.calls.filter { $0.hasPrefix("owner_events_get") }.count, 2)
    }

    /// Settings › Accounts, Muted (DESIGN.md): read with the account, Add
    /// takes valid new names only, a refusal reads the lists again, and a
    /// mute made elsewhere comes with `account_changed`.
    func testTheMutedLists() async {
        let settings = SettingsModel(app: app, launch: nil)
        let account = sampleAccount()
        api.mutes = Mutes(repos: ["example-org/legacy"], users: ["example-bot"], prs: [])
        settings.windowOpened()
        settings.show(.account("1000001"))
        await settle()
        XCTAssertEqual(settings.mutes(.repo, of: "1000001"), ["example-org/legacy"])
        XCTAssertFalse(settings.canAddMute(.repo, "Example-Org/Legacy", of: "1000001"))
        XCTAssertFalse(settings.canAddMute(.repo, "sandbox", of: "1000001"))
        XCTAssertTrue(settings.canAddMute(.repo, "example-org/sandbox", of: "1000001"))
        XCTAssertFalse(settings.canAddMute(.pr, "example-org/api", of: "1000001"))
        XCTAssertTrue(settings.canAddMute(.pr, "example-org/api#402", of: "1000001"))
        api.mutes.prs = ["example-org/api#402"]
        XCTAssertTrue(settings.addMute(.pr, "example-org/api#402", of: account))
        await settle()
        XCTAssertEqual(settings.mutes(.pr, of: "1000001"), ["example-org/api#402"])
        var cleared = 0
        api.refuse["mute"] = DaemonError(code: .notFound, message: "not found: PR example-org/api#999")
        XCTAssertTrue(settings.addMute(.pr, "example-org/api#999", of: account) { cleared += 1 })
        await settle()
        XCTAssertEqual(
            settings.errors[SettingsModel.muteErrorKey(.pr, "1000001")], "Couldn't mute: pull request not found"
        )
        XCTAssertEqual(cleared, 0, "the field keeps the text after a refusal")
        api.refuse["mute"] = DaemonError(code: .invalid, message: "invalid: bad name")
        XCTAssertTrue(settings.addMute(.repo, "example-org/x", of: account))
        await settle()
        XCTAssertEqual(settings.errors[SettingsModel.muteErrorKey(.repo, "1000001")], "Couldn't mute: invalid: bad name")
        api.refuse = [:]
        XCTAssertTrue(settings.addMute(.repo, "example-org/y", of: account) { cleared += 1 })
        await settle()
        XCTAssertEqual(cleared, 1, "cleared once the daemon took it")
        XCTAssertNil(settings.errors[SettingsModel.muteErrorKey(.repo, "1000001")])
        api.refuse = [:]
        api.clearCalls()
        api.mutes.users = []
        app.handle(.accountChanged(sampleAccount()))
        await settle()
        XCTAssertEqual(api.calls.filter { $0.hasPrefix("mutes_get") }, ["mutes_get example-work"])
        XCTAssertEqual(settings.mutes(.user, of: "1000001"), [])
    }

    func testAddAccountFromNoAccountsYetShowsTheSheet() {
        let settings = SettingsModel(app: app, launch: nil)
        settings.show(.addAccount)
        XCTAssertEqual(settings.tab, .accounts)
        XCTAssertEqual(settings.requestedSheet, .addAccount)
        XCTAssertEqual(SettingsModel.keys.suffix(4), ["auto_dismiss_after_days", "dismissed_keep_days", "confirm_dismiss", "show_labels"])
    }

    /// `Group Order…` of the Group menu: Accounts with the account selected
    /// on its Group order tab, on every press.
    func testGroupOrderOpensTheAccountOnItsGroupOrderTab() {
        let settings = SettingsModel(app: app, launch: nil)
        settings.show(.groupOrder("1000001"))
        XCTAssertEqual(settings.tab, .accounts)
        XCTAssertEqual(settings.selection, .account("1000001"))
        XCTAssertEqual(settings.accountTab, .groupOrder)
        settings.accountTab = .muted
        settings.show(.groupOrder("1000001"))
        XCTAssertEqual(settings.accountTab, .groupOrder, "every press")
        settings.select(.owner(account: "1000001", owner: "o"))
        settings.show(.groupOrder("1000001"))
        XCTAssertEqual(settings.selection, .account("1000001"), "from an owner")
        XCTAssertEqual(settings.accountTab, .groupOrder)
    }

    /// The account pane opens on Account and goes back to it whenever
    /// another row is selected; it keeps its tab while the same row stays
    /// selected and when Settings opens again.
    func testTheAccountPaneTabs() {
        let settings = SettingsModel(app: app, launch: nil)
        XCTAssertEqual(AccountTab.allCases.map(\.rawValue), ["Account", "Owners", "Group order", "Muted"])
        settings.show(.account("1000001"))
        XCTAssertEqual(settings.accountTab, .account, "opens on Account")
        settings.accountTab = .muted
        settings.select(.account("1000001"))
        XCTAssertEqual(settings.accountTab, .muted, "the same row")
        settings.windowClosed()
        settings.windowOpened()
        XCTAssertEqual(settings.accountTab, .muted, "Settings opened again")
        settings.select(.account("2000002"))
        XCTAssertEqual(settings.accountTab, .account, "another account")
        settings.accountTab = .owners
        settings.select(.owner(account: "2000002", owner: "o"))
        settings.select(.account("2000002"))
        XCTAssertEqual(settings.accountTab, .account, "back from an owner")
        // Settings of `No owners yet`: the Owners tab, where Add owner… is.
        settings.show(.owners("1000001"))
        XCTAssertEqual(settings.selection, .account("1000001"))
        XCTAssertEqual(settings.accountTab, .owners)
        // Settings… of a token warning: the Account tab, where Token is.
        settings.show(.account("1000001"))
        XCTAssertEqual(settings.accountTab, .account)
    }

    /// Group order shows the current Group by (Owner while None) until a
    /// value is picked, and again on every opening of Settings, another
    /// account and `Group Order…`.
    func testGroupOrderStartsOnTheCurrentGroupBy() {
        let settings = SettingsModel(app: app, launch: nil)
        settings.show(.account("1000001"))
        XCTAssertEqual(settings.groupOrderValue(groupBy: .none), .owner)
        XCTAssertEqual(settings.groupOrderValue(groupBy: .status), .status)
        settings.pickGroupOrder(.involvement)
        XCTAssertEqual(settings.groupOrderValue(groupBy: .status), .involvement)
        settings.windowClosed()
        settings.windowOpened()
        XCTAssertEqual(settings.groupOrderValue(groupBy: .status), .status, "the window opened again")
        settings.pickGroupOrder(.involvement)
        settings.show(.groupOrder("1000001"))
        XCTAssertEqual(settings.groupOrderValue(groupBy: .repository), .repository, "Group Order… again")
        settings.pickGroupOrder(.involvement)
        settings.select(.owner(account: "1000001", owner: "o"))
        XCTAssertEqual(settings.groupOrderValue(groupBy: .repository), .involvement, "the same account")
        settings.select(.account("2000002"))
        XCTAssertEqual(settings.groupOrderValue(groupBy: .repository), .repository, "another account")
    }

    func testAddAccountAndRemoveNeedTheKeychain() {
        let settings = SettingsModel(app: app, launch: nil)
        XCTAssertTrue(settings.canAddAccount)
        XCTAssertTrue(settings.canRemoveAccount)
        for state in [KeychainState.unavailable, .unreadable] {
            app.handle(.keychainChanged(.known(state)))
            XCTAssertFalse(settings.canAddAccount, "\(state)")
            XCTAssertFalse(settings.canRemoveAccount, "\(state)")
        }
        app.handle(.keychainChanged(.known(.ok)))
        XCTAssertTrue(settings.canAddAccount)
    }

    /// DESIGN.md, "Settings": Text size takes 9 to 18 only.
    func testTextSizeFieldAndStepper() async {
        let settings = SettingsModel(app: app, launch: nil)
        XCTAssertTrue(SettingsModel.keys.contains("text_size"))
        settings.config["text_size"] = .int(12)
        settings.setTextSize("19")
        XCTAssertEqual(settings.errors["text_size"], "Enter a number from 9 to 18")
        settings.setTextSize("1.5")
        XCTAssertEqual(settings.errors["text_size"], "Enter a whole number")
        settings.setTextSize("12")
        await settle()
        XCTAssertNil(settings.errors["text_size"])
        XCTAssertFalse(api.calls.contains { $0.hasPrefix("config_set") }, "the same value is not sent")
        settings.setTextSize("14")
        await settle()
        XCTAssertTrue(api.calls.contains("config_set text_size int(14)"))
        settings.config["text_size"] = .int(18)
        api.clearCalls()
        settings.stepTextSize(.larger)
        settings.config["text_size"] = .int(9)
        settings.stepTextSize(.smaller)
        await settle()
        XCTAssertEqual(api.calls, [], "the stepper stops at 9 and 18")
        settings.stepTextSize(.larger)
        await settle()
        XCTAssertEqual(api.calls, ["config_set text_size int(10)"])
    }

    func testNotifyFollowsList() {
        XCTAssertEqual(EventColumn.allCases, [.list, .notify], "two columns")
        XCTAssertTrue(SettingsModel.cellEnabled(EventCell(list: false, notify: false), .list))
        XCTAssertFalse(SettingsModel.cellEnabled(EventCell(list: false, notify: false), .notify))
        XCTAssertTrue(SettingsModel.cellEnabled(EventCell(list: true, notify: false), .notify))
    }

    func testCopyReplacesTheTargetTable() async {
        let settings = SettingsModel(app: app, launch: nil)
        let account = sampleAccount()
        api.events = ["mentioned": EventCell(list: true, notify: false)]
        XCTAssertEqual(settings.otherOwners(of: "o2", in: account).map(\.id), ["o3", "o4"])
        var copied: Bool?
        settings.copyTable(from: account.owners[1], to: account.owners[0], of: account) { copied = $0 }
        await settle()
        XCTAssertEqual(copied, true)
        XCTAssertTrue(api.calls.contains("owner_events_copy example-work acme-corp example-org"))
        XCTAssertEqual(settings.cell("o2", .mentioned), EventCell(list: true, notify: false))
    }
}

@MainActor
final class SheetTests: XCTestCase {
    var defaults: UserDefaults!
    var suite = ""
    var api: FakeAPI!
    var app: AppModel!

    override func setUp() async throws {
        (defaults, suite) = testDefaults()
        api = FakeAPI()
        app = AppModel(api: api, store: UIStateStore(defaults: defaults), opener: FakeOpener(), notifier: FakeNotifier(), clock: { T0 })
        var me = sampleAccount()
        me.token = TokenInfo(registered: true, lastTest: LastTest(at: 100, results: []))
        app.handle(.snapshot(accounts: [me], keychain: .known(.ok), dbUnreadable: false))
        // The snapshot reads every account's list (the menu bar dot).
        await settle()
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suite)
    }

    /// Sheets.html: the result list is there before Test, names only, so
    /// the sheet keeps its height.
    func testTheResultListIsReservedBeforeTheTest() async {
        let add = TokenSheetModel(mode: .add, app: app)
        XCTAssertEqual(add.resultRows, ["Account", "Scopes", "Notifications", "Team membership"].map(ResultRow.placeholder))
        let edit = TokenSheetModel(mode: .edit("1000001"), app: app)
        XCTAssertEqual(edit.resultRows, ["Account", "Scopes", "Notifications", "Team membership", "example-org", "acme-corp"].map(ResultRow.placeholder), "Public has none")
        let result = TestResult(item: .scopes, label: "Scopes", outcome: .ok, text: "OK")
        let org = TestResult(item: .owner, label: "example-org", owner: "o2", outcome: .ok, text: "OK")
        let publicRow = TestResult(item: .owner, label: "Public", owner: "o4", outcome: .failed, text: "Failed")
        api.testResults = [result, org, publicRow]
        edit.test()
        await settle()
        XCTAssertEqual(edit.resultRows, [.result(TestResultLine(result)), .result(TestResultLine(org))], "the daemon's Public row is left out")
        XCTAssertFalse(edit.showsSaveLater, "Public's failure does not count either")
        let unknownId = TestResult(item: .owner, label: "public", owner: "gone", outcome: .ok, text: "OK")
        XCTAssertTrue(edit.isPublicRow(unknownId), "by its label when the id is unknown")
    }

    func testAddAccountTestsWithoutAnAccountAndSavesWithAccountAdd() async {
        let sheet = TokenSheetModel(mode: .add, app: app)
        XCTAssertEqual(sheet.title, "Add account")
        XCTAssertEqual(sheet.placeholder, "")
        XCTAssertFalse(sheet.canTest, "nothing pasted")
        XCTAssertFalse(sheet.canSave)
        sheet.token = "  ghp_secret\n"
        XCTAssertTrue(sheet.canSave, "Save without a test is allowed")
        api.testResults = [
            TestResult(item: .account, label: "Account", outcome: .ok, text: "example-user"),
            TestResult(item: .scopes, label: "Scopes", outcome: .failed, text: "Missing (read:org)"),
        ]
        sheet.test()
        await settle()
        XCTAssertEqual(api.calls.last, "token_test - pasted")
        XCTAssertTrue(sheet.showsSaveLater)
        XCTAssertTrue(sheet.canSave)
        var saved: Bool?
        sheet.save { saved = $0 }
        XCTAssertEqual(sheet.token, "", "the field is cleared as the token goes")
        await settle()
        XCTAssertEqual(saved, true)
        XCTAssertEqual(api.calls.last, "account_add")
        XCTAssertTrue(app.isChecking("9919001"), "Checking… until the daemon's test arrives")
        app.handle(.accountChanged(Account(id: "9919001", login: "new", token: TokenInfo(lastTest: LastTest(at: T0, results: [])))))
        XCTAssertFalse(app.isChecking("9919001"))
    }

    func testAFailedAccountItemBlocksSave() async {
        let sheet = TokenSheetModel(mode: .add, app: app)
        sheet.token = "ghp_x"
        api.testResults = [TestResult(item: .account, label: "Account", outcome: .failed, text: "example-work is already added")]
        sheet.test()
        await settle()
        XCTAssertFalse(sheet.canSave)
        sheet.token = "ghp_y"
        XCTAssertNil(sheet.results, "a new paste drops the old results")
        XCTAssertTrue(sheet.canSave)
        api.failNext = DaemonError(code: .invalid, message: "example-work is already added")
        var saved: Bool?
        sheet.save { saved = $0 }
        await settle()
        XCTAssertEqual(saved, false)
        XCTAssertEqual(sheet.error, "example-work is already added")
    }

    func testEditTestsTheSavedTokenUntilANewOneIsPasted() async {
        let sheet = TokenSheetModel(mode: .edit("1000001"), app: app)
        XCTAssertEqual(sheet.title, "Token for example-work")
        XCTAssertEqual(sheet.placeholder, TokenState.masked)
        XCTAssertTrue(sheet.canTest, "the saved token")
        XCTAssertFalse(sheet.canSave, "only a pasted token saves")
        sheet.test()
        await settle()
        XCTAssertEqual(api.calls.last, "token_test example-work saved")
        sheet.token = "ghp_new"
        sheet.test()
        await settle()
        XCTAssertEqual(api.calls.last, "token_test example-work pasted")
        var saved: Bool?
        sheet.save { saved = $0 }
        await settle()
        XCTAssertEqual(saved, true)
        XCTAssertEqual(api.calls.last, "token_set example-work")
        XCTAssertTrue(app.isChecking("1000001"))
        var same = sampleAccount()
        same.token = TokenInfo(lastTest: nil)
        app.handle(.accountChanged(same))
        XCTAssertTrue(app.isChecking("1000001"), "the save cleared last_test; still checking")
        same.token = TokenInfo(lastTest: LastTest(at: 100, results: []))
        app.handle(.accountChanged(same))
        XCTAssertTrue(app.isChecking("1000001"), "the old test does not end it")
        same.token = TokenInfo(lastTest: LastTest(at: T0, results: []))
        app.handle(.accountChanged(same))
        XCTAssertFalse(app.isChecking("1000001"))
    }

    func testEditOfAnAccountWithoutATokenStartsEmpty() {
        var me = sampleAccount()
        me.token = TokenInfo(registered: false)
        app.handle(.accountChanged(me))
        let sheet = TokenSheetModel(mode: .edit("1000001"), app: app)
        XCTAssertEqual(sheet.placeholder, "")
        XCTAssertFalse(sheet.canTest)
    }

    func testAddOwnerShowsWhyItFailedAndStaysOpen() async {
        api.ownerErrors["nobody"] = DaemonError(code: .notFound, message: "not found: owner nobody")
        api.ownerErrors["offline"] = DaemonError(code: .unreachable, message: "unreachable")
        let sheet = AddOwnerModel(account: "1000001", app: app)
        XCTAssertFalse(sheet.canAdd, "nothing typed")
        XCTAssertTrue(sheet.hasPublic)
        XCTAssertFalse(sheet.canAddPublic, "Public is there already")
        var closed = 0
        sheet.name = "nobody"
        sheet.add { closed += 1 }
        await settle()
        XCTAssertEqual(sheet.error, "Owner not found")
        sheet.name = "offline"
        XCTAssertNil(sheet.error, "typing clears it")
        sheet.add { closed += 1 }
        await settle()
        XCTAssertEqual(sheet.error, "Couldn't reach GitHub")
        sheet.name = " example-org "
        sheet.add { closed += 1 }
        await settle()
        XCTAssertEqual(closed, 1)
        XCTAssertEqual(api.calls.last, "owner_add example-work example-org")
    }

    func testAddPublicAndTheKeychainRule() async {
        app.handle(.accountChanged(Account(id: "1000001", login: "example-work")))
        let sheet = AddOwnerModel(account: "1000001", app: app)
        XCTAssertTrue(sheet.canAddPublic)
        var closed = false
        sheet.addPublic { closed = true }
        await settle()
        XCTAssertTrue(closed)
        XCTAssertTrue(api.calls.contains("owner_add example-work public"))
        app.handle(.keychainChanged(.known(.unavailable)))
        sheet.name = "example-org"
        XCTAssertFalse(sheet.canAdd, "Add needs the token, which cannot be read")
    }
}

final class LauncherEnvironmentTests: XCTestCase {
    /// The launched daemon gets the app's environment, so
    /// `SHIIBAR_GH_STATE_DIR` reaches it (docs/tasks/M3.md, "Daemon
    /// lifecycle"). A stand-in script records what it received.
    func testTheStateDirectoryOverrideIsPassedOn() throws {
        let dir = temporaryDirectory()
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let script = (dir as NSString).appendingPathComponent("fake-daemon")
        let out = (dir as NSString).appendingPathComponent("seen")
        try "#!/bin/sh\nprintf '%s %s' \"$SHIIBAR_GH_STATE_DIR\" \"$1\" > \"\(out)\"\n"
            .write(toFile: script, atomically: true, encoding: .utf8)
        chmod(script, 0o755)
        let previous = ProcessInfo.processInfo.environment["SHIIBAR_GH_STATE_DIR"]
        setenv("SHIIBAR_GH_STATE_DIR", dir, 1)
        defer {
            if let previous { setenv("SHIIBAR_GH_STATE_DIR", previous, 1) } else { unsetenv("SHIIBAR_GH_STATE_DIR") }
        }
        let launcher = ProcessDaemonLauncher(executable: URL(fileURLWithPath: script), stateRoot: dir)
        try launcher.launch()
        let deadline = Date().addingTimeInterval(10)
        while (try? String(contentsOfFile: out, encoding: .utf8)) == nil && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.02)
        }
        XCTAssertEqual(try String(contentsOfFile: out, encoding: .utf8), "\(dir) --foreground")
        XCTAssertTrue(FileManager.default.fileExists(atPath: StateDirectory.daemonLog(root: dir)))
    }
}

@MainActor
final class LaunchSyncTests: XCTestCase {
    var defaults: UserDefaults!
    var suite = ""
    var api: FakeAPI!

    override func setUp() async throws {
        (defaults, suite) = testDefaults()
        api = FakeAPI()
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suite)
    }

    func testAChangedSettingMovesTheLoginItem() async {
        let item = FakeLoginItem(.enabled)
        let launch = LaunchAtLogin(service: item, api: api, store: UIStateStore(defaults: defaults))
        api.config["launch_at_login"] = .bool(false)
        await launch.configChanged(key: "launch_at_login", value: .bool(false))
        XCTAssertEqual(item.calls, ["unregister"])
        await launch.configChanged(key: "launch_at_login", value: .bool(false))
        XCTAssertEqual(item.calls, ["unregister"], "already off")
        await launch.configChanged(key: "status_interval_minutes", value: .int(2))
        XCTAssertEqual(item.calls, ["unregister"], "another key")
        api.config["launch_at_login"] = .bool(true)
        await launch.configChanged(key: "launch_at_login", value: .bool(true))
        XCTAssertEqual(item.calls, ["unregister", "register"])
        XCTAssertEqual(api.config["launch_at_login"], .bool(true))
    }

    func testARefusedChangeWritesWhatMacOSHasBack() async {
        let item = RefusingLoginItem()
        let launch = LaunchAtLogin(service: item, api: api, store: UIStateStore(defaults: defaults))
        api.config["launch_at_login"] = .bool(true)
        await launch.configChanged(key: "launch_at_login", value: .bool(true))
        XCTAssertEqual(api.config["launch_at_login"], .bool(false))
    }

    func testOpeningSettingsWritesASystemSettingsChangeToTheSetting() async {
        // The user turned the login item off in System Settings.
        let item = FakeLoginItem(.notRegistered)
        let launch = LaunchAtLogin(service: item, api: api, store: UIStateStore(defaults: defaults))
        let app = AppModel(api: api, store: UIStateStore(defaults: defaults), opener: FakeOpener(), notifier: FakeNotifier(), clock: { T0 })
        let settings = SettingsModel(app: app, launch: launch)
        api.config["launch_at_login"] = .bool(true)
        settings.windowOpened()
        await settle()
        settings.windowClosed()
        XCTAssertEqual(api.config["launch_at_login"], .bool(false))
        XCTAssertEqual(settings.config["launch_at_login"], .bool(false))
        XCTAssertFalse(settings.launchOn)
        XCTAssertEqual(item.calls, [], "the setting follows macOS, not the other way")
    }

    func testTheSettingsCheckboxFollowsACLIChangeOnceTheLoginItemMoved() async {
        let item = FakeLoginItem(.enabled)
        let launch = LaunchAtLogin(service: item, api: api, store: UIStateStore(defaults: defaults))
        let app = AppModel(api: api, store: UIStateStore(defaults: defaults), opener: FakeOpener(), notifier: FakeNotifier(), clock: { T0 })
        let settings = SettingsModel(app: app, launch: launch)
        settings.refreshLaunch()
        XCTAssertTrue(settings.launchOn)
        app.observeConfig { key, value in
            Task { await launch.configChanged(key: key, value: value) }
        }
        // `shiibar-gh config set launch_at_login false` elsewhere.
        api.config["launch_at_login"] = .bool(false)
        app.handle(.configChanged(key: "launch_at_login", value: .bool(false)))
        await settle()
        XCTAssertEqual(item.calls, ["unregister"])
        XCTAssertFalse(settings.launchOn, "read after the login item changed")
        XCTAssertEqual(settings.launchStatus, .notRegistered)
    }

    func testSettingsFollowConfigChanged() async {
        let app = AppModel(api: api, store: UIStateStore(defaults: defaults), opener: FakeOpener(), notifier: FakeNotifier(), clock: { T0 })
        let settings = SettingsModel(app: app, launch: nil)
        app.handle(.configChanged(key: "future_setting", value: .int(20)))
        XCTAssertEqual(settings.config["future_setting"], .int(20))
    }
}

final class RefusingLoginItem: LoginItemService {
    var status: LoginItemStatus = .notRegistered
    struct Refused: Error {}
    func register() throws { throw Refused() }
    func unregister() throws { throw Refused() }
    func openSystemSettings() {}
}

@MainActor
final class MainMenuTests: XCTestCase {
    /// ⌘V reaches a text field only through a menu item with that key
    /// equivalent and no target, so the first responder gets `paste:`.
    func testTheEditMenuCarriesTheTextShortcutsForTheFirstResponder() throws {
        let menu = MainMenu.make()
        let edit = try XCTUnwrap(menu.items.compactMap(\.submenu).first { $0.title == "Edit" })
        let items = edit.items.filter { !$0.isSeparatorItem }
        let found = items.map { item in
            "\(item.keyEquivalentModifierMask.contains(.shift) ? "⇧" : "")⌘\(item.keyEquivalent) \(item.action.map(NSStringFromSelector) ?? "-")"
        }
        XCTAssertEqual(found, ["⌘z undo:", "⇧⌘z redo:", "⌘x cut:", "⌘c copy:", "⌘v paste:", "⌘a selectAll:"])
        XCTAssertTrue(items.allSatisfy { $0.target == nil })
        XCTAssertEqual(menu.items.count, 2, "the app menu and Edit only")
    }

    @MainActor
    func testTheAppMenuHasAboutSettingsCloseWindowAndQuit() throws {
        // A menu item's action is sent through the application object, which
        // does not exist yet when this test runs before any other that
        // creates it.
        _ = NSApplication.shared
        var ran: [String] = []
        let menu = MainMenu.make(MainMenu.Actions(about: { ran.append("about") }, settings: { ran.append("settings") }))
        let app = try XCTUnwrap(menu.items.first?.submenu)
        let items = app.items.filter { !$0.isSeparatorItem }
        XCTAssertEqual(items.map(\.title), ["About Shiibar GH", "Settings…", "Close Window", "Quit Shiibar GH"])
        XCTAssertEqual(items.map(\.keyEquivalent), ["", ",", "w", "q"])
        XCTAssertEqual(items[2].action, #selector(NSWindow.performClose(_:)))
        XCTAssertNil(items[2].target, "the key window closes; none, and it is disabled")
        XCTAssertEqual(items[3].action, #selector(NSApplication.terminate(_:)), "the same path as the ⌄ Quit")
        app.performActionForItem(at: app.index(of: items[1]))
        app.performActionForItem(at: app.index(of: items[0]))
        XCTAssertEqual(ran, ["settings", "about"])
    }

    func testTheAppIsRegularWhileAWindowOrSettingsIsOpen() {
        var windows = RegularWindows()
        XCTAssertTrue(windows.opened("window:org"), "regular")
        XCTAssertFalse(windows.opened("settings"))
        XCTAssertFalse(windows.opened("window:org"))
        XCTAssertFalse(windows.closed("window:org"), "Settings is still open")
        XCTAssertTrue(windows.isRegular)
        XCTAssertTrue(windows.closed("settings"), "back to the accessory app")
        XCTAssertFalse(windows.closed("settings"))
        XCTAssertFalse(windows.isRegular)
    }

    /// A text field handles the selector the ⌘V item sends.
    @MainActor
    func testATextFieldEditorAnswersTheEditActions() {
        let editor = NSTextView()
        for item in MainMenu.editItems where item.action != "redo:" && item.action != "undo:" {
            XCTAssertTrue(editor.responds(to: NSSelectorFromString(item.action)), item.action)
        }
    }
}

@MainActor
final class AppearanceTests: XCTestCase {
    func testTheAppearanceIsLoadedAndFollowsConfigChanged() async {
        let (defaults, suite) = testDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let api = FakeAPI()
        api.config["appearance"] = .string("dark")
        let app = AppModel(api: api, store: UIStateStore(defaults: defaults), opener: FakeOpener(), notifier: FakeNotifier(), clock: { T0 })
        var applied: [AppAppearance] = []
        let follower = AppearanceFollower(app: app) { applied.append($0) }
        await follower.load()
        XCTAssertEqual(applied, [.dark])
        app.handle(.configChanged(key: "appearance", value: .string("light")))
        app.handle(.configChanged(key: "future_setting", value: .int(3)))
        app.handle(.configChanged(key: "appearance", value: .string("sepia")))
        XCTAssertEqual(applied, [.dark, .light, .system], "an unknown value follows the Mac")
        XCTAssertEqual(follower.current, .system)
    }

    func testTitlesAndDefault() {
        XCTAssertEqual(AppAppearance.allCases.map(\.title), ["System", "Light", "Dark"])
        XCTAssertEqual(AppAppearance(nil), .system)
        XCTAssertEqual(AppAppearance(.string("dark")), .dark)
    }
}


/// The popover's and the window's height (DESIGN.md, "Screens", "Filter"):
/// the user's, raised to the least height for the text size (the open
/// options and the list's minimum included).
final class SurfaceHeightTests: XCTestCase {
    func testTheMinimumByTextSize() {
        // Above the list with the options open: header, tabs, search and
        // Filter rows and the options' area; below: the key hints.
        // The popover's parts as laid out (ShiibarGhAppTests,
        // HeaderAndWindowTests): above the list 161 + the options' area 70
        // at text size 12.
        XCTAssertEqual(SurfaceHeight.minimum(above: 150, below: 26, k: 1), 300, "never under 300")
        XCTAssertEqual(SurfaceHeight.minimum(above: 161 + 70, below: 28, k: 1), 359)
        XCTAssertEqual(SurfaceHeight.minimum(above: 196 + 105, below: 34, k: 1.5), 485, "at 18: everything grows")
        XCTAssertEqual(SurfaceHeight.minimum(above: 142.5 + 52.5, below: 24, k: 0.75), 300, "at 9: under 300")
    }

    func testARememberedHeightIsRaisedToTheMinimum() {
        var height = SurfaceHeight(user: 320)
        XCTAssertEqual(height.shown(), 320)
        XCTAssertTrue(height.setMinimum(415))
        XCTAssertEqual(height.shown(), 415, "raised when applied")
        XCTAssertEqual(height.user, 320, "the user's height is the one kept")
        XCTAssertFalse(height.setMinimum(415.2), "no change under half a point")
        XCTAssertFalse(height.setMinimum(415), "the same minimum: nothing changes")
        height.setMinimum(300)
        XCTAssertEqual(height.shown(), 320, "a smaller text size: back to the user's height")
        var tall = SurfaceHeight(user: 700)
        tall.setMinimum(415)
        XCTAssertEqual(tall.shown(), 700, "tall enough: unchanged")
        XCTAssertEqual(SurfaceHeight(user: 320).raised(to: 415, room: nil), 415)
    }

    func testAResizeIsKeptAndTheScreenCaps() {
        var height = SurfaceHeight(user: 320)
        height.setMinimum(415)
        height.setByUser(480)
        XCTAssertEqual(height.shown(), 480)
        height.setMinimum(800)
        XCTAssertEqual(height.shown(room: 600), 600, "the screen's room: the list gets what is left")
        XCTAssertEqual(height.shown(room: 200), 300, "never under 300")
        XCTAssertEqual(SurfaceHeight(user: 100).user, 300)
    }
}
