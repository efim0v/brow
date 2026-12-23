// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import AppKit
import SwiftUI
import XCTest
@testable import GroveAppKit
import GroveCore
@testable import BrowKit

/// Back finds things as they were left: the page it was asked for on, however one went on from
/// there, the list where it was scrolled to, the search, the canvas. And a section that is not in
/// view is told so.
@MainActor
final class PanelBackTests: XCTestCase {
    private let now = MadeUpLimits.morning()

    private func open(on tab: NotchTab) throws -> (world: SessionsWorld, panel: NotchPanelController, questions: QuestionsSection) {
        let world = try SessionsWorld.make(now: now)
        let notch = try NotchRender.open(store: world.store, clock: PanelClock(now: { [now] in now }), tab: tab,
                                         screen: MadeUpLimits.screen14, host: world.host, pinned: true)
        PanelPages.addRooms(to: notch.controller)
        notch.controller.openPinned(on: tab)
        addTeardownBlock { @MainActor in
            notch.controller.hide()
            withExtendedLifetime(world) {}
        }
        return (world, notch.controller, try XCTUnwrap(notch.controller.sections.section(.questions) as? QuestionsSection))
    }

    private func escape(_ panel: NotchPanelController) { XCTAssertTrue(panel.handle(NotchKeyPress(command: .escape))) }

    // MARK: - Where Back leads

    /// A page left by its section's own way and opened again from somewhere else goes back there, not
    /// to where it was asked for the first time.
    func testBackLeadsToWhereThePageWasAskedForLast() throws {
        let (world, panel, questions) = try open(on: .questions)
        let state = world.state
        questions.open(.session("s-promo"))
        // On from the session's page inside Projects, and to the list by Projects' own map.
        state.open(.project(world.shopID))
        state.goBack()
        XCTAssertEqual(state.route, .projects)
        state.go(to: .session("s-promo"))
        escape(panel)
        XCTAssertEqual(panel.model.tab, .projects)
        XCTAssertEqual(state.route, .projects)
    }

    /// The next question comes by itself after an answer; Back from it is where the first was asked for.
    func testAPageThatFollowsAnotherHasItsWayBack() throws {
        let (world, panel, questions) = try open(on: .projects)
        world.state.go(to: .question("q-address"))
        questions.follow(with: .question("q-video"))
        XCTAssertEqual(questions.page, .question("q-video"))
        // Away and back does not forget it.
        questions.open(.session("s-promo"))
        escape(panel)
        XCTAssertEqual(questions.page, .question("q-video"))
        escape(panel)
        XCTAssertEqual(panel.model.tab, .projects)
        XCTAssertEqual(world.state.route, .projects)

        // Opened from the section's own home, home is where it leads.
        panel.openPinned(on: .questions)
        XCTAssertEqual(questions.page, .home)
        questions.open(.question("q-address"))
        questions.follow(with: .question("q-video"))
        escape(panel)
        XCTAssertEqual(questions.page, .home)
        XCTAssertEqual(panel.model.tab, .questions)
    }

    // MARK: - The canvas

    /// Asked for another place, the open canvas moves there: it is the same page, with its keys and one
    /// way back.
    func testTheCanvasMovesAndStaysTheSamePage() throws {
        let (_, panel, questions) = try open(on: .agents)
        panel.open(.tree(at: "q-video"))
        var keys: [NotchKey] = []
        questions.takesKeys(on: questions.page) { keys.append($0); return true }
        panel.open(.tree(at: "q-address"))
        XCTAssertEqual(questions.page.view, .tree(at: nil))
        XCTAssertTrue(panel.handle(NotchKeyPress(command: .section(.zoomToFit))))
        XCTAssertEqual(keys, [.zoomToFit])
        escape(panel)
        XCTAssertEqual(panel.model.tab, .agents, "once")
        XCTAssertFalse(panel.model.onStage)
    }

    /// The canvas is moved to a place once. Back from a session's page it is where the user left it, and
    /// the same place can be asked for again.
    func testTheCanvasIsMovedOnceAndLeftAsItWas() throws {
        let (_, panel, questions) = try open(on: .agents)
        panel.open(.tree(at: "q-video"))
        questions.arrived()
        XCTAssertEqual(questions.page, .tree(at: nil))
        XCTAssertTrue(panel.model.onStage)
        questions.open(.session("s-promo"))
        XCTAssertFalse(panel.model.onStage)
        escape(panel)
        XCTAssertTrue(panel.model.onStage)
        XCTAssertEqual(questions.page, .tree(at: nil))
        panel.open(.tree(at: "q-video"))
        XCTAssertEqual(questions.page, .tree(at: "q-video"))
        questions.arrived()
        escape(panel)
        XCTAssertEqual(panel.model.tab, .agents)
    }

    // MARK: - Lists and searches

    private func scroll(in panel: NotchPanelController) throws -> NSScrollView {
        func find(_ view: NSView) -> [NSScrollView] { (view as? NSScrollView).map { [$0] } ?? view.subviews.flatMap(find) }
        return try XCTUnwrap(find(panel.host).max { $0.frame.height < $1.frame.height })
    }

    private func pause(_ seconds: TimeInterval, _ panel: NotchPanelController) async {
        let deadline = Date().addingTimeInterval(seconds)
        repeat {
            panel.host.layoutSubtreeIfNeeded()
            try? await Task.sleep(nanoseconds: 20_000_000)
        } while Date() < deadline
    }

