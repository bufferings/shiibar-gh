import AppKit
@testable import ShiibarGhCore
import XCTest

/// The menu bar image drawn into a bitmap for the light and the dark menu
/// bar: the glyph takes the account's system color resolved for that
/// appearance, None takes black or white, the dot takes the color it is
/// given (the unread blue), and the marks are cut out of the glyph.
@MainActor
final class MenuBarImageTests: XCTestCase {
    func render(_ image: NSImage, dark: Bool) throws -> NSBitmapImageRep {
        let rep = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 52, pixelsHigh: 44, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ))
        rep.size = NSSize(width: MenuBarImage.width, height: MenuBarImage.height)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        image.draw(in: NSRect(x: 0, y: 0, width: MenuBarImage.width, height: MenuBarImage.height))
        NSGraphicsContext.restoreGraphicsState()
        return rep
    }

    /// The opaque pixels' colors in sRGB.
    func inks(_ rep: NSBitmapImageRep) -> [NSColor] {
        var out: [NSColor] = []
        for x in 0..<rep.pixelsWide {
            for y in 0..<rep.pixelsHigh {
                if let c = rep.colorAt(x: x, y: y), c.alphaComponent > 0.95, let s = c.usingColorSpace(.sRGB) { out.append(s) }
            }
        }
        return out
    }

    func close(_ a: NSColor, _ b: NSColor) -> Bool {
        abs(a.redComponent - b.redComponent) + abs(a.greenComponent - b.greenComponent) + abs(a.blueComponent - b.blueComponent) < 0.12
    }

    func resolved(_ color: NSColor, dark: Bool) -> NSColor {
        var out = color
        NSAppearance(named: dark ? .darkAqua : .aqua)!.performAsCurrentDrawingAppearance {
            out = color.usingColorSpace(.sRGB)!
        }
        return out
    }

    func testTheGlyphTakesTheSystemColorOfTheAppearance() throws {
        for dark in [false, true] {
            let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)!
            let image = MenuBarImage.make(color: .red, marks: MenuBarMarks(dot: false, triangle: false), appearance: appearance)
            XCTAssertFalse(image.isTemplate, "a template would lose the tint")
            let inks = inks(try render(image, dark: dark))
            XCTAssertGreaterThan(inks.count, 20)
            let red = resolved(.systemRed, dark: dark)
            XCTAssertTrue(inks.allSatisfy { close($0, red) }, "dark=\(dark)")
        }
    }

    func testNoneIsBlackInLightAndWhiteInDark() throws {
        for dark in [false, true] {
            let image = MenuBarImage.make(color: .none, marks: MenuBarMarks(dot: false, triangle: false), appearance: NSAppearance(named: dark ? .darkAqua : .aqua)!)
            let want: NSColor = dark ? .white : .black
            let inks = inks(try render(image, dark: dark))
            XCTAssertGreaterThan(inks.count, 20)
            XCTAssertTrue(inks.allSatisfy { close($0, want.usingColorSpace(.sRGB)!) }, "dark=\(dark)")
        }
    }

    func testTheMarksAreDrawn() throws {
        let appearance = NSAppearance(named: .aqua)!
        let plain = inks(try render(MenuBarImage.make(color: .blue, marks: MenuBarMarks(dot: false, triangle: false), appearance: appearance), dark: false))
        let marked = inks(try render(MenuBarImage.make(color: .blue, marks: MenuBarMarks(dot: true, triangle: true), appearance: appearance), dark: false))
        // The dot is the fixed unread blue (systemBlue), the same as the
        // blue account color, so only the marked image has it in quantity.
        let dot = MenuBarImage.dotColor(for: appearance)
        XCTAssertTrue(close(dot, resolved(.systemBlue, dark: false)), "systemBlue, not the accent color")
        XCTAssertFalse(marked.contains { close($0, .black.usingColorSpace(.sRGB)!) }, "no number in the menu bar text color")
        let yellow = NSColor(srgbRed: 1, green: 0.8, blue: 0, alpha: 1)
        XCTAssertFalse(plain.contains { close($0, yellow) })
        XCTAssertGreaterThan(marked.filter { close($0, yellow) }.count, 10, "the warning sign is yellow whatever the account color")
        XCTAssertGreaterThan(marked.filter { close($0, dot) }.count, 10, "the dot")
    }

    /// The dot is drawn in the color the image is made with (the status
    /// item's look keeps the same color).
    func testTheDotTakesTheColorGiven() throws {
        let appearance = NSAppearance(named: .aqua)!
        let purple = NSColor(srgbRed: 0.584, green: 0.239, blue: 0.588, alpha: 1)
        let orange = NSColor(srgbRed: 0.969, green: 0.510, blue: 0.106, alpha: 1)
        for dot in [purple, orange] {
            let image = MenuBarImage.make(color: .none, marks: MenuBarMarks(dot: true, triangle: false), appearance: appearance, dot: dot)
            let inks = inks(try render(image, dark: false))
            XCTAssertGreaterThan(inks.filter { close($0, dot) }.count, 10, "\(dot)")
        }
        XCTAssertEqual(MenuBarImage.components(purple).count, 4)
    }
}
