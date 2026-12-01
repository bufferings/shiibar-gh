// The palette as AppKit and SwiftUI colors, and which appearance a surface
// uses (DESIGN.md, "UI": the Appearance setting, System following the Mac).
//
// The grounds, the lines, the text grays, the selection and the unread
// blue are system colors (DESIGN.md, "Colors"), resolved for the
// appearance they are drawn in, with the same expressions as shiibar-cc's
// surfaces. The SDK's NSColor.h describes `labelColor` as the "foreground
// color for static text", `secondaryLabelColor` for "secondary static
// text" and `separatorColor` as "used for separators between sections of
// content" (checked in the macOS SDK headers, 2026-11-17). Only Settings
// uses the user's accent color (`controlAccentColor`); the list surfaces,
// the Group menu's rows and the list's confirmation sheets draw controls
// and selection in the label color, and the unread marks are a fixed blue.

import AppKit
import SwiftUI

extension RGB {
    public var nsColor: NSColor { NSColor(srgbRed: red, green: green, blue: blue, alpha: 1) }
}

/// A color role in AppKit and in SwiftUI: the AppKit color, resolved when
/// drawn, or a SwiftUI color given for it.
public struct Tone: Equatable {
    public let nsColor: NSColor
    public let color: Color

    public init(_ nsColor: NSColor, swiftUI: Color? = nil) {
        self.nsColor = nsColor
        color = swiftUI ?? Color(nsColor: nsColor)
    }

    /// A color that is `light` in the light appearance and `dark` in the
    /// dark one, each worked out when the color is resolved.
    public init(light: @escaping () -> NSColor, dark: @escaping () -> NSColor) {
        self.init(NSColor(name: nil) { appearance in appearance.isDark ? dark() : light() })
    }

    public static func == (lhs: Tone, rhs: Tone) -> Bool { lhs.nsColor == rhs.nsColor }

    /// The color as drawn in the light or dark appearance, in sRGB (tests
    /// and the menu bar image's key).
    public func resolved(dark: Bool) -> NSColor {
        var color = NSColor.clear
        NSAppearance(named: SurfaceAppearance.named(dark: dark))?.performAsCurrentDrawingAppearance {
            color = nsColor.usingColorSpace(.sRGB) ?? nsColor
        }
        return color
    }
}

extension Palette {
    // MARK: Grounds and lines

    /// The list's ground in the popover and the window: a shade off the
    /// system backgrounds, so the cards stand out on light and on dark
    /// (shiibar-cc's list ground).
    public static let background = Tone(
        light: { NSColor.controlBackgroundColor.blended(withFraction: lightGroundGray, of: .systemGray) ?? .windowBackgroundColor },
        dark: { darkGround }
    )
    /// The share of gray in the light ground (shiibar-cc's value): dark
    /// enough that the white cards read against it, with the heading bands
    /// darker still.
    public static let lightGroundGray: CGFloat = 0.10
    private static var darkGround: NSColor {
        NSColor.windowBackgroundColor.blended(withFraction: 0.3, of: .black) ?? .windowBackgroundColor
    }
    /// A card, and the fields and boxes on the list's ground: the control
    /// background on light; on dark, white at 0.10 over the ground, made
    /// opaque because the card's text is drawn into an image of its own
    /// (shiibar-cc draws the same veil translucent).
    public static let surface = Tone(
        light: { .controlBackgroundColor },
        dark: { over(darkGround, white: darkSurfaceWhite) }
    )

    /// The white of a card over the dark ground (shiibar-cc's value): on
    /// dark the ground, the band and the card get lighter in that order.
    public static let darkSurfaceWhite: CGFloat = 0.10

    /// White at `white` alpha composited over `ground` in sRGB, as the
    /// translucent veil would draw (`blended(withFraction:of:)` mixes in
    /// another space and comes out lighter).
    private static func over(_ ground: NSColor, white: CGFloat) -> NSColor {
        guard let g = ground.usingColorSpace(.sRGB) else { return ground }
        func mix(_ c: CGFloat) -> CGFloat { c * (1 - white) + white }
        return NSColor(srgbRed: mix(g.redComponent), green: mix(g.greenComponent), blue: mix(g.blueComponent), alpha: 1)
    }
    /// The ground of Settings and of the sheets.
    public static let settingsBackground = Tone(.windowBackgroundColor)
    /// Every border and dividing line but a card's outer border.
    public static let border = Tone(.separatorColor)
    /// A card's outer border (DESIGN.md, "Colors"): twice the separator,
    /// black at 0.20 on light, white at 0.24 on dark; no NSColor has it.
    public static let cardBorder = Tone(NSColor(name: nil) { appearance in
        appearance.isDark ? NSColor.white.withAlphaComponent(cardBorderAlpha.dark) : NSColor.black.withAlphaComponent(cardBorderAlpha.light)
    })
    public static let cardBorderAlpha: (light: CGFloat, dark: CGFloat) = (0.20, 0.24)

