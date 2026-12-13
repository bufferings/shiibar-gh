// What one surface (the popover or the window) of an account shows: its
// tab, whether the Dismissed list is open and its selection (the selected
// item and the selected cards) (DESIGN.md, "Open in window": the popover and
// the window keep these apart), and the cards `Unread only` keeps showing
// for a while (`UnreadLinger`). The expanded rows of the cards and of the row
// bodies, the cards opened or closed, the Filters and the search texts are
// the account's and shared. The data and the saved choices come from the shared
// `AccountViewModel`.

import Combine
import Foundation

/// A property that publishes its new value before it is set, as
/// `@Published` does, but does not tell the model's observers
/// (`objectWillChange`): the selection and a drag change often,
/// and only the views that show them follow them (the list's line views,
/// `SurfaceChrome`), not every view of the surface.
@propertyWrapper
public struct Quiet<Value> {
    private final class Box {
        var value: Value
        let willChange = PassthroughSubject<Value, Never>()

        init(_ value: Value) {
            self.value = value
        }
    }

    private let box: Box

    public init(wrappedValue: Value) {
        box = Box(wrappedValue)
    }

    /// Subscribers get the new value before it is stored, as with
    /// `@Published`: while they run, the property still reads the old one.
    public var wrappedValue: Value {
        get { box.value }
        nonmutating set {
            box.willChange.send(newValue)
            box.value = newValue
        }
    }

    /// The current value, then each new one.
    public var projectedValue: AnyPublisher<Value, Never> {
        box.willChange.prepend(box.value).eraseToAnyPublisher()
    }
}

/// What the surface shows around the list that follows the selection: the
/// key hints. Published only when a value changes.
@MainActor
public final class SurfaceChrome: ObservableObject {
    @Published public internal(set) var hints: [KeyHint] = []

    nonisolated init() {}
}

@MainActor
public final class SurfaceListModel: ObservableObject {
    public let surface: Surface
    public unowned let data: AccountViewModel
    /// The last tab, kept per surface (DESIGN.md, "Tabs").
    @Published public private(set) var tab: ListTab
    @Published public private(set) var showingDismissed = false
    /// Whether the search field has the keyboard.
    @Published public var searchFocused = false
    /// The tab row's width without wrapping, as laid out (the app's tab
    /// row): a window is never narrower (DESIGN.md, "Minimum width").
    public var onTabRowWidth: ((Double) -> Void)?
    @Quiet public private(set) var selection: SelectionItem? = nil { didSet { refreshChrome(); selectionMoved() } }
    /// Cards whose rows show past the newest three: the account's, kept
    /// (DESIGN.md, "Rows in a card"), mirrored here for the list.
    @Published public private(set) var expandedRows: Set<String>
    /// The selected cards of this surface (DESIGN.md, "Selection"): the
    /// card of the selected item, or several with ⌘-click, ⇧-click, ⇧↑↓ and
    /// ⌘A. Not kept.
    @Quiet public private(set) var selectedCards = CardSelection() { didSet { refreshChrome(); selectionMoved() } }
    /// What the Dismiss confirmation sheet asks about while it shows (a
    /// card's ×, or `Dismiss all`; DESIGN.md, "Confirming ×", "`Dismiss
    /// all`"): the list takes no input meanwhile.
    @Published public private(set) var confirmingDismiss: DismissConfirmation? = nil
    /// `Don't ask again` on that sheet; off each time the sheet opens.
    @Published public var skipsNextConfirmations = false
    /// What the Remove confirmation sheet asks about while it shows
    /// (DESIGN.md, "Dismissed list", "Remove from Dismissed"): the cards
    /// selected when it was asked for, with its title and text as they were
    /// then.
    @Published public private(set) var confirmingRemove: RemoveConfirmation? = nil

    /// A confirmation sheet shows: the list takes no input but its answer.
    public var confirming: Bool { confirmingDismiss != nil || confirmingRemove != nil }
    /// The card whose height changes because `more`, `less`, "+ N more" or
    /// `Show less` was pressed here: the list shows that change as an
    /// animation (DESIGN.md, "Row body"). Taken by the list once.
    private var animatedCard: String?
    /// The selection `+ N more` or `Show less` hands on: the list does not
    /// scroll to it (DESIGN.md, "Selection and keys"). Set only while the
    /// selection is assigned.
    public private(set) var unrevealedSelection: SelectionItem?

    public func takeAnimatedCard() -> String? {
        defer { animatedCard = nil }
        return animatedCard
    }

    /// Hands the selection on without scrolling to it.
    private func handSelection(to item: SelectionItem) {
        unrevealedSelection = item
        selection = item
        unrevealedSelection = nil
    }
    /// The card being dragged, while a drag is on.
    @Quiet public private(set) var dragging: String? = nil
    /// How many cards the drag moves (all the selected ones when the
    /// dragged card is one of them).
    @Quiet public private(set) var draggingCount = 1
    /// Where the dragged card would land, for the insertion line.
    @Quiet public private(set) var dropTarget: DropTarget? = nil
    /// The cards `Unread only` keeps showing after they were read
    /// (DESIGN.md, "Filter"): shown, counted and selectable like the others.
    @Published public private(set) var lingering: Set<String> = []
    /// The kept cards in their last 0.3 seconds: drawn faded.
    @Quiet public private(set) var fading: Set<String> = []
    /// Sent with the kept cards whose time is up, right before they hide:
    /// the list keeps the selected item (or the first in view) where it is
    /// on the screen.
    public let lingerHides = PassthroughSubject<Set<String>, Never>()
    private var linger: UnreadLinger
    private var lingerDeadline: Double?
    private var lingerGeneration = 0
    /// A right-click menu shows: no kept card hides until it closes.
    public private(set) var menuShowing = false
    private var forward: AnyCancellable?
    private var clicks = ClickClassifier()

    init(data: AccountViewModel, surface: Surface) {
        self.data = data
        self.surface = surface
        linger = UnreadLinger(duration: data.app.linger.duration)
        tab = data.app.store.lastTab(account: data.accountId, surface: surface)
        expandedRows = data.expandedRows
        forward = data.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
        // The model changed (its data, the tab, the search): the hints
        // once the change is made.
        chromeWatch = objectWillChange.sink { [weak self] _ in
            guard let self, !self.chromeScheduled else { return }
            self.chromeScheduled = true
            DispatchQueue.main.async { [weak self] in
                self?.chromeScheduled = false
                self?.refreshChrome()
            }
        }
        refreshChrome()
    }

