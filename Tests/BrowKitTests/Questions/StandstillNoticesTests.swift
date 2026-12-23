// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import XCTest
@testable import BrowKit
@testable import GroveCore

/// When Brow says that a session stands still, and in which words.
@MainActor
final class StandstillNoticesTests: XCTestCase {
    private final class Poster: QuestionNoticePosting {
        var posted: [StandstillNotice] = []
        var withdrawn: [String] = []
        var onOpen: ((String) -> Void)?
        func post(_ notice: StandstillNotice) { posted.append(notice) }
        func withdraw(_ sessions: [String]) { withdrawn += sessions }
    }

    private let start = Date()
    private var now = Date()
    private let poster = Poster()
    private let model = QuestionsModel()
    private var isAllowed = true
    private lazy var notices = StandstillNotices(model: model, poster: poster, isAllowed: { [unowned self] in isAllowed }, clock: { [unowned self] in now })

    override func setUp() async throws {
        now = start
        _ = notices
    }

    /// media-upload with two questions that hold it up, idle since `since`.
    private func stops(_ state: SessionState = .yourTurn, since: Date, fullUntil: Date? = nil, asks: Bool = true) {
        let facts = SessionFacts(AskingSession(id: "s-promo", state: state, fullUntil: fullUntil), name: "media-upload", project: "acme-shop",
                                 cwd: nil, since: since, prompt: nil, reply: nil)
        var state = QuestionsState()
        if asks {
            state.asked = ["Raise the limit?", "Start again?"].enumerated().map { index, title in
                MadeUpQuestions.question("q-\(index)", title, session: "s-promo", topic: "media-upload", options: ["Yes", "No"]) { $0.holds = true; $0.minutes = 2 }
            }
        }
        model.show(MadeUpQuestions.reading(state, sessions: [facts], now: now))
    }

    func testItSaysWhoAndHowMuchOncePerStop() {
        stops(since: now)
        XCTAssertEqual(poster.posted, [], "two minutes first")
        now += 121
        notices.look()
        XCTAssertEqual(poster.posted, [StandstillNotice(session: "s-promo", name: "media-upload", questions: 2, minutes: 4, first: "q-0")])
        XCTAssertEqual(poster.posted.first?.title, "media-upload stands still")
        XCTAssertEqual(poster.posted.first?.body, "2 questions, about 4 min")
        let since = start
        now += 600
        stops(since: since)
        XCTAssertEqual(poster.posted.count, 1)

        // It goes on, and stops again.
        stops(.working, since: now)
        XCTAssertEqual(poster.withdrawn, ["s-promo"])
        stops(since: now)
        now += 121
        notices.look()
        XCTAssertEqual(poster.posted.count, 2)
    }

    func testAnsweredMeansTheNoticeGoes() {
        stops(since: now)
        now += 121
        notices.look()
        stops(since: start, asks: false)
        XCTAssertEqual(poster.withdrawn, ["s-promo"])
    }

    func testNothingIsSaidWhileThePanelIsOpen() {
        model.panelChanged(open: true)
        stops(since: now)
        now += 121
        notices.look()
        model.panelChanged(open: false)
        now += 600
        notices.look()
        XCTAssertEqual(poster.posted, [], "he saw the number")
    }

    func testWhatAnAnswerWouldNotMoveIsNotSaid() {
        for (state, full) in [(SessionState.needsPermission, nil), (.closed, nil), (.yourTurn, start.addingTimeInterval(9000))] as [(SessionState, Date?)] {
            now = start
            stops(state, since: now, fullUntil: full)
            now += 121
            notices.look()
        }
        XCTAssertEqual(poster.posted, [])
    }

    func testAStopFromBeforeBrowStartedIsNotNews() {
        stops(since: start.addingTimeInterval(-3600))
        XCTAssertEqual(poster.posted, [])
    }

    func testSwitchedOffItIsSilent() {
        isAllowed = false
        stops(since: now)
        now += 121
        notices.look()
        XCTAssertEqual(poster.posted, [])
    }

    /// It wakes by itself, for that one moment.
    func testItWakesWhenTheTwoMinutesAreOver() async {
        // Not `start`: XCTest makes every test of a run at its beginning, and this one would wait for
        // as long as the others before it took.
        now = Date()
        stops(since: now.addingTimeInterval(-StandstillNotices.after + 0.3))
        XCTAssertEqual(poster.posted, [])
        now = Date().addingTimeInterval(1)
        let end = Date().addingTimeInterval(10)
        while poster.posted.isEmpty, Date() < end { try? await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertEqual(poster.posted.count, 1)
    }
}
