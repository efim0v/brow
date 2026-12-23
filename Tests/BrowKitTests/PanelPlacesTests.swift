// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import SwiftUI
import XCTest
@testable import GroveAppKit
import GroveCore
@testable import BrowKit

/// The sections that come and go with what they have to show, and the pages opened from anywhere:
/// each returns to where it was asked for, in another section too, and the panel takes its size.
@MainActor
final class PanelPlacesTests: XCTestCase {
    private let now = MadeUpLimits.morning()

    /// The panel over the made-up projects, with Questions and Agents in it.
    private func open(on tab: NotchTab = .projects) throws -> (world: SessionsWorld, panel: NotchPanelController) {
        let world = try SessionsWorld.make(now: now)
        let notch = try NotchRender.open(store: world.store, clock: PanelClock(now: { [now] in now }), tab: tab,
                                         screen: MadeUpLimits.screen14, host: world.host, pinned: true)
        PanelPages.addRooms(to: notch.controller)
        notch.controller.openPinned(on: tab)
        addTeardownBlock { @MainActor in
            notch.controller.hide()
            withExtendedLifetime(world) {}
        }
        return (world, notch.controller)
    }

    private func settle(until condition: () -> Bool, within seconds: TimeInterval = 30) async {
        let deadline = Date().addingTimeInterval(seconds)
        while !condition(), Date() < deadline { try? await Task.sleep(nanoseconds: 10_000_000) }
    }

    private func questions(_ panel: NotchPanelController) throws -> QuestionsSection {
        try XCTUnwrap(panel.sections.section(.questions) as? QuestionsSection)
    }

    private func escape(_ panel: NotchPanelController) { XCTAssertTrue(panel.handle(NotchKeyPress(command: .escape))) }

    // MARK: - There while there is something to show

    func testQuestionsAndAgentsAreThereOnlyWhileTheyHaveSomething() async throws {
        let notch = FakeNotch()
        let questions = QuestionsHost(), agents = AgentsHost()
        questions.notch = notch
        agents.notch = notch
        XCTAssertEqual(notch.sections.tabs, [], "a new Brow has neither")

        questions.model.standing = 2
        questions.model.open = MadeUpQuestions.model().open
        await settle(until: { notch.badges.questions != NotchMark() }, within: 0.2)
        XCTAssertEqual(notch.badges.questions, NotchMark(), "no number without its section")

        questions.model.isOn = true
        await settle(until: { notch.sections.tabs == [.questions] })
        XCTAssertEqual(notch.sections.tabs, [.questions])
        XCTAssertEqual(notch.badges.questions, NotchMark(needsYou: 2, quiet: questions.model.open.count))

        agents.model.isShown = true
        agents.model.show(AgentsReading(things: [MadeUpAgents.thing("test-box", held: MadeUpAgents.checkout)]))
        await settle(until: { notch.sections.tabs.count == 2 })
        XCTAssertEqual(notch.sections.tabs, [.questions, .agents])
        XCTAssertEqual(notch.badges.agents, NotchMark(needsYou: 0, quiet: 1))

        questions.model.isOn = false
        await settle(until: { notch.sections.tabs == [.agents] })
        XCTAssertEqual(notch.sections.tabs, [.agents])
        XCTAssertEqual(notch.badges.questions, NotchMark())
    }

    /// ⌘3 is Questions whether or not Projects is there, and nothing while it is not.
    func testEachSectionKeepsItsKey() throws {
        XCTAssertEqual(NotchTab.allCases.map(\.title), ["Limits", "Projects", "Questions", "Agents"])
        XCTAssertEqual(NotchTab.allCases.map(\.shortcut), ["1", "2", "3", "4"])
        let (_, panel) = try open()
        XCTAssertTrue(panel.handle(NotchKeyPress(command: .tab(.questions))))
        XCTAssertEqual(panel.model.tab, .questions)
        XCTAssertTrue(panel.handle(NotchKeyPress(command: .tab(.agents))))
        XCTAssertEqual(panel.model.tab, .agents)
        panel.sections.unregister(.questions)
        XCTAssertTrue(panel.handle(NotchKeyPress(command: .tab(.questions))))
        XCTAssertEqual(panel.model.tab, .agents)
    }

    // MARK: - There and back

