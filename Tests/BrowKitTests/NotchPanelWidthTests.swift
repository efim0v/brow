// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import AppKit
import SwiftUI
import XCTest
import GroveAppKit
import GroveCore
@testable import BrowKit

/// The open panel takes the width of the page in front: the window makes room before the outline
/// grows and gives it back once the outline has shrunk, the pointer goes by the outline, and the
/// pet, the strip and Limits' height know nothing of it. The panel is never ordered in and the
/// pointer is the test's own.
@MainActor
final class NotchPanelWidthTests: XCTestCase {
    private let now = MadeUpLimits.morning()
    private let onStrip = NSPoint(x: 756, y: 966)
    /// On the 14" screen, centred on 756: inside a 748 pt panel, 90 pt left of a 460 pt one.
    private let nearTheWideEdge = NSPoint(x: 430, y: 800)
    private let away = NSPoint(x: 100, y: 100)

    private func controller(pet: Bool = false) throws -> (panel: NotchPanelController, page: StubSection, pet: PetController?) {
        let store = try MadeUpLimits.store(count: 2, now: now, appDir: Fixture.tempDir("notch-width").path)
        let pet = pet ? PetController(store: store, petStore: PetStore(directory: try Fixture.tempDir("notch-width-pet").path),
                                      senses: false, defaults: UserDefaults(suiteName: "brow-notch-width-\(UUID().uuidString)")!) : nil
        let panel = NotchPanelController(store: store, clock: PanelClock(now: { [now] in now }), pet: pet,
                                         onExpandedChange: { _ in }, onSettings: {})
        panel.drivesWindow = false
        panel.screen = { MadeUpLimits.screen14 }
        panel.now = { [now] in now }
        panel.reduceMotion = { false }
        let page = StubSection()
        panel.sections.register(.projects, page)
        panel.show()
        addTeardownBlock { @MainActor in panel.hide() }
        return (panel, page, pet)
    }

    /// The page in front asks for `width`: as Workspaces says it, a turn later the panel has it.
    private func turn(_ page: StubSection, to width: CGFloat, in panel: NotchPanelController) async {
        page.preferredContentWidth = width
        panel.sections.pageChanged()
        await settle(until: { panel.model.frames.expanded.width == width + 40 })
        XCTAssertEqual(panel.model.frames.expanded.width, width + 40, "the page, its insets and the flares")
    }

    private func settle(until condition: () -> Bool, within seconds: TimeInterval = 30) async {
        let deadline = Date().addingTimeInterval(seconds)
        while !condition(), Date() < deadline { try? await Task.sleep(nanoseconds: 10_000_000) }
    }

    private func window(_ panel: NotchPanelController) throws -> NSWindow { try XCTUnwrap(panel.host.window) }

    /// Growing, the window is wide before the outline springs out; shrinking, it is wide until the
    /// spring is over. Both stay on the notch's axis.
    func testTheWindowGrowsAtOnceAndShrinksAfterTheSpring() async throws {
        let (panel, page, _) = try controller()
        panel.openPinned(on: .projects)
        let window = try window(panel)
        XCTAssertEqual(window.frame, panel.model.frames.expanded)
        XCTAssertEqual(window.frame.width, 472)

        await turn(page, to: 720, in: panel)
        XCTAssertEqual(window.frame, panel.model.frames.expanded)
        XCTAssertEqual(window.frame.width, 760)
        XCTAssertEqual(window.frame.midX, 756)

        await turn(page, to: 432, in: panel)
        XCTAssertEqual(window.frame.width, 760, "the outline is still shrinking")
        XCTAssertEqual(window.frame.midX, 756)
        XCTAssertEqual(panel.model.frames.expanded.width, 472)
        await settle(until: { window.frame.width == 472 })
        XCTAssertEqual(window.frame, panel.model.frames.expanded)
    }

