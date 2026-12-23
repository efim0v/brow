// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import SwiftUI
import XCTest
@testable import BrowKit
@testable import GroveAppKit
@testable import GroveCore

/// The pages of the Questions tab in the open panel, and the way through them by keys.
@MainActor
final class QuestionPagesTests: XCTestCase {
    private let now = Date()

    /// The panel open on Questions, with the made-up morning or a reading of the test's own.
    private func open(_ reading: QuestionsReading? = nil) throws -> (host: QuestionsHost, notch: NotchRender, section: QuestionsSection, world: SessionsWorld) {
        let world = try PanelPages.world(.questions, now: now)
        let notch = try NotchRender.open(store: world.store, clock: PanelClock(now: { [now] in now }), tab: .limits,
                                         screen: MadeUpLimits.screen14, host: world.host, pinned: true)
        let model = MadeUpQuestions.model(now: now)
        if let reading { model.show(reading) }
        let host = QuestionsHost(model: model)
        host.notch = notch.controller
        AgentsHost(model: MadeUpAgents.model()).notch = notch.controller
        notch.controller.openPinned(on: .questions)
        // The section knows its panel weakly, as the panel does the made-up projects.
        addTeardownBlock { @MainActor in
            notch.controller.hide()
            withExtendedLifetime((world, host)) {}
        }
        return (host, notch, host.section, world)
    }

    /// Nothing is read then, and there is no tab yet.
    func testAClickOnANoticeThatStartedBrowOpensItsQuestion() async throws {
        let world = try PanelPages.world(.questions, now: now)
        let notch = try NotchRender.open(store: world.store, clock: PanelClock(now: { [now] in now }), tab: .limits,
                                         screen: MadeUpLimits.screen14, host: world.host, pinned: false)
        defer { notch.controller.hide() }
        let host = QuestionsHost(model: QuestionsModel(clock: { [now] in now }))
        host.notch = notch.controller
        host.clicked("q-breaks")
        XCTAssertEqual(host.section.page, .home)
        host.model.show(MadeUpQuestions.reading(now: now))
        let end = Date().addingTimeInterval(30)
        while host.section.page == .home, Date() < end { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertEqual(host.section.page, .question("q-breaks"))
        XCTAssertEqual(notch.controller.model.tab, .questions)
    }

    private func settle(_ seconds: TimeInterval = 0.3) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }

    // MARK: - Keys

    func testReturnGoesThroughAllTheCards() throws {
        let (host, _, section, _) = try open()
        settle()
        XCTAssertTrue(section.handleKey(.open))
        XCTAssertEqual(section.page, .question("q-video"))
        settle()
        XCTAssertEqual(host.model.place(of: "q-video")?.of, host.model.home.standingQuestions, "as many as the button promised")
        XCTAssertTrue(section.handleKey(.right))
        XCTAssertEqual(section.page, .question("q-breaks"))
        XCTAssertFalse(section.forward == false)
        settle()
        XCTAssertTrue(section.handleKey(.left))
        XCTAssertFalse(section.forward)
        settle()
        XCTAssertTrue(section.handleKey(.digit(2)))
        XCTAssertTrue(section.handleKey(.text("n")))
        XCTAssertTrue(section.handleKey(.openWithOptions))
        XCTAssertEqual(section.page, .question("q-breaks"))
        XCTAssertFalse(host.model.open.contains { $0.id == "q-video" })
        settle()
        XCTAssertTrue(section.escape())
        XCTAssertEqual(section.page, .home)
        XCTAssertFalse(section.escape(), "then the panel closes")
    }

    func testArrowsChooseARow() throws {
        let (_, _, section, _) = try open()
        settle()
        XCTAssertTrue(section.handleKey(.down))
        settle()
        XCTAssertTrue(section.handleKey(.down))
        settle()
        XCTAssertTrue(section.handleKey(.open))
        XCTAssertEqual(section.page, .question("q-edits"))
    }

    func testTheLastAnswerLeadsToTheEnd() throws {
        let (host, _, section, _) = try open()
        section.start(["q-video", "q-breaks"])
        settle()
        XCTAssertTrue(section.handleKey(.open))
        settle()
        XCTAssertTrue(section.handleKey(.open))
        XCTAssertEqual(section.page, .done)
        XCTAssertEqual(host.model.standing, 0 + host.model.home.standing.count)
    }

    func testSearchFindsTitlesAndTexts() throws {
        let questions = MadeUpQuestions.reading(now: now).state.open
        XCTAssertEqual(QuestionsSearch.hits("4K video", in: questions).map(\.id), ["q-video"])
        XCTAssertEqual(QuestionsSearch.hits("map", in: questions).first?.title.localizedCaseInsensitiveContains("map"), true)
        XCTAssertEqual(QuestionsSearch.hits("  ", in: questions), [])
        let (_, _, section, _) = try open()
        XCTAssertTrue(section.handleKey(.find))
        section.search.words = "offline"
        settle()
        XCTAssertTrue(section.handleKey(.open))
        XCTAssertEqual(section.page, .question(QuestionsSearch.hits("offline", in: questions)[0].id))
    }