    /// A card in the list opens its session's page; Back is the list again, and from a project's own
    /// screen that screen.
    func testASessionsPageReturnsToTheListItWasOpenedIn() throws {
        let (world, panel) = try open()
        let state = world.state
        let row = try XCTUnwrap(state.recentSessionsByProject[world.shopID]?.first)
        for origin in [Route.projects, .project(world.shopID), .otherSessions] {
            state.route = origin
            state.openPage(of: SessionRef(row: row))
            XCTAssertEqual(state.route, .session(row.sessionId))
            XCTAssertEqual(panel.model.frames.expanded.width, 600, "the page's width in the same turn")
            escape(panel)
            XCTAssertEqual(state.route, origin)
            XCTAssertTrue(panel.model.expanded)
        }
        XCTAssertEqual(panel.trail.steps.count, 0)
    }

    /// Question → its session → its accounts, and back by Esc and by the Back button, step by step.
    func testBackAcrossSections() throws {
        let (world, panel) = try open(on: .questions)
        let questions = try questions(panel)
        questions.open(.question(MadeUpQuestions.first))
        XCTAssertEqual(questions.page, .question(MadeUpQuestions.first))
        questions.open(.session("s-promo"))
        XCTAssertEqual(panel.model.tab, .projects)
        XCTAssertEqual(world.state.route, .session("s-promo"))
        world.state.go(to: .queue("s-promo"))
        XCTAssertEqual(world.state.route, .queue("s-promo"))
        XCTAssertEqual(panel.model.frames.expanded.width, 472)

        world.state.goBack()
        XCTAssertEqual(world.state.route, .session("s-promo"))
        XCTAssertEqual(panel.model.tab, .projects)
        escape(panel)
        XCTAssertEqual(panel.model.tab, .questions)
        XCTAssertEqual(questions.page, .question(MadeUpQuestions.first))
        questions.goBack()
        XCTAssertEqual(questions.page, .home)
        escape(panel)
        XCTAssertFalse(panel.model.expanded, "at the root Esc closes")
    }

    /// The section left behind has its own page again when it comes back into view, and not before:
    /// it would change under its own fade.
    func testTheSectionVisitedIsPutBack() throws {
        let (world, panel) = try open(on: .questions)
        world.state.route = .project(world.shopID)
        try questions(panel).open(.session("s-promo"))
        escape(panel)
        XCTAssertEqual(panel.model.tab, .questions)
        XCTAssertEqual(world.state.route, .session("s-promo"), "still fading out")
        panel.select(.projects)
        XCTAssertEqual(world.state.route, .project(world.shopID))
    }

    /// From a card in Projects to the tree and back: the stage comes and goes with the page.
    func testTheTreeTakesTheStageAndGivesItBack() throws {
        let (world, panel) = try open()
        world.state.go(to: .tree(at: "q-video"))
        XCTAssertEqual(panel.model.tab, .questions)
        XCTAssertEqual(try questions(panel).page.view, .tree(at: nil))
        XCTAssertTrue(panel.model.onStage)
        escape(panel)
        XCTAssertEqual(panel.model.tab, .projects)
        XCTAssertFalse(panel.model.onStage)
        XCTAssertEqual(panel.model.frames.expanded.width, 472)
        panel.select(.questions)
        XCTAssertFalse(panel.model.onStage, "Questions is where it was, not on the tree")
    }

    /// Closed and opened again, a page is where it was and still knows its way back.
    func testTheWayBackOutlivesAClose() throws {
        let (_, panel) = try open(on: .agents)
        panel.open(.question("q-address"))
        panel.dismiss(.outsideClick)
        panel.pointerMoved(to: NSPoint(x: 100, y: 100))
        panel.pointerMoved(to: NSPoint(x: 756, y: 966))
        XCTAssertTrue(panel.model.expanded)
        XCTAssertEqual(try questions(panel).page, .question("q-address"))
        panel.pin()
        escape(panel)
        XCTAssertEqual(panel.model.tab, .agents)
    }

    /// Opened from a notification there is nowhere to return to: Back is the section's own.
    func testAPageOpenedOnAClosedPanelGoesBackInItsOwnSection() throws {
        let (_, panel) = try open(on: .agents)
        panel.dismiss(.escape)
        XCTAssertTrue(panel.open(.question("q-address")))
        XCTAssertTrue(panel.model.expanded)
        XCTAssertTrue(panel.model.pinned)
        escape(panel)
        XCTAssertEqual(try questions(panel).page, .home)
        XCTAssertEqual(panel.model.tab, .questions)
    }