    /// The key hints (`SurfaceChrome`).
    public let chrome = SurfaceChrome()
    private var chromeWatch: AnyCancellable?
    private var chromeScheduled = false

    func refreshChrome() {
        let hints = self.hints
        if chrome.hints != hints { chrome.hints = hints }
    }

    var app: AppModel { data.app }

    /// `show_labels`: the cards' label line and the search of label names.
    public var showLabels: Bool { app.showLabels }

    /// `auto_dismiss_after_days`, for the tooltip of `Dismissed in N days`.
    public var autoDismissDays: Int64 { app.autoDismissDays }

    // MARK: Derived lists

    /// Whose search text the search field shows: the tab's, or the
    /// Dismissed list's.
    public var searchScope: SearchScope {
        showingDismissed ? .dismissed : .tab(tab)
    }

    /// The search text of what shows (the account's).
    public var search: String {
        data.search(searchScope)
    }

    // MARK: Filter

    /// The Filter of the tab shown (the account's).
    public var filter: ListFilter { data.filter(tab) }

    /// What the tab shows: its Filter and the cards kept by `Unread only`.
    public var visibility: Visibility {
        Visibility(filter: filter, kept: lingering)
    }

    /// The Filter the Filter row shows and changes: the tab's, or the
    /// Dismissed list's while it shows (DESIGN.md, "Filter", "Dismissed
    /// list").
    public var rowFilter: ListFilter { showingDismissed ? data.dismissedFilter : filter }

    /// The Filter row under the search row (DESIGN.md, "Screens",
    /// "Filter"): always, every setting at its default too; the Dismissed
    /// list's while it shows.
    public var showsFilterRow: Bool { true }

    /// The controls of the Filter row, left to right: the Dismissed list's
    /// has no Unread only and no Group; ↺ only while a setting differs
    /// from its default; Group in All only.
    public var filterControls: [FilterControl] {
        var controls = PRStatus.allCases.map(FilterControl.status) + MuteChoice.allCases.map(FilterControl.muted)
        if !showingDismissed { controls.append(.unreadOnly) }
        if showsReset { controls.append(.reset) }
        if showsGroupButton { controls.append(.group) }
        return controls
    }

    /// ↺ Reset shows: a setting of what shows differs from its default.
    public var showsReset: Bool { !rowFilter.isDefault }

    /// The line under the Filter row: the tab's cards with a colored
    /// unread row its Filter hides. Not in the Dismissed list (DESIGN.md,
    /// "Filter", "Hidden unread").
    public var hiddenUnread: HiddenUnread {
        showingDismissed ? .none : Listing.hiddenUnread(data.cards, tab: tab, filter: filter)
    }

    /// `Nothing matches` offers `Reset`: setting the Filter that shows back
    /// to its defaults would show a card the search text matches; Reset
    /// keeps the text, so without such a card it would show nothing
    /// (DESIGN.md, "Filter", "First run, failure and empty").
    public var offersFilterReset: Bool {
        guard emptyText == EmptyState.nothingMatches, !rowFilter.isDefault else { return false }
        return showingDismissed
            ? Listing.dismissedResetReveals(cards: data.cards, search: search)
            : Listing.resetReveals(tab: tab, cards: data.cards, search: search, labels: app.showLabels)
    }

    /// The Group button at the right end of the Filter row: All only, not
    /// while the Dismissed list shows (DESIGN.md, "All", "Group menu"). It
    /// opens the Group menu, which the row shows itself.
    public var showsGroupButton: Bool { tab == .all && !showingDismissed }

    /// A confirmation sheet ends as `Cancel` does (a notification clicked).
    func endConfirmation() {
        if confirmingDismiss != nil { confirmingDismiss = nil }
        if confirmingRemove != nil { confirmingRemove = nil }
    }

    /// A control of the Filter row pressed: a change of the settings of
    /// what shows (↺ back to the defaults). The Group button changes none
    /// (it opens the Group menu).
    public func pressFilter(_ control: FilterControl) {
        if control == .group { return }
        if control == .reset, !showsReset { return }
        if showingDismissed {
            data.setDismissedFilter(control.pressed(data.dismissedFilter))
        } else {
            data.setFilter(control.pressed(filter), tab: tab)
        }
    }

    /// ↺ Reset: the settings of what shows go back to their defaults. The
    /// search text and the other tabs stay.
    public func resetFilter() {
        pressFilter(.reset)
    }

    public func setMuteChoice(_ choice: MuteChoice) {
        pressFilter(.muted(choice))
    }

    /// A status toggle pressed: on or off (every status may be off).
    public func toggleStatus(_ status: PRStatus) {
        pressFilter(.status(status))
    }

    public func setUnreadOnly(_ on: Bool) {
        guard !showingDismissed, filter.unreadOnly != on else { return }
        pressFilter(.unreadOnly)
    }

    /// A tab's Filter changed (here or on the other surface): on that tab
    /// the cards `Unread only` kept hide at once, the cards it hides now
    /// leave the selection.
    func filterChanged(_ changed: ListTab) {
        guard changed == tab, !showingDismissed else { return }
        resetLinger()
        keepSelection()
    }

    // MARK: Unread only

    /// The selection moved: a kept card held by it starts counting once
    /// it is let go.
    private func selectionMoved() {
        updateLinger()
    }

    /// The cards changed (AccountViewModel), or the selection did: a card
    /// shown that lost its last colored unread row is kept. Worked out before
    /// the selection follows the change, so a selected card that was read
    /// stays selected.
    func updateLinger() {
        guard !showingDismissed else { return }
        // A popover or window not shown keeps nothing: a card read while it
        // is closed does not show when it opens (DESIGN.md, "Filter").
        guard isShown else {
            if !linger.ids.isEmpty || !lingering.isEmpty || !fading.isEmpty { dropLinger() }
            linger.reset()
            return
        }
        let filter = self.filter
        guard filter.unreadOnly || !lingering.isEmpty || !fading.isEmpty else { return }
        var selected = selectedCards.cards
        if let card = selection?.owningCard { selected.insert(card) }
        let now = app.linger.now()
        linger.update(cards: Listing.cards(data.cards, tab: tab), filter: filter, selected: selected, now: now)
        publishLinger(now: now)
    }

