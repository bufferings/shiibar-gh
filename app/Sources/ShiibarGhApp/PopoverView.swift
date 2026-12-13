// The popover of one account, also the content of its window
// (docs/design/Main.html, Keychain.html, MenuBarIcon.html): the header,
// the banners, the tab row, the search row, the Filter row
// (FilterViews.swift), the list (CardViews.swift), the key hints and the
// confirmation sheets. The Group menu of the Filter row is a standard menu
// (GroupMenu.swift).
//
// Sizes are the boards' points at text size 12, multiplied by
// `textScale` (DESIGN.md, "Text size"): the fonts are fixed point sizes
// (`.system(size:)`), so the app scales the numbers itself instead of using
// Dynamic Type, which macOS SwiftUI does not apply to fixed sizes.

import AppKit
import Combine
import ShiibarGhCore
import SwiftUI

/// The ratio of `text_size` to 12.
struct TextScaleKey: EnvironmentKey {
    static let defaultValue: CGFloat = 1
}

extension EnvironmentValues {
    var textScale: CGFloat {
        get { self[TextScaleKey.self] }
        set { self[TextScaleKey.self] = newValue }
    }
}

/// What the surface around the list does for it.
struct SurfaceActions {
    /// `Open in window` (the popover of an account).
    var openWindow: (() -> Void)?
    /// `Open in popover` (the window of an account).
    var openPopover: (() -> Void)?
    var openSettings: (SettingsDestination) -> Void
    var about: () -> Void
    var quit: () -> Void
    /// `Settings…` in the ⌄ menu: only where no Settings button sits next
    /// to it (the popover of `No accounts yet`). The account's header has
    /// its gear button right beside the menu.
    var menuHasSettings = false

    /// The ⌄ menu (DESIGN.md, "Screens"); nil is a separator. In an
    /// account's header: About Shiibar GH, a separator, Quit. Without an
    /// account: About Shiibar GH, Settings…, a separator, Quit.
    var menuItems: [IconMenuItem?] {
        var items: [IconMenuItem?] = [IconMenuItem(MainMenu.aboutTitle, action: about)]
        if menuHasSettings { items.append(IconMenuItem("Settings…") { openSettings(.general) }) }
        return items + [nil, IconMenuItem("Quit", action: quit)]
    }
}

/// A value the surface shows, worked out from the models and published
/// only when it changes. A change of the models (a dismiss, a new list, the
/// time of the last update) draws again only the parts whose values changed,
/// not every view of the surface (DESIGN.md, "Speed of operation").
@MainActor
final class Derived<Value: Equatable>: ObservableObject {
    @Published private(set) var value: Value
    private let compute: () -> Value
    private var watch: AnyCancellable?

    init(_ triggers: [AnyPublisher<Void, Never>], _ compute: @escaping () -> Value) {
        self.compute = compute
        value = compute()
        watch = Publishers.MergeMany(triggers).sink { [weak self] in
            guard let self else { return }
            DerivedFlush.mark(ObjectIdentifier(self)) { [weak self] in self?.update() }
        }
    }

    func update() {
        let next = compute()
        if next != value { value = next }
    }
}

/// Works the marked values out again once per run loop pass, after the
/// models changed (they publish before they change) and before SwiftUI
/// updates its views (a main run loop observer of order -1, below SwiftUI's
/// and the list's 0; see ListTable.swift).
@MainActor
enum DerivedFlush {
    private static var pending: [ObjectIdentifier: () -> Void] = [:]
    private static var observer: CFRunLoopObserver?

    static func mark(_ id: ObjectIdentifier, _ update: @escaping () -> Void) {
        pending[id] = update
        if observer == nil {
            observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, true, -1) { _, _ in
                MainActor.assumeIsolated { flush() }
            }
            if let observer { CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes) }
        }
        CFRunLoopWakeUp(CFRunLoopGetMain())
    }

    static func flush() {
        while !pending.isEmpty {
            let updates = pending.values
            pending = [:]
            for update in updates { update() }
        }
    }
}

/// The header, the banners and what the surface shows below them.
struct SurfaceTop: Equatable {
    var k: CGFloat
    var account: Account?
    var dbUnreadable: Bool
    var usage: ApiUsage
    var failure: String?
    var refreshing: Bool
    var keepOnTop: Bool
    var keepDays: Int64
}

/// The tab row.
struct TabRowState: Equatable {
    var tab: ListTab
    var showingDismissed: Bool
    var counts: [ListTab: Int]
    var compact: Bool
    var dismissedCount: Int
}

/// The search row: the search field only.
struct SearchRowState: Equatable {
    var search: String
    var focused: Bool
}

/// The `← Dismissed` heading: shown, and the count.
struct DismissedHeadingState: Equatable {
    var showing: Bool
    var count: Int
}

/// The derived values of one surface.
@MainActor
final class SurfaceState {
    let top: Derived<SurfaceTop>
    let tabs: Derived<TabRowState>
    let search: Derived<SearchRowState>
    let filterRow: Derived<FilterRowState>
    let dismissed: Derived<DismissedHeadingState>
    /// Mark tab as read can be pressed.
    let markAllRead: Derived<Bool>
    /// What the confirmation sheet asks about while it shows: a card's ×
    /// or `Dismiss all`, or Remove from Dismissed in the Dismissed list.
    let confirming: Derived<SurfaceSheet?>

