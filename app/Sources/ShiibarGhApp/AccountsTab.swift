// Settings › Accounts: the sidebar of accounts and owners, the account pane
// with its tabs Account, Owners, Group order and Muted, the owner pane on one
// page without tabs, and the sheets (Settings.html,
// SettingsOwner.html, Sheets.html, Keychain.html; DESIGN.md, "Settings ›
// Accounts" and "Settings rules").

import AppKit
import ShiibarGhCore
import SwiftUI

enum AccountsSheet: Identifiable {
    case addAccount
    case editToken(String)
    case addOwner(String)
    case copy(account: String, owner: String)

    var id: String {
        switch self {
        case .addAccount: return "add"
        case .editToken(let id): return "token:" + id
        case .addOwner(let id): return "owner:" + id
        case .copy(let account, let owner): return "copy:\(account):\(owner)"
        }
    }
}

/// The account pane's tabs: the standard segmented control of AppKit, its
/// selected segment in the user's accent color like the other selections of
/// Settings (DESIGN.md, "Colors", the accent color). SwiftUI's segmented
/// Picker leaves that color to macOS, which can draw the selected segment
/// gray. `selectedSegmentBezelColor` is public AppKit (NSSegmentedControl.h,
/// macOS 10.12.2: "the color of the selected segment's bevel, in appearances
/// that support it"). `controlAccentColor` resolves when the control draws,
/// and a change of the system colors draws every view again
/// (`SystemColors`, Drawing.swift).
struct AccountTabControl: NSViewRepresentable {
    @Binding var selection: AccountTab

    static let accessibilityLabel = "Account settings"

    func makeCoordinator() -> Coordinator { Coordinator(selection: $selection) }

    func makeNSView(context: Context) -> NSSegmentedControl {
        let control = NSSegmentedControl(
            labels: AccountTab.allCases.map(\.rawValue),
            trackingMode: .selectOne,
            target: context.coordinator,
            action: #selector(Coordinator.changed(_:))
        )
        control.selectedSegmentBezelColor = .controlAccentColor
        // Equal segments, the width SwiftUI's segmented Picker gave them.
        control.segmentDistribution = .fillEqually
        control.setAccessibilityLabel(Self.accessibilityLabel)
        control.setContentHuggingPriority(.required, for: .horizontal)
        control.setContentHuggingPriority(.required, for: .vertical)
        control.selectedSegment = Self.index(selection)
        return control
    }

    func updateNSView(_ control: NSSegmentedControl, context: Context) {
        context.coordinator.selection = $selection
        let index = Self.index(selection)
        if control.selectedSegment != index { control.selectedSegment = index }
    }

    static func index(_ tab: AccountTab) -> Int {
        AccountTab.allCases.firstIndex(of: tab) ?? 0
    }

    final class Coordinator: NSObject {
        var selection: Binding<AccountTab>

        init(selection: Binding<AccountTab>) { self.selection = selection }

        @objc func changed(_ sender: NSSegmentedControl) {
            let tabs = AccountTab.allCases
            guard tabs.indices.contains(sender.selectedSegment) else { return }
            selection.wrappedValue = tabs[sender.selectedSegment]
        }
    }
}

struct AccountsTab: View {
    @ObservedObject var model: SettingsModel
    @ObservedObject var app: AppModel
    var shortcuts: GlobalShortcutCenter
    @State private var sheet: AccountsSheet?