    /// Whether this surface is shown: the popover while it is open, the
    /// window while it is open (with the focus or not).
    public var isShown: Bool {
        app.isDisplayed(surface, account: data.accountId)
    }

    /// Nothing kept, no timer, nothing faded.
    private func dropLinger() {
        linger.reset()
        lingerGeneration += 1
        lingerDeadline = nil
        if !fading.isEmpty { fading = [] }
        if !lingering.isEmpty { lingering = [] }
    }

    /// The surface is shown again (the popover opened, the window opened):
    /// the cards without a colored unread row now do not show, selected or
    /// not (DESIGN.md, "Filter").
    func shown() {
        resetLinger()
        keepSelection()
    }

    /// Nothing kept: a tab opened, the Filter changed, the Dismissed list,
    /// the surface closed. The cards shown now are the ones kept next.
    private func resetLinger() {
        dropLinger()
        updateLinger()
    }

    private var lingerBlocked: Bool { dragging != nil || menuShowing }

    private func publishLinger(now: Double) {
        let ids = linger.ids
        if ids != lingering { lingering = ids }
        let faded = linger.fading(now: now)
        if faded != fading { fading = faded }
        guard var next = linger.nextDeadline(now: now) else {
            lingerDeadline = nil
            lingerGeneration += 1
            return
        }
        // Time is up but a drag or a menu holds the cards: the end of it
        // hides them (`lingerTick`).
        if lingerBlocked, next <= now { return }
        next = max(next, now)
        if lingerDeadline == next { return }
        lingerDeadline = next
        lingerGeneration += 1
        let generation = lingerGeneration
        app.linger.schedule(next - now) { [weak self] in
            guard let self, self.lingerGeneration == generation else { return }
            self.lingerDeadline = nil
            self.lingerTick()
        }
    }

    /// The time of a kept card came: it fades, or it hides (not during a
    /// drag or a menu).
    public func lingerTick() {
        guard !showingDismissed else { return }
        let now = app.linger.now()
        let gone = linger.expire(now: now, blocked: lingerBlocked)
        if !gone.isEmpty { lingerHides.send(gone) }
        publishLinger(now: now)
        if !gone.isEmpty { keepSelection() }
    }

    /// The right-click menu shows, then closes.
    public func menuOpened() {
        menuShowing = true
    }

    public func menuClosed() {
        menuShowing = false
        if !lingering.isEmpty { lingerTick() }
    }

    /// Row bodies expanded with `more` (the account's).
    public var expandedBodies: Set<String> { data.expandedBodies }

    private struct SectionsKey: Equatable {
        var revision: Int
        var tab: ListTab
        var dismissed: Bool
        var search: String
        var kept: Set<String>
    }

    /// The last few: switching tabs back and forth finds them.
    private var cachedSections: [(SectionsKey, [SectionLayout])] = []

    /// Worked out once per change of the data, the tab or the search.
    public var sections: [SectionLayout] {
        let key = SectionsKey(revision: data.revision, tab: tab, dismissed: showingDismissed, search: search, kept: lingering)
        if let (_, sections) = cachedSections.first(where: { $0.0 == key }) { return sections }
        let sections: [SectionLayout]
        if let account = data.account, !showingDismissed {
            sections = Listing.sections(
                tab: tab, cards: data.cards, account: account, options: data.options, orders: data.groupOrders,
                repositories: data.repositories,
                folding: Listing.Folding(
                    collapsed: data.collapsed, expanded: data.expanded, search: search, visibility: visibility,
                    labels: app.showLabels
                )
            )
        } else {
            sections = []
        }
        cachedSections.removeAll { $0.0.revision != key.revision }
        cachedSections.insert((key, sections), at: 0)
        if cachedSections.count > 4 { cachedSections.removeLast() }
        return sections
    }

    /// The Dismissed list by repository, after its Filter and its search.
    public var dismissedGroups: [DismissedGroup] {
        Listing.dismissedGroups(data.cards, filter: data.dismissedFilter, search: data.search(.dismissed))
    }

    /// The Dismissed list's cards after its search, in the order shown:
    /// group by group (↑↓ goes from card to card across the groups).
    public var dismissedCards: [Card] {
        dismissedGroups.flatMap(\.cards)
    }

    /// Every dismissed card, whatever the Filter and the search: the count
    /// of the Dismissed button.
    public var dismissedCount: Int {
        Listing.dismissed(data.cards).count
    }

    public func unreadCount(_ tab: ListTab) -> Int {
        Listing.unreadCount(data.cards, tab: tab)
    }

    public var view: ListView {
        showingDismissed
            ? ListView(tab: nil, dismissed: dismissedCards, expandedRows: data.expandedRows, cards: data.cards)
            : ListView(
                tab: tab, sections: sections, expandedRows: data.expandedRows, cards: data.cards, compact: data.compact,
                toggled: data.cardToggles
            )
    }

    /// The text in place of an empty list.
    public var emptyText: String? {
        showingDismissed
            ? Listing.dismissedEmptyText(loaded: data.loaded, cards: data.cards, filter: data.dismissedFilter, search: search)
            : Listing.emptyText(
                loaded: data.loaded, tab: tab, cards: data.cards, search: search, visibility: visibility, labels: app.showLabels
            )
    }

    public var items: [SelectionItem] {
        PopoverLogic.items(view)
    }

    /// The surface shows the list and the search field: not while the
    /// account has no owner or the database cannot be read (DESIGN.md,
    /// "Keyboard").
    public var showsList: Bool {
        SurfaceRules.content(account: data.account, dbUnreadable: app.dbUnreadable) == .list
    }

    public var hints: [KeyHint] {
        // A confirmation sheet takes only ⏎ and Esc, which its buttons show.
        if confirming { return [] }
        if searchFocused { return PopoverLogic.searchHints(hasText: !search.isEmpty, hasItems: !items.isEmpty) }
        guard multiple else { return PopoverLogic.hints(selection: selection, view: view) }
        if showingDismissed { return PopoverLogic.multipleDismissedHints }
        return PopoverLogic.multipleHints(
            tab: tab, canReorder: canReorderSelected, canToggle: selectedInOrder.contains { !$0.rows.isEmpty }
        )
    }

