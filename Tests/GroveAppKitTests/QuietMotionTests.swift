// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import AppKit
import SwiftUI
import XCTest
@testable import GroveAppKit

@MainActor
final class QuietMotionTests: XCTestCase {
    func testAgesAreReadAgainOnlyWhileTheyAreShown() {
        let start = Date(timeIntervalSinceReferenceDate: 100)
        let shown = Array(WhileShowing(every: 5, true).entries(from: start, mode: .normal).prefix(3))
        XCTAssertEqual(shown, [start, start.addingTimeInterval(5), start.addingTimeInterval(10)])
        XCTAssertEqual(Array(WhileShowing(every: 5, false).entries(from: start, mode: .normal)), [start])
    }

    func testTheArcTurnsByItselfAndStopsWhenAsked() throws {
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 40, height: 40), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let view = TurningArcView(frame: CGRect(x: 0, y: 0, width: 12, height: 12))
        view.isTurning = true
        XCTAssertNil(view.arc.animation(forKey: "turn"), "not before it is in a window")
        window.contentView?.addSubview(view)
        view.layoutSubtreeIfNeeded()
        let turn = try XCTUnwrap(view.arc.animation(forKey: "turn") as? CABasicAnimation)
        XCTAssertEqual(turn.duration, 1.6)
        XCTAssertEqual(turn.repeatCount, .infinity)
        // Its stroke reaches from the top, clockwise, over three quarters of the circle.
        let box = try XCTUnwrap(view.arc.path?.boundingBoxOfPath)
        XCTAssertEqual(box, CGRect(x: 0, y: 0, width: 12, height: 12))
        XCTAssertEqual(view.arc.path?.currentPoint.x ?? -1, 0, accuracy: 0.01)
        view.isTurning = false
        XCTAssertNil(view.arc.animation(forKey: "turn"))
        view.isTurning = true
        view.removeFromSuperview()
        XCTAssertNil(view.arc.animation(forKey: "turn"), "nothing turns that nobody can see")
    }

    /// The page says something new all day. In a real window, which stands beside every screen.
    func testALineThatChangesLeavesNothingBehind() throws {
        final class Line: ObservableObject { @Published var number = 10 }
        struct Page: View {
            @ObservedObject var line: Line
            var body: some View {
                Text("sync is next, about 10:\(line.number), then \(line.number % 9) more").font(.system(size: 11.5)).foregroundStyle(.white)
                    .contentTransition(.changes).animation(.easeOut(duration: 0.2), value: line.number)
            }
        }
        _ = NSApplication.shared
        let line = Line()
        let window = NSWindow(contentRect: CGRect(x: -4000, y: -4000, width: 400, height: 40), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: Page(line: line))
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        func change() {
            line.number += 1
            RunLoop.main.run(until: Date().addingTimeInterval(0.25))
        }
        for _ in 0..<2 { change() }
        let before = mstats().bytes_used
        for _ in 0..<8 { change() }
        XCTAssertLessThan(Double(mstats().bytes_used) - Double(before), 20_000_000)
    }

    /// Six sessions at work in an open panel: the window hosting them is laid out when something
    /// changes and not for the turning arcs. In a real, transparent window in a corner of the screen.
    func testTheWindowDoesNotWakeForTheArcs() throws {
        guard ProcessInfo.processInfo.environment["QUIET_MOTION"] == "1" else {
            throw XCTSkip("set QUIET_MOTION=1 to count the display cycles of a real window")
        }
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.main, "a display to draw on")
        func cycles(_ content: some View) -> Int {
            let host = CountingHost(rootView: content.environment(\.groveIsShowing, true))
            let window = NSWindow(contentRect: CGRect(origin: screen.frame.origin, size: CGSize(width: 60, height: 140)),
                                  styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.isOpaque = false
            window.backgroundColor = .clear
            window.alphaValue = 0.01
            window.ignoresMouseEvents = true
            window.contentView = host
            window.orderFrontRegardless()
            defer { window.orderOut(nil) }
            RunLoop.main.run(until: Date().addingTimeInterval(0.5))
            let before = host.layouts
            RunLoop.main.run(until: Date().addingTimeInterval(3))
            return host.layouts - before
        }
        // As the arc was drawn before: what this display does with a schedule that is not paused.
        let scheduled = cycles(TimelineView(.animation(minimumInterval: 1.0 / 30)) { context in
            Circle().trim(from: 0, to: 0.75).stroke(.white).rotationEffect(.degrees(context.date.timeIntervalSinceReferenceDate * 225))
        })
        let turned = cycles(VStack { ForEach(0..<6, id: \.self) { _ in SessionStatusGlyph(status: .working) } })
        print("display cycles in 3 s: \(scheduled) with a schedule, \(turned) with six arcs")
        guard scheduled > 30 else { throw XCTSkip("the display is asleep") }
        XCTAssertLessThanOrEqual(turned, 3)
    }
}

/// A hosting view that counts its layout passes: one per display cycle that updates it.
private final class CountingHost<Content: View>: NSHostingView<Content> {
    private(set) var layouts = 0

    override func layout() {
        super.layout()
        layouts += 1
    }
}