    /// The panel gives the section the text of keys nobody else uses.
    func testTypedTextReachesTheCard() {
        func key(_ code: UInt16, _ characters: String, _ typed: String, _ flags: NSEvent.ModifierFlags = [], editing: Bool = false) -> NotchKeyPress.Command? {
            NotchKeyPress(keyCode: code, characters: characters, modifiers: flags, editingText: editing, typed: typed).command
        }
        XCTAssertEqual(key(0, "a", "a"), .section(.text("a")))
        XCTAssertEqual(key(0, "a", "A", .shift), .section(.text("A")))
        XCTAssertEqual(key(3, "а", "а"), .section(.text("а")))
        XCTAssertNil(key(0, "a", "a", editing: true))
        XCTAssertNil(key(0, "a", "a", .command))
        XCTAssertNil(key(122, "\u{F704}", "\u{F704}"), "F1")
        XCTAssertEqual(key(6, "z", "z", .command), .section(.undo))
        XCTAssertNil(key(6, "z", "z", .command, editing: true), "the field's own undo")
        XCTAssertEqual(key(18, "1", "1"), .section(.digit(1)))
    }

    // MARK: - Words

    func testTheStripSaysWhoGetsWhat() {
        let reading = MadeUpQuestions.reading(now: now)
        let question = reading.byID["q-video"]!, other = reading.byID["q-breaks"]!
        let leaving = [question, other].map { LeavingAnswer(question: $0, reply: .advised(for: $0), givenAt: now, releaseAt: now.addingTimeInterval(8)) }
        let next = LeavingStrip.next(leaving) { _ in "media-upload" }
        XCTAssertEqual(next.map { LeavingStrip.words($0, left: 8) }, "media-upload gets 2 answers in 8 s")
        XCTAssertEqual(next.map { LeavingStrip.words($0, left: nil) }, "media-upload gets 2 answers when you move on")
    }

    /// Days from the first one on, as every other list counts them.
    func testAnAge() {
        XCTAssertEqual([0.5, 5, 59, 60, 23 * 60, 30 * 60, 72 * 60].map { QuestionWords.age(now.addingTimeInterval(-$0 * 60), now: now) },
                       [nil, "5m", "59m", "1h", "23h", "1d", "3d"])
    }

