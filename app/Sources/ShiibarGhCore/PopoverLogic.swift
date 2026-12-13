// The popover's state without a screen: the selection, the keys and their
// hint line, the right-click menus (DESIGN.md, "Screens", "Keyboard" and
// "Selection and keys"), and when an account counts as open (the menu bar
// dot and the cards kept until the list closes).

import Foundation

/// One stop of the selection.
public enum SelectionItem: Equatable, Hashable {
    /// A section or group heading.
    case section(String)
    /// A card's header: the three lines above the rows.
    case header(card: String)
    case row(id: String, card: String)
    /// "+ N more" in a card.
    case moreRows(card: String)
    /// `Older activity on GitHub` at the end of a card's expanded rows.
    case olderActivity(card: String)
    /// `Show less` at the very end of a card's expanded rows.
    case lessRows(card: String)
    /// "+ N more PRs" or "Show less" of a section.
    case more(String)

    public var id: String {
        switch self {
        case .section(let key): return "section:" + key
        case .header(let card): return "header:" + card
        case .row(let id, _): return "row:" + id
        case .moreRows(let card): return "more-rows:" + card
        case .olderActivity(let card): return "older:" + card
        case .lessRows(let card): return "less-rows:" + card
        case .more(let key): return "more:" + key
        }
    }

    /// The card a header or a row belongs to: the target of ⌫, ⌥↑↓ and
    /// I / D / W (DESIGN.md, "Keyboard").
    public var card: String? {
        switch self {
        case .header(let card), .row(_, let card): return card
        case .section, .moreRows, .olderActivity, .lessRows, .more: return nil
        }
    }

    /// The card of an item inside a card: its heading, a row, "+ N more",
    /// `Older activity on GitHub` or `Show less`.
    public var owningCard: String? {
        switch self {
        case .header(let card), .row(_, let card), .moreRows(let card), .olderActivity(let card), .lessRows(let card): return card
        case .section, .more: return nil
        }
    }
}

public enum Key: Equatable {
    case up, down, open, markAllRead, find
    /// ⌘C: the link of the selected item.
    case copy
    /// ⌫: Dismiss, or Restore in the Dismissed list.
    case delete
    /// ⌥↑ and ⌥↓.
    case reorder(up: Bool)
    /// I, D and W.
    case moveTo(PlacementSection)
    /// ⌘1, ⌘2 and ⌘3.
    case tab(ListTab)
    /// Esc in the Dismissed list.
    case back
    /// ⇧↑ and ⇧↓: the selection grows (or shrinks) by a card.
    case extend(up: Bool)
    /// ⌘A: every card shown.
    case selectAll
    /// Esc in a tab while something is selected.
    case clearSelection
    /// ←: the selected cards close (DESIGN.md, "Keyboard").
    case hideActivity
    /// →: the selected cards open.
    case showActivity
    /// ⌘⌫ in the Dismissed list: Remove from Dismissed, after the
    /// confirmation.
    case removeFromDismissed
}

/// The open or closed state of a card of the tabs (DESIGN.md, "Card",
/// "Opening and closing a card"): the display mode decides (Detailed open,
/// Compact closed) unless the card was toggled against it. A card without
/// rows shows `No activity` and has no state.
public enum CardOpenState {
    public static func isOpen(_ card: Card, compact: Bool, toggled: Set<String>) -> Bool {
        !card.rows.isEmpty && toggled.contains(card.id) == compact
    }

    /// The toggle's tooltip and name.
    public static let hideActivity = "Hide activity"
    public static let showActivity = "Show activity"
    /// In place of the toggle on a card without rows.
    public static let noActivity = "No activity"
}