    /// The rows ⇧R and Mark tab as read send.
    public var rowsToRead: [String] {
        showingDismissed
            ? [] : Listing.rowsToRead(tab: tab, cards: data.cards)
    }

    /// Mark tab as read can be pressed: a colored unread row in the tab, and
    /// not the Dismissed list (DESIGN.md, "Screens").
    public var canMarkAllRead: Bool { !rowsToRead.isEmpty }

    /// Whether a card of the tabs shows its rows (the account's).
    public func isOpen(_ card: Card) -> Bool { data.isOpen(card) }

    /// The cards laid out now, in order (the ⇧-click range, ⌘A).
    public var shownCards: [String] {
        if showingDismissed { return dismissedCards.map(\.id) }
        return sections.filter(\.isLeaf).flatMap { $0.cards.map(\.id) }
    }

    /// The selected cards in the order shown.
    public var selectedInOrder: [Card] {
        if showingDismissed { return dismissedCards.filter { selectedCards.contains($0.id) } }
        return MultiRules.ordered(selectedCards, sections: sections, tabCards: tabShown)
    }

    /// Several cards are selected: keys, a drag and the menu act on all.
    public var multiple: Bool { selectedCards.isMultiple }

    /// The cards of the tab before the search, folding and collapsing:
    /// those the Filter shows.
    private var tabShown: [Card] {
        Listing.shown(data.cards, tab: tab, visibility: visibility)
    }

    func keepSelection() {
        let kept = PopoverLogic.keep(selection, in: items)
        if kept != selection { selection = kept }
        updateSelectedCards()
    }

    /// Selected cards that are no longer shown leave the selection
    /// (dismissed, moved out, folded, hidden by the Filter…), the
    /// anchor with its card (DESIGN.md, "Selection"). The selected item's
    /// card stays selected.
    private func updateSelectedCards() {
        var next = selectedCards
        next.update(shown: Set(shownCards))
        if let card = selection?.owningCard, !next.contains(card) {
            if next.isEmpty { next.only(card) } else { next.add([card]) }
        }
        if next != selectedCards { selectedCards = next }
    }

    /// A new list arrived.
    func listArrived() {
        keepSelection()
        if let pr = pendingReveal {
            pendingReveal = nil
            reveal(pr: pr, waitForList: false)
        }
    }

    /// A PR to show once the next list arrives: the notification came
    /// before the card was read.
    private var pendingReveal: String?

    // MARK: Tabs and the Dismissed list

    public func openTab(_ next: ListTab) {
        if showingDismissed { closeDismissedList() }
        guard next != tab else { return }
        tab = next
        app.store.setLastTab(next, account: data.accountId, surface: surface)
        clearSelectedCards()
        resetLinger()
        keepSelection()
    }

    public func openDismissedList() {
        guard !showingDismissed else { return }
        resetLinger()
        showingDismissed = true
        clearSelectedCards()
        selection = nil
    }

    /// A switch of form (DESIGN.md, "Surface form"): this surface opens on
    /// the tab the other one showed, kept as its last tab, with the
    /// Dismissed list open if it was open there.
    func receive(_ handoff: SurfaceHandoff) {
        openTab(handoff.tab)
        if handoff.dismissed { openDismissedList() }
    }

    /// ← or Esc: back to the tab; the list's search text stays.
    public func closeDismissedList() {
        guard showingDismissed else { return }
        showingDismissed = false
        clearSelectedCards()
        selection = nil
        resetLinger()
    }

    // MARK: Selection, keys and clicks

    /// Select an item alone: by ↑↓, a click or a right click. Its card is
    /// the only selected card; a row is read.
    public func select(_ item: SelectionItem?, readsRow: Bool = true) {
        if item != selection { selection = item }
        var cards = selectedCards
        if let card = item?.owningCard { cards.only(card) } else { cards.clear() }
        if cards != selectedCards { selectedCards = cards }
        if readsRow, case .row(let id, _)? = item { data.markRead([id]) }
    }

    /// The press that selected `item` ended without starting a drag: a row
    /// is read now (a press on a row that becomes a drag reads nothing).
    func pressEnded(on item: SelectionItem) {
        if case .row(let id, _) = item, selection == item { data.markRead([id]) }
    }

    private var press = CardPress()

    /// A press on a card's heading or row (`CardPress`). `draggable`: the
    /// card can be dragged here (Review and Mine).
    public func pressDown(_ item: SelectionItem, count: Int, draggable: Bool) {
        let card = item.owningCard
        let now = press.down(
            item, count: count, severalSelected: multiple, cardSelected: card.map { selectedCards.contains($0) } ?? false,
            draggable: draggable
        )
        if case .click(let readsRow) = now { click(.item(item), count: count, readsRow: readsRow) }
    }

    /// The press ended. After a drag (`beginDrag`) it does nothing.
    public func pressUp() {
        switch press.up() {
        case .select(let item)?: click(.item(item), count: 1)
        case .read(let item)?: pressEnded(on: item)
        case nil: break
        }
    }

    /// How a click with ⌘ or ⇧ selects (DESIGN.md, "Selection").
    public enum ClickExtent: Equatable {
        /// ⌘: the card in or out of the selection.
        case toggle
        /// ⇧: the cards shown from the anchor to this one.
        case range
    }

    /// ⌘-click or ⇧-click on a card (anywhere but its controls), in the
    /// tabs and the Dismissed list alike.
    public func click(card: String, extent: ClickExtent) {
        clicks = ClickClassifier()
        var cards = selectedCards
        switch extent {
        case .toggle:
            cards.toggle(card)
            if cards.contains(card) {
                selection = .header(card: card)
            } else if selection?.owningCard == card {
                selection = selectedInOrder(cards).last.map { .header(card: $0.id) }
            }
        case .range:
            cards.range(to: card, shown: shownCards)
            selection = .header(card: card)
        }
        if cards != selectedCards { selectedCards = cards }
    }

