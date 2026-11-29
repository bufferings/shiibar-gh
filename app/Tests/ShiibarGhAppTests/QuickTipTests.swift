// The icon buttons' tooltip (QuickTip): it shows after its own short delay,
// not sooner, and goes when the pointer leaves. The pointer is followed by
// an AppKit tracking area (HoverTracking.swift), which keeps reporting
// after a key is typed into a text field, and which takes no click.

import AppKit
import ShiibarGhCore
import SwiftUI
import XCTest

@MainActor
final class QuickTipTests: XCTestCase {
    func testTheTipShowsAfterItsDelayAndGoesOnCancel() {
        XCTAssertLessThanOrEqual(QuickTip.delay, 0.5)
        XCTAssertGreaterThanOrEqual(QuickTip.delay, 0.3)
        let owner = QuickTip.Owner()
        QuickTip.schedule("Dismiss", owner: owner, appearance: nil)
        XCTAssertFalse(QuickTip.isShown, "not at once")
        let early = expectation(description: "before the delay")
        DispatchQueue.main.asyncAfter(deadline: .now() + QuickTip.delay / 2) {
            XCTAssertFalse(QuickTip.isShown)
            early.fulfill()
        }
        wait(for: [early], timeout: 2)
        let shown = expectation(description: "after the delay")
        DispatchQueue.main.asyncAfter(deadline: .now() + QuickTip.delay) {
            XCTAssertTrue(QuickTip.isShown)
            shown.fulfill()
        }
        wait(for: [shown], timeout: 2)
        QuickTip.cancel(owner: QuickTip.Owner())
        XCTAssertTrue(QuickTip.isShown, "another button's cancel leaves it")
        QuickTip.cancel(owner: owner)
        XCTAssertFalse(QuickTip.isShown)
    }

    func testTheTrackingViewReportsEnterAndExitAndTakesNoClick() throws {
        var reports: [Bool] = []
        let root = Button {} label: { Color.gray.frame(width: 80, height: 40) }
            .buttonStyle(.plain)
            .onPointerHover { reports.append($0) }
        let host = NSHostingView(rootView: root)
        host.frame = NSRect(x: 0, y: 0, width: 80, height: 40)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: true)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        func find(_ view: NSView) -> HoverTrackingView? {
            (view as? HoverTrackingView) ?? view.subviews.lazy.compactMap(find).first
        }
        let tracker = try XCTUnwrap(find(host))
        tracker.updateTrackingAreas()
        let options = try XCTUnwrap(tracker.trackingOptions)
        XCTAssertTrue(options.isSuperset(of: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect]))
        XCTAssertEqual(tracker.convert(tracker.bounds, to: host).size, CGSize(width: 80, height: 40), "the whole view")

        func event(_ type: NSEvent.EventType) throws -> NSEvent {
            try XCTUnwrap(NSEvent.enterExitEvent(
                with: type, location: NSPoint(x: 40, y: 20), modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, trackingNumber: 0, userData: nil
            ))
        }
        tracker.mouseEntered(with: try event(.mouseEntered))
        tracker.mouseEntered(with: try event(.mouseEntered))
        tracker.mouseExited(with: try event(.mouseExited))
        XCTAssertEqual(reports, [true, false], "enter once, then exit")
        tracker.mouseEntered(with: try event(.mouseEntered))
        window.contentView = nil
        XCTAssertEqual(reports, [true, false, true, false], "leaving the window while inside is an exit")

        XCTAssertNil(tracker.hitTest(NSPoint(x: 40, y: 20)))
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        let hit = host.hitTest(NSPoint(x: 40, y: 20))
        XCTAssertFalse(hit is HoverTrackingView, "clicks reach the SwiftUI view")
    }

    /// The ⌄ button shows no tooltip (its menu opens under it with the
    /// pointer still on it); another header button shows its tooltip
    /// (DESIGN.md, "Screens").
    func testTheMoreButtonShowsNoTooltip() throws {
        func enter(_ view: some View) throws -> (host: NSHostingView<AnyView>, window: NSWindow) {
            let host = NSHostingView(rootView: AnyView(view))
            host.frame = NSRect(x: 0, y: 0, width: 24, height: 24)
            let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: true)
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            func all(_ view: NSView) -> [HoverTrackingView] {
                ((view as? HoverTrackingView).map { [$0] } ?? []) + view.subviews.flatMap(all)
            }
            let trackers = all(host)
            XCTAssertFalse(trackers.isEmpty)
            let entered = try XCTUnwrap(NSEvent.enterExitEvent(
                with: .mouseEntered, location: NSPoint(x: 12, y: 12), modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, trackingNumber: 0, userData: nil
            ))
            for tracker in trackers { tracker.mouseEntered(with: entered) }
            return (host, window)
        }
        func shownAfterTheDelay() -> Bool {
            RunLoop.main.run(until: Date().addingTimeInterval(QuickTip.delay + 0.2))
            return QuickTip.isShown
        }
        QuickTip.cancel()
        let more = try enter(MenuIconButton(icon: BoardIcons.chevron, label: "More", items: []))
        XCTAssertFalse(shownAfterTheDelay(), "no tooltip on ⌄")
        _ = more.window
        let settings = try enter(HeaderButton(icon: BoardIcons.settings, size: 16, label: "Settings") {})
        XCTAssertTrue(shownAfterTheDelay(), "another header button shows its tooltip")
        QuickTip.cancel()
        _ = settings.window
    }

    /// A press while the tip waits stops it: a button whose action opens
    /// another window keeps the pointer on it, and the tip would show after
    /// the delay and stay. The press watch (a local event monitor, which
    /// sees only events the app's own loop takes, so it is not driven here)
    /// starts with the schedule, not with the tip shown, and a press cancels.
    func testAPressStopsAWaitingTip() {
        QuickTip.cancel()
        XCTAssertFalse(QuickTip.watchesPresses)
        let owner = QuickTip.Owner()
        QuickTip.schedule("Settings", owner: owner, appearance: nil)
        XCTAssertFalse(QuickTip.isShown)
        XCTAssertTrue(QuickTip.watchesPresses, "presses are watched while the tip waits")
        QuickTip.cancel()
        RunLoop.main.run(until: Date().addingTimeInterval(QuickTip.delay + 0.2))
        XCTAssertFalse(QuickTip.isShown, "the waiting tip does not show")
        XCTAssertFalse(QuickTip.watchesPresses)
    }
}