    /// The window's width is nothing to SwiftUI: its host stays where it is on the screen. A page on
    /// its way out keeps the coordinates it had, and with a host that moved it jumped aside.
    func testTheHostStaysWhereItIsWhileTheWindowChangesItsWidth() async throws {
        let (panel, page, _) = try controller()
        panel.openPinned(on: .projects)
        let window = try window(panel)
        func onScreen() -> CGRect { window.convertToScreen(panel.host.convert(panel.host.bounds, to: nil)) }
        let before = onScreen()
        XCTAssertEqual(before.midX, 756)
        await turn(page, to: 720, in: panel)
        XCTAssertEqual(window.frame.width, 760)
        XCTAssertEqual(onScreen(), before)
        await turn(page, to: 432, in: panel)
        await settle(until: { window.frame.width == 472 })
        XCTAssertEqual(onScreen(), before)
    }

    /// The frames the pages report of their rows and the pointer's place are in one space, at every
    /// width: a card is under the pointer where it is drawn, and nowhere else.
    func testARowIsUnderThePointerWhereItIsDrawn() async throws {
        let (panel, page, _) = try controller()
        let hover = panel.model.cardHover
        // A row on the leading 100 pt of the page, 40 pt high, that says its frame as the cards do.
        page.page = AnyView(Color.clear.frame(width: 100, height: 40)
            .background(GeometryReader { geo in
                Color.clear.preference(key: SessionCardFrames.self, value: ["s-one": geo.frame(in: .named(SessionCardFrames.hostSpace))])
            })
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .onPreferenceChange(SessionCardFrames.self) { frames in MainActor.assumeIsolated { hover.setFrames(frames) } })
        panel.openPinned(on: .projects)
        for width in [CGFloat(432), 720] {
            if width != 432 { await turn(page, to: width, in: panel) }
            let layout = NotchShellLayout(frames: panel.model.frames, showsSwitch: true, showEars: true)
            let outline = panel.model.frames.expanded
            func at(_ x: CGFloat, _ y: CGFloat) -> NSPoint {
                NSPoint(x: outline.minX + layout.contentInsetX + x, y: outline.maxY - layout.contentTop - y)
            }
            await settle(until: {
                panel.host.layoutSubtreeIfNeeded()
                panel.pointerMoved(to: at(4, 4))
                return hover.session == "s-one"
            })
            for (x, y, inside) in [(4.0, 4.0, true), (96, 36, true), (-4, 20, false), (104, 20, false), (50, 44, false)] {
                panel.pointerMoved(to: at(x, y))
                XCTAssertEqual(hover.session, inside ? "s-one" : nil, "\(x), \(y) of the \(width) pt page")
            }
        }
    }

    /// Back and forth before the window has given the room back: it keeps what the wider page needs.
    func testAPageThatWidensAgainKeepsItsWindow() async throws {
        let (panel, page, _) = try controller()
        panel.openPinned(on: .projects)
        await turn(page, to: 720, in: panel)
        await turn(page, to: 432, in: panel)
        await turn(page, to: 560, in: panel)
        XCTAssertEqual(try window(panel).frame.width, 760)
        await turn(page, to: 720, in: panel)
        try? await Task.sleep(nanoseconds: UInt64((NotchPanelController.closeSettle + 0.2) * 1_000_000_000))
        XCTAssertEqual(try window(panel).frame, panel.model.frames.expanded)
        XCTAssertEqual(try window(panel).frame.width, 760)
    }

    /// The part of the window beside a page that has just become narrower shows the desktop: its
    /// clicks go there, and the outline's own stay the panel's. Where the page was a moment ago is
    /// the panel's until the spring has settled, for a second click on Back.
    func testTheRoomBesideTheOutlineLetsClicksThrough() async throws {
        let (panel, page, _) = try controller()
        let window = try window(panel)
        XCTAssertTrue(window.ignoresMouseEvents, "closed")
        panel.openPinned(on: .projects)
        XCTAssertFalse(window.ignoresMouseEvents)
        await turn(page, to: 720, in: panel)
        panel.pointerMoved(to: nearTheWideEdge)
        XCTAssertFalse(window.ignoresMouseEvents, "inside the wide page")

        await turn(page, to: 432, in: panel)
        XCTAssertTrue(window.frame.contains(nearTheWideEdge))
        XCTAssertFalse(window.ignoresMouseEvents, "the outline is still leaving the pointer")
        panel.pointerMoved(to: NSPoint(x: nearTheWideEdge.x + 2, y: nearTheWideEdge.y))
        XCTAssertFalse(window.ignoresMouseEvents, "a hand that shakes between the two clicks")
        panel.pointerMoved(to: NSPoint(x: 756, y: 800))
        XCTAssertFalse(window.ignoresMouseEvents)
        panel.pointerMoved(to: nearTheWideEdge)
        XCTAssertTrue(window.ignoresMouseEvents, "it had been inside: beside the outline is outside")
    }