    init(app: AppModel, model: AccountViewModel, list: SurfaceListModel) {
        let appChanges = app.objectWillChange.map { _ in () }.eraseToAnyPublisher()
        let modelChanges = model.objectWillChange.map { _ in () }.eraseToAnyPublisher()
        let listChanges = list.objectWillChange.map { _ in () }.eraseToAnyPublisher()
        top = Derived([appChanges, modelChanges]) { [unowned app, unowned model] in
            SurfaceTop(
                k: CGFloat(TextSize.ratio(app.textSize)), account: app.account(model.accountId), dbUnreadable: app.dbUnreadable,
                usage: model.usage, failure: model.failure, refreshing: app.refreshing.contains(model.accountId),
                keepOnTop: model.keepOnTop, keepDays: app.keepDays
            )
        }
        // The list forwards its account's changes.
        tabs = Derived([listChanges]) { [unowned list] in
            TabRowState(
                tab: list.tab, showingDismissed: list.showingDismissed,
                counts: Dictionary(uniqueKeysWithValues: ListTab.allCases.map { ($0, list.unreadCount($0)) }),
                compact: list.compact, dismissedCount: list.dismissedCount
            )
        }
        search = Derived([listChanges]) { [unowned list] in
            SearchRowState(search: list.search, focused: list.searchFocused)
        }
        filterRow = Derived([listChanges]) { [unowned list, unowned model] in
            FilterRowState(
                controls: list.filterControls, filter: list.rowFilter, groupBy: model.options.groupBy, hidden: list.hiddenUnread
            )
        }
        dismissed = Derived([listChanges]) { [unowned list] in
            // The heading's count: the cards the list's Filter shows,
            // whatever the search (DESIGN.md, "Dismissed list").
            DismissedHeadingState(
                showing: list.showingDismissed,
                count: list.showingDismissed ? Listing.dismissedGroups(list.data.cards, filter: list.data.dismissedFilter, search: "").map(\.cards.count).reduce(0, +) : 0
            )
        }
        markAllRead = Derived([listChanges]) { [unowned list] in list.canMarkAllRead }
        confirming = Derived([listChanges]) { [unowned list] in
            if let asked = list.confirmingRemove { return .remove(asked) }
            return list.confirmingDismiss.map(SurfaceSheet.dismiss)
        }
    }
}

/// The confirmation sheet a surface shows.
enum SurfaceSheet: Equatable {
    case dismiss(DismissConfirmation)
    case remove(RemoveConfirmation)
}

struct PopoverView: View {
    var app: AppModel
    var model: AccountViewModel
    /// This surface's own tab, search, selection and expanded
    /// rows. Not observed here: the parts that show them follow derived
    /// values (`SurfaceState`), so a change draws only the parts it changes.
    var list: SurfaceListModel
    var avatars: AvatarStore
    var actions: SurfaceActions
    var surface: Surface
    var state: SurfaceState
    @ObservedObject var top: Derived<SurfaceTop>

    init(
        app: AppModel, model: AccountViewModel, list: SurfaceListModel, avatars: AvatarStore, actions: SurfaceActions, surface: Surface,
        state: SurfaceState
    ) {
        self.app = app
        self.model = model
        self.list = list
        self.avatars = avatars
        self.actions = actions
        self.surface = surface
        self.state = state
        top = state.top
    }

    var body: some View {
        let k = top.value.k
        TimelineView(.periodic(from: .now, by: 30)) { context in
            content(now: Int64(context.date.timeIntervalSince1970))
        }
        .frame(minWidth: 300, minHeight: 300)
        .background(Palette.background.color)
        .foregroundColor(Palette.text.color)
        .font(.system(size: 13 * k))
        .environment(\.textScale, k)
    }

    @ViewBuilder
    func content(now: Int64) -> some View {
        let value = top.value
        let account = value.account
        VStack(spacing: 0) {
            Header(
                login: account?.login ?? "", color: account?.accountColor ?? .none,
                updated: value.dbUnreadable ? nil : RelativeTime.updated(account?.updatedAt, now: now),
                usage: value.usage, keepOnTop: value.keepOnTop, toggleKeepOnTop: { [model] in model.toggleKeepOnTop() },
                surface: surface, refreshing: value.refreshing, actions: actions, refresh: { [app, model] in app.refreshIfIdle(model.accountId) },
                markAllRead: state.markAllRead, markAll: { [list] in list.perform(.markAllRead) }
            )
            .background {
                ZStack {
                    // The window moves by its whole header (DESIGN.md,
                    // "Open in window"), not only by the thin title strip.
                    if surface == .window { WindowDragArea() }
                    SurfaceAnchor(content: CardContext.of(list, avatars: avatars).content, part: .header)
                }
            }
            switch SurfaceRules.content(account: account, dbUnreadable: value.dbUnreadable) {
            case .unreadable:
                CenteredMessage(title: EmptyState.unreadable, button: "Reset") { app.reset() }
            case .noOwners:
                BannerView(lines: Warnings.banner(account?.warnings ?? [], now: now)) { app.bannerButton($0, account: model.accountId) }
                CenteredMessage(title: EmptyState.noOwnersTitle, detail: EmptyState.noOwnersDetail, button: "Settings") {
                    actions.openSettings(.owners(model.accountId))
                }
            case .list:
                // The bands come and go on their own: the surface's least
                // height leaves them out (`SurfaceRoot.onMinimumHeight`).
                VStack(spacing: 0) {
                    BannerView(lines: PerfMode.hidesBanners ? [] : Warnings.banner(account?.warnings ?? [], now: now)) {
                        app.bannerButton($0, account: model.accountId)
                    }
                    if let failure = value.failure {
                        FailureBand(text: failure)
                    }
                }
                .background(SurfaceAnchor(content: CardContext.of(list, avatars: avatars).content, part: .bands))
                TabRow(list: list, state: state.tabs)
                SearchRow(list: list, state: state.search)
                FilterRowSlot(list: list, state: state.filterRow, content: CardContext.of(list, avatars: avatars).content) { [actions, model] in
                    actions.openSettings(.groupOrder(model.accountId))
                }
                DismissedHeadingSlot(list: list, state: state.dismissed, keepDays: value.keepDays)
                ListSlot(content: CardContext.of(list, avatars: avatars).content, now: now)
                KeyHintsSlot(chrome: list.chrome)
                    .background(SurfaceAnchor(content: CardContext.of(list, avatars: avatars).content, part: .hints))
            }
        }
    }

    /// The root of the surface: this view, the list (ListTable.swift) and
    /// the confirmation sheets over both.
    static func root(
        app: AppModel, model: AccountViewModel, list: SurfaceListModel, avatars: AvatarStore, actions: SurfaceActions, surface: Surface
    ) -> SurfaceRoot {
        let state = SurfaceState(app: app, model: model, list: list)
        return SurfaceRoot(
            content: PopoverView(app: app, model: model, list: list, avatars: avatars, actions: actions, surface: surface, state: state),
            overlay: SheetOverlay(top: state.top, confirming: state.confirming, list: list),
            list: CardContext.of(list, avatars: avatars).content
        )
    }
}

/// The Dismiss and Remove confirmations, over the list too, with the
/// surface's text size.
struct SheetOverlay: View {
    @ObservedObject var top: Derived<SurfaceTop>
    @ObservedObject var confirming: Derived<SurfaceSheet?>
    var list: SurfaceListModel