    // MARK: Text and icons

    public static let text = Tone(.labelColor)
    public static let secondary = Tone(.secondaryLabelColor)
    public static let tertiary = Tone(.tertiaryLabelColor)
    public static let quaternary = Tone(.quaternaryLabelColor)
    /// The search field's placeholder, and its clear button.
    public static let placeholder = Tone(.placeholderTextColor)

    // MARK: Fills

    /// A section's or a group's band heading: a gray veil over the list's
    /// ground (shiibar-cc's values).
    public static let band = Tone(NSColor(name: nil) { appearance in
        NSColor.systemGray.withAlphaComponent(appearance.isDark ? bandAlpha.dark : bandAlpha.light)
    })
    /// The band's opacity of system gray on light and on dark.
    public static let bandAlpha: (light: CGFloat, dark: CGFloat) = (0.12, 0.08)
    /// A hovered icon button and a key chip of the key hints: system gray
    /// at 0.16.
    public static let fill = Tone(NSColor(name: nil) { _ in NSColor.systemGray.withAlphaComponent(0.16) })
    /// The ground of an app-drawn button that is on or selected (DESIGN.md,
    /// "Colors", "On and selected buttons": the selected display mode, the
    /// open Dismissed button, the pin on, the Filter row's toggles on, the
    /// chosen part of the Muted segment, the Group button while its menu is
    /// open): the user's accent color, under a white glyph (`onGlyph`). A
    /// button that is off has no ground and its glyph in the secondary
    /// label color.
    public static let onFill = Tone(NSColor(name: nil) { _ in .controlAccentColor }, swiftUI: .accentColor)
    /// The glyph of an app-drawn button that is on or selected, on `onFill`.
    public static let onGlyph = Tone(.white)
    /// The on ground and glyph by whether the window is key: in a window
    /// that is not key, system gray at 0.32 under a label-colored glyph,
    /// as macOS draws its own controls there without the accent color.
    public static func onFill(key: Bool) -> Tone { key ? onFill : onFillInactive }
    public static func onGlyph(key: Bool) -> Tone { key ? onGlyph : text }
    static let onFillInactive = Tone(NSColor(name: nil) { _ in NSColor.systemGray.withAlphaComponent(0.32) })
    /// The selected tab's underline: the accent color, system gray in a
    /// window that is not key.
    public static func tabLine(key: Bool) -> Tone { key ? accent : tabLineInactive }
    static let tabLineInactive = Tone(.systemGray)
    /// The hover over a Filter row control (Main.html `.fx .fi.hov`): a
    /// light shade over its look, black at 0.05 on light, white at 0.06 on
    /// dark.
    public static let hoverShade = Tone(NSColor(name: nil) { appearance in
        appearance.isDark ? NSColor.white.withAlphaComponent(0.06) : NSColor.black.withAlphaComponent(0.05)
    })

    // MARK: Unread

    /// The unread marks (DESIGN.md, "Colors"): the dots of rows, cards,
    /// "+ N more PRs" and a card's "+ N more", the dot of the line of
    /// hidden unread pull requests under the Filter row and the menu bar
    /// icon's dot. systemBlue, not the user's accent
    /// color, so an unread dot keeps one meaning and never takes the green,
    /// red or orange of a state.
    public static let unread = Tone(.systemBlue)

    // MARK: Settings

    /// The user's accent color: in Settings (DESIGN.md, "Colors": Settings
    /// follows macOS) the selected tab, the default buttons of Settings and
    /// its sheets, ✓ of the Events table and the Global shortcut field while
    /// recording; on the list surfaces the selected tab's underline
    /// (`tabLine`).
    public static let accent = Tone(NSColor(name: nil) { _ in .controlAccentColor }, swiftUI: .accentColor)
    /// Settings only: the selected tab and the selected row of its lists,
    /// a pale accent tint.
    public static let selection = Tone(
        NSColor(name: nil) { _ in NSColor.controlAccentColor.withAlphaComponent(0.16) }, swiftUI: Color.accentColor.opacity(0.16)
    )

    // MARK: Selection and controls

    /// The marks drawn by the app on the list surfaces and on the list's
    /// confirmation sheets (the text buttons, the tabs' unread counts, the
    /// drag marks: the insertion line, a drop target's frame and the count
    /// of dragged cards; the checked `Don't ask again`, the tint of
    /// standard controls): the user's accent color (DESIGN.md, "Colors"),
    /// whether the window is key or not.
    public static let control = Tone(NSColor(name: nil) { _ in .controlAccentColor }, swiftUI: .accentColor)