    var body: some View {
        VStack(spacing: 0) {
            if let dialog = KeychainDialog.for(app.keychain) {
                BannerView(lines: [BannerLine.keychain(dialog)]) { app.bannerButton($0, account: nil) }
                .padding(.bottom, 8)
            }
            HStack(spacing: 0) {
                Sidebar(model: model, app: app) { sheet = .addAccount }
                Group {
                    if let owner = model.selectedOwner, let account = model.selectedAccount {
                        ScrollView {
                            VStack(alignment: .leading, spacing: 12) {
                                OwnerPane(model: model, app: app, account: account, owner: owner) {
                                    sheet = .copy(account: account.id, owner: owner.id)
                                }
                            }
                            .padding(Self.pane)
                        }
                    } else if let account = model.selectedAccount {
                        AccountPane(model: model, app: app, shortcuts: shortcuts, account: account) { sheet = $0 }
                    } else {
                        // No account: the message and Add account… on the
                        // right (DESIGN.md, "Settings › Accounts").
                        VStack(spacing: 10) {
                            Text(EmptyState.noAccountsTitle).font(.system(size: 13, weight: .semibold))
                            SettingsButton(title: "Add account…", enabled: model.canAddAccount) { sheet = .addAccount }
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                        .padding(.top, 60)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        // Another row selected: a recording ends (DESIGN.md, "Global
        // shortcut field").
        .onChange(of: model.selection) { _, selection in
            if case .account(let id) = selection {
                shortcuts.selectionChanged(to: id)
            } else {
                shortcuts.selectionChanged(to: nil)
            }
        }
        .sheet(item: $sheet) { sheet in
            switch sheet {
            case .addAccount:
                TokenSheet(model: TokenSheetModel(mode: .add, app: app), app: app) { self.sheet = nil }
            case .editToken(let id):
                TokenSheet(model: TokenSheetModel(mode: .edit(id), app: app), app: app) { self.sheet = nil }
            case .addOwner(let id):
                AddOwnerSheet(model: AddOwnerModel(account: id, app: app)) { self.sheet = nil }
            case .copy(let account, let owner):
                CopySheet(settings: model, app: app, accountId: account, ownerId: owner) { self.sheet = nil }
            }
        }
        .onReceive(app.$accounts) { _ in model.ensureSelection() }
        .onReceive(model.$requestedSheet) { request in
            guard request == .addAccount else { return }
            model.requestedSheet = nil
            if model.canAddAccount { sheet = .addAccount }
        }
    }

    /// The padding of the right side.
    static let pane = EdgeInsets(top: 14, leading: 16, bottom: 16, trailing: 16)
}

// MARK: - Sidebar

struct Sidebar: View {
    @ObservedObject var model: SettingsModel
    @ObservedObject var app: AppModel
    var addAccount: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(app.accounts) { account in
                        row(selected: model.selection == .account(account.id), indent: false) {
                            if account.accountColor.showsDot { AccountMark(color: account.accountColor) }
                            Text(account.login).lineLimit(1)
                        } action: { model.select(.account(account.id)) }
                        ForEach(account.owners) { owner in
                            row(selected: model.selection == .owner(account: account.id, owner: owner.id), indent: true) {
                                Text(owner.displayName).lineLimit(1)
                            } action: { model.select(.owner(account: account.id, owner: owner.id)) }
                        }
                    }
                }
            }
            Spacer(minLength: 0)
            Button(action: addAccount) {
                Text("Add account…").font(.system(size: 12)).frame(maxWidth: .infinity)
            }
            .disabled(!model.canAddAccount)
        }
        .padding(EdgeInsets(top: 10, leading: 8, bottom: 10, trailing: 8))
        .frame(width: 170)
        .frame(maxHeight: .infinity)
        .background(Palette.settingsBackground.color)
        .overlay(alignment: .trailing) { Rectangle().fill(Palette.border.color).frame(width: 1) }
    }

    func row<Label: View>(selected: Bool, indent: Bool, @ViewBuilder label: () -> Label, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) { label() }
                .font(.system(size: 12, weight: selected && !indent ? .semibold : .regular))
                .foregroundColor(selected ? Palette.accent.color : (indent ? Palette.text.color : Palette.text.color))
                .padding(EdgeInsets(top: 6, leading: indent ? 26 : 8, bottom: 6, trailing: 8))
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 6).fill(selected ? Palette.selection.color : .clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Account pane

struct AccountPane: View {
    @ObservedObject var model: SettingsModel
    @ObservedObject var app: AppModel
    @ObservedObject var shortcuts: GlobalShortcutCenter
    var account: Account
    var open: (AccountsSheet) -> Void
    @State private var confirmRemove = false

    /// The rows under the Account heading, in this order (DESIGN.md,
    /// "Settings › Accounts").
    enum AccountRow: CaseIterable {
        case token, color, shortcut

        var title: String {
            switch self {
            case .token: return "Token"
            case .color: return "Menu bar icon color"
            case .shortcut: return GlobalShortcutField.label
            }
        }
    }

    /// The line under a row's description: the failure of the color, the
    /// shortcut field's message (shown as Text size's out of range text is;
    /// DESIGN.md, "Global shortcut field").
    static func message(_ row: AccountRow, account: String, errors: [String: String], shortcuts: GlobalShortcutCenter) -> String? {
        switch row {
        case .token: return nil
        case .color: return errors["color:" + account]
        case .shortcut: return shortcuts.hints[account]?.text
        }
    }

    @ViewBuilder
    private func accountRow(_ row: AccountRow) -> some View {
        let message = Self.message(row, account: account.id, errors: model.errors, shortcuts: shortcuts)
        switch row {
        case .token:
            // Redrawn every few seconds so Checking… also goes away when the
            // check runs out of time (TokenChecks.limit) without an event.
            TimelineView(.periodic(from: .now, by: 5)) { _ in
                let checking = app.isChecking(account.id)
                let label = TokenState.label(account: account, keychain: app.keychain, checking: checking, now: app.now)
                Item(first: true) {
                    Label2(title: row.title, sub: TokenState.expiry(account))
                    Control {
                        if let label { StateText(label: label) }
                        if TokenState.canEdit(keychain: app.keychain) {
                            SettingsButton(title: "Edit…", enabled: !checking) { open(.editToken(account.id)) }
                        }
                    }
                }
            }
        case .color:
            SettingRow(title: row.title, sub: SettingsText.colorDetail, error: message) {
                Picker("", selection: Binding(get: { account.accountColor }, set: { model.setColor(account, $0) })) {
                    ForEach(AccountColor.allCases, id: \.self) { color in
                        Label {
                            Text(color.title)
                        } icon: {
                            Image(nsImage: Swatch.image(color))
                        }
                        .tag(color)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .fixedSize()
            }
        case .shortcut:
            SettingRow(title: row.title, sub: SettingsText.shortcutDetail, error: message) {
                GlobalShortcutField(center: shortcuts, account: account.id)
                    // A new field for another account: the old one's
                    // monitors go with it.
                    .id(account.id)
            }
        }
    }

    /// The segmented control at the top stays; under it Group order fills
    /// the rest of the height and the other tabs scroll when taller than
    /// the window (DESIGN.md, "Settings › Accounts").
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Spacer()
                AccountTabControl(selection: $model.accountTab)
                    .fixedSize()
                Spacer()
            }
            .padding(EdgeInsets(top: AccountsTab.pane.top, leading: AccountsTab.pane.leading, bottom: 10, trailing: AccountsTab.pane.trailing))
            if model.accountTab == .groupOrder {
                Section2(title: GroupOrderBox.title, detail: GroupOrderBox.detail) {
                    GroupOrderBox(settings: model, model: app.viewModel(account.id))
                        .id(account.id)
                        .frame(maxHeight: .infinity)
                }
                .frame(maxHeight: .infinity, alignment: .top)
                .padding(EdgeInsets(top: 0, leading: AccountsTab.pane.leading, bottom: AccountsTab.pane.bottom, trailing: AccountsTab.pane.trailing))
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) { tab }
                        .padding(EdgeInsets(top: 0, leading: AccountsTab.pane.leading, bottom: AccountsTab.pane.bottom, trailing: AccountsTab.pane.trailing))
                }
            }
        }
    }

    @ViewBuilder
    private var tab: some View {
        switch model.accountTab {
        case .account: accountTab
        case .owners: owners
        case .groupOrder: EmptyView()
        case .muted: muted
        }
    }

    /// Account, API usage and Remove.
    @ViewBuilder
    private var accountTab: some View {
        Section2(title: "Account") {
            ForEach(AccountRow.allCases, id: \.self) { row in
                accountRow(row)
            }
        }
        Section2(title: "API usage") {
            ForEach(Array(ApiUsageLine.lines(account.rateLimit).enumerated()), id: \.offset) { index, line in
                Item(first: index == 0) {
                    Label2(title: line.title, sub: line.detail)
                    Control {
                        Text(line.value)
                            .font(.system(size: 12).monospacedDigit())
                            .fontWeight(line.warn ? .semibold : .regular)
                            .foregroundColor(line.warn ? Palette.caution.color : Palette.text.color)
                            .lineLimit(1)
                            .fixedSize()
                    }
                }
            }
        }
        Section2(title: "Remove") {
            SettingRow(title: "Remove this account", sub: SettingsText.removeAccountDetail, error: model.errors["account:" + account.id], first: true) {
                SettingsButton(title: "Remove…", enabled: model.canRemoveAccount) { confirmRemove = true }
            }
        }
        .alert(SettingsText.removeAccountTitle(account.login), isPresented: $confirmRemove) {
            Button("Remove") { model.removeAccount(account) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(SettingsText.removeAccountDetail)
        }
    }

    private var muted: some View {
        Section2(title: "Muted") {
            MutedRow(model: model, account: account, kind: .repo, title: "Repositories", detail: SettingsText.mutedReposDetail, first: true)
            MutedRow(model: model, account: account, kind: .user, title: "Users", detail: SettingsText.mutedUsersDetail)
            MutedRow(model: model, account: account, kind: .pr, title: "Pull requests", detail: SettingsText.mutedPullRequestsDetail)
        }
    }

    private var owners: some View {
        Section2(title: "Owners") {
            ForEach(Array(account.owners.enumerated()), id: \.element.id) { index, owner in
                Button { model.select(.owner(account: account.id, owner: owner.id)) } label: {
                    Item(first: index == 0) {
                        Label2(title: owner.displayName, sub: owner.kindTitle)
                        Control { Text("\u{203A}").foregroundColor(Palette.secondary.color) }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            HStack {
                Spacer()
                SettingsButton(title: "Add owner…") { open(.addOwner(account.id)) }
            }
            .padding(EdgeInsets(top: 8, leading: 14, bottom: 8, trailing: 14))
            .overlay(alignment: .top) {
                if !account.owners.isEmpty { Rectangle().fill(Palette.border.color).frame(height: 1) }
            }
        }
    }
}

/// Group order (DESIGN.md, "Settings › Accounts", "Group order"): the order
/// of the groups of All for each value of Group by. At the left Owner,
/// Repository, Status and Involvement; at the right that value's groups,
/// dragged to reorder or moved to an end from a row's context menu. It
/// shows the current Group by first (Owner while it is None), on every
/// opening, for another account and on every `Group Order…`
/// (`SettingsModel.groupOrderPicked`). Both columns reach the bottom of the
/// tab and follow the window's height; the right list scrolls inside its
/// box. The account's changes (owners, new repositories) show at once.
/// Settings follows macOS: the selected value is in the accent color.
struct GroupOrderBox: View {
    static let title = "Group order"
    static let detail = "The order of the groups in All. Drag to reorder."
    static let sideWidth: CGFloat = 150
    /// A value at the left.
    static let sideRowHeight: CGFloat = 24
    /// A row of the right list as List draws it on macOS: its content of
    /// 20 points and List's 4 points above and below.
    static let rowHeight: CGFloat = 28
    static let rowContentHeight: CGFloat = 20
    /// The right list is never shorter than this many rows (and its 1 point
    /// border on each side).
    static let leastRows = 8
    static var leastListHeight: CGFloat { CGFloat(leastRows) * rowHeight + 2 }

    @ObservedObject var settings: SettingsModel
    @ObservedObject var model: AccountViewModel

    private var value: GroupBy { settings.groupOrderValue(groupBy: model.options.groupBy) }

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(GroupMenuRules.ordered, id: \.self) { item in
                    Button { settings.pickGroupOrder(item) } label: {
                        Text(item.title)
                            .font(.system(size: 12, weight: value == item ? .semibold : .regular))
                            .foregroundColor(value == item ? Palette.accent.color : Palette.text.color)
                            .padding(.horizontal, 8)
                            .frame(maxWidth: .infinity, minHeight: Self.sideRowHeight, alignment: .leading)
                            .background(RoundedRectangle(cornerRadius: 6).fill(value == item ? Palette.selection.color : .clear))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(value == item ? .isSelected : [])
                }
            }
            .padding(8)
            .frame(width: Self.sideWidth, alignment: .topLeading)
            .frame(maxHeight: .infinity, alignment: .top)
            .overlay(alignment: .trailing) { Rectangle().fill(Palette.border.color).frame(width: 1) }
            GroupOrderList(model: model, by: value, groups: model.groups(value))
                .frame(minHeight: Self.leastListHeight, maxHeight: .infinity)
                .padding(EdgeInsets(top: 8, leading: 12, bottom: 8, trailing: 12))
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }
}

/// One group order, its rows moved by dragging (List `onMove`) or by `Move
/// to Top` and `Move to Bottom` of a row's context menu, in a rounded box.
///
/// The drop line and the row separators run from the box's left edge to its
/// right edge (DESIGN.md, "Constants", "Group order"). AppKit draws the drop
/// line from 3 points left of the table to 11 points short of its right
/// edge, so the list is 11 points wider than the box and clipped by it, and
/// the table starts 3 points in; the scroller keeps inside the box. List's
/// own separators start at the row content (8 points into the row) and
/// never left of the table, as the row view clips them, so the list draws
/// its own in each row's background, from 3 points left of the row, with
/// the row view's clipping off.
struct GroupOrderList: View {
    @ObservedObject var model: AccountViewModel
    var by: GroupBy
    var groups: [GroupItem]

    var body: some View {
        GeometryReader { g in
            list.frame(width: g.size.width + 11, height: g.size.height)
        }
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Palette.border.color, lineWidth: 1))
        .accessibilityLabel("Order of " + by.title)
    }

    private var list: some View {
        List {
            ForEach(Array(groups.enumerated()), id: \.element.id) { index, group in
                HStack(spacing: 8) {
                    Text("\u{2261}").foregroundColor(Palette.tertiary.color)
                    Text(group.title).lineLimit(1)
                }
                .font(.system(size: 12))
                .frame(height: GroupOrderBox.rowContentHeight)
                .listRowSeparator(.hidden)
                // Under every row but the last, as List draws them.
                .listRowBackground(
                    VStack(spacing: 0) {
                        Spacer(minLength: 0)
                        if index < groups.count - 1 {
                            Rectangle().fill(Palette.border.color).frame(height: 1).padding(.leading, -3)
                        }
                    }
                    .background(RowUnclipper())
                )
                .contextMenu {
                    ForEach(GroupOrderMove.allCases, id: \.self) { move in
                        Button(move.title) { model.moveGroup(by, key: group.key, move) }
                            .disabled(!move.enabled(index, count: groups.count))
                    }
                }
            }
            .onMove { source, destination in model.moveGroups(by, from: source, to: destination) }
        }
        .listStyle(.plain)
        .environment(\.defaultMinListRowHeight, GroupOrderBox.rowHeight)
        .safeAreaPadding(.leading, 3)
        .contentMargins(.trailing, 11, for: .scrollIndicators)
    }
}