/// What a key, a click or a menu item asks for. The app carries it out.
public enum PopoverAction: Equatable {
    /// Open the URL; `read` is the row opened, which is read too.
    case open(String, read: String?)
    case copyLink(String)
    case place(PlaceMove)
    case dismiss(card: String)
    /// The card's ×: Dismiss after the confirmation (DESIGN.md, "Confirming
    /// ×"). The menu's `Dismiss` and ⌫ are `dismiss`.
    case confirmDismiss(card: String)
    /// `Dismiss all` on the heading of Done (the section key): its cards,
    /// after the confirmation when `confirm_dismiss` is on (DESIGN.md,
    /// "`Dismiss all`").
    case dismissAll(section: String)
    case restore(card: String)
    /// ⌫ and the menu's `Restore` in the Dismissed list: every selected card.
    case restoreSelected
    /// `Remove from Dismissed…` in the Dismissed list: these cards, after
    /// the confirmation (DESIGN.md, "Dismissed list", "Remove from
    /// Dismissed").
    case confirmRemove(cards: [String])
    /// The card's open and close toggle (DESIGN.md, "Card", "Opening and
    /// closing a card").
    case toggleOpen(card: String)
    case mute(MuteKind, String)
    case unmute(MuteKind, String)
    /// A heading: fold or unfold the section.
    case toggleSection(String)
    /// "+ N more PRs" (expand) and "Show less" (fold again).
    case toggleMore(String)
    /// "+ N more" in a card.
    case expandRows(card: String)
    /// `Show less` in a card: back to the newest three rows.
    case collapseRows(card: String)
    /// `more` or `less` of a row's body. The selection and the unread state
    /// stay.
    case toggleBody(row: String)
    /// The placement tag: open that tab with the card selected.
    case showInTab(card: String)
    case markAllRead
    /// `Mark this pull request as read` and `Mark selected pull requests as
    /// read`: every unread row of these cards, gray ones included (DESIGN.md,
    /// "How unread clears").
    case markRead(cards: [String])
    /// An item of the multi-card menu, on every selected card.
    case multi(MultiOperation)
    /// The links of the selected cards, one a line (the multi-card menu's
    /// `Copy link`, ⌘C).
    case copyLinks
}

/// What the Dismiss confirmation sheet asks about: the card whose × was
/// pressed, or the cards `Dismiss all` took when it was pressed (they stay
/// the same while the sheet shows, whatever the list does meanwhile).
public enum DismissConfirmation: Equatable {
    case card(String)
    /// `section`: the key of the Done whose heading it was.
    case all(section: String, cards: [String])

    public var title: String {
        switch self {
        case .card: return DismissedText.confirmTitle
        case .all(_, let cards): return DismissedText.confirmAllTitle(count: cards.count)
        }
    }

    public func text(keepDays: Int64) -> String {
        switch self {
        case .card: return DismissedText.confirmText(keepDays: keepDays)
        case .all: return DismissedText.confirmAllText(keepDays: keepDays)
        }
    }
}

/// What the Remove confirmation sheet asks about: the cards selected when
/// `Remove from Dismissed…` or ⌘⌫ was pressed, with the title and the text
/// worded for their count then. Neither changes while the sheet shows.
public struct RemoveConfirmation: Equatable {
    public var cards: [String]
    public var title: String
    public var text: String

    public init(cards: [Card]) {
        self.cards = cards.map(\.id)
        title = DismissedText.removeTitle(cards: cards)
        text = DismissedText.removeText(count: cards.count)
    }
}

public struct KeyHint: Equatable {
    public var key: String
    public var text: String

    public init(_ key: String, _ text: String) {
        self.key = key
        self.text = text
    }
}

/// An item of a right-click menu (DESIGN.md, "Keyboard", the mouse table).
/// nil in a list is a separator.
public struct MenuEntry: Equatable {
    public var title: String
    public var action: PopoverAction

    public init(_ title: String, _ action: PopoverAction) {
        self.title = title
        self.action = action
    }
}

/// What a surface lists now: a tab's sections, or the Dismissed list.
public struct ListView: Equatable {
    /// nil for the Dismissed list.
    public var tab: ListTab?
    public var sections: [SectionLayout]
    /// The Dismissed list's cards after its search.
    public var dismissed: [Card]
    /// Cards whose rows are expanded (the account's, shared by the popover
    /// and the window).
    public var expandedRows: Set<String>
    /// Every card of the account, before the search: the whole section a
    /// reorder moves in.
    public var cards: [Card]
    /// Compact (DESIGN.md, "Compact"): the cards are closed unless opened.
    public var compact: Bool
    /// The cards opened or closed against the display mode.
    public var toggled: Set<String>

    public init(
        tab: ListTab?, sections: [SectionLayout] = [], dismissed: [Card] = [], expandedRows: Set<String> = [], cards: [Card] = [],
        compact: Bool = false, toggled: Set<String> = []
    ) {
        self.tab = tab
        self.sections = sections
        self.dismissed = dismissed
        self.expandedRows = expandedRows
        self.cards = cards
        self.compact = compact
        self.toggled = toggled
    }

    public var isDismissed: Bool { tab == nil }

    /// Whether a card of the tab shows its rows (`CardOpenState`).
    public func isOpen(_ card: Card) -> Bool {
        CardOpenState.isOpen(card, compact: compact, toggled: toggled)
    }

    /// A card shown or folded in this view, with its section.
    public func card(_ id: String) -> (Card, SectionLayout?)? {
        if isDismissed { return dismissed.first { $0.id == id }.map { ($0, nil) } }
        for section in sections where section.isLeaf {
            if let card = section.matching.first(where: { $0.id == id }) { return (card, section) }
        }
        return nil
    }

