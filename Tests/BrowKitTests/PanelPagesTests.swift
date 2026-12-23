// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import AppKit
import SwiftUI
import XCTest
@testable import GroveAppKit
import GroveCore
@testable import BrowKit

/// Every page of the panel fits the width the panel gives it.
@MainActor
final class PanelPagesTests: XCTestCase {
    private let now = MadeUpLimits.morning()

    /// The screens Brow meets: a small external display, a 13" MacBook Air, a 14" MacBook Pro and
    /// an ordinary 1080p display.
    nonisolated static let screens: [ScreenMetrics] = [
        ScreenMetrics(frame: CGRect(x: 0, y: 0, width: 1024, height: 768), topLeftArea: nil, topRightArea: nil,
                      menuBarHeight: 24),
        OneWindowSessionsRenderTests.screen13, MadeUpLimits.screen14,
        ScreenMetrics(frame: CGRect(x: 0, y: 0, width: 1920, height: 1080), topLeftArea: nil, topRightArea: nil,
                      menuBarHeight: 24),
        // The 13" MacBook Air with Larger Text in its display settings.
        ScreenMetrics(frame: CGRect(x: 0, y: 0, width: 1024, height: 665), topLeftArea: CGRect(x: 0, y: 640, width: 447, height: 25),
                      topRightArea: CGRect(x: 577, y: 640, width: 447, height: 25), menuBarHeight: 25),
    ]

    /// Every page but Limits, its real controls in an offscreen window, needs no more than the
    /// width the panel gives it — on every screen, with a graph 46 lanes wide, branch names of 65
    /// characters and long repository names. What needs more is drawn centred and cut off on both
    /// sides, checkboxes and buttons included.
    ///
    /// Every width the panel gives a page on some screen is measured once. A page knows the screen by
    /// nothing else: its section knows its panel as a `NotchPresenting`, which has no size to ask for.
    func testEveryPageFitsTheWidthItIsGiven() throws {
        var cases: [(name: String, granted: CGFloat, page: PanelPages.Placed)] = []
        defer { for one in cases { one.page.close() } }
        var kept: [Any] = []
        for page in PanelPages.Page.allCases where page != .limits {
            let (world, notch) = try PanelPages.open(page, now: now, screen: Self.screens[0], ownWindow: false)
            notch.layOut()
            kept += [world, notch.controller]
            var widths: Set<CGFloat> = []
            for screen in Self.screens {
                notch.controller.screen = { screen }
                notch.controller.render()
                let layout = NotchShellLayout(frames: notch.controller.model.frames, showsSwitch: true, showEars: true)
                let granted = layout.contentWidth
                guard widths.insert(granted).inserted else { continue }
                let bare = try PanelPages.screen(page, world: world, notch: notch.controller)
                cases.append(("\(page) on \(Int(screen.frame.width)) pt", granted, PanelPages.Placed(world.state, screen: bare, granted: granted)))
            }
        }
        PanelPages.Placed.wait(for: cases.map(\.page))
        for one in cases { XCTAssertLessThanOrEqual(one.page.neededWidth, one.granted + 0.5, one.name) }
        withExtendedLifetime(kept) {}
    }

    /// The two forms with a branch picker in every repository's row fit the narrowest page too,
    /// where a picker as wide as its longest branch pushes the row out: the width they ask for
    /// hides that.
    func testTheBranchPickersLeaveTheFormsTheirWidth() throws {
        for page in [PanelPages.Page.settings, .createWorkspace] {
            let world = try PanelPages.world(page, now: now)
            XCTAssertLessThanOrEqual(PanelPages.neededWidth(world.state, granted: PageWidth.narrow),
                                     PageWidth.narrow + 0.5, "\(page)")
            withExtendedLifetime(world) {}
        }
    }

    /// Every page as the open panel draws it, real controls included, for review:
    ///
    ///     PANEL_PAGES_DIR=/path/to/renders PANEL_PAGES_SUFFIX=after …
    ///
    /// `PANEL_PAGES_SCREEN` is one of `screens` by its number, `PANEL_PAGES_SCALE` 1 for a display that is not Retina.
    func testRenderEveryPage() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let path = environment["PANEL_PAGES_DIR"], !path.isEmpty else {
            throw XCTSkip("set PANEL_PAGES_DIR to render the panel's pages")
        }
        let out = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let screen = environment["PANEL_PAGES_SCREEN"].flatMap(Int.init).map { Self.screens[$0] } ?? MadeUpLimits.screen14
        let scale = environment["PANEL_PAGES_SCALE"].flatMap(Double.init) ?? 2
        for page in PanelPages.Page.allCases {
            let (world, notch) = try PanelPages.open(page, now: now, screen: screen)
            var scan: Task<Void, Never>?
            if page == .stats {
                // A scan already under way makes the tab's own wait for it (as `DemoScreenshotTests` does).
                scan = Task { await world.state.refreshCodeStats(projectID: world.shopID) }
                for _ in 0..<100 where !world.state.isStatsScanning { await Task.yield() }
                world.state.isStatsScanning = false
            }
            XCTAssertEqual(notch.controller.model.tab, page.tab)
            let window = notch.controller.model.frames.expanded.size
            let view = NotchRootView(model: notch.controller.model)
                .padding(EdgeInsets(top: 0, leading: 40, bottom: 24, trailing: 40))
                .background(Color(red: 0xF3 / 255, green: 0xE8 / 255, blue: 0xD2 / 255))
            try PanelPages.shoot(view, size: CGSize(width: window.width + 80, height: window.height + 24),
                                 scale: scale, settle: { PanelPages.fillBranches(world.state) },
                                 to: out.appendingPathComponent("\(page.rawValue)-\(environment["PANEL_PAGES_SUFFIX"] ?? "after").png"))
            scan?.cancel()
            await scan?.value
        }
    }
}