    /// Standard controls (switches, checkboxes, segmented controls) take
    /// the accent color where they accept a tint (DESIGN.md, "Colors").
    var body: some View {
        main.tint(Palette.control.color)
    }

    private var main: some View {
        let k = top.value.k
        return Group {
            switch confirming.value {
            case .dismiss(let asked)?:
                DismissConfirmSheet(asked: asked, keepDays: top.value.keepDays, list: list) { list.answerDismiss($0) }
            case .remove(let asked)?:
                RemoveConfirmSheet(asked: asked) { list.answerRemove($0) }
            case nil:
                EmptyView()
            }
        }
        .foregroundColor(Palette.text.color)
        .font(.system(size: 13 * k))
        .environment(\.textScale, k)
    }
}

/// The confirmation of a card's × and of `Dismiss all` (DESIGN.md,
/// "Confirming ×", "`Dismiss all`"; Main.html, Sheets.html); only the title
/// and the text differ. ⏎ and Esc are read by the surface's keys
/// (`KeyRules`), so the buttons never take the keyboard focus.
struct DismissConfirmSheet: View {
    var asked: DismissConfirmation
    var keepDays: Int64
    @ObservedObject var list: SurfaceListModel
    var answer: (Bool) -> Void
    @Environment(\.textScale) var k

    var body: some View {
        ZStack(alignment: .top) {
            Color.black.opacity(0.12)
                .contentShape(Rectangle())
                .onTapGesture {}
            VStack(alignment: .leading, spacing: 10) {
                Text(asked.title).font(.system(size: 13 * k, weight: .semibold))
                Text(asked.text(keepDays: keepDays))
                    .font(.system(size: 12 * k))
                    .foregroundColor(Palette.secondary.color)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    CheckBox(title: DismissedText.confirmSkip, on: list.skipsNextConfirmations) {
                        list.skipsNextConfirmations.toggle()
                        return list.skipsNextConfirmations
                    }
                    Spacer()
                    SettingsButton(title: "Cancel") { answer(false) }
                    SettingsButton(title: "Dismiss", primary: true) { answer(true) }
                }
            }
            .padding(EdgeInsets(top: 14, leading: 16, bottom: 14, trailing: 16))
            .background(
                RoundedRectangle(cornerRadius: 10)
                    .fill(Palette.settingsBackground.color)
                    .shadow(color: .black.opacity(0.22), radius: 15, y: 12)
            )
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Palette.border.color, lineWidth: 1))
            .padding(EdgeInsets(top: 118, leading: 20, bottom: 20, trailing: 20))
        }
    }
}

/// The confirmation of Remove from Dismissed (DESIGN.md, "Dismissed
/// list", "Remove from Dismissed"; Sheets.html): the form of the × confirmation without
/// `Don't ask again`; `Remove` is the default button, filled in system red
/// with white text.
struct RemoveConfirmSheet: View {
    var asked: RemoveConfirmation
    var answer: (Bool) -> Void
    @Environment(\.textScale) var k

    var body: some View {
        ZStack(alignment: .top) {
            Color.black.opacity(0.12)
                .contentShape(Rectangle())
                .onTapGesture {}
            VStack(alignment: .leading, spacing: 10) {
                Text(asked.title).font(.system(size: 13 * k, weight: .semibold))
                Text(asked.text)
                    .font(.system(size: 12 * k))
                    .foregroundColor(Palette.secondary.color)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    Spacer()
                    SettingsButton(title: "Cancel") { answer(false) }
                    SettingsButton(title: "Remove", primary: true, destructive: true) { answer(true) }
                }
            }
            .padding(EdgeInsets(top: 14, leading: 16, bottom: 14, trailing: 16))
            .background(
                RoundedRectangle(cornerRadius: 10)
                    .fill(Palette.settingsBackground.color)
                    .shadow(color: .black.opacity(0.22), radius: 15, y: 12)
            )
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Palette.border.color, lineWidth: 1))
            .padding(EdgeInsets(top: 118, leading: 20, bottom: 20, trailing: 20))
        }
    }
}

// MARK: - Header

/// Behind the window's header: a press on its empty parts and its texts
/// (not on its buttons, which are in front) moves the window, as the title
/// bar does (`performWindowDragWithEvent:`, NSWindow.h, macOS 10.11: "Starts
/// a window drag based on the specified mouse-down event").
final class WindowDragView: NSView {
    override var mouseDownCanMoveWindow: Bool { true }

    /// The press that brings the window forward moves it too: while
    /// another app or window has the focus, the first press reaches the
    /// view (NSView.h, `acceptsFirstMouse:`; the hosting view, which took
    /// the title strip before, does not take a first press, so a window
    /// out of focus did not move from there: the same in 0.4.0).
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        frame.contains(point) ? self : nil
    }

    override func mouseDown(with event: NSEvent) {
        window?.performDrag(with: event)
    }
}

struct WindowDragArea: NSViewRepresentable {
    func makeNSView(context: Context) -> WindowDragView { WindowDragView() }

    func updateNSView(_ view: WindowDragView, context: Context) {}
}

/// The account color's mark (DESIGN.md, "Account color"; Main.html
/// `.adot`): a rounded square, 10 points with a 2.5-point radius at text
/// size 12. A square, because circles mark unread rows, avatars and the
/// window's buttons.
struct AccountMark: View {
    var color: AccountColor
    var size: CGFloat = AccountMark.size

    static let size: CGFloat = 10
    static let radius: CGFloat = 2.5

    var body: some View {
        RoundedRectangle(cornerRadius: Self.radius * size / Self.size, style: .continuous)
            .fill(color.dotColor)
            .frame(width: size, height: size)
    }
}

/// Part 1 of the popover's header (DESIGN.md, "Screens"; Main.html
/// `.pbar`): the account's mark and name, centered, alone in a band of the
/// section bands' color with a separator under it, looking like the
/// window's title bar, which is this band in the window. A name too long is
/// cut with `…`; without a color the name alone is centered.
struct AccountBand: View {
    var login: String
    var color: AccountColor

