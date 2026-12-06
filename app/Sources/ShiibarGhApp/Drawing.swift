// The boards' icons and colors in AppKit and SwiftUI.

import AppKit
import Combine
import ShiibarGhCore
import SwiftUI

/// The generation of the system colors. The list's lines and controls keep
/// images drawn with resolved colors (ListCells.swift, `LineView.DrawKey`),
/// and a change of the system colors (an accessibility setting such as
/// Increase contrast) resolves the same appearance to other colors: each
/// change counts here, the lines take the count into their key, and every
/// view of the app's windows is drawn again. Apple documents
/// `systemColorsDidChangeNotification` as "sent when the system colors have
/// changed, such as through a system control panel interface"
/// (developer.apple.com, NSColor, checked 2026-11-17). The list's cached
/// images draw nothing in the accent color (only Settings uses it, through
/// SwiftUI), so the accent color is not part of the key. The light and
/// dark switch (`NSApp.effectiveAppearance`, observed as AppDelegate.swift
/// does) is counted as well, though each view also hears of it itself.
@MainActor
enum SystemColors {
    private(set) static var epoch = 0

    static let changed = PassthroughSubject<Void, Never>()
    private static var observers: [Any] = []

    /// Starts watching (once, at launch).
    static func watch() {
        guard observers.isEmpty else { return }
        observers.append(NotificationCenter.default.addObserver(
            forName: NSColor.systemColorsDidChangeNotification, object: nil, queue: .main
        ) { _ in MainActor.assumeIsolated { bump() } })
        observers.append(NSApp.observe(\.effectiveAppearance) { _, _ in
            DispatchQueue.main.async { bump() }
        })
        // The on buttons drawn by the app go gray in a window that is not
        // key: its views draw again when it gains or loses the key.
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { note in
                MainActor.assumeIsolated {
                    guard let window = note.object as? NSWindow else { return }
                    keyMayChange(window)
                }
            })
        }
        // `isKeyWindow` is false while the app is not active. AppKit can post
        // `didBecomeKeyNotification` for the popover before the activation
        // completes, and then posts no key notification when it does: the
        // activation is a key change for every window.
        for name in [NSApplication.didBecomeActiveNotification, NSApplication.didResignActiveNotification] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated {
                    for window in NSApp.windows { keyMayChange(window) }
                }
            })
        }
        observers.append(NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification, object: nil, queue: .main
        ) { note in
            MainActor.assumeIsolated {
                guard let window = note.object as? NSWindow else { return }
                drawnKey[ObjectIdentifier(window)] = nil
            }
        })
    }

    /// Whether each window was last drawn again as key.
    private static var drawnKey: [ObjectIdentifier: Bool] = [:]

    /// Draws the window's views again when its key state differs from the
    /// one they were last drawn again for.
    private static func keyMayChange(_ window: NSWindow) {
        let key = window.isKeyWindow
        let id = ObjectIdentifier(window)
        guard drawnKey[id] != key else { return }
        drawnKey[id] = key
        if let view = window.contentView?.superview ?? window.contentView { redraw(view) }
    }

    /// A change: the next drawing resolves the colors again.
    static func bump() {
        epoch += 1
        changed.send()
        for window in NSApp.windows {
            if let view = window.contentView?.superview ?? window.contentView { redraw(view) }
        }
    }

    private static func redraw(_ view: NSView) {
        view.needsDisplay = true
        for subview in view.subviews { redraw(subview) }
    }
}