    public func row(_ id: String) -> (Row, Card)? {
        for section in sections where section.isLeaf {
            for card in section.matching {
                if let row = card.rows.first(where: { $0.id == id }) { return (row, card) }
            }
        }
        return nil
    }
}

public enum PopoverLogic {
    /// Tabs: each heading, then each card's header, its rows, its "+ N more"
    /// or `Older activity on GitHub`, and the section's "+ N more PRs" (or
    /// "Show less"), top to bottom. The Dismissed list: the card headers.
    public static func items(_ view: ListView) -> [SelectionItem] {
        if view.isDismissed { return view.dismissed.map { .header(card: $0.id) } }
        var items: [SelectionItem] = []
        for section in view.sections {
            if section.showsHeader { items.append(.section(section.key)) }
            for card in section.cards {
                let expanded = view.expandedRows.contains(card.id)
                items.append(.header(card: card.id))
                // A closed card: no rows and no footers.
                if !view.isOpen(card) { continue }
                items += Listing.visibleRows(card, expanded: expanded).map { .row(id: $0.id, card: card.id) }
                if Listing.moreRows(card, expanded: expanded) != nil { items.append(.moreRows(card: card.id)) }
                if Listing.showsOlderActivity(card, expanded: expanded) { items.append(.olderActivity(card: card.id)) }
                if Listing.showsLessRows(card, expanded: expanded) { items.append(.lessRows(card: card.id)) }
            }
            if section.foldLine != nil { items.append(.more(section.key)) }
        }
        return items
    }

    /// The selection after ↑ or ↓. Nothing selected starts at the top (↓)
    /// or the bottom (↑).
    public static func move(_ selection: SelectionItem?, up: Bool, in items: [SelectionItem]) -> SelectionItem? {
        guard !items.isEmpty else { return nil }
        guard let selection, let index = items.firstIndex(of: selection) else {
            return up ? items.last : items.first
        }
        let next = up ? max(0, index - 1) : min(items.count - 1, index + 1)
        return items[next]
    }

    /// Keep the selection on the same item after a change, a row by its id
    /// wherever it went; else nothing.
    public static func keep(_ selection: SelectionItem?, in items: [SelectionItem]) -> SelectionItem? {
        guard let selection else { return nil }
        if items.contains(selection) { return selection }
        if case .row(let id, _) = selection {
            return items.first { if case .row(id, _) = $0 { return true } else { return false } }
        }
        return nil
    }

    // MARK: Keys

    /// What a key asks for on the selected item; nil when it does nothing
    /// (DESIGN.md, "Keyboard"). ⇧R, ⌘F, ⌘C, ⌘1–3 and Esc are handled by the
    /// surface.
    public static func action(for key: Key, selection: SelectionItem?, view: ListView) -> PopoverAction? {
        if key == .markAllRead { return view.isDismissed ? nil : .markAllRead }
        guard let selection else { return nil }
        switch key {
        case .open:
            switch selection {
            case .section(let key):
                guard view.sections.contains(where: { $0.key == key && $0.showsHeader }) else { return nil }
                return .toggleSection(key)
            case .more(let key):
                guard view.sections.contains(where: { $0.key == key && $0.foldLine != nil }) else { return nil }
                return .toggleMore(key)
            case .header(let id):
                return view.card(id).map { .open($0.0.url, read: nil) }
            case .row(let id, _):
                return view.row(id).map { .open($0.0.url, read: $0.0.id) }
            case .moreRows(let id):
                return view.card(id) == nil ? nil : .expandRows(card: id)
            case .olderActivity(let id):
                return view.card(id).map { .open($0.0.url, read: nil) }
            case .lessRows(let id):
                return view.card(id) == nil ? nil : .collapseRows(card: id)
            }
        case .delete:
            guard let id = selection.card, let (card, _) = view.card(id) else { return nil }
            return view.isDismissed ? .restore(card: card.id) : .dismiss(card: card.id)
        case .reorder(let up):
            guard !view.isDismissed, view.tab != .all, let id = selection.card, let (card, section) = view.card(id),
                  let section, let move = CardDrop.reorder(card, up: up, refs: section.matching)
            else { return nil }
            return .place(move)
        case .moveTo(let target):
            // Review and Mine only: in All, I / D / W do nothing.
            guard view.tab == .review || view.tab == .mine, let id = selection.card, let (card, _) = view.card(id),
                  let move = CardDrop.moveTo(target, card) else { return nil }
            return .place(move)
        default:
            return nil
        }
    }

