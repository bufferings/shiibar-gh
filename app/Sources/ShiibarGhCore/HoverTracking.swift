// The pointer over a SwiftUI view, through an AppKit tracking area: the
// tooltips (QuickTip) and the hover looks of the surfaces and Settings.
//
// SwiftUI's `.onHover` stops reporting in a window once a key has been
// typed into a text field of that window (a minimal app with a TextField
// and a hovered view shows it on macOS 27.2), so the tooltips and the hover
// grounds would stop after a search. A tracking area of the window's own
// (`NSTrackingArea` with `.mouseEnteredAndExited`, `.activeAlways` and
// `.inVisibleRect`, NSTrackingArea.h) keeps reporting. The view that owns
// it never takes a click (`hitTest(_:)` answers nil), so presses still
// reach the SwiftUI view under it.

import AppKit
import SwiftUI

/// The view that reports the pointer entering and leaving its bounds.
public final class HoverTrackingView: NSView {
    /// True on entering, false on leaving (and on leaving the window while
    /// inside).
    public var report: (Bool) -> Void = { _ in }
    public private(set) var inside = false
    private var area: NSTrackingArea?

    public override func hitTest(_ point: NSPoint) -> NSView? { nil }

    public override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area { removeTrackingArea(area) }
        let next = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(next)
        area = next
    }

    /// The tracking area, for tests.
    public var trackingOptions: NSTrackingArea.Options? { area?.options }

    public override func mouseEntered(with event: NSEvent) { set(true) }
    public override func mouseExited(with event: NSEvent) { set(false) }

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { set(false) }
    }

    private func set(_ value: Bool) {
        guard value != inside else { return }
        inside = value
        report(value)
    }
}

private struct HoverTracker: NSViewRepresentable {
    var report: (Bool) -> Void

    func makeNSView(context: Context) -> HoverTrackingView {
        let view = HoverTrackingView()
        view.report = report
        return view
    }

    func updateNSView(_ view: HoverTrackingView, context: Context) {
        view.report = report
    }
}

extension View {
    /// `.onHover` through an AppKit tracking area (see the top of this
    /// file): `report` gets true when the pointer enters the view and false
    /// when it leaves.
    public func onPointerHover(_ report: @escaping (Bool) -> Void) -> some View {
        background(HoverTracker(report: report).allowsHitTesting(false))
    }
}