/// Lets the table row view that holds it draw outside its bounds.
struct RowUnclipper: NSViewRepresentable {
    final class Probe: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            var view = superview
            while let current = view, !(current is NSTableRowView) { view = current.superview }
            view?.clipsToBounds = false
        }
    }

    func makeNSView(context: Context) -> Probe { Probe() }
    func updateNSView(_ view: Probe, context: Context) {}
}

/// The color sample of the Menu bar icon color popup.
enum Swatch {
    static func image(_ color: AccountColor) -> NSImage {
        let image = NSImage(size: NSSize(width: 12, height: 12), flipped: false) { rect in
            let path = NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: 3, yRadius: 3)
            if let fill = color.nsColor {
                fill.setFill()
                path.fill()
            }
            NSColor.black.withAlphaComponent(0.12).setStroke()
            path.stroke()
            return true
        }
        return image
    }
}

// MARK: - Owner pane

struct OwnerPane: View {
    @ObservedObject var model: SettingsModel
    @ObservedObject var app: AppModel
    var account: Account
    var owner: Owner
    var copy: () -> Void
    @State private var confirmRemove = false

    /// One page, boxes from the top: Owner, Notifications, Events, Remove
    /// (DESIGN.md, "Settings › Accounts", rule 7). The right side scrolls
    /// when the page is taller than the window.
    var body: some View {
        ErrorText(text: model.errors["owner:" + owner.id])
        Section2(title: "Owner") {
            SettingRow(title: "Enabled", sub: SettingsText.enabledDetail, first: true) {
                Toggle("", isOn: Binding(get: { owner.enabled }, set: { model.setOwnerEnabled(owner, of: account, $0) }))
                    .toggleStyle(.switch).labelsHidden().controlSize(.small)
            }
        }
        Section2(title: "Notifications") {
            SettingRow(title: SettingsText.notifyTitle(owner.displayName), sub: SettingsText.notifyDetail, first: true) {
                Toggle("", isOn: Binding(get: { owner.notify }, set: { model.setOwnerNotify(owner, of: account, $0) }))
                    .toggleStyle(.switch).labelsHidden().controlSize(.small)
            }
            SettingRow(title: "Skip draft pull requests", sub: SettingsText.skipDraftsDetail) {
                Toggle("", isOn: Binding(get: { owner.skipDrafts }, set: { model.setSkipDrafts(owner, of: account, $0) }))
                    .toggleStyle(.switch).labelsHidden().controlSize(.small)
            }
        }
        Section2(title: "Events") {
            EventTable(cells: { model.cell(owner.id, $0) }, editable: true) { kind, column, on in
                model.setEvent(owner, of: account, kind, column, on)
            }
            .padding(EdgeInsets(top: 4, leading: 10, bottom: 8, trailing: 10))
            ErrorText(text: model.errors["events:" + owner.id]).padding(.horizontal, 14)
            SettingRow(title: "Copy table from another owner", sub: SettingsText.copyDetail) {
                SettingsButton(title: "Copy…", enabled: !model.otherOwners(of: owner.id, in: account).isEmpty, action: copy)
            }
        }
        Section2(title: "Remove") {
            SettingRow(title: "Remove this owner", sub: SettingsText.removeOwnerDetail, first: true) {
                SettingsButton(title: "Remove…") { confirmRemove = true }
            }
        }
        .alert(SettingsText.removeOwnerTitle(owner.displayName), isPresented: $confirmRemove) {
            Button("Remove") { model.removeOwner(owner, of: account) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(SettingsText.removeOwnerDetail)
        }
    }
}

/// The event table: List and Notify per kind, grouped. Checkboxes
/// only here (rule 2). Read only in the Copy sheet.
struct EventTable: View {
    var cells: (EventKind) -> EventCell
    var editable: Bool
    var set: (EventKind, EventColumn, Bool) -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Event").frame(maxWidth: .infinity, alignment: .leading)
                ForEach(EventColumn.allCases, id: \.self) { column in
                    Text(column.rawValue.capitalized).frame(width: 56)
                }
            }
            .font(.system(size: 11, weight: .semibold))
            .foregroundColor(Palette.secondary.color)
            .padding(EdgeInsets(top: 4, leading: 6, bottom: 4, trailing: 6))
            .overlay(alignment: .bottom) { Rectangle().fill(Palette.border.color).frame(height: 1) }
            ForEach(SettingsText.eventGroups, id: \.0) { group, kinds in
                Text(group)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(Palette.text.color)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(EdgeInsets(top: 7, leading: 6, bottom: 4, trailing: 6))
                    .background(Palette.settingsBackground.color.opacity(0.5))
                ForEach(kinds, id: \.self) { kind in
                    let cell = cells(kind)
                    HStack {
                        Text(SettingsText.eventTitle(kind)).frame(maxWidth: .infinity, alignment: .leading)
                        ForEach(EventColumn.allCases, id: \.self) { column in
                            mark(cell, kind, column).frame(width: 56)
                        }
                    }
                    .font(.system(size: 12))
                    .padding(EdgeInsets(top: 3, leading: 6, bottom: 3, trailing: 6))
                    .overlay(alignment: .top) { Rectangle().fill(Palette.border.color).frame(height: 1) }
                }
            }
        }
    }

    @ViewBuilder
    func mark(_ cell: EventCell, _ kind: EventKind, _ column: EventColumn) -> some View {
        let on = cell.value(column)
        if !SettingsModel.hasColumn(kind, column) {
            // My review's Notify (SettingsOwner.html): a dash, not a control.
            Text("\u{2013}")
                .foregroundColor(editable ? Palette.tertiary.color : Palette.secondary.color)
                .help(editable ? SettingsModel.noNotifyHelp : "")
                .accessibilityLabel(SettingsModel.noNotifyLabel)
        } else if editable {
            Toggle("", isOn: Binding(get: { on }, set: { set(kind, column, $0) }))
                .toggleStyle(.checkbox)
                .labelsHidden()
                .disabled(!SettingsModel.cellEnabled(cell, column))
        } else {
            Text(on ? "\u{2713}" : "\u{2013}")
                .fontWeight(on ? .semibold : .regular)
                .foregroundColor(on ? Palette.accent.color : Palette.secondary.color)
        }
    }
}