    /// The hint line while several cards are selected (DESIGN.md,
    /// "Keyboard"): `⌥↑↓ Reorder` only when it moves them, `I D W Move to`
    /// in Review and Mine only.
    public static func multipleHints(tab: ListTab, canReorder: Bool, canToggle: Bool = false) -> [KeyHint] {
        var hints = [moveHint]
        if canToggle { hints.append(KeyHint("\u{2190}\u{2192}", "Hide/Show activity")) }
        if canReorder { hints.append(reorderHint) }
        if tab != .all { hints.append(moveToHint) }
        hints += [dismissHint, KeyHint("esc", "Clear"), markAllHint, searchHint]
        return hints
    }

    /// The hint line while the search field has the keyboard: Esc clears
    /// the text, and with no text goes back to the list; ↓ goes back while
    /// the list has an item.
    public static func searchHints(hasText: Bool, hasItems: Bool) -> [KeyHint] {
        switch (hasText, hasItems) {
        case (true, true): return [KeyHint("\u{2193}", "List"), KeyHint("esc", "Clear")]
        case (false, true): return [KeyHint("\u{2193} esc", "List")]
        case (true, false): return [KeyHint("esc", "Clear")]
        case (false, false): return [KeyHint("esc", "List")]
        }
    }

    static let markAllHint = KeyHint("\u{21E7}R", "Mark tab read")
    static let searchHint = KeyHint("\u{2318}F", "Search")
    static let moveHint = KeyHint("\u{2191}\u{2193}", "Move")
    static let openHint = KeyHint("\u{23CE}", "Open")
    static let backHint = KeyHint("esc", "Back")
    static let restoreHint = KeyHint("\u{232B}", "Restore")
    static let removeHint = KeyHint("\u{2318}\u{232B}", "Remove")
    static let hideHint = KeyHint("\u{2190}", "Hide activity")
    static let showHint = KeyHint("\u{2192}", "Show activity")
    static let reorderHint = KeyHint("\u{2325}\u{2191}\u{2193}", "Reorder")
    static let moveToHint = KeyHint("I D W", "Move to")
    static let dismissHint = KeyHint("\u{232B}", "Dismiss")

    /// DESIGN.md, "Keyboard": the hint line keeps the height of the hint
    /// list that wraps to the most lines at the width and text size, so it
    /// does not change with the selection. These are the longest list of
    /// each kind; every list the builders make keeps the order of one of
    /// them with some hints left out. The line wraps greedily with lines of
    /// one height, so leaving hints out never takes more lines.
    public static let reservedHintSets: [[KeyHint]] = {
        func header(_ toggle: KeyHint) -> [KeyHint] {
            [moveHint, openHint, toggle, reorderHint, moveToHint, dismissHint, markAllHint, searchHint]
        }
        return [
            header(hideHint), header(showHint),
            multipleHints(tab: .review, canReorder: true, canToggle: true),
            [moveHint, openHint, restoreHint, removeHint, backHint, searchHint],
            [moveHint, KeyHint("\u{23CE}", "Expand"), hideHint, markAllHint, searchHint],
            [moveHint, KeyHint("\u{23CE}", "Show less"), hideHint, markAllHint, searchHint],
            [moveHint, KeyHint("\u{23CE}", "Collapse"), markAllHint, searchHint],
            searchHints(hasText: true, hasItems: true), searchHints(hasText: false, hasItems: true),
            searchHints(hasText: false, hasItems: false),
        ]
    }()

    /// The hint line while several cards of the Dismissed list are selected.
    public static let multipleDismissedHints = [moveHint, restoreHint, removeHint, backHint, searchHint]