    /// Back clicked twice: the second click is the panel's own while the outline leaves the pointer,
    /// and a click there once it has settled is outside.
    func testASecondClickOnBackStaysInThePanel() async throws {
        let (panel, page, _) = try controller()
        let window = try window(panel)
        panel.openPinned(on: .projects)
        await turn(page, to: 720, in: panel)
        panel.pointerMoved(to: nearTheWideEdge)
        await turn(page, to: 432, in: panel)
        XCTAssertTrue(panel.model.pinned)
        let deadline = Date().addingTimeInterval(NotchPanelController.closeSettle * 0.6)
        while Date() < deadline {
            XCTAssertFalse(window.ignoresMouseEvents)
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        await settle(until: { window.frame.width == 472 })
        XCTAssertFalse(window.frame.contains(nearTheWideEdge), "nothing of the panel's is left there")
        XCTAssertTrue(panel.model.expanded)
    }

    /// Back is near the edge: the page it goes to is narrower, and the pointer is left outside the
    /// outline. The panel stays open until the pointer has been in the new outline, or leaves
    /// where the old one was; from then on the outline alone counts.
    func testAPageThatNarrowsUnderThePointerDoesNotCloseThePanel() async throws {
        let (panel, page, _) = try controller()
        panel.openPinned(on: .projects)
        panel.unpin()
        await turn(page, to: 720, in: panel)
        panel.pointerMoved(to: nearTheWideEdge)
        await turn(page, to: 432, in: panel)

        func collapses() async -> Bool {
            try? await Task.sleep(nanoseconds: UInt64((NotchPanelController.collapseDelay + 0.25) * 1_000_000_000))
            return !panel.model.expanded
        }
        panel.pointerMoved(to: NSPoint(x: nearTheWideEdge.x + 2, y: nearTheWideEdge.y))
        var closed = await collapses()
        XCTAssertFalse(closed, "the pointer has only moved where the page was")

        panel.pointerMoved(to: NSPoint(x: 756, y: 800))
        panel.pointerMoved(to: nearTheWideEdge)
        closed = await collapses()
        XCTAssertTrue(closed, "it had been inside: beside the outline is outside")
    }

    func testLeavingWhereTheWidePageWasClosesThePanel() async throws {
        let (panel, page, _) = try controller()
        panel.openPinned(on: .projects)
        panel.unpin()
        await turn(page, to: 720, in: panel)
        panel.pointerMoved(to: nearTheWideEdge)
        await turn(page, to: 432, in: panel)
        panel.pointerMoved(to: away)
        await settle(until: { !panel.model.expanded })
        XCTAssertFalse(panel.model.expanded)
    }

    /// The panel opens at the width of the page it opens on, and the switch takes the next one's.
    func testTheSwitchTakesEachSectionsWidth() throws {
        let (panel, page, _) = try controller()
        page.preferredContentWidth = 720
        panel.pointerMoved(to: onStrip)
        XCTAssertEqual(panel.model.tab, .limits)
        XCTAssertEqual(panel.model.frames.expanded.width, 472)
        panel.select(.projects)
        XCTAssertEqual(panel.model.frames.expanded.width, 760)
        panel.select(.limits)
        XCTAssertEqual(panel.model.frames.expanded.width, 472)
    }

    /// Limits is measured at its own width whatever page is in front, once: the height every
    /// section shares does not jump when a page widens.
    func testAWidePageDoesNotMeasureLimitsAgain() async throws {
        let (panel, page, _) = try controller()
        panel.openPinned(on: .projects)
        let height = panel.model.frames.expanded.height
        let layouts = panel.limitsLayouts
        await turn(page, to: 720, in: panel)
        XCTAssertEqual(panel.model.frames.expanded.height, height)
        XCTAssertEqual(panel.limitsLayouts, layouts)
    }

    /// The pet's zones, and with them where it stands, are the same at every width: a page that
    /// widens neither moves it nor starts its relayout. The pointer reaches it in its own
    /// coordinates.
    func testThePetStaysWhereItIsAtEveryWidth() async throws {
        let (panel, page, pet) = try controller(pet: true)
        let layer = try XCTUnwrap(pet).layer
        panel.openPinned(on: .projects)
        let zones = try XCTUnwrap(layer.zones)
        let docks = layer.dock.changes
        let size = panel.model.petSize
        XCTAssertEqual(size.width, 472)
        await turn(page, to: 720, in: panel)
        XCTAssertEqual(layer.zones, zones)
        XCTAssertEqual(layer.dock.changes, docks)
        XCTAssertEqual(panel.model.petSize, size)
    }

    /// The strip's readouts are drawn at the same place on the screen at every width.
    func testTheStripStaysWhereItIsAtEveryWidth() async throws {
        let (panel, page, _) = try controller()
        panel.openPinned(on: .projects)
        func strip() throws -> Data {
            let renderer = ImageRenderer(content: NotchRootView(model: panel.model).environment(\.colorScheme, .dark))
            renderer.scale = 2
            let image = try XCTUnwrap(renderer.cgImage)
            // The strip's 389 pt around the notch, 32 pt tall.
            let crop = CGRect(x: image.width / 2 - 389, y: 0, width: 778, height: 64)
            let cropped = try XCTUnwrap(image.cropping(to: crop))
            return try XCTUnwrap(NSBitmapImageRep(cgImage: cropped).representation(using: .png, properties: [:]))
        }
        let narrow = try strip()
        await turn(page, to: 720, in: panel)
        XCTAssertEqual(try strip(), narrow)
    }

    /// Projects tells the panel when the page in front changes: a route, a project's tab, a graph
    /// that arrives with more lanes.
    func testTheRouteTheTabAndTheGraphSetTheWidth() async throws {
        let store = try MadeUpLimits.store(count: 2, now: now, appDir: Fixture.tempDir("notch-width-host").path) {
            $0.workspaces.enabled = true
        }
        let panel = NotchPanelController(store: store, clock: PanelClock(now: { [now] in now }),
                                         onExpandedChange: { _ in }, onSettings: {})
        panel.drivesWindow = false
        panel.screen = { MadeUpLimits.screen14 }
        let folders = WorkspacesFolders.beside(configFile: try Fixture.tempDir("notch-width-grove").appendingPathComponent("config.json"))
        let host = WorkspacesHost(store: store, folders: folders, groveGuard: GroveAppGuard(runningBundleIdentifiers: { [] }),
                                  groveConfigExists: { true }, watchRunningApps: { _ in NSObject() })
        host.notch = panel
        host.start()
        panel.show()
        addTeardownBlock { @MainActor in host.stop(); panel.hide() }
        panel.openPinned(on: .projects)
        let state = try XCTUnwrap(host.state)
        func width(_ expected: CGFloat, _ what: String) async {
            await settle(until: { panel.model.frames.expanded.width == expected + 40 })
            XCTAssertEqual(panel.model.frames.expanded.width, expected + 40, what)
        }
        await width(432, "the projects")
        state.route = .project(UUID())
        await width(560, "a project's workspaces")
        state.selectedTab = .stats
        await width(720, "its statistics")
        state.selectedTab = .graph
        await width(560, "a graph without commits")
        state.graphNodes = PanelPages.commits(lanes: 46, now: now)
        await width(720, "a graph 46 lanes wide")
        state.route = .projects
        await width(432, "back")
    }
}