    /// The list is where it was scrolled to: after Back, after another section, and after a close. A page
    /// left by Back starts at its top the next time.
    func testAListKeepsItsPlace() async throws {
        let (_, panel, questions) = try open(on: .questions)
        var state = QuestionsState()
        state.asked = (1...40).map {
            MadeUpQuestions.question("q-\($0)", "Question \($0)", session: "s-\($0)", topic: "upload", options: ["Yes", "No"])
        }
        questions.model.show(MadeUpQuestions.reading(state, sessions: [], now: now))
        func offset() throws -> CGFloat { try scroll(in: panel).documentVisibleRect.minY }
        func move(to y: CGFloat) async throws {
            let view = try scroll(in: panel)
            view.contentView.scroll(to: NSPoint(x: 0, y: y))
            view.reflectScrolledClipView(view.contentView)
            await pause(0.3, panel)
        }
        await pause(0.4, panel)
        let list = try scroll(in: panel)
        let room = try XCTUnwrap(list.documentView).frame.height - list.contentSize.height
        XCTAssertGreaterThan(room, 60, "the list fits the panel, and this proves nothing")
        try await move(to: 50)
        XCTAssertEqual(try offset(), 50, accuracy: 1)

        questions.open(.question("q-9"))
        await pause(0.6, panel)
        escape(panel)
        await pause(0.6, panel)
        XCTAssertEqual(try offset(), 50, accuracy: 1, "after Back")

        panel.select(.limits)
        await pause(0.6, panel)
        panel.select(.questions)
        await pause(0.6, panel)
        XCTAssertEqual(try offset(), 50, accuracy: 1, "after another section")

        panel.dismiss(.outsideClick)
        await pause(1, panel)
        XCTAssertFalse(panel.model.shellLive)
        panel.openPinned(on: .questions)
        await pause(0.6, panel)
        XCTAssertEqual(try offset(), 50, accuracy: 1, "after a close")
    }

    func testOnlyAPageLeftByBackForgetsItsPlace() {
        let scrolls = PageScrolls()
        scrolls[Route.projects] = 120
        scrolls[Route.otherSessions] = 40
        scrolls.forget(Route.otherSessions)
        XCTAssertEqual(scrolls[Route.projects], 120)
        XCTAssertEqual(scrolls[Route.otherSessions], 0)
        scrolls[Route.projects] = -8
        XCTAssertEqual(scrolls[Route.projects], 0, "the bounce at the top is not a place")
        scrolls[Route.projects] = 120
        scrolls.clear()
        XCTAssertEqual(scrolls[Route.projects], 0)
    }

    /// A session opened from a search: the field is the list's. It takes neither the page's keys nor its
    /// Esc, and is there again with what was found.
    func testASearchWaitsForTheWayBack() throws {
        let (world, panel, _) = try open(on: .projects)
        let state = world.state
        let section = try XCTUnwrap(panel.sections.section(.projects) as? ProjectsSection)
        func accessory() -> CGFloat { NSHostingController(rootView: section.switchAccessory()).sizeThatFits(in: CGSize(width: 400, height: 28)).width }
        section.search.open()
        state.searchQuery = "promo"
        XCTAssertGreaterThan(accessory(), 60)
        state.go(to: .session("s-promo"))
        XCTAssertLessThan(accessory(), 1, "nothing to search on a session's page")
        XCTAssertFalse(panel.handle(NotchKeyPress(command: .section(.find))))
        escape(panel)
        XCTAssertEqual(state.route, .projects)
        XCTAssertEqual(state.searchQuery, "promo")
        escape(panel)
        XCTAssertEqual(state.searchQuery, "")
        XCTAssertTrue(panel.model.expanded)
    }

    // MARK: - Sections that go away, and another display

    /// A section that goes away while it is in front is out of view: it stops what it does for that.
    func testASectionThatGoesAwayIsToldSo() throws {
        let (_, panel, _) = try open(on: .limits)
        let page = StubSection()
        panel.sections.unregister(.agents)
        panel.sections.register(.agents, page)
        panel.openPinned(on: .agents)
        XCTAssertEqual(page.visible, [true])
        panel.sections.unregister(.agents)
        XCTAssertEqual(page.visible, [true, false])
    }

    /// A lower display takes an open panel within its own height: the footer is not under the Dock.
    func testALowerDisplayMakesAnOpenPanelLower() throws {
        let store = try MadeUpLimits.store(count: 6, now: now, appDir: Fixture.tempDir("panel-back").path)
        let panel = NotchPanelController(store: store, clock: PanelClock(now: { [now] in now }), pet: nil,
                                         onExpandedChange: { _ in }, onSettings: {})
        panel.drivesWindow = false
        panel.screen = { NotchStageTests.wide }
        panel.show()
        addTeardownBlock { @MainActor in panel.hide() }
        panel.openPinned(on: .limits)
        let low = ScreenMetrics(frame: CGRect(x: 0, y: 0, width: 1024, height: 640), topLeftArea: nil, topRightArea: nil,
                                menuBarHeight: 24, visibleFrame: CGRect(x: 0, y: 70, width: 1024, height: 546))
        XCTAssertGreaterThan(panel.model.frames.expanded.height, NotchGeometry.heightCap(for: low), "or this proves nothing")
        panel.screen = { low }
        panel.relayout()
        XCTAssertLessThanOrEqual(panel.model.frames.expanded.height, NotchGeometry.heightCap(for: low))
        XCTAssertEqual(panel.host.window?.frame, panel.model.frames.expanded)
    }
}