    /// The hint line for the selection (DESIGN.md, "Keyboard"): only the
    /// keys that do something, named by what they do. ⇧R and ⌘F always in
    /// the tabs; the Dismissed list has no ⇧R.
    public static func hints(selection: SelectionItem?, view: ListView) -> [KeyHint] {
        if view.isDismissed {
            guard case .header(let id)? = selection, view.card(id) != nil else {
                return (items(view).isEmpty ? [] : [moveHint]) + [backHint, searchHint]
            }
            return [moveHint, openHint, restoreHint, removeHint, backHint, searchHint]
        }
        // ↑↓ while the list has an item to move to.
        var hints = items(view).isEmpty ? [] : [moveHint]
        switch selection {
        case nil:
            break
        case .section(let key)?:
            let collapsed = view.sections.first { $0.key == key }?.collapsed ?? false
            hints.append(KeyHint("\u{23CE}", collapsed ? "Expand" : "Collapse"))
        case .more(let key)?:
            let less = view.sections.first { $0.key == key }.map { $0.more == 0 && $0.showLess } ?? false
            hints.append(KeyHint("\u{23CE}", less ? "Show less" : "Expand"))
        case .moreRows?:
            hints += [KeyHint("\u{23CE}", "Expand"), hideHint]
        case .lessRows?:
            hints += [KeyHint("\u{23CE}", "Show less"), hideHint]
        case .olderActivity?:
            hints += [openHint, hideHint]
        case .row?:
            hints += [openHint, hideHint]
        case .header(let id)?:
            hints.append(openHint)
            // ← on an open card, → on a closed one, neither without rows.
            if let (card, _) = view.card(id), !card.rows.isEmpty { hints.append(view.isOpen(card) ? hideHint : showHint) }
            if let (card, _) = view.card(id), view.tab != .all, let placement = card.placement {
                // ⌥↑↓ only when it moves the card one way or the other.
                if !placement.isDone, let refs = view.card(id)?.1?.matching,
                   CardDrop.reorder(card, up: true, refs: refs) != nil || CardDrop.reorder(card, up: false, refs: refs) != nil {
                    hints.append(reorderHint)
                }
                hints.append(moveToHint)
            }
            hints.append(dismissHint)
        }
        hints += [markAllHint, searchHint]
        return hints
    }

    /// The link ⌘C copies (DESIGN.md, "Keyboard"):
    /// the PR of a card header, the place of a row; nothing for the rest.
    public static func link(for selection: SelectionItem?, view: ListView) -> String? {
        switch selection {
        case .header(let id)?: return view.card(id)?.0.url
        case .row(let id, _)?: return view.row(id)?.0.url
        default: return nil
        }
    }

    // MARK: Menus

    /// The right-click menu of a card header, a row or a card of the
    /// Dismissed list (DESIGN.md, "Keyboard", the mouse table); items that
    /// do not apply are left out. `login` is the account's, for "your own
    /// rows"; `mutes` tell Mute from Unmute for a repository or a user (nil
    /// before they are read: the cards tell what they can).
    /// `canMarkAllRead`: the tab has a colored unread row, as the header's
    /// Mark tab as read button.
    public static func menu(
        for item: SelectionItem, view: ListView, login: String, mutes: Mutes? = nil, canMarkAllRead: Bool = true
    ) -> [MenuEntry?] {
        func head(_ url: String, read: String?) -> [MenuEntry?] {
            [MenuEntry("Open on GitHub", .open(url, read: read)), MenuEntry("Copy link", .copyLink(url))]
        }
        switch item {
        case .header(let id):
            guard let (card, _) = view.card(id) else { return [] }
            if view.isDismissed {
                return head(card.url, read: nil) + [
                    MenuEntry("Restore", .restore(card: card.id)), nil, MenuEntry("Remove from Dismissed\u{2026}", .confirmRemove(cards: [card.id])),
                ]
            }
            var entries = head(card.url, read: nil)
            let placing = placementEntries(card)
            if !placing.isEmpty { entries += [nil] + placing }
            entries += [nil] + muteEntries(card, login: login, mutes: mutes ?? Mutes.inferred(from: view.cards))
            entries += [nil, MenuEntry("Dismiss", .dismiss(card: card.id))]
            entries += readEntries([card], selected: false, canMarkAllRead: canMarkAllRead)
            return entries
        case .row(let id, _):
            guard let (row, card) = view.row(id) else { return [] }
            var entries = head(row.url, read: row.id)
            if let actor = row.actor, !actor.isEmpty, actor.lowercased() != login.lowercased() {
                let muted = (mutes ?? Mutes.inferred(from: view.cards)).contains(.user, actor)
                entries += [nil, MenuEntry((muted ? "Unmute @" : "Mute @") + actor, muted ? .unmute(.user, actor) : .mute(.user, actor))]
            }
            // The right click has read the row already: the pull request
            // item shows while another row of its card is unread.
            entries += readEntries([card], selected: false, canMarkAllRead: canMarkAllRead)
            return entries
        case .section, .moreRows, .olderActivity, .lessRows, .more:
            return []
        }
    }

    /// The menus' last group: the pull request item while one of `cards`
    /// has an unread row (`selected`: the multi-card menu's wording), `Mark
    /// tab as read` while the tab has a colored one. The labels name what
    /// they read. Items that would do nothing are left out, not dimmed, as
    /// context menus do (DESIGN.md, "Keyboard", "Mouse").
    public static func readEntries(_ cards: [Card], selected: Bool, canMarkAllRead: Bool) -> [MenuEntry?] {
        var group: [MenuEntry] = []
        let unread = cards.filter { $0.rows.contains(where: \.unread) }.map(\.id)
        if !unread.isEmpty {
            let title = selected ? "Mark selected pull requests as read" : "Mark this pull request as read"
            group.append(MenuEntry(title, .markRead(cards: unread)))
        }
        if canMarkAllRead { group.append(MenuEntry(tabReadTitle, .markAllRead)) }
        return group.isEmpty ? [] : [nil] + group
    }