    func testLaterIsNeverTheSameMorningTwice() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let sunday = Date(timeIntervalSince1970: 1_766_318_400) // 21 Dec 2025, a Sunday, 12:00
        let later = QuestionTime.later(now: sunday, calendar: calendar)
        XCTAssertEqual(later.map(\.title), ["In 3 hours", "Tomorrow at 09:00", "Next week"])
        XCTAssertEqual(later.map { $0.date.timeIntervalSince(sunday) / 3600 }, [3, 21, 21 + 7 * 24])
    }

    // MARK: - Pictures

    func testRenderThePages() throws {
        let out = try QuestionPictures.folder()
        let (host, notch, section, world) = try open()
        _ = world
        /// The picture is of a view of its own, so the keys whose traces it shows are pressed in it.
        func shoot(_ name: String, _ keys: [NotchKey] = []) throws {
            var keys = keys
            settle(0.4)
            notch.pose(expanded: false)
            let panel = notch.controller, size = panel.model.frames.expanded.size
            try PanelPages.shoot(NotchRootView(model: panel.model).environment(\.colorScheme, .dark).padding(.horizontal, 20)
                                    .background(Color(red: 0xF3 / 255, green: 0xE8 / 255, blue: 0xD2 / 255)),
                                 size: CGSize(width: size.width + 40, height: size.height), settle: {
                                     self.settle(0.3)
                                     while !keys.isEmpty { XCTAssertTrue(section.handleKey(keys.removeFirst())); self.settle(0.15) }
                                 },
                                 to: out.appendingPathComponent("tab-\(name).png"))
        }
        try shoot("home")
        section.start(host.model.home.all)
        try shoot("card")
        section.turn(to: .review("s-trail"))
        try shoot("review")
        try shoot("review-unticked", [.down, .right, .down, .down, .text(" ")])
        section.start(["c-0"])
        try shoot("check")
        var old = MadeUpQuestions.reading(now: now)
        for (id, name, days) in [("s-old", "lease-reader", 9.0), ("s-older", "photo-import", 16)] {
            old.state.asked += ["Which names do the files get?", "Keep the empty folders?"].enumerated().map {
                MadeUpQuestions.question("\(id)-\($0.offset)", $0.element, session: id, topic: name, options: ["As they are", "By date"])
            }
            old.facts[id] = SessionFacts(AskingSession(id: id, state: .closed, closedSince: now.addingTimeInterval(-days * 86_400)), name: name,
                                         project: "field-notes", since: now.addingTimeInterval(-days * 86_400))
        }
        host.model.show(MadeUpQuestions.reading(old.state, sessions: Array(old.facts.values), working: 2, now: now))
        section.turn(to: .closed)
        try shoot("closed", [.down])
        section.turn(to: .decided)
        try shoot("decided")
        // What stood still is answered, the rest can wait.
        var later = MadeUpQuestions.reading(now: now)
        later.state.asked.removeAll { ["q-video", "q-breaks", "q-edits"].contains($0.id) }
        host.model.show(MadeUpQuestions.reading(later.state, sessions: Array(later.facts.values), working: 2, now: now))
        section.turn(to: .done)
        try shoot("done")
        host.model.show(MadeUpQuestions.reading(now: now))
        section.turn(to: .home)
        section.search.open()
        section.search.words = "map"
        try shoot("search")
        section.search.close()
        var reading = MadeUpQuestions.reading(now: now)
        reading.state.leaving = [reading.byID["q-video"]!, reading.byID["q-breaks"]!].map {
            LeavingAnswer(question: $0, reply: .advised(for: $0), givenAt: Date(), releaseAt: Date().addingTimeInterval(10))
        }
        reading.state.asked.removeAll { ["q-video", "q-breaks", "q-edits"].contains($0.id) }
        reading.state.sent = [SentAnswers(session: "s-sync", count: 1, releasedAt: now, readAt: nil)]
        reading.home = QuestionsHome.make(reading.state, facts: reading.facts, inTerminal: [], working: 2, now: now)
        host.model.show(reading)
        try shoot("home-answered")
        section.start(["q-filters"])
        try shoot("card-strip")
        section.turn(to: .home)
        try shootTheUnusual(host.model, section) { try shoot($0) }
        host.model.surroundings.mayAsk = true
        let working = [("media-upload", "Edit · upload.ts", "acme-shop"), ("offline-sync", "Edit · merge.ts", "field-notes"),
                       ("search-filters", "Bash · npm test", "acme-shop")].map {
            SessionFacts(AskingSession(id: $0.0, state: .working), name: $0.0, project: $0.2, since: now, step: $0.1)
        }
        host.model.show(MadeUpQuestions.reading(QuestionsState(), sessions: working, working: 3, now: now))
        try shoot("empty")
    }

    /// Pages that few see: long names, a tree nobody keeps, an answer that did not go, a store that
    /// cannot be read, and a question that needs a yes.
    private func shootTheUnusual(_ model: QuestionsModel, _ section: QuestionsSection, _ shoot: (String) throws -> Void) throws {
        let names = [PanelPages.longBranch, "offline-sync-for-notes-with-pictures-and-voice-recordings", "checkout-redesign"]
            + (1...12).map { "field-notes-\($0)" }
        var state = QuestionsState()
        state.asked = names.enumerated().flatMap { index, name in
            (0...(index % 3)).map { number in
                MadeUpQuestions.question("l-\(index)-\(number)", "Should the \(name) export keep every picture at its full size, or make them smaller first?", session: name,
                                         topic: "Export", options: ["Keep them", "Smaller"]) { $0.holds = index < 4; $0.minutes = 3 }
            }
        }
        var approval = Question(id: "a-1", session: names[2], kind: .approval, title: "Publish the search beta to 40 testers?", revision: "1")
        approval.why = "All tests pass. The testers get an email at once, it cannot be called back."
        approval.holds = true
        state.asked.append(approval)
        let sessions = names.enumerated().map { index, name in
            SessionFacts(AskingSession(id: name, state: index < 4 ? .yourTurn : .working), name: name,
                         project: index == 0 ? PanelPages.repositories[0] : "acme-shop", since: now.addingTimeInterval(-3600 * Double(index + 1)))
        }
        var reading = MadeUpQuestions.reading(state, sessions: sessions, working: 11, now: now)
        reading.home.keeperless = [.init(folder: "/tmp/trail-guide/pages", source: "guide", title: "Trail guide", questions: 4)]
        reading.home.candidates = Array(sessions.prefix(3))
        model.show(reading)
        try shoot("home-long")
        section.start(["a-1"])
        try shoot("approval")
        section.turn(to: .home)
        reading.refused = ["l-0-0": "This question has changed. Look at it again."]
        model.show(reading)
        try shoot("refused")
        model.forget("l-0-0")
        reading.refused = [:]
        reading.problem = "The database disk image is malformed."
        model.show(reading)
        try shoot("problem")
        reading.problem = nil
        model.show(reading)
    }

    /// The panel's own window while things move: an answered card and the next one, and a row that
    /// went on working. What moment each picture catches depends on how busy the Mac is.
    func testRenderTheMotion() async throws {
        let out = try QuestionPictures.folder()
        let (host, notch, section, _) = try open()
        let panel = notch.controller
        panel.reduceMotion = { false }
        let window = try XCTUnwrap(panel.host.window)
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        func film(_ name: String, _ change: () -> Void) async throws {
            try await Task.sleep(nanoseconds: 1_200_000_000)
            change()
            for step in 1...8 {
                let bounds = panel.host.bounds
                let rep = try XCTUnwrap(NSBitmapImageRep(
                    bitmapDataPlanes: nil, pixelsWide: Int(bounds.width), pixelsHigh: Int(bounds.height), bitsPerSample: 8, samplesPerPixel: 4,
                    hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
                rep.size = bounds.size
                panel.host.cacheDisplay(in: bounds, to: rep)
                try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: out.appendingPathComponent("film-\(name)-\(step).png"))
                try await Task.sleep(nanoseconds: 35_000_000)
            }
        }
        section.start(host.model.home.all)
        try await film("next-card") { XCTAssertTrue(section.handleKey(.open)) }
        section.turn(to: .home)
        try await film("rows") {
            let old = MadeUpQuestions.reading(now: self.now)
            var facts = old.facts
            facts["s-promo"]?.standing = AskingSession(id: "s-promo", state: .working)
            var next = MadeUpQuestions.reading(old.state, sessions: Array(facts.values), inTerminal: old.home.inTerminal, working: 3, now: self.now)
            next.actions = 1
            host.model.show(next)
        }
    }

    // MARK: - In Projects

    /// Once, while Claude may not ask here and somebody waited long; and never again after "not for me".
    func testTheIntroductionIsForALongWait() throws {
        let world = try PanelPages.world(.projects, now: now)
        let state = world.state
        XCTAssertNil(state.questionsIntro(now: now), "the host cannot turn it on")
        state.turnOnQuestions = {}
        let project = try XCTUnwrap(state.recentSessionsByProject.keys.first)
        func waits(_ minutes: Double) {
            state.recentSessionsByProject = [project: [ProjectSessionRow(
                sessionId: "s-promo", title: "media-upload", cwd: "/tmp/acme-shop", location: "acme-shop", accountName: "work",
                lastActivity: now.addingTimeInterval(-minutes * 60), state: .asksYou, cmuxWorkspaceId: nil)]]
        }
        waits(9)
        XCTAssertNil(state.questionsIntro(now: now))
        waits(40)
        XCTAssertEqual(state.questionsIntro(now: now)?.title, "media-upload")
        XCTAssertEqual([2400, 7300, 180_000].map(QuestionsIntroCard.wait), ["40 min", "2 h", "2 days"])
        state.dismissQuestionsIntro()
        XCTAssertNil(state.questionsIntro(now: now))
    }

    func testACardSaysHowManyQuestionsItsSessionLeft() throws {
        let (host, _, section, _) = try open()
        XCTAssertEqual(host.model.questionsBySession["s-promo"], SessionQuestionCount(count: 2, holdsUp: true))
        XCTAssertEqual(host.model.questionsBySession["s-trail"], SessionQuestionCount(count: 10, holdsUp: false))
        host.openCards(of: "s-promo")
        XCTAssertEqual(section.page, .question("q-video"))
        XCTAssertEqual(host.model.place(of: "q-video")?.of, 2)
    }

    func testRenderTheCardsInProjects() throws {
        let out = try QuestionPictures.folder()
        let world = try PanelPages.world(.projects, now: now)
        let state = world.state
        state.turnOnQuestions = {}
        let rows = Array(state.recentSessionsByProject.values.joined().prefix(3))
        state.questionsBySession = [rows[0].sessionId: SessionQuestionCount(count: 2, holdsUp: true), rows[1].sessionId: SessionQuestionCount(count: 3, holdsUp: false)]
        let waited = ProjectSessionRow(sessionId: "s-promo", title: "media-upload", cwd: "/tmp/acme-shop", location: "acme-shop", accountName: "work",
                                       lastActivity: Date().addingTimeInterval(-2400), state: .asksYou, cmuxWorkspaceId: nil)
        let view = VStack(spacing: 8) {
            QuestionsIntroCard(state: state, session: waited)
            ForEach(rows) { SessionPreviewCard(state: state, row: $0) }
        }
        .padding(14).background(.black).environment(\.groveAccent, NotchTheme.cream)
        try PanelPages.shoot(view, size: CGSize(width: 460, height: 350), to: out.appendingPathComponent("projects-cards.png"))
    }
}