/// A Muted list (Settings.html, rule 4): the label and its description on
/// the left; on the right a framed list, below it a field with `Add`
/// (Enter adds too) and − for the selected row.
struct MutedRow: View {
    @ObservedObject var model: SettingsModel
    var account: Account
    var kind: MuteKind
    var title: String
    var detail: String
    var first = false
    @State private var selected: String?
    @State private var name = ""

    var body: some View {
        let entries = model.mutes(kind, of: account.id)
        let canAdd = model.canAddMute(kind, name, of: account.id)
        Item(first: first) {
            Label2(title: title, sub: detail, error: model.errors[SettingsModel.muteErrorKey(kind, account.id)])
                .frame(maxHeight: .infinity, alignment: .top)
            VStack(alignment: .leading, spacing: 6) {
                VStack(spacing: 0) {
                    ForEach(entries, id: \.self) { entry in
                        Text(entry)
                            .font(.system(size: 12))
                            .lineLimit(1)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(EdgeInsets(top: 4, leading: 10, bottom: 4, trailing: 10))
                            .background(selected == entry ? Palette.selection.color : Color.clear)
                            .contentShape(Rectangle())
                            .onTapGesture { selected = entry }
                            .overlay(alignment: .top) {
                                if entry != entries.first { Rectangle().fill(Palette.border.color).frame(height: 1) }
                            }
                    }
                }
                .frame(minHeight: 22, alignment: .top)
                .background(RoundedRectangle(cornerRadius: 6).fill(Palette.surface.color))
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(Palette.border.color, lineWidth: 1))
                HStack(spacing: 4) {
                    TextField("", text: $name)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 12))
                        .onSubmit(add)
                        .accessibilityLabel("Add to " + title)
                    SettingsButton(title: "Add", enabled: canAdd, action: add)
                    SettingsButton(title: "\u{2212}", enabled: selected.map(entries.contains) ?? false) {
                        if let selected {
                            model.removeMute(kind, selected, of: account)
                            self.selected = nil
                        }
                    }
                    .accessibilityLabel("Remove")
                }
            }
            .frame(width: 240)
        }
    }

    /// The field keeps the text until the daemon takes it.
    func add() {
        let sent = name
        model.addMute(kind, name, of: account) {
            if name == sent { name = "" }
        }
    }
}

