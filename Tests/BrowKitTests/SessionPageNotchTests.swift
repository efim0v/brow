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

    /// ↩ on a line that opens the rest of a list, and ↩ again: the second opens a question. It
    /// never starts the session, which has nothing to do with the line that was there.
    func testReturnAfterTheLineHasGoneStartsNothing() throws {
        let (state, section, world) = try open("s-promo") { id, now in
            var page = MadeUpSessionPages.waits(id, now)
            page.questions = (1...12).map { MadeUpSessionPages.question("q-\($0)", "Question \($0)") }
            return page
        }
        let model = state.sessionPage
        var asked: [PanelPlace] = []
        state.openPlace = { asked.append($0); return true }
        XCTAssertTrue(section.handleKey(.up))
        XCTAssertEqual(model.focus, .allQuestions)
        _ = section.handleKey(.open)
        XCTAssertEqual(model.focus, .question("q-6"))
        _ = section.handleKey(.open)
        XCTAssertEqual(asked, [.question("q-6")])

        // It is answered somewhere else before the key comes.
        var page = try XCTUnwrap(model.page)
        page.questions.removeAll { $0.id == "q-6" }
        model.show(page, now: now, focus: model.focus)
        _ = section.handleKey(.open)
        XCTAssertEqual(asked.count, 1)
        XCTAssertEqual(model.focus, .question("q-7"))
        XCTAssertNil(state.actionError, "nothing was started")
        withExtendedLifetime(world) {}
    }

    /// A question opened far down the page, and Back: the page is where it was.
    func testThePageKeepsItsPlace() async throws {
        let world = try SessionsWorld.make(now: now)
        let notch = try NotchRender.open(store: world.store, clock: PanelClock(now: { [now] in now }), tab: .projects,
                                         screen: MadeUpLimits.screen14, host: world.host, pinned: true)
        let panel = notch.controller
        PanelPages.addRooms(to: panel)
        panel.openPinned(on: .projects)
        addTeardownBlock { @MainActor in
            panel.hide()
            withExtendedLifetime(world) {}
        }
        world.state.pageReaderOverride = { [now] in StillReader(page: MadeUpSessionPages.crowded($0.ref.sessionId, now)) }
        // The panel's own look at the disk finds none of the made-up sessions: the page keeps its own.
        world.state.allLiveProcessesOverride = []
        world.state.openedSession = try XCTUnwrap(world.state.pageHead(of: "s-webhooks")).ref
        world.state.go(to: .session("s-webhooks"))
        func list() throws -> NSScrollView {
            func find(_ view: NSView) -> [NSScrollView] { (view as? NSScrollView).map { [$0] } ?? view.subviews.flatMap(find) }
            return try XCTUnwrap(find(panel.host).max { $0.frame.height < $1.frame.height })
        }
        func until(_ what: String, _ isSo: () throws -> Bool) async throws {
            let deadline = Date().addingTimeInterval(30)
            while Date() < deadline {
                panel.host.layoutSubtreeIfNeeded()
                if try isSo() { return }
                try await Task.sleep(nanoseconds: 50_000_000)
            }
            XCTFail(what)
        }
        let route = Route.session("s-webhooks")
        try await until("the page is longer than the panel") {
            let view = try list()
            return world.state.sessionPage.page?.usage != nil && view.documentView!.frame.height > view.contentSize.height + 100
        }
        // The list of the page before may be there still, on its way out.
        try await until("it was scrolled") {
            let view = try list()
            view.contentView.scroll(to: NSPoint(x: 0, y: 90))
            view.reflectScrolledClipView(view.contentView)
            return panel.model.scrolls[route] == 90
        }
        world.state.go(to: .question("q-1"))
        try await until("the question is open") { panel.model.tab == .questions }
        try await Task.sleep(nanoseconds: 600_000_000)
        XCTAssertTrue(panel.handle(NotchKeyPress(command: .escape)))
        XCTAssertEqual(world.state.route, route)
        try await until("the page is where it was") {
            let top = try list().documentVisibleRect.minY
            return panel.model.tab == .projects && abs(top - 90) < 1
        }
    }

    /// Opened by its id alone, from a question, for a session of an account Brow does not have.
    func testASessionNoListHasIsLookedForOnTheDisk() async throws {
        let id = "0b1c2d3e-0000-4000-8000-00000000000c"
        let world = try SessionsWorld.make(now: now), state = world.state
        let folder = try Fixture.tempDir("session-elsewhere"), projects = folder.appendingPathComponent("somebody/projects/-Users-demo-field-notes")
        state.folders.home = folder.path
        try FileManager.default.createDirectory(at: projects, withIntermediateDirectories: true)
        let line = #"{"type":"user","uuid":"u1","sessionId":"\#(id)","timestamp":"2026-12-01T10:00:00.000Z","cwd":"/Users/demo/field-notes","message":{"role":"user","content":"sort the notes"}}"#
        try Data((line + "\n").utf8).write(to: projects.appendingPathComponent(id + ".jsonl"))

        XCTAssertNil(state.pageHead(of: id))
        let none = await state.findSession(id)
        XCTAssertFalse(none, "nobody has said where it is")
        _ = try HarnessStore(folder: state.harness).ask([NewQuestion(title: "By date?", why: "They have none.", parts: [.init(options: [.init(key: "1", text: "Yes"), .init(key: "2", text: "No")])])],
                                                        from: Asker(id: id, configDir: folder.appendingPathComponent("somebody").path))
        let found = await state.findSession(id)
        XCTAssertTrue(found)
        let head = try XCTUnwrap(state.pageHead(of: id))
        XCTAssertEqual(head.project, "field-notes")
        XCTAssertEqual(head.state, .closed)
        let talk = await state.pageReader(of: head).talk()
        XCTAssertEqual(talk?.messages.ownPrompt?.text, "sort the notes")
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
        // From there to the start of it by the keyboard alone: the arrows and space choose, ↩ is the button's own.
        XCTAssertEqual(ProjectsFooterStatus.line(host: world.host, state: state, now: now), "space add or remove · ↩ resume")
        XCTAssertTrue(section.handleKey(.down))
        XCTAssertTrue(section.handleKey(.text(" ")))
        XCTAssertEqual(state.launchRequest?.hasNewOrder, true)
        XCTAssertFalse(section.handleKey(.open))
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
        // Without the panel: opening one reads the lists again, and here is nothing to read.
        let world = try SessionsWorld.make(now: now), state = world.state
        state.sessionPage.show(MadeUpSessionPages.working(id, now), now: now)
        accounts.fill(state, mover: engine)
        state.queues.move(accounts.ref(state), to: "work")
        state.queues.confirm(id)
        func until(_ isTrue: () -> Bool) async throws {
            let end = Date().addingTimeInterval(30)
            while !isTrue(), Date() < end { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertTrue(isTrue())
        }
        try await until { !engine.asked.isEmpty }
        engine.finish(.moved(session: "s-moved", pause: 3, note: nil))
        try await until { state.queues.current(of: id) == "s-moved" }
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

/// Reads one made-up page, the same every time.
struct StillReader: SessionPageReading {
    let page: SessionPage

    func talk() async -> SessionTalk? { SessionTalk(messages: page.messages, path: "/nowhere/\(page.id).jsonl") }
    func questions() async -> SessionQuestions? { SessionQuestions(open: page.questions, answersWaiting: page.answersWaiting) }
    func usage(runningSince: Date?, outline: (@Sendable (SessionOutline) -> Void)?, progress: @escaping @Sendable (Double) -> Void) async throws -> SessionUsage {
        guard let usage = page.usage else { throw GroveError.io("nothing to count") }
        return usage
    }
    func questionFiles() async -> [String] { [] }
    func close() async {}
}