    /// The tab-wide read's name in the menus (DESIGN.md, "Keyboard",
    /// "Mouse").
    public static let tabReadTitle = "Mark tab as read"

    /// Move to …, Remove from …, Add to … for the card's placement, Done
    /// included; your own PR is never removed from Mine nor added to Review.
    static func placementEntries(_ card: Card) -> [MenuEntry] {
        guard let placement = card.placement else {
            var entries: [MenuEntry] = []
            if !card.authoredByMe {
                entries.append(MenuEntry("Add to Review", .place(PlaceMove(card: card.id, target: .review(.inbox), position: .byDefault, verb: .add))))
            }
            entries.append(MenuEntry("Add to Mine", .place(PlaceMove(card: card.id, target: .mine(.inbox), position: .byDefault, verb: .add))))
            return entries
        }
        guard let tab = placement.tab.value else { return [] }
        func move(_ title: String, _ target: PlaceTarget) -> MenuEntry {
            MenuEntry("Move to " + title, .place(PlaceMove(card: card.id, target: target, position: .byDefault, verb: .move)))
        }
        let remove = PlaceMove(card: card.id, target: .none, position: .byDefault, verb: .remove)
        var entries = PlacementSection.menuOrder.filter { $0 != placement.section.value }.map { move($0.title, PlaceTarget(tab, $0)) }
        switch tab {
        case .review:
            entries.append(MenuEntry("Remove from Review", .place(remove)))
        case .mine:
            if !card.authoredByMe { entries.append(MenuEntry("Remove from Mine", .place(remove))) }
        }
        return entries
    }

    /// `Mute this pull request` on a card that is not muted, `Unmute this
    /// pull request` on a muted one, whatever mutes it (DESIGN.md, "Mute and
    /// unmute"); `Mute owner/repo` and `Mute @author`, each reading `Unmute
    /// …` while that name is muted (your own PR is not muted by them, so
    /// the account's mutes tell, not the card). Your own PR offers no `Mute
    /// @<you>`, only its Unmute if you muted yourself elsewhere.
    static func muteEntries(_ card: Card, login: String = "", mutes: Mutes = Mutes()) -> [MenuEntry?] {
        var entries: [MenuEntry?] = []
        let repo = Listing.repository(card.pr)
        entries.append(card.isMuted
            ? MenuEntry("Unmute this pull request", .unmute(.pr, card.pr))
            : MenuEntry("Mute this pull request", .mute(.pr, card.pr)))
        entries.append(mutes.contains(.repo, repo)
            ? MenuEntry("Unmute " + repo, .unmute(.repo, repo))
            : MenuEntry("Mute " + repo, .mute(.repo, repo)))
        let authorMuted = mutes.contains(.user, card.author)
        let mine = card.authoredByMe || (!login.isEmpty && card.author.lowercased() == login.lowercased())
        if !card.author.isEmpty, !mine || authorMuted {
            entries.append(authorMuted
                ? MenuEntry("Unmute @" + card.author, .unmute(.user, card.author))
                : MenuEntry("Mute @" + card.author, .mute(.user, card.author)))
        }
        return entries
    }
}

// MARK: - Open surfaces

/// The popover, or the always-on-top window while it counts as open
/// (`WindowFocus`).
public enum Surface: String, Hashable {
    case popover
    case window
}

/// An account is open while any of its surfaces is: 0 to 1 opens it, 1 to 0
/// closes it (the menu bar dot, `CardLinger`). Keyed by account id.
public struct OpenSurfaces: Equatable {
    private var open: [String: Set<Surface>] = [:]

    public init() {}

    public mutating func opened(_ surface: Surface, account: String) -> Bool {
        let wasOpen = !(open[account]?.isEmpty ?? true)
        open[account, default: []].insert(surface)
        return !wasOpen
    }

    public mutating func closed(_ surface: Surface, account: String) -> Bool {
        guard var surfaces = open[account], surfaces.contains(surface) else { return false }
        surfaces.remove(surface)
        open[account] = surfaces.isEmpty ? nil : surfaces
        return surfaces.isEmpty
    }

    public func isOpen(_ account: String) -> Bool {
        !(open[account]?.isEmpty ?? true)
    }

    public func isOpen(_ surface: Surface, account: String) -> Bool {
        open[account]?.contains(surface) ?? false
    }

    public mutating func forget(_ account: String) {
        open[account] = nil
    }