    /// The window's title bar: its height, its title font and the mark and
    /// spacing of its title (`WindowTitle`). None of them follows the text
    /// size, as the window's title bar does not (DESIGN.md, "Constants").
    static var height: CGFloat { WindowTitle.barHeight }
    static var font: NSFont { WindowTitle.font }
    static let gap: CGFloat = WindowTitle.gap
    static let side: CGFloat = 16

    var body: some View {
        HStack(spacing: Self.gap) {
            if color.showsDot { AccountMark(color: color, size: AccountMark.size) }
            Text(login)
                .font(Font(Self.font))
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .padding(.horizontal, Self.side)
        .frame(maxWidth: .infinity)
        .frame(height: Self.height)
        .background(Palette.band.color)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Palette.border.color).frame(height: 1)
        }
        .accessibilityElement(children: .combine)
    }
}

struct Header: View {
    /// The Refresh button's tooltip: it names ⌘R (DESIGN.md, "Keyboard").
    static let refreshHelp = "Refresh (\u{2318}R)"
    /// Around part 2, the row (Main.html `.phead`).
    static let rowInsets = EdgeInsets(top: 8, leading: 16, bottom: 0, trailing: 10)

    var login: String
    var color: AccountColor
    var updated: String?
    var usage: ApiUsage
    var keepOnTop: Bool
    var toggleKeepOnTop: () -> Void
    var surface: Surface
    var refreshing: Bool
    var actions: SurfaceActions
    var refresh: () -> Void
    /// Mark tab as read: whether it can be pressed now, and its action.
    var markAllRead: Derived<Bool>?
    var markAll: () -> Void = {}
    @Environment(\.textScale) var k

    /// DESIGN.md, "Screens": two parts, the band with the account's name
    /// and the row below it. The window's title bar is its band, so the
    /// window shows the row only.
    var body: some View {
        VStack(spacing: 0) {
            if surface == .popover { AccountBand(login: login, color: color) }
            row.padding(Self.rowInsets)
        }
    }

    /// Part 2: `Updated …` and the API usage at the left, the buttons at
    /// the right. The buttons never shrink: short of room, the API usage
    /// goes whole first, then `Updated …` is cut with `…` at its end
    /// (DESIGN.md, "Screens"; `HeaderRowFit`).
    private var row: some View {
        let slots = Self.buttons(surface: surface, canOpenWindow: actions.openWindow != nil)
        return GeometryReader { geometry in
            let fit = HeaderRowFit.fit(
                width: geometry.size.width, k: k, buttons: slots.count,
                updated: updated.map { Ink.width($0, Ink.font(11 * k)) } ?? 0,
                usage: updated.map { Ink.width($0 + " · ", Ink.font(11 * k)) + UsageView.width(usage, k: k) } ?? 0
            )
            HStack(spacing: Self.buttonGap) {
                Group {
                    if let updated {
                        if fit.showsUsage {
                            // "Updated 1m ago · API [25%]" (DESIGN.md,
                            // "Rate limits").
                            HStack(spacing: 0) {
                                Text(updated + " · ").foregroundColor(Palette.secondary.color)
                                UsageView(usage: usage)
                            }
                            .fixedSize()
                        } else {
                            Text(updated)
                                .foregroundColor(Palette.secondary.color)
                                .truncationMode(.tail)
                                .frame(maxWidth: fit.updatedWidth, alignment: .leading)
                        }
                    }
                }
                .font(.system(size: 11 * k))
                .lineLimit(1)
                // A press on the texts goes to what is behind them: in the
                // window, the drag area that moves it.
                .allowsHitTesting(false)
                Spacer(minLength: 0)
                ForEach(slots, id: \.self) { button in
                    Group {
                        switch button {
                        case .markRead:
                            if let markAllRead { MarkAllReadButton(state: markAllRead, scale: k, action: markAll) }
                        case .refresh:
                            RefreshButton(refreshing: refreshing, scale: k, action: refresh)
                        case .pin:
                            PinButton(on: keepOnTop, scale: k, toggle: toggleKeepOnTop)
                        case .openWindow:
                            HeaderButton(icon: BoardIcons.window, size: 15, label: "Open in window", scale: k) { actions.openWindow?() }
                        case .openPopover:
                            HeaderButton(icon: BoardIcons.openInPopover, size: 15, label: "Open in popover", scale: k) { actions.openPopover?() }
                        case .settings:
                            HeaderButton(icon: BoardIcons.settings, size: 16, label: "Settings", scale: k) { actions.openSettings(.general) }
                        case .more:
                            MenuIconButton(icon: BoardIcons.chevron, label: "More", items: actions.menuItems, scale: k)
                        }
                    }
                    .fixedSize()
                }
            }
        }
        .frame(height: HeaderButton.side * k)
    }

    /// Between the buttons: the same at every text size.
    static let buttonGap: CGFloat = 6

    enum Slot: Hashable { case markRead, refresh, openWindow, openPopover, pin, settings, more }

    /// DESIGN.md, "Screens", "Open in window": the popover has Mark tab as
    /// read, Refresh, Open in window, Settings, ⌄; the window has Mark tab
    /// as read, Refresh, Open in popover, the pin, Settings, ⌄.
    static func buttons(surface: Surface, canOpenWindow: Bool) -> [Slot] {
        switch surface {
        case .popover:
            return [.markRead, .refresh] + (canOpenWindow ? [.openWindow] : []) + [.settings, .more]
        case .window:
            return [.markRead, .refresh, .openPopover, .pin, .settings, .more]
        }
    }
}

/// Header row 2 at a width (DESIGN.md, "Screens", "Constants"): the
/// buttons, each 24 × 24 points times k, 6 points apart, at the right end;
/// left of them `Updated …` with the API usage when the whole of it fits,
/// else `Updated …` alone, cut to the room left. The bar is never cut.
enum HeaderRowFit {
    struct Fit: Equatable {
        var showsUsage: Bool
        /// The room `Updated …` is shown in (alone, or with the usage).
        var updatedWidth: CGFloat
        /// The buttons, left to right, in the row's coordinates.
        var buttons: [CGRect]
    }