// MARK: - Sheets

/// Add account and Edit… (Sheets.html). The field always shows dots; the
/// app never knows the saved token or its length.
struct TokenSheet: View {
    @StateObject var model: TokenSheetModel
    @ObservedObject var app: AppModel
    var close: () -> Void

    init(model: TokenSheetModel, app: AppModel, close: @escaping () -> Void) {
        _model = StateObject(wrappedValue: model)
        self.app = app
        self.close = close
    }

    var isAdd: Bool { model.mode == .add }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(model.title).font(.system(size: 13, weight: .semibold))
            Text(isAdd
                 ? "One classic token per account. The token's owner becomes the account. It reads notifications, pull requests and checks in every owner you add."
                 : "One classic token for this account. It reads notifications, pull requests and checks in every owner.")
                .font(.system(size: 11)).foregroundColor(Palette.secondary.color).fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 12) {
                    Label2(title: "1. Create a token on GitHub", sub: "Opens GitHub with the scopes filled in: repo, notifications, read:org.")
                    SettingsButton(title: "Create token…") { app.open(CreateTokenURL.classic) }
                }
                .padding(EdgeInsets(top: 10, leading: 12, bottom: 6, trailing: 12))
                Text(SettingsText.ssoNote).font(.system(size: 11)).foregroundColor(Palette.secondary.color)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(EdgeInsets(top: 0, leading: 12, bottom: 10, trailing: 12))
            }
            .background(RoundedRectangle(cornerRadius: 6).fill(Palette.surface.color))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(Palette.border.color, lineWidth: 1))
            VStack(alignment: .leading, spacing: 2) {
                Text("2. Paste the token and test it").font(.system(size: 12, weight: .semibold))
                Text(isAdd
                     ? "The field always shows dots. Test checks the token without saving it."
                     : "The field always shows dots. From Edit…, it holds the saved token; Test checks it as is, or paste a new one to replace it.")
                    .font(.system(size: 11)).foregroundColor(Palette.secondary.color).fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 8) {
                SecureField("", text: $model.token, prompt: Text(model.placeholder))
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { model.test() }
                SettingsButton(title: model.testing ? "Checking…" : "Test", enabled: model.canTest) { model.test() }
            }
            // The result list is there from the start, names faint until a
            // test fills it, so the sheet keeps its height (Sheets.html).
            VStack(spacing: 0) {
                ForEach(Array(model.resultRows.enumerated()), id: \.offset) { _, row in
                    HStack(spacing: 8) {
                        switch row {
                        case .placeholder(let label):
                            Text(label).foregroundColor(Palette.secondary.color).frame(maxWidth: .infinity, alignment: .leading)
                        case .result(let line):
                            Text(line.label).frame(maxWidth: .infinity, alignment: .leading)
                            Text(line.text).foregroundColor(tone(line.tone))
                            if let url = line.authorize {
                                SettingsButton(title: "Authorize…") { app.open(url) }
                            }
                        }
                    }
                    .font(.system(size: 12))
                    .frame(minHeight: 22)
                    .padding(EdgeInsets(top: 3, leading: 10, bottom: 3, trailing: 10))
                    .overlay(alignment: .top) { Rectangle().fill(Palette.border.color).frame(height: 1) }
                }
            }
            .background(RoundedRectangle(cornerRadius: 6).fill(Palette.surface.color))
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(Palette.border.color, lineWidth: 1))
            ErrorText(text: model.error)
            HStack(spacing: 8) {
                if model.showsSaveLater {
                    Text(SettingsText.saveLater).font(.system(size: 11)).foregroundColor(Palette.secondary.color)
                }
                Spacer()
                SettingsButton(title: "Cancel") {
                    model.cancel()
                    close()
                }
                SettingsButton(title: model.saving ? "Saving…" : "Save", primary: true, enabled: model.canSave) {
                    model.save { saved in if saved { close() } }
                }
            }
        }
        .padding(EdgeInsets(top: 16, leading: 18, bottom: 16, trailing: 18))
        .frame(width: 520)
        .background(Palette.settingsBackground.color)
    }

    func tone(_ tone: TestResultLine.Tone) -> Color {
        switch tone {
        case .good: return Palette.greenText.color
        case .bad: return Palette.orangeText.color
        case .caution: return Palette.caution.color
        case .neutral: return Palette.secondary.color
        }
    }
}

