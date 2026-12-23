// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import AppKit
import SwiftUI
import XCTest
import GroveAppKit
import GroveCore
@testable import BrowKit

/// A page that takes the stage: the panel is nearly the whole screen, the same outline in the same
/// window, pinned while it is, and small again once closed. The panel is never ordered in and the
/// pointer is the test's own.
@MainActor
final class NotchStageTests: XCTestCase {
    private let now = MadeUpLimits.morning()
    private let onStrip = NSPoint(x: 756, y: 966)
    /// Below the small panel on the 14" screen and inside the stage, and outside both.
    private let onStageOnly = NSPoint(x: 100, y: 500)
    private let away = NSPoint(x: 8, y: 500)

    /// 1280 × 800 without a notch, the Dock at the bottom.
    static let small = ScreenMetrics(frame: CGRect(x: 0, y: 0, width: 1280, height: 800), topLeftArea: nil,
                                             topRightArea: nil, menuBarHeight: 24,
                                             visibleFrame: CGRect(x: 0, y: 70, width: 1280, height: 706))
    /// The 14" screen with the Dock on its left.
    static let dockAtTheSide = ScreenMetrics(frame: MadeUpLimits.screen14.frame,
                                                     topLeftArea: MadeUpLimits.screen14.topLeftArea,
                                                     topRightArea: MadeUpLimits.screen14.topRightArea,
                                                     menuBarHeight: 33, notchHeight: 32,
                                                     visibleFrame: CGRect(x: 80, y: 0, width: 1432, height: 949))
    /// Wider than the host's usual width, left of and below the first screen's origin.
    static let wide = ScreenMetrics(frame: CGRect(x: -3440, y: -200, width: 3440, height: 1440), topLeftArea: nil,
                                            topRightArea: nil, menuBarHeight: 24,
                                            visibleFrame: CGRect(x: -3440, y: -130, width: 3440, height: 1346))

    private func controller(screen: ScreenMetrics = MadeUpLimits.screen14, pet: Bool = false) throws
        -> (panel: NotchPanelController, page: StubSection, pet: PetController?) {
        let store = try MadeUpLimits.store(count: 2, now: now, appDir: Fixture.tempDir("notch-stage").path)
        let pet = pet ? PetController(store: store, petStore: PetStore(directory: try Fixture.tempDir("notch-stage-pet").path),
                                      senses: false, defaults: UserDefaults(suiteName: "brow-notch-stage-\(UUID().uuidString)")!) : nil
        let panel = NotchPanelController(store: store, clock: PanelClock(now: { [now] in now }), pet: pet,
                                         onExpandedChange: { _ in }, onSettings: {})
        panel.drivesWindow = false
        panel.screen = { screen }
        panel.now = { [now] in now }
        panel.reduceMotion = { false }
        let page = StubSection()
        panel.sections.register(.questions, page)
        panel.show()
        addTeardownBlock { @MainActor in panel.hide() }
        return (panel, page, pet)
    }

    private func take(_ stage: Bool, _ page: StubSection, in panel: NotchPanelController) {
        page.wantsStage = stage
        panel.sections.pageChanged()
    }

    private func settle(until condition: () -> Bool, within seconds: TimeInterval = 30) async {
        let deadline = Date().addingTimeInterval(seconds)
        while !condition(), Date() < deadline { try? await Task.sleep(nanoseconds: 10_000_000) }
    }