    private func selectedInOrder(_ cards: CardSelection) -> [Card] {
        if showingDismissed { return dismissedCards.filter { cards.contains($0.id) } }
        return MultiRules.ordered(cards, sections: sections, tabCards: tabShown)
    }

    /// A click on the list's empty part, or Esc: nothing selected.
    public func clearSelection() {
        if selection != nil { selection = nil }
        clearSelectedCards()
    }

    private func clearSelectedCards() {
        if !selectedCards.isEmpty || selectedCards.anchor != nil { selectedCards.clear() }
    }

    /// A click (DESIGN.md, "What a press does"): `count` is the click
    /// count. The first click selects at once, a double click on the same
    /// heading or row opens it, a control acts once per series. Returns
    /// whether a control may act.
    /// `readsRow` false: a row selected is read only at `pressEnded(on:)`,
    /// once the press is known not to start a drag.
    @discardableResult
    public func click(_ target: ClickTarget, count: Int, readsRow: Bool = true) -> Bool {
        switch clicks.classify(target, count: count) {
        case .select(let item):
            select(item, readsRow: readsRow)
        case .open(let item):
            if let action = PopoverLogic.action(for: .open, selection: item, view: view) { perform(action) }
        case .control:
            return true
        case .nothing:
            break
        }
        return false
    }

    /// The right-click menu of an item. On a selected card while several
    /// are selected: the multi-card menu, for all of them. Else the item is
    /// selected alone (and read) first.
    public func rightClick(_ item: SelectionItem) -> [MenuEntry?] {
        if showingDismissed, multiple, let card = item.owningCard, selectedCards.contains(card) {
            // The Dismissed list's multi-card menu (DESIGN.md, "Selection").
            return [
                MenuEntry("Copy link", .copyLinks), MenuEntry("Restore", .restoreSelected), nil,
                MenuEntry("Remove from Dismissed\u{2026}", .confirmRemove(cards: selectedInOrder.map(\.id))),
            ]
        }
        if !showingDismissed, multiple, let card = item.owningCard, selectedCards.contains(card) {
            // The multi-card menu (DESIGN.md, "Selection"): the selection
            // stays, a row is not read.
            let cards = selectedInOrder
            let items = MultiRules.menu(tab, cards: cards)
            let moves = items.filter { $0.operation != .dismiss }.map { MenuEntry($0.title, .multi($0.operation)) }
            var entries: [MenuEntry?] = [MenuEntry("Copy link", .copyLinks)]
            if !moves.isEmpty { entries += [nil] + moves }
            entries += [nil, MenuEntry("Dismiss", .multi(.dismiss))]
            entries += PopoverLogic.readEntries(cards, selected: true, canMarkAllRead: canMarkAllRead)
            return entries
        }
        select(item)
        if data.mutes == nil { data.loadMutes() }
        return PopoverLogic.menu(
            for: item, view: view, login: data.account?.login ?? "", mutes: data.mutes, canMarkAllRead: canMarkAllRead
        )
    }

    /// The confirmation sheet's `Dismiss` (⏎) or `Cancel` (Esc): only the
    /// card whose × was pressed, or the cards `Dismiss all` took, are
    /// dismissed, whatever is selected. `Don't ask again` counts with
    /// `Dismiss` only.
    public func answerDismiss(_ confirmed: Bool) {
        guard let asked = confirmingDismiss else { return }
        confirmingDismiss = nil
        guard confirmed else { return }
        if skipsNextConfirmations { app.stopConfirmingDismiss() }
        switch asked {
        case .card(let card): data.dismiss(card)
        case .all(let section, let cards): dismissDone(section, cards)
        }
    }

    /// The Remove confirmation's `Remove` (⏎) or `Cancel` (Esc): only the
    /// cards it was asked for, those still in the Dismissed list; nothing
    /// for `Cancel`. A refused card comes back to the list (DESIGN.md,
    /// "Dismissed list", "Remove from Dismissed").
    public func answerRemove(_ confirmed: Bool) {
        guard let asked = confirmingRemove else { return }
        confirmingRemove = nil
        guard confirmed else { return }
        let still = Set(Listing.dismissed(data.cards).map(\.id))
        let taken = asked.cards.filter(still.contains)
        // A card the daemon refused comes back selected (DESIGN.md,
        // "Selection and operations on several cards").
        if !taken.isEmpty { data.removeAllFromDismissed(taken, failed: reselectRefused()) }
    }

    /// Cards a move of the selected cards could not make stay selected with
    /// the moved ones (they all stay in the list).
    private var reselect: ([String]) -> Void {
        { [weak self] failed in
            guard let self else { return }
            var cards = self.selectedCards
            cards.add(failed)
            if cards != self.selectedCards { self.selectedCards = cards }
        }
    }

    /// Cards an operation that takes the selected cards out of the list
    /// (Dismiss, Restore, Remove from Dismissed) could not take come back
    /// as the whole selection (DESIGN.md, "Selection and operations on
    /// several cards"): the others left the list. One card is selected as a
    /// click selects it, so it shows selected and the keys act on it.
    /// `keeping`: cards the operation skipped, which stay selected too.
    /// Cards not shown when it answers are left out; with none shown, the
    /// selection stays as it is.
    private func reselectRefused(keeping: [String] = []) -> ([String]) -> Void {
        { [weak self] failed in
            guard let self, !failed.isEmpty else { return }
            let shown = self.shownCards
            // Only shown cards: a card no longer shown (hidden by the
            // Filter, the search, Unread only) leaves the selection.
            let all = failed + keeping.filter { !failed.contains($0) }
            let ordered = shown.filter(all.contains)
            guard !ordered.isEmpty else { return }
            var cards = CardSelection()
            cards.set(ordered)
            if cards != self.selectedCards { self.selectedCards = cards }
            let head = SelectionItem.header(card: ordered[0])
            if self.selection != head { self.selection = head }
        }
    }

    /// ⏎ or Esc on whichever confirmation sheet shows.
    public func answerConfirmation(_ confirmed: Bool) {
        if confirmingRemove != nil {
            answerRemove(confirmed)
        } else {
            answerDismiss(confirmed)
        }
    }

