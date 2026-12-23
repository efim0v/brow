// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import AppKit
import SwiftUI
import XCTest
@testable import BrowKit
@testable import GroveAppKit
@testable import GroveCore

/// Ten questions in a row by keys, through the panel as the keys really come: held down, typed into
/// a note, pressed twice.
@MainActor
final class QuestionKeysTests: XCTestCase {
    private let now = Date()
    private var time: TimeInterval = 1000

    /// The panel open on Questions. The section's own clock stands still until the test moves it.
    private func open(_ reading: QuestionsReading? = nil) throws -> (panel: NotchPanelController, model: QuestionsModel, section: QuestionsSection) {
        let world = try PanelPages.world(.questions, now: now)
        let notch = try NotchRender.open(store: world.store, clock: PanelClock(now: { [now] in now }), tab: .limits,
                                         screen: MadeUpLimits.screen14, host: world.host, pinned: true)
        let model = QuestionsModel(clock: { [now] in now })
        model.show(reading ?? MadeUpQuestions.reading(now: now))
        let host = QuestionsHost(model: model)
        host.notch = notch.controller
        host.section.uptime = { [unowned self] in time }
        notch.controller.openPinned(on: .questions)
        addTeardownBlock { @MainActor in
            notch.controller.hide()
            withExtendedLifetime((world, host)) {}
        }
        return (notch.controller, model, host.section)
    }

    private func settle(_ seconds: TimeInterval = 0.3) {
        time += 1
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }

    private func reading(_ questions: [Question], state: SessionState = .yourTurn) -> QuestionsReading {
        var all = QuestionsState()
        all.asked = questions
        let sessions = Set(questions.compactMap(\.session)).sorted().map {
            SessionFacts(AskingSession(id: $0, state: state), name: $0, project: "acme-shop", since: now.addingTimeInterval(-60))
        }
        return MadeUpQuestions.reading(all, sessions: sessions, now: now)
    }