    /// `width`: the row inside its insets. `updated`: the width of
    /// `Updated …`; `usage`: of `Updated … · ` and the usage together.
    static func fit(width: CGFloat, k: CGFloat, buttons count: Int, updated: CGFloat, usage: CGFloat) -> Fit {
        let side = HeaderButton.side * k
        let gap = Header.buttonGap
        let buttonsWidth = CGFloat(count) * side + CGFloat(max(0, count - 1)) * gap
        var x = width - buttonsWidth
        var rects: [CGRect] = []
        for _ in 0..<count {
            rects.append(CGRect(x: x, y: 0, width: side, height: side))
            x += side + gap
        }
        // The left part, the spacer and the buttons are 6 points apart.
        let room = max(0, width - buttonsWidth - 2 * gap)
        // 2 points to spare: SwiftUI's text may come a fraction wider than
        // the measured one, and the usage is never cut.
        let shows = usage.rounded(.up) + 2 <= room
        return Fit(showsUsage: shows, updatedWidth: shows ? usage : min(updated.rounded(.up), room), buttons: rects)
    }
}

/// `API` and one bar with the percentage inside, like a battery (Main.html
/// `.api` and `.batt`): the higher usage rate of GraphQL and REST. No
/// numbers and no tooltip; `API –` before any value (DESIGN.md, "Rate
/// limits").
struct UsageView: View {
    var usage: ApiUsage
    @Environment(\.textScale) var k

    /// The width it takes at the ratio k: `API` (semibold while warning),
    /// then the 40-point bar 5 points after it, or ` –` without a value.
    static func width(_ usage: ApiUsage, k: CGFloat) -> CGFloat {
        let api = Ink.width("API", Ink.font(11 * k, usage.warn ? .semibold : .regular))
        guard usage.fraction != nil, usage.percent != nil else { return api + Ink.width(" \u{2013}", Ink.font(11 * k)) }
        return api + 5 + 40 * k
    }

    var body: some View {
        HStack(spacing: 0) {
            Text("API")
                .fontWeight(usage.warn ? .semibold : .regular)
                .foregroundColor(usage.warn ? Palette.caution.color : Palette.secondary.color)
            if let fraction = usage.fraction, let percent = usage.percent {
                ZStack(alignment: .leading) {
                    Rectangle().fill(Palette.quaternary.color)
                    Rectangle()
                        .fill(usage.warn ? Palette.usageWarnFill.color : Palette.tertiary.color)
                        .frame(width: 40 * k * CGFloat(fraction))
                    Text(percent)
                        .font(.system(size: 9 * k, weight: .bold))
                        .foregroundColor(usage.warn ? Palette.usageWarnText.color : Palette.text.color)
                        .frame(width: 40 * k)
                }
                .frame(width: 40 * k, height: 12 * k)
                .clipShape(RoundedRectangle(cornerRadius: 3))
                .padding(.leading, 5)
            } else {
                Text(" \u{2013}").foregroundColor(Palette.secondary.color)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(usage.text)
    }
}

/// Refresh (DESIGN.md, "Screens"; Main.html `.iconbtn.busy`): while it
/// runs, the icon itself turns clockwise, one turn per second at an even
/// speed, the button takes no press and shows at 40% opacity, with the
/// tooltip and name `Refreshing…`. With Reduce Motion on it does not turn.
/// When it ends, the icon is upright again at full opacity.
///
/// The button stays enabled for SwiftUI and ignores presses itself, so the
/// pointer still reaches it and the tooltip shows; the turn is worked out
/// from the time inside the button only, so it draws nothing else.
struct RefreshButton: View {
    static let helpWhileRefreshing = "Refreshing\u{2026}"
    static let opacityWhileRefreshing = 0.4
    /// Seconds per turn.
    static let period: Double = 1

    var refreshing: Bool
    var scale: CGFloat
    var action: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// The icon's angle in degrees, clockwise, `elapsed` seconds into a
    /// refresh: 0 when it is not running or motion is reduced.
    static func angle(elapsed: Double, refreshing: Bool, reduceMotion: Bool) -> Double {
        guard refreshing, !reduceMotion else { return 0 }
        let turns = elapsed / period
        return (turns - turns.rounded(.down)) * 360
    }

    /// A press: the action, only while Refresh is not running.
    static func press(refreshing: Bool, action: () -> Void) {
        if !refreshing { action() }
    }

    var body: some View {
        Button {
            Self.press(refreshing: refreshing, action: action)
        } label: {
            RefreshIcon(refreshing: refreshing, turning: refreshing && !reduceMotion, scale: scale)
                .frame(width: HeaderButton.side * scale, height: HeaderButton.side * scale)
                .contentShape(Rectangle())
        }
        .buttonStyle(HoverButtonStyle(active: !refreshing))
        .opacity(refreshing ? Self.opacityWhileRefreshing : 1)
        .quickHelp(refreshing ? Self.helpWhileRefreshing : Header.refreshHelp)
        // Assistive apps read a button that is disabled while it runs.
        .accessibilityRepresentation {
            Button(refreshing ? Self.helpWhileRefreshing : "Refresh", action: action)
                .disabled(refreshing)
        }
    }
}

/// The Refresh icon, turning while `turning`.
private struct RefreshIcon: View {
    var refreshing: Bool
    var turning: Bool
    var scale: CGFloat
    @State private var start = Date()

    var body: some View {
        TimelineView(.animation(paused: !turning)) { context in
            IconView(icon: BoardIcons.refresh, size: 16 * scale, color: Palette.secondary.color)
                .rotationEffect(.degrees(RefreshButton.angle(
                    elapsed: context.date.timeIntervalSince(start), refreshing: refreshing, reduceMotion: !turning
                )))
        }
        .onChange(of: turning) { _, now in
            if now { start = Date() }
        }
    }
}

/// Mark tab as read (DESIGN.md, "Screens", "Mark tab as read button";
/// Main.html `.iconbtn.mread`): two offset checks, left of Refresh, as ⇧R.
/// While no row in ⇧R's range is unread, and while the Dismissed list
/// shows, it takes no press and shows at 40% opacity, as Refresh does while
/// it runs; the tooltip stays. Never a keyboard focus stop.
struct MarkAllReadButton: View {
    static let help = "Mark tab as read (\u{21E7}R)"
    static let disabledOpacity = RefreshButton.opacityWhileRefreshing

    @ObservedObject var state: Derived<Bool>
    var scale: CGFloat
    var action: () -> Void

    var body: some View {
        let enabled = state.value
        Button {
            if enabled { action() }
        } label: {
            IconView(icon: BoardIcons.markAllRead, size: 16 * scale, color: Palette.secondary.color)
                .frame(width: HeaderButton.side * scale, height: HeaderButton.side * scale)
                .contentShape(Rectangle())
        }
        .buttonStyle(HoverButtonStyle(active: enabled))
        .focusable(false)
        .opacity(enabled ? 1 : Self.disabledOpacity)
        .quickHelp(Self.help)
        .accessibilityRepresentation {
            Button(Self.help, action: action).disabled(!enabled)
        }
    }
}

/// Keep on top (Main.html `.pin`): on, the on ground and the pin filled in
/// the on glyph's color (`Palette.onFill(key:)`, `onGlyph(key:)`); off, no
/// ground and the pin outlined in the secondary label color (DESIGN.md,
/// "Colors", "On and selected buttons").
struct PinButton: View {
    @Environment(\.controlActiveState) private var activeState
    var on: Bool
    var scale: CGFloat = 1
    var toggle: () -> Void

    var body: some View {
        Button(action: toggle) {
            Group {
                if on {
                    IconShape(icon: BoardIcons.pin).fill(Palette.onGlyph(key: activeState == .key).color)
                } else {
                    IconView(icon: BoardIcons.pin, size: 14 * scale, color: Palette.secondary.color)
                }
            }
            .frame(width: 14 * scale, height: 14 * scale)
            .frame(width: HeaderButton.side * scale, height: HeaderButton.side * scale)
            .contentShape(Rectangle())
        }
        // The hover fill of the other header buttons (Main.html `.pin.hov`).
        .buttonStyle(HoverButtonStyle(on: on))
        .quickHelp("Keep on top")
        .accessibilityLabel("Keep on top")
        .accessibilityValue(on ? "On" : "Off")
    }
}

/// The yellow banner: one line per warning, each with its button
/// (DESIGN.md, "Showing warnings").
struct BannerView: View {
    var lines: [BannerLine]
    var press: (BannerButton) -> Void
    @Environment(\.textScale) var k

    var body: some View {
        if !lines.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                    HStack(alignment: .center, spacing: 8) {
                        IconView(icon: BoardIcons.warning, size: 14 * k, color: Palette.text.color)
                        Text(line.text).fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        if let button = line.button {
                            SettingsButton(title: button.title) { press(button) }
                        }
                    }
                }
            }
            .font(.system(size: 12 * k))
            .foregroundColor(Palette.text.color)
            .padding(EdgeInsets(top: 7, leading: 10, bottom: 7, trailing: 10))
            .background(RoundedRectangle(cornerRadius: 8).fill(Palette.warningBand.color))
            .padding(EdgeInsets(top: 8, leading: 12, bottom: 0, trailing: 12))
        }
    }
}