    public var openAccounts: [String] {
        open.keys.sorted()
    }
}

/// DESIGN.md, "How unread clears": the always-on-top window counts as open
/// while the focus is on it or on Settings opened from it, which counts for
/// the window that had the focus right before Settings got it (none when
/// the focus came from elsewhere). Its confirmation sheets are drawn inside
/// the window and take no focus, and so is the Group menu's (the focus on a
/// menu does not move the window's state). The focus on any other window
/// of the app (another account's window, a popover, About), the app no
/// longer active, or the window closing makes it closed, and so does
/// minimizing it.
public struct WindowFocus: Equatable {
    /// Where the focus is now.
    public enum Key: Equatable {
        /// An account's window.
        case window(String)
        /// Settings, or a sheet on it.
        case settings
        /// A menu's window (at the pop-up menu level): a menu with view
        /// items, the Group menu, takes the key while it shows. Not a move
        /// of the focus, whichever comes first, the menu's tracking or its
        /// window's key.
        case menu
        /// Any other window of the app, or no window.
        case other
        /// The app is no longer active.
        case inactive
    }

    /// The account whose window counts as open.
    public private(set) var account: String?

    public init() {}

    /// The focus moved: the account whose window closes and the one whose
    /// window opens (nil when none).
    public mutating func moved(to key: Key) -> (closed: String?, opened: String?) {
        let next: String?
        switch key {
        case .window(let id): next = id
        case .settings, .menu: next = account
        case .other, .inactive: next = nil
        }
        defer { account = next }
        return next == account ? (nil, nil) : (account, next)
    }

    /// The window closed or was minimized: true when it counted as open
    /// (the caller reports its close).
    @discardableResult
    public mutating func closed(_ id: String) -> Bool {
        guard account == id else { return false }
        account = nil
        return true
    }
}

// MARK: - What a surface shows

/// The body of an account's popover and window (DESIGN.md, "First run,
/// failure and empty" and "When the database cannot be read").
public enum PopoverContent: Equatable {
    /// "Couldn't read saved state" and Reset only.
    case unreadable
    /// "No owners yet", "Add an owner in Settings" and Settings only.
    case noOwners
    /// The banners, the tab row, the search row, the list and key hints.
    case list
}

/// The popover of the shiibar-gh icon shown while there is no account.
public enum NoAccountsContent: Equatable {
    case unreadable
    case noAccounts
}

/// Where a Settings button goes.
public enum SettingsDestination: Equatable {
    case general
    /// Accounts with this account selected on its Account tab (`Settings…`
    /// of a token warning, whose Token row is there).
    case account(String)
    case accounts
    /// Accounts with the Add account sheet shown (`Add account…` of `No
    /// accounts yet`).
    case addAccount
    /// Accounts with this account selected on its Owners tab (Settings of
    /// `No owners yet`, whose `Add owner…` is there).
    case owners(String)
    /// Accounts with this account selected on its Group order tab
    /// (`Group Order…` of the Group menu).
    case groupOrder(String)
}

public enum SurfaceRules {
    /// The order in which windows are ordered to the front so that all of
    /// them come forward and keep the order they have: the back-most first.
    /// `frontToBack` is the current order of the windows on screen; a window
    /// that is not in it (a minimized one coming back) goes first, behind
    /// the others. Ordering them in any other sequence would put the last
    /// one over the window an icon or a shortcut has just brought forward.
    public static func backToFront<ID: Hashable>(_ ids: [ID], frontToBack: [ID]) -> [ID] {
        let rank = Dictionary(frontToBack.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        let offScreen = ids.filter { rank[$0] == nil }
        let onScreen = ids.filter { rank[$0] != nil }.sorted { rank[$0]! > rank[$1]! }
        return offScreen + onScreen
    }

    /// The popover closed because a menu bar icon was pressed: the icon's
    /// action runs on the release, so whether another popover takes its
    /// place is known only after that action. Until then the close is not
    /// reported, and the app does not stop being a regular app under the
    /// popover that follows (DESIGN.md, "Switching to a regular app").
    public static func popoverCloseWaitsForIcon(replaced: Bool, pressOnIcon: Bool) -> Bool {
        !replaced && pressOnIcon
    }

    public static func content(account: Account?, dbUnreadable: Bool) -> PopoverContent {
        if dbUnreadable { return .unreadable }
        if let account, account.owners.isEmpty { return .noOwners }
        return .list
    }

    public static func noAccountsContent(dbUnreadable: Bool) -> NoAccountsContent {
        dbUnreadable ? .unreadable : .noAccounts
    }

    /// DESIGN.md, "Screens" and "UI": the popover closes when the app
    /// stops being active (`NSApplication.didResignActiveNotification`),
    /// except the measurement mode's (`measuring`, its behavior
    /// `.applicationDefined`), which stays until closed in code.
    public static func closesPopoverOnResign(shown: Bool, measuring: Bool) -> Bool {
        shown && !measuring
    }

    /// DESIGN.md, "UI": `popoverShouldClose`. A `.transient` popover
    /// closes by itself when another window of the app becomes key or is
    /// pressed (Settings closes it in code before it opens). That close is
    /// refused while the switch to a regular app is in progress
    /// (`ActivationSwitch`). A close the app asks for itself (`inCode`: the
    /// icon, a global shortcut, Settings, the app resigning) always goes
    /// ahead.
    public static func allowsPopoverClose(inCode: Bool, switching: Bool) -> Bool {
        inCode || !switching
    }
}

/// DESIGN.md, "UI" and "Switching to a regular app": becoming a regular
/// app bounces activation through the Dock, so the app resigns and becomes
/// active again right away. The switch runs from before the Dock is
/// activated until the first `didBecomeActive` after the app's own
/// activation call, or until the deadline. A `didResignActive` meanwhile is
/// deferred: when the switch ends at the deadline with the app not active,
/// it applies then; when the app became active again, it is dropped.
public struct ActivationSwitch: Equatable {
    public enum Phase: Equatable { case idle, bouncing, reactivating }
    public private(set) var phase: Phase = .idle
    public private(set) var resignDeferred = false