    /// A move of the switch is not something to go back over.
    func testTheSwitchForgetsTheWayBack() throws {
        let (world, panel) = try open(on: .questions)
        try questions(panel).open(.session("s-promo"))
        panel.select(.limits)
        panel.select(.projects)
        escape(panel)
        XCTAssertEqual(panel.model.tab, .projects)
        XCTAssertEqual(world.state.route, .projects)
    }

    /// The section a page was asked for in is gone, or the page's own is: no way there.
    func testPlacesOfSectionsThatAreNotThere() throws {
        let (world, panel) = try open(on: .questions)
        try questions(panel).open(.session("s-promo"))
        panel.sections.unregister(.questions)
        escape(panel)
        XCTAssertEqual(world.state.route, .projects, "Projects' own way back")
        XCTAssertFalse(panel.open(.question("q-video")))
        XCTAssertEqual(panel.model.tab, .projects)
    }

    /// The same page asked for twice has one way back.
    func testAskedForTwiceItReturnsOnce() throws {
        let (_, panel) = try open(on: .limits)
        panel.open(.shared("test-box"))
        panel.open(.shared("test-box"))
        escape(panel)
        XCTAssertEqual(panel.model.tab, .limits)
    }

    /// → opens the page of the card the keyboard is on; ↩ is still Go or Resume.
    func testTheRightArrowOpensTheFocusedCardsPage() throws {
        let (world, panel) = try open()
        let state = world.state
        XCTAssertFalse(panel.handle(NotchKeyPress(command: .section(.right))), "no card has the focus")
        let row = try XCTUnwrap(state.listedSessionOrder.first)
        state.keyboardFocus = row.id
        XCTAssertTrue(panel.handle(NotchKeyPress(command: .section(.right))))
        XCTAssertEqual(state.route, .session(row.sessionId))
    }

    /// The panel's room for the pages' own keys: the page in front has them, the next one does not.
    func testAPagesKeysLeaveWithIt() throws {
        let (_, panel) = try open(on: .questions)
        let questions = try questions(panel)
        questions.open(.question("q-video"))
        var keys: [NotchKey] = [], closes = 1
        questions.takesKeys(on: .question("q-video"), { keys.append($0); return true }, escape: {
            defer { closes = 0 }
            return closes > 0
        })
        XCTAssertTrue(panel.handle(NotchKeyPress(command: .section(.digit(2)))))
        XCTAssertEqual(keys, [.digit(2)])
        escape(panel)
        XCTAssertEqual(questions.page, .question("q-video"), "Esc closed the page's own first")
        escape(panel)
        XCTAssertEqual(questions.page, .home)
        XCTAssertFalse(panel.handle(NotchKeyPress(command: .section(.digit(2)))))
    }

    // MARK: - The switch row

    /// Four names with their numbers, the ⌘ keys, and each section's own buttons fit the narrowest
    /// panel; so does an open search.
    func testTheSwitchRowFitsTheNarrowestPanel() throws {
        let (world, panel) = try open()
        panel.badges.projectsNeedYou = 12
        panel.badges.questions = NotchMark(needsYou: 10)
        panel.badges.agents = NotchMark(quiet: 14)
        let section = try XCTUnwrap(panel.sections.section(.projects) as? ProjectsSection)
        func width(keys: Bool) -> CGFloat {
            let row = NotchTabSwitch(tabs: panel.sections.tabs, selected: .questions, badges: panel.badges, showsKeys: keys,
                                     onSelect: { _ in }) { section.switchAccessory() }
            return NSHostingController(rootView: row).sizeThatFits(in: CGSize(width: NotchGeometry.contentWidth, height: 28)).width
        }
        XCTAssertEqual(panel.sections.tabs.count, 4)
        XCTAssertLessThanOrEqual(width(keys: false), NotchGeometry.contentWidth)
        XCTAssertLessThanOrEqual(width(keys: true), NotchGeometry.contentWidth)
        section.search.open()
        XCTAssertLessThanOrEqual(width(keys: false), NotchGeometry.contentWidth, "searching")
        section.search.close()
        world.state.filter(account: "work")
        XCTAssertLessThanOrEqual(width(keys: false), NotchGeometry.contentWidth, "one account's")
    }
}