    /// The selection on the list surfaces (DESIGN.md, "Colors",
    /// "Selection"): a veil over a selected card's heading (the whole card
    /// in the Dismissed list, every card of several selected), a row or
    /// item in a card, a heading, `+ N more PRs` and a drop target. The
    /// accent color at 0.16 while the list takes the keys; the system's
    /// unemphasized selection color while it does not (its window is not
    /// key, or the search field has the keyboard). No ring round a card
    /// and no line beside a heading.
    public static func cardSelection(active: Bool) -> Tone { active ? selectionActive : selectionInactive }
    public static func rowSelection(active: Bool) -> Tone { active ? selectionActive : selectionInactive }
    static let selectionActive = Tone(accentTint(0.16))
    static let selectionInactive = Tone(.unemphasizedSelectedContentBackgroundColor)

    static func accentTint(_ alpha: CGFloat) -> NSColor {
        NSColor(name: nil) { _ in NSColor.controlAccentColor.withAlphaComponent(alpha) }
    }

    /// A destructive default button (`Remove` of the Remove confirmation;
    /// DESIGN.md, "Dismissed list", "Remove from Dismissed"): systemRedColor.
    public static let destructive = Tone(.systemRed)

    // MARK: Bands

    /// The warning band: a light system yellow veil under label-colored
    /// text.
    public static let warningBand = Tone(NSColor(name: nil) { _ in NSColor.systemYellow.withAlphaComponent(0.18) })
    /// The failure band of an operation: the same with system red, set
    /// apart from the warning band.
    public static let failureBand = Tone(NSColor(name: nil) { _ in NSColor.systemRed.withAlphaComponent(0.14) })

    /// `searchMatch` with its alpha for the appearance it is drawn in.
    public static let searchMatchColor: NSColor = {
        let rgb = searchMatch
        let light = NSColor(srgbRed: rgb.red, green: rgb.green, blue: rgb.blue, alpha: searchMatchAlpha.light)
        let dark = NSColor(srgbRed: rgb.red, green: rgb.green, blue: rgb.blue, alpha: searchMatchAlpha.dark)
        return NSColor(name: nil) { appearance in appearance.isDark ? dark : light }
    }()
}

extension NSAppearance {
    public var isDark: Bool { bestMatch(from: [.darkAqua, .aqua]) == .darkAqua }
}

extension Shade {
    /// A color that follows the light or dark appearance it is drawn in.
    public var nsColor: NSColor {
        let light = self.light.nsColor
        let dark = self.dark.nsColor
        return NSColor(name: nil) { appearance in appearance.isDark ? dark : light }
    }

    public var color: Color { Color(nsColor: nsColor) }
}

extension AccountColor {
    /// DESIGN.md, "Account colors": the macOS system colors, which Apple
    /// documents as adapting to vibrancy and accessibility settings
    /// (NSColor.systemRed, "Returns a color object for red that
    /// automatically adapts to vibrancy and accessibility settings"). None
    /// has no color: the icon takes the menu bar's own and the dot the text
    /// color.
    public var nsColor: NSColor? {
        switch self {
        case .none: return nil
        case .red: return .systemRed
        case .orange: return .systemOrange
        case .yellow: return .systemYellow
        case .green: return .systemGreen
        case .blue: return .systemBlue
        case .purple: return .systemPurple
        }
    }

    /// Whether the account name has its dot before it (the popover's and
    /// the window's header, the account list of Settings): every color but
    /// None, which has neither the dot nor its room (DESIGN.md, "Account
    /// color").
    public var showsDot: Bool { self != .none }

    /// The dot before the account name: the color, or the text color.
    public var dotColor: Color {
        nsColor.map { Color(nsColor: $0) } ?? Palette.text.color
    }
}

extension Account {
    /// An unknown color reads as None.
    public var accountColor: AccountColor { color.value ?? .none }
}

public enum SurfaceAppearance {
    /// Dark or light for the popover, the window and Settings: the setting
    /// when it is Light or Dark, the Mac's own when it is System.
    public static func isDark(setting: AppAppearance, systemDark: Bool) -> Bool {
        switch setting {
        case .system: return systemDark
        case .light: return false
        case .dark: return true
        }
    }

    /// The appearance set on each surface. Set explicitly, never inherited:
    /// a popover inherits from the view it is anchored to, and a status
    /// item's button carries the menu bar's appearance, which macOS picks
    /// for the wallpaper rather than for the app.
    public static func named(dark: Bool) -> NSAppearance.Name {
        dark ? .darkAqua : .aqua
    }
}
