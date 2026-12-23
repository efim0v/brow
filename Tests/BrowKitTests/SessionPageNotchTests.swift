// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import SwiftUI
import XCTest
import GroveCore
@testable import GroveAppKit
@testable import BrowKit

/// The session page in the panel: its keys, its line in the footer, where its rows lead.
@MainActor
final class SessionPageNotchTests: XCTestCase {
    private let now = MadeUpLimits.morning()

    private func open(_ id: String, _ page: (String, Date) -> SessionPage) throws -> (state: AppState, section: any NotchSection, world: SessionsWorld) {
        let world = try SessionsWorld.make(now: now)
        let notch = try NotchRender.open(store: world.store, clock: PanelClock(now: { [now] in now }), tab: .projects,
                                         screen: MadeUpLimits.screen14, host: world.host, pinned: true)
        addTeardownBlock { @MainActor in notch.controller.hide() }
        world.state.route = .session(id)
        world.state.sessionPage.show(page(id, now), now: now)
        return (world.state, try XCTUnwrap(notch.controller.sections.section(.projects)), world)
    }

    func testTheKeysGoThroughThePageAndOpenWhatTheyStandOn() throws {
        let (state, section, world) = try open("s-checkout", MadeUpSessionPages.working)
        let model = state.sessionPage
        XCTAssertTrue(section.handleKey(.down))
        XCTAssertTrue(section.handleKey(.down))
        let reply = try XCTUnwrap(model.focus)
        XCTAssertEqual(reply, .reply(model.exchanges[0].id))
        XCTAssertTrue(section.handleKey(.open))
        XCTAssertTrue(model.opened.contains(reply))
        XCTAssertTrue(section.handleKey(.open))
        XCTAssertFalse(model.opened.contains(reply), "↩ folds it again")

        for _ in 0..<5 { _ = section.handleKey(.down) }
        XCTAssertEqual(model.focus, .earlier)
        _ = section.handleKey(.open)
        XCTAssertEqual(model.exchanges.count, 5)
        XCTAssertEqual(model.focus, .earlier, "the focus stays on the same line, now Less")

        var asked: PanelPlace?
        state.openPlace = { asked = $0; return true }
        for _ in 0..<9 { _ = section.handleKey(.down) }
        XCTAssertEqual(model.focus, .question("q-1"))
        _ = section.handleKey(.open)
        XCTAssertEqual(asked, .question("q-1"))
        withExtendedLifetime(world) {}
    }

    func testTheFooterSaysTheContextAndTheStart() throws {
        let (state, _, world) = try open("s-checkout", MadeUpSessionPages.working)
        XCTAssertTrue(ProjectsFooterStatus.line(host: world.host, state: state, now: now).hasPrefix("context 412K · started "))
        state.sessionPage.show(SessionPage(id: "s-checkout"), now: now)
        XCTAssertEqual(ProjectsFooterStatus.line(host: world.host, state: state, now: now), "esc back")
    }

    func testAClosedSessionIsResumedWithOptionsAndARunningOneIsNot() throws {
        let (state, section, world) = try open("s-checkout", MadeUpSessionPages.working)
        XCTAssertFalse(section.handleKey(.openWithOptions))
        state.route = .session("s-promo")
        XCTAssertTrue(section.handleKey(.openWithOptions))
        XCTAssertEqual(state.launchRequest?.sessionId, "s-promo")
        withExtendedLifetime(world) {}
    }

    func testAnswersThatWaitGoWithTheResume() throws {
        let (state, _, world) = try open("s-promo", MadeUpSessionPages.waits)
        let promo = try XCTUnwrap(state.session(id: "s-promo")), checkout = try XCTUnwrap(state.session(id: "s-checkout"))
        XCTAssertFalse(state.answersWaiting(for: promo))
        var page = MadeUpSessionPages.waits("s-promo", now)
        page.answersWaiting = 1
        state.sessionPage.show(page, now: now)
        XCTAssertTrue(state.answersWaiting(for: promo))
        XCTAssertFalse(state.answersWaiting(for: checkout), "another session's")
        withExtendedLifetime(world) {}
    }

    /// Moved to another account, a session goes on under a new id: its page stays the same page.
    func testThePageStaysWithASessionThatMoves() async throws {
        let id = MadeUpQueue.session, engine = StillEngine(), accounts = MadeUpQueue()
        let (state, _, world) = try open(id, MadeUpSessionPages.working)
        accounts.fill(state, mover: engine)
        state.queues.move(accounts.ref(state), to: "work")
        state.queues.confirm(id)
        func until(_ isTrue: () -> Bool) async throws {
            let end = Date().addingTimeInterval(5)
            while !isTrue(), Date() < end { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertTrue(isTrue())
        }
        try await until { !engine.asked.isEmpty }
        engine.finish(.moved(session: "s-moved", pause: 3, note: nil))
        try await until { state.queues.current(of: id) == "s-moved" }
        XCTAssertEqual(state.pageHead(of: id)?.ref.sessionId, id, "until the lists know the new one")
        state.liveSessions.append(LiveProcess(pid: 2, sessionId: "s-moved", cwd: "/Users/demo/acme-shop", status: "busy", accountName: "work"))
        XCTAssertEqual(state.pageHead(of: id)?.ref.sessionId, "s-moved")
        XCTAssertEqual(state.sessionPage.page?.questions.count, 1, "what it knew is still there")
        withExtendedLifetime((world, accounts)) {}
    }

    func testTheHeadOfEveryKindOfSession() throws {
        let (state, _, world) = try open("s-checkout", MadeUpSessionPages.working)
        XCTAssertEqual(state.pageHead(of: "s-checkout")?.project, "acme-shop")
        XCTAssertNil(state.pageHead(of: "s-nowhere"))
        state.liveSessions.append(LiveProcess(pid: 1, sessionId: "s-new", cwd: "/Users/demo/trail-guide", status: "busy", accountName: "somebody"))
        let new = try XCTUnwrap(state.pageHead(of: "s-new"))
        XCTAssertEqual([new.ref.title, new.project], ["trail-guide", "trail-guide"])
        XCTAssertEqual(new.state, .working)
        XCTAssertTrue(new.ref.isLive)
        // The page of a session no list has any more, as its card knew it.
        state.openedSession = SessionRef(sessionId: "s-old", cwd: "/Users/demo/field-notes", accountName: "work", title: "Old one", isLive: true, lastActivity: now)
        XCTAssertEqual(state.pageHead(of: "s-old")?.state, .closed)
        XCTAssertEqual(state.session(id: "s-old")?.isLive, false)
        withExtendedLifetime(world) {}
    }
}