    public init() {}

    public var inProgress: Bool { phase != .idle }

    /// Before the Dock is activated.
    public mutating func began() {
        phase = .bouncing
        resignDeferred = false
    }

    /// The app's own activation call after the bounce.
    public mutating func reactivating() {
        if phase == .bouncing { phase = .reactivating }
    }

    /// `didResignActive`: true when it applies now (no switch in progress).
    public mutating func resigned() -> Bool {
        guard inProgress else { return true }
        resignDeferred = true
        return false
    }

    /// `didBecomeActive`: ends the switch once the app's own activation
    /// call was made; the deferred resign is dropped.
    public mutating func becameActive() {
        guard phase == .reactivating else { return }
        phase = .idle
        resignDeferred = false
    }

    /// The deadline: ends a switch still in progress. True when a deferred
    /// resign applies now (the app is not active).
    public mutating func deadline(active: Bool) -> Bool {
        guard inProgress else { return false }
        let applies = resignDeferred && !active
        phase = .idle
        resignDeferred = false
        return applies
    }
}

/// A menu bar icon of the app: an account's, or the one shown with no
/// account.
public enum StatusIcon: Equatable, Sendable {
    case account(String)
    case noAccounts
}

/// DESIGN.md, "Surface form": with the popover shown, macOS can make the
/// app stop being active when a press on a menu bar icon begins, before
/// the press reaches the app. The popover closes then; that close is the
/// press's. The icon's action that follows reads the state before the
/// press: on the icon of the popover that closed it does nothing more (the
/// popover is not opened again); on another icon it acts as the table
/// says. No action comes when the press does not reach the app or is
/// released off the icon: the mark ends once the buttons are up.
public struct IconPressClose: Equatable {
    /// Whose popover closed, and the icon under the press.
    public private(set) var closed: StatusIcon?
    public private(set) var pressed: StatusIcon?

    public init() {}

    /// A close is waiting for the action of the pressed icon.
    public var pending: Bool { pressed != nil }

    /// The popover of `popover` closed because the app stopped being
    /// active; `pressedIcon` is the icon under a mouse button held down
    /// then, nil when no button was down or it was off the icons.
    public mutating func closed(popover: StatusIcon, pressedIcon: StatusIcon?) {
        closed = pressedIcon == nil ? nil : popover
        pressed = pressedIcon
    }

    /// The action of `icon`: true when the press closed that icon's own
    /// popover, so the action does nothing more. The mark ends.
    public mutating func action(on icon: StatusIcon) -> Bool {
        defer { closed = nil; pressed = nil }
        return pressed == icon && closed == icon
    }

    /// No action came: the mark ends.
    public mutating func expire() {
        closed = nil
        pressed = nil
    }
}

extension SurfaceRules {

    /// The icon under `point` (screen coordinates), nil when none.
    public static func icon(at point: CGPoint, frames: [(icon: StatusIcon, frame: CGRect)]) -> StatusIcon? {
        frames.first { $0.frame.contains(point) }?.icon
    }

    /// The app's icon shows when there is no account (DESIGN.md,
    /// "Screens").
    public static func showsAppIcon(_ accounts: [Account]) -> Bool {
        accounts.isEmpty
    }
}
