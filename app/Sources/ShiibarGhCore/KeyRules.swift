// What a key does while the popover or a window has the focus (DESIGN.md,
// "Keyboard" and "Search field"), without AppKit: the app reads the key
// code, the characters and the modifiers from the NSEvent and does what
// `KeyRules.decide` returns.

import Foundation

public enum KeyModifier: Hashable {
    case command, shift, option, control
}

/// One key press. `characters` is `charactersIgnoringModifiers`, which keeps
/// the effect of Shift: ⇧R reads "R" and ⌘+ (Shift-= on a US keyboard) "+".
public struct KeyPress: Equatable {
    public var keyCode: UInt16
    public var characters: String
    public var modifiers: Set<KeyModifier>

    public init(keyCode: UInt16 = 0, characters: String = "", modifiers: Set<KeyModifier> = []) {
        self.keyCode = keyCode
        self.characters = characters
        self.modifiers = modifiers
    }

    // Virtual key codes of the keys the popover reads (Carbon `kVK_*`).
    public static let escape: UInt16 = 53
    public static let downArrow: UInt16 = 125
    public static let upArrow: UInt16 = 126
    public static let returnKey: UInt16 = 36
    public static let enter: UInt16 = 76
    /// ⌫ (`kVK_Delete`).
    public static let delete: UInt16 = 51
    public static let leftArrow: UInt16 = 123
    public static let rightArrow: UInt16 = 124
}

public enum KeyInput: Equatable {
    case key(Key)
    /// ↓, or Esc in an empty field, in the search field: back to the list.
    case leaveSearch
    /// Esc in the search field with text: the text goes, the field keeps
    /// the keyboard.
    case clearSearch
    case textSize(TextSize.Change)
    /// ⌘R: Refresh, as the header's button (DESIGN.md, "Keyboard"); in the
    /// search field and the Dismissed list too.
    case refresh
    case quit
    /// The answer of the confirmation sheet (Dismiss or Remove): ⏎ its
    /// default button, Esc `Cancel`.
    case answerDismiss(Bool)
    /// Taken and dropped: the confirmation sheet shows.
    case ignore
    /// Not ours: the field types it, or the system handles it (Esc in a tab
    /// closes the popover).
    case pass
}

public enum KeyRules {
    /// `inDismissed`: the Dismissed list shows, where Esc goes back to the
    /// tab. `hasItems`: the list has an item to select, which ↓ in the
    /// search field goes to. `hasSelection`: something is selected, which Esc clears in a
    /// tab. `confirming`: a confirmation
    /// sheet (× or Remove) shows, which takes ⏎ and Esc; the list takes no
    /// other key. `composing`: the search field holds text not yet
    /// committed by an input method, which takes every key but ⌘Q (Esc
    /// cancels, the arrows choose, ⏎ commits), before the sheet too.
    public static func decide(
        _ press: KeyPress, inSearch: Bool, hasSearchText: Bool, inDismissed: Bool = false, hasSelection: Bool = false,
        confirming: Bool = false, hasItems: Bool = true, composing: Bool = false
    ) -> KeyInput {
        let mods = press.modifiers
        let chars = press.characters
        if mods == [.command] && chars == "q" { return .quit }
        if composing { return .pass }
        if confirming {
            guard mods.isEmpty else { return .ignore }
            switch press.keyCode {
            case KeyPress.returnKey, KeyPress.enter: return .answerDismiss(true)
            case KeyPress.escape: return .answerDismiss(false)
            default: return .ignore
            }
        }
        // ⌘C copies the field's own text in the search field.
        if mods == [.command] && chars == "c" { return inSearch ? .pass : .key(.copy) }
        // ⌘⌫: Remove from Dismissed in the Dismissed list, nothing in a tab; text editing
        // in the search field.
        if mods == [.command] && press.keyCode == KeyPress.delete {
            if inSearch { return .pass }
            return inDismissed ? .key(.removeFromDismissed) : .ignore
        }
        // ⌘ keys work in the search field too.
        if mods == [.command] || mods == [.command, .shift] {
            switch chars {
            case "=", "+": return .textSize(.larger)
            case "-": return .textSize(.smaller)
            case "0": return .textSize(.reset)
            case "f" where mods == [.command]: return .key(.find)
            case "r" where mods == [.command]: return .refresh
            // ⌘A selects the field's text in the search field.
            case "a" where mods == [.command]: return inSearch ? .pass : .key(.selectAll)
            case "1" where mods == [.command]: return .key(.tab(.all))
            case "2" where mods == [.command]: return .key(.tab(.review))
            case "3" where mods == [.command]: return .key(.tab(.mine))
            default: return .pass
            }
        }
        if inSearch {
            // Esc clears the text; with no text it leaves, an empty list
            // too (Esc closes the popover or goes back there, ⇧R reads the
            // hidden cards). ↓ leaves with or without text while the list
            // has an item to go to. ⇧R, I, D, W and ⌫ are text.
            guard mods.isEmpty else { return .pass }
            switch press.keyCode {
            case KeyPress.escape:
                return hasSearchText ? .clearSearch : .leaveSearch
            case KeyPress.downArrow: return hasItems ? .leaveSearch : .pass
            default: return .pass
            }
        }
        if mods == [.shift] {
            switch press.keyCode {
            case KeyPress.upArrow: return .key(.extend(up: true))
            case KeyPress.downArrow: return .key(.extend(up: false))
            default: return chars.lowercased() == "r" ? .key(.markAllRead) : .pass
            }
        }
        if mods == [.option] {
            switch press.keyCode {
            case KeyPress.upArrow: return .key(.reorder(up: true))
            case KeyPress.downArrow: return .key(.reorder(up: false))
            default: return .pass
            }
        }
        guard mods.isEmpty else { return .pass }
        switch press.keyCode {
        case KeyPress.upArrow: return .key(.up)
        case KeyPress.downArrow: return .key(.down)
        case KeyPress.returnKey, KeyPress.enter: return .key(.open)
        case KeyPress.delete: return .key(.delete)
        case KeyPress.leftArrow: return .key(.hideActivity)
        case KeyPress.rightArrow: return .key(.showActivity)
        case KeyPress.escape:
            if inDismissed { return .key(.back) }
            return hasSelection ? .key(.clearSelection) : .pass
        default:
            switch chars.lowercased() {
            // I, D and W (DESIGN.md, "Keyboard"); T is no key.
            case "i": return .key(.moveTo(.inbox))
            case "d": return .key(.moveTo(.doing))
            case "w": return .key(.moveTo(.waiting))
            default: return .pass
            }
        }
    }
}
