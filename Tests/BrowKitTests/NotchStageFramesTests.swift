// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import AppKit
import SwiftUI
import XCTest
@testable import BrowKit

/// What the panel's way to the stage costs with a heavy page in it: 400 cards and their lines, as a
/// large question tree has (`STAGE_CARDS` for another number). The main thread's own time, since
/// frames are lost to whatever else the Mac does. Skipped unless asked for: it puts the panel's window on the screen
/// for a few seconds, all but transparent and deaf to clicks, since macOS draws nothing for a
/// window that is off it.
///
///     STAGE_FRAMES=1 … -XCTest BrowKitTests.NotchStageFramesTests
@MainActor
final class NotchStageFramesTests: XCTestCase {
    func testTheFramesWhileThePanelGrows() async throws {
        guard ProcessInfo.processInfo.environment["STAGE_FRAMES"] == "1" else {
            throw XCTSkip("set STAGE_FRAMES=1 to measure the panel's frames")
        }
        _ = NSApplication.shared
        let now = MadeUpLimits.morning()
        let store = try MadeUpLimits.store(count: 3, now: now, appDir: Fixture.tempDir("stage-frames").path)
        let panel = NotchPanelController(store: store, clock: PanelClock(now: { now }), onExpandedChange: { _ in }, onSettings: {})
        panel.drivesWindow = false
        panel.reduceMotion = { false }
        let page = StubSection()
        page.preferredContentWidth = 560
        page.page = AnyView(HeavyPage())
        panel.sections.register(.questions, page)
        panel.show()
        defer { panel.hide() }
        let window = try XCTUnwrap(panel.host.window)
        window.alphaValue = 0.01
        window.ignoresMouseEvents = true
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        panel.openPinned(on: .questions)
        window.ignoresMouseEvents = true
        try await Task.sleep(nanoseconds: 1_500_000_000)

        let meter = FrameMeter(view: panel.host)
        for turn in 0..<8 {
            let grows = turn % 2 == 0
            meter.start()
            page.wantsStage = grows
            panel.sections.pageChanged()
            window.ignoresMouseEvents = true
            try await Task.sleep(nanoseconds: 700_000_000)
            print("stage \(grows ? "grows  " : "shrinks") \(meter.stop())")
            try await Task.sleep(nanoseconds: 400_000_000)
        }
    }
}

/// Cards on a canvas's worth of room, each a few views, with the lines between them.
private struct HeavyPage: View {
    static let cards = Int(ProcessInfo.processInfo.environment["STAGE_CARDS"] ?? "") ?? 400

    var body: some View {
        ZStack(alignment: .topLeading) {
            Path { path in
                for index in 0..<Self.cards {
                    path.move(to: Self.place(index / 4))
                    path.addQuadCurve(to: Self.place(index), control: CGPoint(x: 700, y: 400))
                }
            }
            .stroke(Color.white.opacity(0.2))
            ForEach(0..<Self.cards, id: \.self) { index in
                HStack(spacing: 5) {
                    Circle().fill(NotchTheme.cream).frame(width: 7, height: 7)
                    Text("checkout-redesign \(index)").font(.system(size: 9))
                    Text("\(index % 7)").font(.system(size: 8, weight: .bold))
                        .padding(.horizontal, 3).background(Capsule().fill(NotchTheme.needsYou.opacity(0.5)))
                }
                .padding(3)
                .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(NotchTheme.card()))
                .offset(x: Self.place(index).x, y: Self.place(index).y)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    static func place(_ index: Int) -> CGPoint { CGPoint(x: (index % 10) * 142, y: (index / 10) * 19) }
}

/// The display's frames, and how long the main thread worked in the turns between them.
@MainActor
private final class FrameMeter: NSObject {
    private var link: CADisplayLink?
    private var stamps: [CFTimeInterval] = []
    /// The main thread's time in each turn of its run loop, as the kernel counts it.
    private var busy: [CFTimeInterval] = []
    private var woke = FrameMeter.threadTime()
    private var observer: CFRunLoopObserver?
    private let view: NSView

    init(view: NSView) { self.view = view }

    func start() {
        stamps = []
        busy = []
        woke = Self.threadTime()
        link = view.displayLink(target: self, selector: #selector(tick))
        link?.add(to: .main, forMode: .common)
        let activities = CFRunLoopActivity.afterWaiting.rawValue | CFRunLoopActivity.beforeWaiting.rawValue
        // Last, after Core Animation's own commit in the same turn.
        observer = CFRunLoopObserverCreateWithHandler(nil, activities, true, CFIndex.max) { [weak self] _, activity in
            MainActor.assumeIsolated {
                guard let self else { return }
                let time = Self.threadTime()
                if activity == .afterWaiting { self.woke = time } else { self.busy.append(time - self.woke) }
            }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
    }

    nonisolated private static func threadTime() -> CFTimeInterval {
        Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)) / 1_000_000_000
    }

    @objc private func tick(_ link: CADisplayLink) { stamps.append(link.timestamp) }

    func stop() -> String {
        link?.invalidate()
        if let observer { CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes) }
        let gaps = zip(stamps.dropFirst(), stamps).map { ($0 - $1) * 1_000 }.sorted()
        let work = busy.map { $0 * 1_000 }.sorted()
        func text(_ value: Double?) -> String { String(format: "%.1f", value ?? 0) }
        return "frames \(stamps.count), gap median \(text(gaps.isEmpty ? nil : gaps[gaps.count / 2])) worst \(text(gaps.last)) ms, "
            + "main thread \(text(work.reduce(0, +))) ms in all, the longest turns \(work.suffix(3).reversed().map { text($0) })"
    }
}