/// Add owner (Sheets.html).
struct AddOwnerSheet: View {
    @StateObject var model: AddOwnerModel
    var close: () -> Void

    init(model: AddOwnerModel, close: @escaping () -> Void) {
        _model = StateObject(wrappedValue: model)
        self.close = close
    }

    var body: some View {
        let typed = model.name.trimmingCharacters(in: .whitespaces)
        VStack(alignment: .leading, spacing: 12) {
            Text(SettingsText.addOwnerTitle(model.account?.login ?? "")).font(.system(size: 13, weight: .semibold))
            VStack(alignment: .leading, spacing: 2) {
                Text("Owner").font(.system(size: 12, weight: .semibold))
                Text("The login of an organization or a personal account.").font(.system(size: 11)).foregroundColor(Palette.secondary.color)
            }
            VStack(alignment: .leading, spacing: 4) {
                TextField("", text: $model.name)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { model.add(done: close) }
                ErrorText(text: model.error)
            }
            Text(SettingsText.addOwnerNote(typed))
                .font(.system(size: 11)).foregroundColor(Palette.secondary.color).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                SettingsButton(title: "Add Public instead", enabled: model.canAddPublic) { model.addPublic(done: close) }
                Spacer()
                SettingsButton(title: "Cancel", action: close)
                SettingsButton(title: model.busy ? "Adding…" : "Add", primary: true, enabled: model.canAdd) { model.add(done: close) }
            }
        }
        .padding(EdgeInsets(top: 16, leading: 18, bottom: 16, trailing: 18))
        .frame(width: 440)
        .background(Palette.settingsBackground.color)
    }
}

