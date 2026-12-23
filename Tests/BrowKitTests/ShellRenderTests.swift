// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import AppKit
import SwiftUI
import XCTest
@testable import GroveAppKit
import GroveCore
@testable import BrowKit

/// The panel's frame, for review: the switch with four sections at the narrowest width, and the
/// stage on every kind of screen, on its way there and arrived. Real controls, at real size.
/// Skipped unless `SHELL_RENDERS_DIR` is set. The pages themselves: `PanelPagesTests`.
@MainActor
final class ShellRenderTests: XCTestCase {
    private let now = MadeUpLimits.morning()

    private func folder() throws -> URL {
        guard let path = ProcessInfo.processInfo.environment["SHELL_RENDERS_DIR"], !path.isEmpty else {
            throw XCTSkip("set SHELL_RENDERS_DIR to render the panel's frame")
        }
        let out = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        return out
    }

    private static let desktop = Color(red: 0xF3 / 255, green: 0xE8 / 255, blue: 0xD2 / 255)

    /// The switch at 432 pt of room: with every number, with the ⌘ keys, searching, narrowed to an
    /// account, and in each section.
    func testRenderTheSwitch() throws {
        let out = try folder()
        let (world, notch) = try PanelPages.open(.projects, now: now)
        let panel = notch.controller
        panel.badges.projectsNeedYou = 12
        panel.badges.questions = NotchMark(needsYou: 3)
        panel.badges.agents = NotchMark(quiet: 2)
        let search = try XCTUnwrap(panel.sections.section(.projects) as? ProjectsSection).search
        let states: [(String, () -> Void)] = [
            ("switch-numbers", {}),
            ("switch-keys", { panel.model.showsKeys = true }),
            ("switch-search", { panel.model.showsKeys = false; search.open() }),
            ("switch-account", { search.close(); world.state.filter(account: "work") }),
            ("switch-questions", { world.state.filter(account: nil); panel.select(.questions) }),
            ("switch-agents", { panel.select(.agents) }),
        ]
        for (name, set) in states {
            set()
            let size = panel.model.frames.expanded.size
            try PanelPages.shoot(NotchRootView(model: panel.model).padding(.horizontal, 20).background(Self.desktop),
                                 size: CGSize(width: size.width + 40, height: size.height),
                                 settle: {}, to: out.appendingPathComponent("\(name).png"))
        }
    }

    /// The stage, arrived, on each screen: the whole screen with its menu bar and its Dock.
    func testRenderTheStage() throws {
        let out = try folder()
        for (name, screen) in [("14", MadeUpLimits.screen14), ("1280x800", NotchStageTests.small),
                               ("dock-left", NotchStageTests.dockAtTheSide), ("no-notch", MadeUpLimits.externalScreen)] {
            let (world, notch) = try PanelPages.open(.tree, now: now, screen: screen)
            try shoot(notch, on: screen, to: out.appendingPathComponent("stage-\(name).png"))
            withExtendedLifetime(world) {}
        }
    }

    /// The panel's own window while the outline springs to the stage and back: the page is at its
    /// final size throughout, and the black uncovers it. Off the screen; what moment each picture
    /// catches depends on how busy the Mac is.
    func testRenderTheWayToTheStage() async throws {
        let out = try folder()
        let (world, notch) = try PanelPages.open(.questions, now: now)
        let panel = notch.controller
        panel.reduceMotion = { false }
        let window = try XCTUnwrap(panel.host.window)
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        for (name, place) in [("grows", PanelPlace.tree(at: nil)), ("shrinks", nil)] as [(String, PanelPlace?)] {
            try await Task.sleep(nanoseconds: 1_000_000_000)
            if let place { panel.open(place) } else { _ = panel.handle(NotchKeyPress(command: .escape)) }
            for step in 1...6 {
                try await Task.sleep(nanoseconds: 50_000_000)
                let host = panel.host, bounds = host.bounds
                let rep = try XCTUnwrap(NSBitmapImageRep(
                    bitmapDataPlanes: nil, pixelsWide: Int(bounds.width), pixelsHigh: Int(bounds.height),
                    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                    colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
                rep.size = bounds.size
                host.cacheDisplay(in: bounds, to: rep)
                try XCTUnwrap(rep.representation(using: .png, properties: [:]))
                    .write(to: out.appendingPathComponent("stage-\(name)-\(step).png"))
            }
        }
        withExtendedLifetime(world) {}
    }

    private func shoot(_ notch: NotchRender, on screen: ScreenMetrics, to url: URL) throws {
        let visible = screen.visibleFrame ?? screen.frame
        let frames = notch.controller.model.frames
        let view = ZStack(alignment: .topLeading) {
            Self.desktop
            // The Dock.
            if visible.minY > screen.frame.minY {
                Rectangle().fill(Color.gray.opacity(0.5))
                    .frame(width: screen.frame.width, height: visible.minY - screen.frame.minY)
                    .offset(y: screen.frame.maxY - visible.minY)
            }
            if visible.minX > screen.frame.minX {
                Rectangle().fill(Color.gray.opacity(0.5)).frame(width: visible.minX - screen.frame.minX)
            }
            NotchRootView(model: notch.controller.model)
                .frame(width: frames.expanded.width, height: frames.expanded.height)
                .offset(x: frames.expanded.minX - screen.frame.minX, y: screen.frame.maxY - frames.expanded.maxY)
        }
        .frame(width: screen.frame.width, height: screen.frame.height)
        try PanelPages.shoot(view, size: screen.frame.size, settle: {}, to: url)
    }
}