    @discardableResult
    private func press(_ panel: NotchPanelController, _ code: UInt16, _ typed: String, editing: Bool = false, _ flags: NSEvent.ModifierFlags = [],
                       held: Bool = false) throws -> Bool {
        let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil,
                                                   characters: typed, charactersIgnoringModifiers: typed, isARepeat: held, keyCode: code))
        return panel.handle(NotchKeyPress(event: event, editingText: editing))
    }

    private func answer(_ panel: NotchPanelController, held: Bool = false) throws { XCTAssertTrue(try press(panel, 36, "\r", held: held)) }

    private func type(_ text: String, into panel: NotchPanelController) throws { for letter in text { try press(panel, 200, String(letter)) } }

    // MARK: - ↩

    /// The key is held a moment too long: one card is answered, the next is there to be read.
    func testReturnHeldDownAnswersOneCard() throws {
        let (panel, model, section) = try open()
        section.start(model.home.all)
        settle()
        let before = model.open.count
        try answer(panel)
        for _ in 0..<12 {
            time += 0.03
            try answer(panel, held: true)
        }
        time += 5
        try answer(panel, held: true)
        XCTAssertEqual(model.open.count, before - 1)
        time += 5
        try answer(panel)
        XCTAssertEqual(model.open.count, before - 2, "let go and pressed again")
    }

    /// Pressed twice: the second one comes while the next card slides in.
    func testReturnAnswersOnlyWhatCouldBeRead() throws {
        let (panel, model, section) = try open()
        section.start(model.home.all)
        settle()
        let before = model.open.count
        try answer(panel)
        time += 0.1
        try answer(panel)
        XCTAssertEqual(model.open.count, before - 1)
        try press(panel, 19, "2")
        time += 0.05
        try answer(panel)
        XCTAssertEqual(model.open.count, before - 2, "whoever chose on it has read it")
    }

    /// The same ↩ that opened the suggestions does not accept them.
    func testASecondReturnDoesNotAcceptTheReview() throws {
        let (panel, model, section) = try open()
        section.turn(to: .review("s-trail"))
        time += 0.1
        let before = model.open.count
        try answer(panel)
        XCTAssertEqual(model.open.count, before)
        settle()
        try answer(panel)
        XCTAssertEqual(model.open.count, before - 9)
    }

    /// "3 questions" on the button are three on the cards; what can wait comes when he goes on.
    func testAnswerGoesThroughWhatStandsStillAndThenOffersTheRest() throws {
        let (panel, model, section) = try open()
        settle()
        XCTAssertEqual(model.home.standingQuestions, 3)
        try answer(panel)
        XCTAssertEqual(model.place(of: "q-video")?.of, 3)
        for _ in 0..<3 {
            time += 1
            try answer(panel)
        }
        XCTAssertEqual(section.page, .done)
        XCTAssertEqual(QuestionsDoneView.words(model).title, "Nobody waits any more")
        XCTAssertEqual(QuestionsDoneView.words(model).subtitle, "\(model.home.all.count) questions can wait")
        settle()
        try answer(panel)
        guard case .question(let id) = section.page else { return XCTFail("↩ goes on") }
        XCTAssertEqual(model.place(of: id)?.of, model.home.all.count)
    }

    // MARK: - Typing

    func testAWrittenAnswerMayBeginWithADigit() throws {
        let free = MadeUpQuestions.question("q-size", "How large may a file be?", session: "media", topic: "media-upload", options: [], advised: false)
        let choice = MadeUpQuestions.question("q-where", "Where is it made smaller?", session: "media", topic: "media-upload", options: ["On the phone", "On the server"])
        let (panel, model, section) = try open(reading([free, choice]))
        section.start(["q-size", "q-where"])
        settle(0.05)
        try type("25 MB", into: panel)
        XCTAssertEqual(section.form(for: free).draft, ReplyDraft(picks: [0: .text("25 MB")]))
        time += 1
        try answer(panel)
        XCTAssertEqual(section.page, .question("q-where"))
        time += 1
        try type("90 MB", into: panel)
        XCTAssertEqual(section.form(for: choice).draft, ReplyDraft(picks: [0: .option("1")], note: "90 MB"))
        XCTAssertEqual(model.open.map(\.id), ["q-where"])
    }

    /// In a window of its own: ↩ answers from the note, the keyboard is the next card's at once, and
    /// Esc leaves the note before it leaves the card.
    func testTheNoteGivesTheKeyboardBack() async throws {
        let (panel, model, section) = try open()
        let window = try XCTUnwrap(panel.host.window)
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        section.start(model.home.all)
        func waitForTheField() async throws {
            for _ in 0..<200 where !(window.firstResponder is NSText && section.form(for: section.card(section.front)!).isWriting) {
                try await Task.sleep(nanoseconds: 20_000_000)
            }
            XCTAssertTrue(window.firstResponder is NSText)
        }
        try await Task.sleep(nanoseconds: 500_000_000)
        time += 1
        try type("n", into: panel)
        try await waitForTheField()
        let first = section.form(for: try XCTUnwrap(section.card("q-video")))
        XCTAssertEqual(CardFooter.words(first, hasOthers: true), "↩ answer · ⇧↩ new line · esc leaves the text")
        XCTAssertFalse(try press(panel, 36, "\r", editing: true, .shift), "a new line is the field's")
        XCTAssertTrue(try press(panel, 53, "\u{1B}", editing: true))
        XCTAssertFalse(window.firstResponder is NSText)
        XCTAssertEqual(section.page, .question("q-video"), "the card stays")
        XCTAssertEqual(first.draft.note, "n")
        try type("o", into: panel)
        try await waitForTheField()
        XCTAssertTrue(try press(panel, 36, "\r", editing: true))
        XCTAssertFalse(window.firstResponder is NSText, "before the next card begins to slide")
        XCTAssertEqual(section.page, .question("q-breaks"))
        try press(panel, 19, "2")
        XCTAssertEqual(section.form(for: try XCTUnwrap(section.card("q-breaks"))).chosen(), .option("2"))
        first.write("stray", in: nil)
        XCTAssertFalse(model.hasUnsaved("q-video"), "an answered card keeps nothing any more")
    }

    /// The field was asked to take the keyboard and the card was left in the same moment.
    func testAFieldOfALeftCardDoesNotTakeTheKeyboard() async throws {
        let (panel, model, section) = try open()
        let window = try XCTUnwrap(panel.host.window)
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        section.start(model.home.all)
        try await Task.sleep(nanoseconds: 500_000_000)
        time += 1
        try type("n", into: panel)
        try answer(panel)
        XCTAssertEqual(section.page, .question("q-breaks"))
        for _ in 0..<20 {
            XCTAssertFalse(window.firstResponder is NSText)
            try await Task.sleep(nanoseconds: 20_000_000)
        }
    }

    func testTheFooterSaysWhatTheKeysDoHere() throws {
        let form = { (question: Question) in AnswerFormModel(question: question) }
        XCTAssertEqual(CardFooter.words(form(SampleQuestions.choice), hasOthers: true),
                       "1–4 choose · ↩ answer · ← → others · ⌘L in 3 hours · ⌘⌫ not needed · esc back")
        XCTAssertTrue(CardFooter.words(form(SampleQuestions.check), hasOthers: false).hasPrefix("1–2 choose · ↩ answer · ⌘L"))
        XCTAssertTrue(CardFooter.words(form(SampleQuestions.free), hasOthers: false).hasPrefix("just type"))
    }

    func testLaterAndNotNeededHaveKeys() throws {
        let (panel, model, section) = try open()
        section.start(model.home.all)
        settle(0.05)
        XCTAssertTrue(try press(panel, 37, "l", .command))
        XCTAssertFalse(model.open.contains { $0.id == "q-video" })
        XCTAssertEqual(section.page, .question("q-breaks"))
        XCTAssertTrue(try press(panel, 51, "\u{7F}", .command))
        XCTAssertFalse(model.open.contains { $0.id == "q-breaks" })
        let trail = try XCTUnwrap(model.question("t-0"))
        XCTAssertEqual(section.later(trail).map(\.title).last, "All from trail-guide tomorrow")
        section.turn(to: .question("t-0"))
        section.later(trail).last?.perform()
        XCTAssertFalse(model.open.contains { $0.session == "s-trail" })
    }

    // MARK: - Lists

    /// The search field has the keyboard, and the results are gone through all the same.
    func testSearchResultsOpenFromTheField() throws {
        let (panel, model, section) = try open()
        XCTAssertTrue(try press(panel, 3, "f", .command))
        section.search.words = "map"
        settle()
        let found = QuestionsSearch.hits("map", in: model.open).map(\.id)
        XCTAssertGreaterThan(found.count, 2)
        XCTAssertTrue(try press(panel, 125, "", editing: true))
        settle()
        XCTAssertTrue(try press(panel, 36, "\r", editing: true))
        XCTAssertEqual(section.page, .question(found[1]), "the first is marked from the beginning")
    }

    func testTheRowTheKeysAreOnIsInSight() async throws {
        let questions = (0..<40).map { MadeUpQuestions.question("q-\($0)", "Question \($0)?", session: "session-\($0)", topic: "Map", options: ["Yes", "No"]) }
        let (panel, _, _) = try open(reading(questions, state: .working))
        let window = try XCTUnwrap(panel.host.window)
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        try await Task.sleep(nanoseconds: 400_000_000)
        XCTAssertEqual(try offset(in: panel), 0)
        for _ in 0..<25 {
            try press(panel, 125, "")
            try await Task.sleep(nanoseconds: 15_000_000)
        }
        try await eventually { try self.offset(in: panel) > 300 }
    }

    func testTheNextPartIsInSight() async throws {
        var question = MadeUpQuestions.question("q-six", "Six things before the release", session: "guide", topic: "Release", options: [], advised: false)
        question.parts = (1...6).map { .init(title: "Thing \($0)?", options: [.init(key: "1", text: "This way"), .init(key: "2", text: "That way")]) }
        let (panel, _, section) = try open(reading([question]))
        let window = try XCTUnwrap(panel.host.window)
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        section.start(["q-six"])
        try await Task.sleep(nanoseconds: 600_000_000)
        for _ in 0..<4 {
            try press(panel, 18, "1")
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertEqual(section.form(for: question).part, 4)
        try await eventually { try self.offset(in: panel) > 100 }
    }

    private func offset(in panel: NotchPanelController) throws -> CGFloat {
        func scrolls(_ view: NSView) -> [NSScrollView] { ((view as? NSScrollView).map { [$0] } ?? []) + view.subviews.flatMap(scrolls) }
        // The note's own never scrolls here.
        return scrolls(panel.host).map { $0.contentView.bounds.origin.y }.max() ?? 0
    }

    private func eventually(_ isTrue: () throws -> Bool) async throws {
        for _ in 0..<300 {
            if try isTrue() { return }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTFail("never")
    }

    // MARK: - The review

    func testWhatIsUntickedStaysUnticked() throws {
        let (panel, model, section) = try open()
        section.turn(to: .review("s-trail"))
        settle(1)
        XCTAssertTrue(try press(panel, 125, ""))
        XCTAssertTrue(try press(panel, 49, " "))
        settle(0.05)
        let left = try XCTUnwrap(model.reviewed("s-trail").first { model.reviews["s-trail"]?.takes($0) == false })
        // To another card and back, and through a closed panel.
        section.start(["t-own"])
        settle()
        section.goBack()
        section.turn(to: .home)
        section.visibilityChanged(false)
        section.visibilityChanged(true)
        // Its agent asks one more meanwhile.
        var reading = MadeUpQuestions.reading(now: now)
        reading.state.asked.append(MadeUpQuestions.question("t-new", "Show the wind?", session: "s-trail", topic: "Map", options: ["Yes", "No"]))
        model.show(MadeUpQuestions.reading(reading.state, sessions: Array(reading.facts.values), now: now))
        section.turn(to: .review("s-trail"))
        settle(1)
        let choice = try XCTUnwrap(model.reviews["s-trail"]), new = try XCTUnwrap(model.question("t-new"))
        XCTAssertFalse(choice.takes(left))
        XCTAssertFalse(choice.takes(new), "nothing is accepted that came after he looked")
        XCTAssertTrue(choice.isNew(new))
        try answer(panel)
        XCTAssertEqual(Set(model.open.filter { $0.session == "s-trail" }.map(\.id)), [left.id, "t-new", "t-own"])
        XCTAssertEqual(section.page, .home)
    }

    /// Down to one it still shows that one; with none left it is over.
    func testTheReviewIsNeverEmpty() throws {
        let (_, model, section) = try open()
        section.turn(to: .review("s-trail"))
        settle(0.1)
        let reading = MadeUpQuestions.reading(now: now)
        func leave(_ count: Int) {
            var state = reading.state
            let gone = Set((count..<9).map { "t-\($0)" })
            state.asked.removeAll { gone.contains($0.id) }
            model.show(MadeUpQuestions.reading(state, sessions: Array(reading.facts.values), now: now))
            settle()
        }
        leave(1)
        XCTAssertEqual(section.page, .review("s-trail"))
        XCTAssertEqual(model.reviewed("s-trail").map(\.id), ["t-0"])
        leave(0)
        XCTAssertEqual(section.page, .home)
    }
}

private extension QuestionsSection {
    /// The question whose card is in front.
    var front: String {
        if case .question(let id) = page { return id }
        return ""
    }
}