    /// `Remove from Dismissed…` or ⌘⌫ in the Dismissed list: the confirmation for these
    /// cards, always (`confirm_dismiss` does not count).
    private func askRemove(_ ids: [String]) {
        guard showingDismissed else { return }
        let cards = ids.compactMap { id in dismissedCards.first { $0.id == id } }
        guard !cards.isEmpty else { return }
        confirmingRemove = RemoveConfirmation(cards: cards)
    }

    /// The cards ⌘⌫ and ⌫ take in the Dismissed list: the selected ones,
    /// in the order shown.
    private var dismissedTargets: [String] {
        if multiple { return selectedInOrder.map(\.id) }
        if let card = selection?.card, dismissedCards.contains(where: { $0.id == card }) { return [card] }
        return []
    }

    /// The cards ← and → take: the selected ones, or the card of the
    /// selected item.
    private var toggleTargets: [String] {
        if multiple { return selectedInOrder.map(\.id) }
        return selection?.owningCard.map { [$0] } ?? []
    }

    /// ← closes, → opens the selected cards (DESIGN.md, "Keyboard"). One
    /// card: ← from its heading or an item in it, → from its heading only;
    /// a heading of a section, "+ N more PRs" and the Dismissed list do
    /// nothing.
    private func setSelectedOpen(_ open: Bool) {
        guard !showingDismissed else { return }
        if !multiple {
            guard let item = selection, let id = item.owningCard, let card = view.card(id)?.0 else { return }
            if open, item != .header(card: id) { return }
            guard data.isOpen(card) != open else { return }
            data.setOpen([id], open)
            return
        }
        data.setOpen(toggleTargets, open)
    }

    /// `Dismiss all`'s cards that are still in that Done (DESIGN.md,
    /// "`Dismiss all`"): one already dismissed, moved to another section or
    /// tab, back where it was by a reopen, or gone is left out. One request
    /// a card, as with several selected cards; a refused one comes back
    /// alone. The selection is not part of it.
    private func dismissDone(_ section: String, _ cards: [String]) {
        let still = Set(data.cards.filter { !$0.isDismissed && $0.sectionKey == section }.map(\.id))
        let taken = cards.filter(still.contains)
        if !taken.isEmpty { data.dismissAll(taken, failed: { _ in }) }
    }

    /// A key while the surface has the focus and the search field does not.
    public func press(_ key: Key) {
        // A confirmation sheet shows: the list takes no input.
        guard !confirming else { return }
        // No list and no search field show (no owner, an unreadable
        // database): nothing for these keys to act on.
        guard showsList else { return }
        switch key {
        case .up, .down:
            // With several cards: from the edge of the selection, to the
            // item before or after it, alone.
            if multiple, let edge = selectedCards.edge {
                select(PopoverLogic.move(.header(card: edge), up: key == .up, in: items))
            } else {
                select(PopoverLogic.move(selection, up: key == .up, in: items))
            }
        case .find:
            searchFocused = true
        case .copy:
            if multiple {
                perform(.copyLinks)
            } else if let link = PopoverLogic.link(for: selection, view: view) {
                app.copy(link)
            }
        case .open where multiple:
            // Several cards: ⏎ does nothing.
            break
        case .tab(let next):
            openTab(next)
        case .back:
            closeDismissedList()
        case .extend(let up):
            extend(up: up)
        case .selectAll:
            var cards = selectedCards
            cards.all(shownCards)
            if cards != selectedCards { selectedCards = cards }
            if selection?.owningCard.map({ cards.contains($0) }) != true {
                selection = shownCards.first.map { .header(card: $0) }
            }
        case .clearSelection:
            clearSelection()
        case .hideActivity:
            setSelectedOpen(false)
        case .showActivity:
            setSelectedOpen(true)
        case .removeFromDismissed:
            askRemove(dismissedTargets)
        case .delete where showingDismissed && multiple:
            perform(.restoreSelected)
        case .delete where !showingDismissed && multiple:
            multi(.dismiss)
        case .moveTo(let section) where !showingDismissed && multiple:
            // Review and Mine only: in All, I / D / W do nothing.
            guard tab != .all, section != .done else { return }
            multi(.move(PlaceTarget(tab == .review ? .review : .mine, section)))
        case .reorder(let up) where !showingDismissed && multiple:
            reorderSelected(up: up)
        case .open, .markAllRead, .delete, .reorder, .moveTo:
            if let action = PopoverLogic.action(for: key, selection: selection, view: view) {
                perform(action)
            }
        }
    }

    /// ↓, or Esc in an empty field, in the search field (DESIGN.md,
    /// "Search field"): back to the list; the text stays. The popover stays.
    public func leaveSearch() {
        searchFocused = false
    }

    /// Typed in the search field, or cleared by its clear button: the
    /// text of what shows, on both surfaces.
    public func setSearch(_ text: String) {
        data.setSearch(text, searchScope)
    }

    /// The search field's clear button shows while there is text (DESIGN.md,
    /// "Screens", "Search field").
    public var showsSearchClear: Bool { !search.isEmpty }

    /// The clear button pressed, or Esc in the field with text: the text of
    /// what shows (the tab's, or the Dismissed list's) goes, and the search
    /// field keeps (or takes) the keyboard.
    public func clearSearch() {
        setSearch("")
        searchFocused = true
    }