    private func pause(_ seconds: TimeInterval) async { try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)) }

    private func window(_ panel: NotchPanelController) throws -> NSWindow { try XCTUnwrap(panel.host.window) }

    // MARK: - How large it is

    /// 24 pt from both sides or from a Dock there, 12 pt above a Dock at the bottom, on the notch's
    /// axis, on every kind of screen.
    func testTheStageLeavesItsMarginsOnEveryScreen() {
        for (screen, size) in [
            (MadeUpLimits.screen14, CGSize(width: 1464, height: 900)),
            (Self.small, CGSize(width: 1232, height: 718)),
            (MadeUpLimits.externalScreen, CGSize(width: 1872, height: 1068)),
            (Self.dockAtTheSide, CGSize(width: 1304, height: 970)),
            (Self.wide, CGSize(width: 3392, height: 1358)),
        ] {
            let stage = NotchGeometry.stage(on: screen)
            XCTAssertEqual(stage, size)
            let frames = NotchGeometry.frames(for: screen, expandedHeight: stage.height, expandedWidth: stage.width)
            let black = frames.expanded.insetBy(dx: frames.flare, dy: 0)
            let visible = screen.visibleFrame ?? screen.frame
            XCTAssertEqual(black.midX, NotchGeometry.axis(of: screen))
            XCTAssertGreaterThanOrEqual(black.minX, visible.minX + 24)
            XCTAssertLessThanOrEqual(black.maxX, visible.maxX - 24)
            XCTAssertEqual(black.maxY, screen.frame.maxY)
            XCTAssertEqual(black.minY, visible.minY + 12)
        }
    }

    // MARK: - One outline, in one window

    /// The window makes room in the turn the page changes, before the outline grows; the page has the
    /// stage's size at once.
    func testTheWindowIsTheStagesAtOnceAndThePanelsAfterTheSpring() async throws {
        let (panel, page, _) = try controller()
        panel.openPinned(on: .questions)
        let window = try window(panel)
        let small = panel.model.frames.expanded
        let turns = panel.model.pageTurns

        take(true, page, in: panel)
        XCTAssertTrue(panel.model.onStage)
        XCTAssertEqual(panel.model.frames.expanded.size, CGSize(width: 1476, height: 900), "the stage and the flares")
        XCTAssertEqual(window.frame, panel.model.frames.expanded)
        XCTAssertEqual(panel.model.pageTurns, turns + 1, "on the spring")
        XCTAssertNil(panel.model.stageFade)

        take(false, page, in: panel)
        XCTAssertEqual(panel.model.frames.expanded, small)
        XCTAssertEqual(window.frame.size, CGSize(width: 1476, height: 900), "the outline is still shrinking")
        XCTAssertEqual(panel.model.pageTurns, turns + 2)
        await settle(until: { window.frame == small })
        XCTAssertEqual(window.frame, small)
    }

    /// The host is as wide as the widest page, on a screen wider than most too, and stays where it is.
    func testTheHostIsWiderThanTheStageOnEveryScreen() throws {
        for screen in [MadeUpLimits.screen14, Self.small, MadeUpLimits.externalScreen, Self.wide] {
            let (panel, page, _) = try controller(screen: screen)
            panel.openPinned(on: .questions)
            let window = try window(panel)
            func onScreen() -> CGRect { window.convertToScreen(panel.host.convert(panel.host.bounds, to: nil)) }
            let before = onScreen()
            take(true, page, in: panel)
            XCTAssertGreaterThanOrEqual(panel.host.frame.width, panel.model.frames.expanded.width)
            XCTAssertEqual(onScreen().midX, before.midX)
            XCTAssertEqual(onScreen().maxY, before.maxY)
            XCTAssertEqual(onScreen().width, before.width)
        }
    }

    /// The pet's zones and the strip's readouts know nothing of the stage.
    func testThePetAndTheStripStayWhereTheyAre() throws {
        let (panel, page, pet) = try controller(pet: true)
        let layer = try XCTUnwrap(pet).layer
        panel.openPinned(on: .questions)
        let zones = try XCTUnwrap(layer.zones), docks = layer.dock.changes, size = panel.model.petSize
        func strip() throws -> Data {
            let renderer = ImageRenderer(content: NotchRootView(model: panel.model).environment(\.colorScheme, .dark))
            renderer.scale = 2
            let image = try XCTUnwrap(renderer.cgImage)
            let crop = CGRect(x: image.width / 2 - 389, y: 0, width: 778, height: 64)
            return try XCTUnwrap(NSBitmapImageRep(cgImage: try XCTUnwrap(image.cropping(to: crop)))
                .representation(using: .png, properties: [:]))
        }
        layer.now = { 9 }
        let before = try strip()
        take(true, page, in: panel)
        XCTAssertEqual(layer.zones, zones)
        XCTAssertEqual(layer.dock.changes, docks)
        XCTAssertEqual(panel.model.petSize, size)
        XCTAssertEqual(try strip(), before)
    }

    /// A page is laid out at the stage's size once: never at the panel's own first, and not at the
    /// sizes the outline has on its way.
    func testAPageIsLaidOutAtItsOwnSizeOnly() async throws {
        let (panel, page, _) = try controller()
        final class Sizes: @unchecked Sendable { var seen: [CGSize] = [] }
        let sizes = Sizes()
        panel.openPinned(on: .questions)
        let window = try window(panel)
        window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        page.page = AnyView(Color.clear.onGeometryChange(for: CGSize.self, of: { $0.size }) { sizes.seen.append($0) })
        panel.host.layoutSubtreeIfNeeded()
        await pause(0.1)
        sizes.seen = []
        take(true, page, in: panel)
        let deadline = Date().addingTimeInterval(1)
        while Date() < deadline {
            panel.host.layoutSubtreeIfNeeded()
            await pause(0.016)
        }
        let layout = NotchShellLayout(frames: panel.model.frames, showsSwitch: true, showEars: true)
        XCTAssertEqual(layout.contentSize, CGSize(width: 1436, height: 900 - 78 - 8 - 42))
        XCTAssertEqual(sizes.seen, [layout.contentSize])
    }

    /// The black hangs from the screen's edge in every frame, there and back: the window has its new
    /// height long before the outline does.
    func testTheOutlineHangsFromTheEdgeAllTheWay() async throws {
        let (panel, page, _) = try controller()
        panel.openPinned(on: .questions)
        let window = try window(panel)
        window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        await pause(0.8)
        // The few points looked at, beside the notch's axis at the very top. To draw the whole host took
        // longer than the outline takes to get there, and most looks came after it.
        let host = panel.host, top = CGRect(x: host.bounds.midX + 6, y: 0, width: 8, height: 8)
        XCTAssertTrue(host.isFlipped, "its top edge is at 0")
        let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: top))
        for stage in [true, false] {
            take(stage, page, in: panel)
            let settled = Date().addingTimeInterval(NotchPanelController.closeSettle)
            var looks = 0
            while looks < 12 || Date() < settled {
                await pause(0.03)
                rep.bitmapData?.update(repeating: 0, count: rep.bytesPerPlane)
                host.cacheDisplay(in: top, to: rep)
                let colour = try XCTUnwrap(rep.colorAt(x: rep.pixelsWide / 2, y: 2))
                XCTAssertEqual(colour.alphaComponent, 1, "\(stage ? "growing" : "shrinking")")
                looks += 1
            }
        }
    }

    /// The footer goes with the outline's bottom edge, there and back: it does not wait at the end for
    /// the black, nor stand in the middle of it.
    func testTheFooterMovesWithTheOutline() async throws {
        let (panel, page, _) = try controller()
        final class Seen: @unchecked Sendable { var bottoms: [CGFloat] = [] }
        let seen = Seen()
        page.footer = AnyView(Text("stub").onGeometryChange(for: CGFloat.self, of: { $0.frame(in: .named(NotchShellView.space)).maxY }) {
            seen.bottoms.append($0)
        })
        panel.openPinned(on: .questions)
        let window = try window(panel)
        window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        await pause(0.8)
        let small = try XCTUnwrap(seen.bottoms.last)
        // A busy Mac may draw no frame in the middle of one spring.
        var between = (there: 0, back: 0)
        for _ in 0..<5 where between.there == 0 || between.back == 0 {
            for stage in [true, false] {
                seen.bottoms = []
                take(stage, page, in: panel)
                let far = NotchGeometry.stage(on: MadeUpLimits.screen14).height - panelBottomGap(small, panel)
                await settle(until: { seen.bottoms.last.map { abs($0 - (stage ? far : small)) < 0.5 } ?? false })
                XCTAssertEqual(try XCTUnwrap(seen.bottoms.last), stage ? far : small, accuracy: 0.5)
                let count = seen.bottoms.filter { $0 > small + 10 && $0 < far - 10 }.count
                if stage { between.there += count } else { between.back += count }
            }
        }
        XCTAssertGreaterThan(between.there, 0, "it was at the stage's bottom at once")
        XCTAssertGreaterThan(between.back, 0, "it was at the panel's bottom at once")
    }

    /// From the small panel's footer text to the panel's bottom edge.
    private func panelBottomGap(_ bottom: CGFloat, _ panel: NotchPanelController) -> CGFloat { panel.model.petSize.height - bottom }

    // MARK: - Pinned while it is

    /// However it got there: the pin button only says so, and the pointer leaving does nothing.
    func testTheStageIsPinnedAndThePointerLeavingDoesNothing() async throws {
        let (panel, page, _) = try controller()
        panel.openPinned(on: .questions)
        panel.unpin()
        take(true, page, in: panel)
        XCTAssertTrue(panel.model.pinned)
        XCTAssertTrue(panel.canBecomeKey)
        panel.pointerMoved(to: onStageOnly)
        XCTAssertFalse(try window(panel).ignoresMouseEvents, "the canvas has its clicks")
        panel.pointerMoved(to: away)
        await pause(NotchPanelController.collapseDelay + 0.3)
        XCTAssertTrue(panel.model.expanded)
    }

    /// A click in another app closes it; opened again it is the same page. Closed, its window is the
    /// small one: nothing invisible lies over the screen.
    func testClosedItIsSmallAndItOpensOnTheSamePage() async throws {
        let (panel, page, _) = try controller()
        panel.openPinned(on: .questions)
        let small = panel.model.frames.expanded
        take(true, page, in: panel)
        panel.dismiss(.outsideClick)
        XCTAssertFalse(panel.model.expanded)
        XCTAssertFalse(panel.model.pinned)
        XCTAssertTrue(try window(panel).ignoresMouseEvents)
        XCTAssertEqual(try window(panel).frame.height, 900, "through the closing spring")
        await settle(until: { (try? self.window(panel).frame) == small })
        XCTAssertEqual(try window(panel).frame, small)
        XCTAssertFalse(panel.model.onStage)

        panel.openPinned(on: panel.remembered)
        XCTAssertEqual(panel.model.tab, .questions)
        XCTAssertTrue(panel.model.onStage)
        XCTAssertEqual(try window(panel).frame.height, 900)
    }

    /// The pointer that only passes over the strip does not cover the screen; one that rests there
    /// opens the page it left, pinned. The stage's whole area does not hold the notch shut.
    func testAHoverOpensTheStageOnlyWhenThePointerRests() async throws {
        let (panel, page, _) = try controller()
        panel.openPinned(on: .questions)
        take(true, page, in: panel)
        panel.dismiss(.outsideClick)
        await settle(until: { !panel.model.onStage })
        panel.pointerMoved(to: onStageOnly)

        panel.pointerMoved(to: onStrip)
        XCTAssertFalse(panel.model.expanded, "not at once")
        panel.pointerMoved(to: onStageOnly)
        await pause(NotchPanelController.stageDelay + 0.2)
        XCTAssertFalse(panel.model.expanded, "it only passed")

        panel.pointerMoved(to: onStrip)
        await settle(until: { panel.model.expanded })
        XCTAssertTrue(panel.model.expanded)
        XCTAssertTrue(panel.model.onStage)
        XCTAssertTrue(panel.model.pinned)
    }

    /// Esc is the page's first; at its root it closes.
    func testEscapeGivesTheStageBackFirst() throws {
        let (panel, page, _) = try controller()
        panel.openPinned(on: .questions)
        take(true, page, in: panel)
        page.popsOnEscape = true
        XCTAssertTrue(panel.handle(NotchKeyPress(command: .escape)))
        XCTAssertTrue(panel.model.expanded)
    }

    /// The switch moves to a section of the usual size and back.
    func testAnotherSectionGivesTheStageBack() throws {
        let (panel, page, _) = try controller()
        panel.openPinned(on: .questions)
        take(true, page, in: panel)
        panel.select(.limits)
        XCTAssertFalse(panel.model.onStage)
        XCTAssertEqual(panel.model.frames.expanded.width, 472)
        panel.select(.questions)
        XCTAssertTrue(panel.model.onStage)
    }

    // MARK: - Displays

    /// The display changes under a large panel: it takes the new one's stage, at once.
    func testAnotherDisplayWhileLarge() throws {
        let (panel, page, _) = try controller()
        panel.openPinned(on: .questions)
        take(true, page, in: panel)
        for screen in [Self.small, Self.wide, Self.dockAtTheSide] {
            panel.screen = { screen }
            panel.relayout()
            let stage = NotchGeometry.stage(on: screen)
            let frames = panel.model.frames
            XCTAssertEqual(frames.expanded.width, stage.width + 2 * frames.flare)
            XCTAssertEqual(frames.expanded.height, stage.height)
            XCTAssertEqual(frames.expanded.maxY, screen.frame.maxY)
            XCTAssertTrue(try window(panel).frame.contains(frames.expanded))
            XCTAssertTrue(panel.model.pinned)
        }
    }

    // MARK: - Reduce Motion

    /// The panel's own black stays, and the stage's fades over it: nothing grows.
    func testReduceMotionFades() async throws {
        let (panel, page, _) = try controller()
        panel.reduceMotion = { true }
        panel.openPinned(on: .questions)
        let small = panel.model.frames, turns = panel.model.pageTurns
        XCTAssertNil(panel.model.stageFade)
        take(true, page, in: panel)
        XCTAssertEqual(panel.model.pageTurns, turns)
        XCTAssertEqual(panel.model.stageFade, StageFade(rest: small, stage: panel.model.frames))
        let stage = panel.model.frames
        take(false, page, in: panel)
        XCTAssertEqual(panel.model.stageFade, StageFade(rest: small, stage: stage))
        XCTAssertEqual(try window(panel).frame, stage.expanded, "until the fade is over")
        panel.dismiss(.escape)
        await settle(until: { panel.model.stageFade == nil })
        XCTAssertNil(panel.model.stageFade)
    }
}