/// `Couldn't dismiss: daemon not running` (Main.html `.fail`): set apart
/// from the yellow warning band, below it.
struct FailureBand: View {
    var text: String
    @Environment(\.textScale) var k

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            IconView(icon: BoardIcons.failure, size: 14 * k, color: Palette.text.color)
            Text(text).fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(.system(size: 12 * k))
        .foregroundColor(Palette.text.color)
        .padding(EdgeInsets(top: 7, leading: 10, bottom: 7, trailing: 10))
        .background(RoundedRectangle(cornerRadius: 8).fill(Palette.failureBand.color))
        .padding(EdgeInsets(top: 8, leading: 12, bottom: 0, trailing: 12))
        .accessibilityElement(children: .combine)
    }
}

struct CenteredMessage: View {
    var title: String
    var detail: String?
    var button: String
    var action: () -> Void
    @Environment(\.textScale) var k

    var body: some View {
        VStack(spacing: 10) {
            Spacer()
            Text(title).font(.system(size: 13 * k, weight: .semibold))
            if let detail {
                Text(detail).font(.system(size: 12 * k)).foregroundColor(Palette.secondary.color)
            }
            SettingsButton(title: button, action: action)
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }
}

// MARK: - Tabs and the search row

/// All | Review | Mine with their unread counts, and at the right end the
/// display mode switch (`Detailed` and `Compact`, icons, their names in the
/// tooltips) and the Dismissed button (Main.html `.ptabs`; DESIGN.md,
/// "Screens", "Compact").
struct TabRow: View {
    var list: SurfaceListModel
    @ObservedObject var state: Derived<TabRowState>
    @Environment(\.textScale) var k
    @Environment(\.controlActiveState) private var activeState

    /// The tab names' line: the display mode switch, the Dismissed icon
    /// and its count are centered on it at every text size (DESIGN.md,
    /// "Screens").
    static let line = VerticalAlignment(TabLine.self)

    enum TabLine: AlignmentID {
        static func defaultValue(in context: ViewDimensions) -> CGFloat { context[VerticalAlignment.center] }
    }

    var body: some View {
        HStack(alignment: Self.line, spacing: 2) {
            ForEach(ListTab.allCases, id: \.self) { tab in
                tabButton(tab)
            }
            Spacer(minLength: 0)
            compactButton
            dismissedButton
                .padding(.leading, 6 * k - 2)
        }
        .padding(EdgeInsets(top: 8, leading: 12, bottom: 0, trailing: 12))
        .background(alignment: .topLeading) { widthProbe }
        .overlay(alignment: .bottom) { Rectangle().fill(Palette.border.color).frame(height: 1) }
    }

    /// The row's width without wrapping, unseen: every name as if selected
    /// (bold), so choosing a tab does not change it, and the right end's
    /// controls. A window is never narrower (DESIGN.md, "Open in window",
    /// "Minimum width").
    var widthProbe: some View {
        HStack(alignment: Self.line, spacing: 2) {
            ForEach(ListTab.allCases, id: \.self) { tab in
                tabLabel(tab, on: true, count: state.value.counts[tab] ?? 0)
            }
            // Zero wide here, but spaced like the row's own spacer.
            Spacer(minLength: 0)
            // The switch's size only: no second live control (an NSView
            // with its own tracking and accessibility) under the row.
            Color.clear.frame(width: ModeSwitchLayout(k: k).size.width, height: ModeSwitchLayout(k: k).size.height)
            dismissedLabel(open: false, count: state.value.dismissedCount)
                .padding(.leading, 6 * k - 2)
        }
        .padding(.horizontal, 12)
        .fixedSize()
        .hidden()
        .accessibilityHidden(true)
        .background(GeometryReader { geometry in
            Color.clear.preference(key: TabRowWidthKey.self, value: geometry.size.width)
        })
        .onPreferenceChange(TabRowWidthKey.self) { [list] width in
            MainActor.assumeIsolated { list.onTabRowWidth?(width) }
        }
    }

