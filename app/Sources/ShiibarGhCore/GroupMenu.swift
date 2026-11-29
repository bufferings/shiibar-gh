// The Group menu of All (DESIGN.md, "All", "Group menu"): the sections
// Group by, Then by and Sort by, each a list of values with ✓ on the
// current one, and `Group Order…`, which opens Group order in Settings ›
// Accounts. A choice applies at once and the menu stays open.

import Foundation

public enum GroupMenuRules {
    /// One value of a section.
    public struct Row: Equatable {
        public var title: String
        public var checked: Bool
        public var enabled: Bool

        public init(title: String, checked: Bool, enabled: Bool) {
            self.title = title
            self.checked = checked
            self.enabled = enabled
        }
    }

    /// A section of the menu, in order.
    public enum Section: Int, CaseIterable, Equatable {
        case groupBy, thenBy, sortBy

        /// The section header.
        public var title: String {
            switch self {
            case .groupBy: return "Group by"
            case .thenBy: return "Then by"
            case .sortBy: return "Sort by"
            }
        }

        public var count: Int {
            switch self {
            case .groupBy, .thenBy: return GroupBy.allCases.count
            case .sortBy: return SortOrder.allCases.count
            }
        }
    }

    /// The last item: Group order in Settings › Accounts.
    public static let groupOrderTitle = "Group Order\u{2026}"

    /// Every value of Group by, ✓ on the current one.
    public static func groupBy(_ options: ListOptions) -> [Row] {
        GroupBy.allCases.map { Row(title: $0.title, checked: $0 == options.groupBy, enabled: true) }
    }

    /// Every value of Then by, ✓ on the current one; the value of Group by
    /// cannot be chosen, and while Group by is None no value can (✓ on
    /// None).
    public static func thenBy(_ options: ListOptions) -> [Row] {
        GroupBy.allCases.map { value in
            Row(title: value.title, checked: value == options.thenBy, enabled: options.groupBy != .none && value != options.groupBy)
        }
    }

    /// Recent activity and Recently added, ✓ on the current one.
    public static func sortBy(_ options: ListOptions) -> [Row] {
        SortOrder.allCases.map { Row(title: $0.title, checked: $0 == options.sort, enabled: true) }
    }

    public static func rows(_ section: Section, _ options: ListOptions) -> [Row] {
        switch section {
        case .groupBy: return groupBy(options)
        case .thenBy: return thenBy(options)
        case .sortBy: return sortBy(options)
        }
    }

    /// The options after choosing the value at `index` of `section`
    /// (Group by equal to the current Then by sets Then by to None,
    /// `ListOptions.setGroupBy`). A value that cannot be chosen changes
    /// nothing.
    public static func choose(_ section: Section, _ index: Int, in options: ListOptions) -> ListOptions {
        guard rows(section, options).indices.contains(index), rows(section, options)[index].enabled else { return options }
        var next = options
        switch section {
        case .groupBy: next.setGroupBy(GroupBy.allCases[index])
        case .thenBy: next.setThenBy(GroupBy.allCases[index])
        case .sortBy: next.sort = SortOrder.allCases[index]
        }
        return next
    }

    /// The value of Group order that Settings shows first: the current
    /// Group by, or Owner while it is None.
    public static func groupOrderStart(_ groupBy: GroupBy) -> GroupBy {
        groupBy == .none ? .owner : groupBy
    }

    /// The four values with a group order, in the order Settings lists them.
    public static let ordered: [GroupBy] = [.owner, .repository, .status, .involvement]
}

/// `Move to Top` and `Move to Bottom` of a row's context menu in Group
/// order (DESIGN.md, "Settings › Accounts", "Group order").
public enum GroupOrderMove: CaseIterable {
    case top, bottom

    public var title: String {
        switch self {
        case .top: return "Move to Top"
        case .bottom: return "Move to Bottom"
        }
    }

    /// Off for the group already at that end.
    public func enabled(_ index: Int, count: Int) -> Bool {
        guard index >= 0, index < count else { return false }
        switch self {
        case .top: return index > 0
        case .bottom: return index < count - 1
        }
    }

    /// The `onMove` destination that puts the row at that end.
    public func destination(count: Int) -> Int {
        switch self {
        case .top: return 0
        case .bottom: return count
        }
    }
}