    public func perform(_ action: PopoverAction) {
        switch action {
        case .multi(let operation):
            multi(operation)
        case .copyLinks:
            // One link a line, in the order shown.
            app.copy(selectedInOrder.map(\.url).joined(separator: "\n"))
        case .open(let url, let read):
            if let read { data.markRead([read]) }
            app.open(url)
        case .copyLink(let text):
            app.copy(text)
        case .place(let move):
            data.place(move)
        case .dismiss(let card):
            data.dismiss(card)
        case .confirmDismiss(let card):
            if app.confirmDismiss {
                skipsNextConfirmations = false
                confirmingDismiss = .card(card)
            } else {
                data.dismiss(card)
            }
        case .dismissAll(let key):
            // The cards shown when it is pressed: the sheet keeps them.
            guard !showingDismissed, let cards = sections.first(where: { $0.key == key })?.dismissAllCards else { return }
            let ids = cards.map(\.id)
            if app.confirmDismiss {
                skipsNextConfirmations = false
                confirmingDismiss = .all(section: key, cards: ids)
            } else {
                dismissDone(key, ids)
            }
        case .restore(let card):
            data.restore(card)
        case .restoreSelected:
            let ids = dismissedTargets
            if ids.count == 1 { data.restore(ids[0]) } else if !ids.isEmpty { data.restoreAll(ids, failed: reselectRefused()) }
        case .confirmRemove(let cards):
            askRemove(cards)
        case .toggleOpen(let id):
            guard let card = view.card(id)?.0, !card.rows.isEmpty else { return }
            let open = !data.isOpen(card)
            data.setOpen([id], open)
        case .mute(let kind, let name):
            data.mute(kind, name, on: true)
        case .unmute(let kind, let name):
            data.mute(kind, name, on: false)
        case .toggleSection(let key):
            let section = sections.first { $0.key == key }
            data.setCollapsed(key, !(section?.collapsed ?? false))
        case .toggleMore(let key):
            guard let section = sections.first(where: { $0.key == key }) else { return }
            data.setExpanded(key, section.more > 0)
        case .expandRows(let card):
            // The card grows downward: its top and the pressed place stay.
            animatedCard = card
            // "+ N more" goes: its card's heading takes the selection.
            if selection == .moreRows(card: card) { handSelection(to: .header(card: card)) }
            data.setRowsExpanded(card, true)
        case .collapseRows(let card):
            // The card's top stays and its bottom rises; nothing scrolls.
            animatedCard = card
            let previous = selection
            data.setRowsExpanded(card, false)
            // An item that went with the rows: "+ N more" takes its place.
            if let previous, previous.owningCard == card, !items.contains(previous) {
                handSelection(to: .moreRows(card: card))
            }
        case .toggleBody(let row):
            animatedCard = data.cards.first { $0.rows.contains { $0.id == row } }?.id
            data.setBodyExpanded(row, !data.expandedBodies.contains(row))
        case .showInTab(let card):
            if let pr = data.cards.first(where: { $0.id == card })?.pr { reveal(pr: pr) }
        case .markAllRead:
            data.markRead(rowsToRead)
        case .markRead(let ids):
            let cards = Set(ids)
            data.markRead(data.cards.filter { cards.contains($0.id) }.flatMap(\.rows).filter(\.unread).map(\.id))
        }
    }

    /// Compact: the account's (DESIGN.md, "Compact"). Not in the Dismissed
    /// list.
    public var compact: Bool { data.compact }

    public func toggleCompact() {
        data.setCompact(!data.compact)
    }

    /// Compact turned on or off, or cards opened or closed: an item of a
    /// card that no longer shows (a row, `+ N more`…) gives the selection to
    /// the card's heading.
    func compactChanged() {
        if let item = selection, let card = item.owningCard, !items.contains(item), items.contains(.header(card: card)) {
            selection = .header(card: card)
        }
        keepSelection()
    }

    /// The account's expanded rows changed (here or on the other surface).
    func rowsChanged() {
        if expandedRows != data.expandedRows { expandedRows = data.expandedRows }
        keepSelection()
    }

    // MARK: Several cards

    /// ⇧↑ or ⇧↓: the next card above or below the selected item's card
    /// joins the range from the anchor (DESIGN.md, "Selection"), in the
    /// tabs and the Dismissed list alike.
    private func extend(up: Bool) {
        let shown = shownCards
        guard !shown.isEmpty else { return }
        let current = selectedCards.edge ?? selection?.owningCard
        let next: String
        if let current, let index = shown.firstIndex(of: current) {
            next = shown[up ? max(0, index - 1) : min(shown.count - 1, index + 1)]
        } else {
            next = up ? shown[shown.count - 1] : shown[0]
        }
        var cards = selectedCards
        if cards.anchor == nil, let current { cards.only(current) }
        cards.range(to: next, shown: shown)
        selection = .header(card: next)
        if cards != selectedCards { selectedCards = cards }
    }

    /// An operation on every selected card of the tab (⌫, I / D / W or an
    /// item of the multi-card menu). The cards stay selected; those it
    /// cannot take stay as they are.
    public func multi(_ operation: MultiOperation) {
        apply(MultiRules.plan(operation, cards: selectedInOrder))
    }

    /// Whether ⌥↑↓ moves the selected cards: those not in Done are all in
    /// one section of Review or Mine (DESIGN.md, "Selection").
    var reorderSection: SectionLayout? {
        guard tab != .all, !showingDismissed else { return nil }
        let keys = Set(selectedInOrder.compactMap { view.card($0.id)?.1 }.filter { !$0.isDone }.map(\.key))
        guard keys.count == 1, let key = keys.first else { return nil }
        return sections.first { $0.key == key }
    }

    /// ⌥↑ or ⌥↓ moves the selected cards one way or the other: the hint
    /// shows only then (DESIGN.md, "Keyboard").
    var canReorderSelected: Bool {
        guard let section = reorderSection else { return false }
        return [true, false].contains { !MultiRules.reorder(selectedInOrder, up: $0, in: section, all: data.cards).isEmpty }
    }

    /// ⌥↑ or ⌥↓ with several cards selected: they move together, when
    /// those not in Done are all in one section.
    private func reorderSelected(up: Bool) {
        guard let section = reorderSection else { return }
        let moves = MultiRules.reorder(selectedInOrder, up: up, in: section, all: data.cards)
        if !moves.isEmpty { data.placeAll(moves, failed: { _ in }) }
    }

    private func apply(_ plan: MultiPlan) {
        // A card the daemon refused to dismiss comes back selected.
        if !plan.dismiss.isEmpty { data.dismissAll(plan.dismiss, failed: reselectRefused(keeping: plan.skipped)) }
        if !plan.moves.isEmpty { data.placeAll(plan.moves, failed: reselect) }
    }