    struct TabRowWidthKey: PreferenceKey {
        static let defaultValue: CGFloat = 0
        static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
    }

    func tabButton(_ tab: ListTab) -> some View {
        // No tab is underlined while the Dismissed list shows.
        let value = state.value
        let on = tab == value.tab && !value.showingDismissed
        let count = value.counts[tab] ?? 0
        return Button { list.openTab(tab) } label: {
            tabLabel(tab, on: on, count: count)
                .overlay(alignment: .bottom) {
                    Rectangle().fill(on ? Palette.tabLine(key: activeState == .key).color : .clear).frame(height: 2)
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(count > 0 ? "\(tab.title), \(count) unread" : tab.title)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    /// A tab's name and count: never wrapped nor shrunk (DESIGN.md,
    /// "Screens").
    func tabLabel(_ tab: ListTab, on: Bool, count: Int) -> some View {
        HStack(spacing: 5 * k) {
            Text(tab.title)
                .font(.system(size: 12 * k, weight: on ? .semibold : .regular))
                .foregroundColor(on ? Palette.text.color : Palette.secondary.color)
                .alignmentGuide(Self.line) { $0[VerticalAlignment.center] }
            if count > 0 {
                Text("\(count)")
                    .font(.system(size: 10 * k, weight: .bold))
                    .foregroundColor(Palette.control.color)
            }
        }
        .fixedSize()
        // 8·k below the names sets the row's bottom line: the display
        // mode switch, centered on the names, keeps 3.5 points of room
        // above the line at text size 12 (DESIGN.md, "Constants").
        .padding(EdgeInsets(top: 4 * k, leading: 10, bottom: 8 * k, trailing: 10))
    }

    /// Detailed and Compact (DESIGN.md, "Compact"): the display mode as a
    /// two-segment switch (FilterViews.swift, `DisplayModeSwitch`).
    var compactButton: some View {
        DisplayModeSwitch(mode: state.value.compact ? .compact : .detailed) { [list] mode in
            if (mode == .compact) != list.compact { list.toggleCompact() }
        }
    }

    /// The board's `.dbtn` (22 points high, 6 of room at the sides, 4
    /// between the icon and the count), scaled with the text; never wrapped.
    func dismissedLabel(open: Bool, count: Int, color: Color = Palette.secondary.color) -> some View {
        HStack(spacing: 4 * k) {
            IconView(icon: BoardIcons.dismissedBox, size: 14 * k, color: color)
            if count > 0 {
                Text("\(count)").font(.system(size: 11 * k)).foregroundColor(color)
            }
        }
        .fixedSize()
        .padding(.horizontal, 6 * k)
        .frame(height: 22 * k)
    }

    var dismissedButton: some View {
        let open = state.value.showingDismissed
        let count = state.value.dismissedCount
        // Open: the on ground and glyph (`Palette.onFill(key:)`,
        // `onGlyph(key:)`); closed, the secondary label color (DESIGN.md,
        // "Colors", "On and selected buttons").
        let color = open ? Palette.onGlyph(key: activeState == .key).color : Palette.secondary.color
        return Button { open ? list.closeDismissedList() : list.openDismissedList() } label: {
            dismissedLabel(open: open, count: count, color: color)
                .background(RoundedRectangle(cornerRadius: 6 * k).fill(open ? Palette.onFill(key: activeState == .key).color : .clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .quickHelp("Dismissed")
        .accessibilityLabel(count > 0 ? "Dismissed, \(count)" : "Dismissed")
    }
}

/// The search row: the search field alone, the whole width of the row, the
/// same in every tab and in the Dismissed list (DESIGN.md, "Screens").
struct SearchRow: View {
    var list: SurfaceListModel
    @ObservedObject var state: Derived<SearchRowState>
    @FocusState private var focused: Bool

    var body: some View {
        SearchRowContent(search: Binding(get: { list.search }, set: { list.setSearch($0) }), focused: $focused) { [list] in
            list.clearSearch()
        }
        .onChange(of: state.value.focused) { _, value in if focused != value { focused = value } }
        .onChange(of: focused) { _, value in if list.searchFocused != value { list.searchFocused = value } }
    }
}

/// The search field of the search row.
struct SearchRowContent: View {
    var search: Binding<String>
    var focused: FocusState<Bool>.Binding
    /// The clear button pressed (nil: the field clears its own text).
    var clear: (() -> Void)? = nil
    @Environment(\.textScale) var k

    var body: some View {
        HStack(spacing: 6) {
            IconView(icon: BoardIcons.search, size: 13 * k, color: Palette.secondary.color)
            TextField("Search", text: search)
                .textFieldStyle(.plain)
                .font(.system(size: 12 * k))
                .focused(focused)
                .accessibilityLabel("Search")
            // At the right end inside the field, only while there is text
            // (no room kept when empty); the text stops before it.
            if !search.wrappedValue.isEmpty {
                SearchClearButton(size: 12 * k) {
                    if let clear {
                        clear()
                    } else {
                        search.wrappedValue = ""
                    }
                    focused.wrappedValue = true
                }
            }
        }
        .padding(.horizontal, 8)
        .frame(height: 24 * k)
        .background(RoundedRectangle(cornerRadius: 6).fill(Palette.surface.color))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Palette.border.color, lineWidth: 1))
        .frame(minWidth: 0, maxWidth: .infinity)
        .padding(EdgeInsets(top: 8, leading: 12, bottom: 8, trailing: 12))
    }
}

/// The search field's clear button (DESIGN.md, "Search field"): a filled
/// circle with a ×, the field's placeholder gray. Never a keyboard focus
/// stop (mouse only, like the popover's other controls); the tooltip
/// `Clear` (QuickTip); assistive apps read "Clear search".
struct SearchClearButton: View {
    var size: CGFloat
    var press: () -> Void

    var body: some View {
        Button(action: press) {
            ZStack {
                Circle().fill(Palette.placeholder.color)
                IconView(icon: BoardIcons.clearSearch, size: size, color: Palette.surface.color)
            }
            .frame(width: size, height: size)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .quickHelp(FilterText.clearSearch)
        .accessibilityLabel(FilterText.clearSearchLabel)
    }
}

/// `← Dismissed`, the PR count and the note (Main.html `.dhead`).
struct DismissedHeading: View {
    var list: SurfaceListModel
    var count: Int
    var keepDays: Int64
    @Environment(\.textScale) var k

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Button { list.closeDismissedList() } label: {
                    Text("\u{2190}").font(.system(size: 13 * k)).foregroundColor(Palette.text.color)
                        .padding(.horizontal, 4)
                        .contentShape(Rectangle())
                }
                .buttonStyle(HoverButtonStyle())
                .accessibilityLabel("Back")
                Text("Dismissed").font(.system(size: 12 * k, weight: .semibold))
                Text(count == 1 ? "1 PR" : "\(count) PRs")
                    .font(.system(size: 11 * k)).foregroundColor(Palette.secondary.color)
                Spacer(minLength: 0)
            }
            .padding(EdgeInsets(top: 2, leading: 12, bottom: 4, trailing: 14))
            Text(DismissedText.note(keepDays: keepDays))
                .font(.system(size: 11 * k))
                .foregroundColor(Palette.secondary.color)
                .padding(EdgeInsets(top: 2, leading: 16, bottom: 8, trailing: 16))
        }
    }
}

/// The parts below observe the surface themselves.
struct DismissedHeadingSlot: View {
    var list: SurfaceListModel
    @ObservedObject var state: Derived<DismissedHeadingState>
    var keepDays: Int64

    var body: some View {
        if state.value.showing {
            DismissedHeading(list: list, count: state.value.count, keepDays: keepDays)
        }
    }
}

struct KeyHintsSlot: View {
    @ObservedObject var chrome: SurfaceChrome

    var body: some View {
        KeyHints(hints: chrome.hints)
    }
}

/// The hint line: wraps when it does not fit, and keeps the height of the
/// hint list that wraps to the most lines at this width and text size
/// (`PopoverLogic.reservedHintSets`), so its height does not change with
/// the selection; a shorter list sits at the top (DESIGN.md, "Keyboard").
struct KeyHints: View {
    var hints: [KeyHint]

    var body: some View {
        ZStack(alignment: .topLeading) {
            ReservedKeyHints()
            HintFlow(hints: hints)
        }
        .font(.system(size: 11 * k))
        .foregroundColor(Palette.secondary.color)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(EdgeInsets(top: 6, leading: 14, bottom: 8, trailing: 12))
        .overlay(alignment: .top) { Rectangle().fill(Palette.border.color).frame(height: 1) }
    }

    @Environment(\.textScale) var k
}

/// The longest hint lists, laid out unseen: only their height counts. Its
/// one input is the text size, so a selection change does not redo it.
struct ReservedKeyHints: View {
    var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(Array(PopoverLogic.reservedHintSets.enumerated()), id: \.offset) { _, hints in
                HintFlow(hints: hints)
            }
        }
        .hidden()
        .accessibilityHidden(true)
    }
}

struct HintFlow: View {
    var hints: [KeyHint]
    @Environment(\.textScale) var k