/// Copy table to … (SettingsOwner.html): the other owner's table read
/// only, and Copy.
struct CopySheet: View {
    @ObservedObject var settings: SettingsModel
    @ObservedObject var app: AppModel
    var accountId: String
    var ownerId: String
    var close: () -> Void
    @State private var from: String?
    @State private var table: [String: EventCell] = [:]
    @State private var copying = false

    var body: some View {
        let account = app.account(accountId)
        let owner = account?.owner(ownerId)
        let others = account.map { settings.otherOwners(of: ownerId, in: $0) } ?? []
        let source = others.first { $0.id == from }
        VStack(alignment: .leading, spacing: 12) {
            Text(SettingsText.copyTitle(owner?.displayName ?? "")).font(.system(size: 13, weight: .semibold))
            HStack(spacing: 12) {
                Label2(title: "Copy from", sub: source.map { "\($0.displayName)'s table:" })
                Control {
                    Picker("", selection: $from) {
                        ForEach(others) { Text($0.displayName).tag(Optional($0.id)) }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .fixedSize()
                }
            }
            EventTable(cells: { table[$0.rawValue] ?? EventCell(list: false, notify: false) }, editable: false) { _, _, _ in }
                .padding(EdgeInsets(top: 2, leading: 8, bottom: 6, trailing: 8))
                .background(RoundedRectangle(cornerRadius: 6).fill(Palette.surface.color))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(Palette.border.color, lineWidth: 1))
            Text(SettingsText.copyNote(owner?.displayName ?? "")).font(.system(size: 12)).foregroundColor(Palette.secondary.color)
            ErrorText(text: settings.errors["events:" + ownerId])
            HStack(spacing: 8) {
                Spacer()
                SettingsButton(title: "Cancel", action: close)
                SettingsButton(title: "Copy", primary: true, enabled: source != nil && owner != nil && !copying) {
                    guard let source, let owner, let account else { return }
                    copying = true
                    settings.copyTable(from: source, to: owner, of: account) { done in
                        copying = false
                        if done { close() }
                    }
                }
            }
        }
        .padding(EdgeInsets(top: 16, leading: 18, bottom: 16, trailing: 18))
        .frame(width: 540)
        .background(Palette.settingsBackground.color)
        .onAppear { if from == nil { from = others.first?.id } }
        .onChange(of: from) { _, id in load(id) }
        .task { load(from ?? others.first?.id) }
    }

    func load(_ id: String?) {
        guard let id, let account = app.account(accountId), let source = account.owner(id) else { return }
        Task {
            if let read = await settings.readTable(source, of: account) { table = read }
        }
    }
}