    /// Show the PR's card: its tab (All without a placement), its search
    /// text cleared,
    /// its section and group unfolded, the card selected. A card no longer
    /// shown (dismissed, gone) only opens the tab (DESIGN.md, "macOS
    /// notifications").
    public func reveal(pr: String, waitForList: Bool = true) {
        // The card is selected: the keys go to the list.
        searchFocused = false
        confirmingDismiss = nil
        confirmingRemove = nil
        closeDismissedList()
        guard let card = data.cards.first(where: { $0.pr == pr }) else {
            // Not read yet (the surface just opened): the list on its way
            // decides.
            if waitForList { pendingReveal = pr }
            return
        }
        openTab(card.tab)
        data.setSearch("", .tab(tab))
        // The tab's Filter hides the card: only what hides it changes
        // (DESIGN.md, "Filter", "Opening a tab to select a card").
        if !card.isDismissed, !visibility.shows(card) {
            data.setFilter(filter.revealing(card), tab: tab)
        }
        guard !card.isDismissed else {
            keepSelection()
            return
        }
        for _ in 0..<3 {
            let sections = self.sections
            if let leaf = sections.first(where: { $0.isLeaf && $0.matching.contains { $0.id == card.id } }) {
                if leaf.collapsed {
                    data.setCollapsed(leaf.key, false)
                    continue
                }
                if !leaf.cards.contains(where: { $0.id == card.id }) {
                    data.setExpanded(leaf.key, true)
                    continue
                }
                // The revealed card alone, in this tab or another (the
                // other selected cards go with it).
                select(.header(card: card.id))
                return
            }
            guard let parent = sections.first(where: { !$0.isLeaf && $0.matching.contains { $0.id == card.id } }) else { return }
            data.setCollapsed(parent.key, false)
        }
    }

    // MARK: Drag and drop

    /// Whether a drag can start on the card: Review and Mine only.
    public func canDrag(_ card: String) -> Bool {
        guard !showingDismissed, tab != .all, let (card, section) = view.card(card), let section else { return false }
        return section.accepts && card.canDrag
    }

    /// What a press on a card that moved past the drag threshold does (once
    /// per press): in Review and Mine the card is dragged; in All, which is
    /// sorted by itself, nothing moves and a hint says where to reorder; in
    /// the Dismissed list, nothing.
    public enum DragStart: Equatable {
        case drag
        case hint(String)
        case nothing
    }

    public static let allIsSortedHint = "All is sorted automatically. Reorder in Review or Mine."

    public func dragStart(card: String) -> DragStart {
        guard !showingDismissed, view.card(card) != nil else { return .nothing }
        if canDrag(card) { return .drag }
        return tab == .all ? .hint(Self.allIsSortedHint) : .nothing
    }

    /// A drag started on a card. A selected card takes the other selected
    /// ones along; an unselected one goes alone.
    public func beginDrag(_ card: String) {
        press.dragStarted()
        dragging = card
        draggingCount = multiple && selectedCards.contains(card) ? selectedInOrder.count : 1
        dropTarget = nil
    }

    /// The pointer of a card drag moved over `zone`: where it would land,
    /// nil when it cannot (the line goes and the drop is refused).
    @discardableResult
    public func dragOver(_ zone: DropZone?) -> DropTarget? {
        guard dragging != nil else { return nil }
        let target = zone.flatMap { CardDrop.target($0, sections: sections) }
        if dropTarget != target { dropTarget = target }
        return target
    }

    /// The pointer left `zone`.
    public func dragExited(_ zone: DropZone) {
        if dropTarget != nil, dropTarget == CardDrop.target(zone, sections: sections) { dropTarget = nil }
    }

    /// The card dropped over `zone`. True when it was taken (even where it
    /// changes nothing), false when refused.
    @discardableResult
    public func drop(_ zone: DropZone?) -> Bool {
        defer {
            dragging = nil
            draggingCount = 1
            dropTarget = nil
            if !lingering.isEmpty { lingerTick() }
        }
        guard let id = dragging, let card = data.cards.first(where: { $0.id == id }), let zone,
              let target = CardDrop.target(zone, sections: sections) else { return false }
        // Dropped on "+ N more PRs": after the last card shown, and the
        // section opens to show where they went. Only a section that has
        // the line (cards folded): a release in the gap under a section's
        // last card comes here too. Not Done's: Done takes cards by its own
        // order.
        if case .more(let key) = zone, let section = sections.first(where: { $0.key == key }), !section.isDone, section.more > 0 {
            data.setExpanded(key, true)
        }
        if multiple && selectedCards.contains(id) {
            let cards = selectedInOrder
            let moves = MultiRules.drop(cards, at: target, sections: sections, all: data.cards)
            if !moves.isEmpty { data.placeAll(moves, failed: { _ in }) }
            // The moved cards are the selection.
            var selected = selectedCards
            selected.set(cards.map(\.id))
            if selected != selectedCards { selectedCards = selected }
            selection = .header(card: id)
            return true
        }
        if let move = CardDrop.move(card, to: target, cards: data.cards) { data.place(move) }
        // The dropped card is the selection.
        selection = .header(card: id)
        var selected = selectedCards
        selected.only(id)
        if selected != selectedCards { selectedCards = selected }
        return true
    }

    /// The drag ended without a drop here (released elsewhere, or Esc).
    public func endDrag() {
        dragging = nil
        draggingCount = 1
        dropTarget = nil
        if !lingering.isEmpty { lingerTick() }
    }

    // MARK: Open and closed

    /// Counts the times the surface closed (the popover, or the window):
    /// the list's scroll positions of each tab are kept while it stays the
    /// same (DESIGN.md, "Scroll position").
    public private(set) var openings = 0

    /// The popover closed (`ends`), or the window no longer counts as open
    /// (`WindowFocus`). The popover drops its selected cards and the
    /// Dismissed list. The search texts stay (DESIGN.md, "Search field");
    /// the expanded rows stay until `Show less` (DESIGN.md, "Rows in a
    /// card").
    func closed(ends: Bool) {
        if ends { end() }
        keepSelection()
    }

    /// The window closed: its selected cards and the Dismissed list go;
    /// the search texts stay.
    func windowClosed() {
        end()
        keepSelection()
    }

    /// The surface closed: a Dismiss or Remove confirmation ends as
    /// `Cancel` does (nothing is dismissed or removed; DESIGN.md, "Surface
    /// form").
    private func end() {
        openings += 1
        showingDismissed = false
        // The next opening starts out of the search field (DESIGN.md,
        // "Search field"); a window that only lost the focus does not end,
        // and keeps where its focus was (DESIGN.md, "Surface form").
        searchFocused = false
        confirmingDismiss = nil
        confirmingRemove = nil
        clearSelectedCards()
        resetLinger()
    }
}