    var body: some View {
        FlowLayout(spacing: 9, lineSpacing: 2) {
            ForEach(Array(hints.enumerated()), id: \.offset) { _, hint in
                HStack(spacing: 3) {
                    Text(hint.key)
                        .font(.system(size: 11 * k, design: .monospaced))
                        .foregroundColor(Palette.text.color)
                        .padding(.horizontal, 4)
                        .background(RoundedRectangle(cornerRadius: 3).fill(Palette.fill.color))
                    Text(hint.text)
                }
                .fixedSize()
            }
        }
    }
}

/// Lays its views out in rows, wrapping to the next row when the width runs
/// out (the SwiftUI `Layout` protocol, macOS 13 and later).
struct FlowLayout: Layout {
    var spacing: CGFloat
    var lineSpacing: CGFloat

    func rows(_ width: CGFloat, _ subviews: Subviews) -> [[(Int, CGSize)]] {
        var rows: [[(Int, CGSize)]] = [[]]
        var x: CGFloat = 0
        for (index, subview) in subviews.enumerated() {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0 && x + size.width > width {
                rows.append([])
                x = 0
            }
            rows[rows.count - 1].append((index, size))
            x += size.width + spacing
        }
        return rows
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .greatestFiniteMagnitude
        let rows = rows(width, subviews)
        let height = rows.map { $0.map(\.1.height).max() ?? 0 }.reduce(0, +) + lineSpacing * CGFloat(max(0, rows.count - 1))
        let used = rows.map { row in row.map(\.1.width).reduce(0, +) + spacing * CGFloat(max(0, row.count - 1)) }.max() ?? 0
        return CGSize(width: proposal.width ?? used, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in rows(bounds.width, subviews) {
            var x = bounds.minX
            let height = row.map(\.1.height).max() ?? 0
            for (index, size) in row {
                subviews[index].place(at: CGPoint(x: x, y: y + (height - size.height) / 2), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += height + lineSpacing
        }
    }
}

// MARK: - No accounts

/// The popover of the app's icon while there is no account
/// (MenuBarIcon.html), or the unreadable state.
struct NoAccountsView: View {
    static let height: CGFloat = 200
    @ObservedObject var app: AppModel
    var actions: SurfaceActions

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Spacer()
                MenuIconButton(icon: BoardIcons.chevron, label: "More", items: actions.menuItems)
            }
            .padding(EdgeInsets(top: 12, leading: 16, bottom: 0, trailing: 10))
            switch SurfaceRules.noAccountsContent(dbUnreadable: app.dbUnreadable) {
            case .unreadable:
                CenteredMessage(title: EmptyState.unreadable, button: "Reset") { app.reset() }
            case .noAccounts:
                if let dialog = KeychainDialog.for(app.keychain) {
                    BannerView(lines: [BannerLine.keychain(dialog)]) { app.bannerButton($0, account: nil) }
                }
                CenteredMessage(title: EmptyState.noAccountsTitle, detail: EmptyState.noAccountsDetail, button: "Add account…") {
                    actions.openSettings(.addAccount)
                }
            }
        }
        .frame(maxWidth: .infinity, minHeight: Self.height, maxHeight: Self.height)
        .background(Palette.background.color)
        .foregroundColor(Palette.text.color)
    }
}
