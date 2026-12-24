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
        /// What stands in Notification Center.
        var standing: Set<String> = []
        var onOpen: ((String) -> Void)?
        func post(_ notice: StandstillNotice) {
            posted.append(notice)
            standing.insert(notice.session)
        }
        func keepStanding(_ sessions: Set<String>) { standing.formIntersection(sessions) }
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
        XCTAssertEqual(poster.standing, ["s-promo"])

        // It goes on, and stops again.
        stops(.working, since: now)
        XCTAssertEqual(poster.standing, [])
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
        XCTAssertEqual(poster.standing, [])
    }

    func testANoticeOfAnEarlierLaunchGoesWhenItsQuestionsAreAnswered() {
        poster.standing = ["s-promo", "s-other"]
        model.panelChanged(open: true)
        model.panelChanged(open: false)
        var unread = MadeUpQuestions.reading(QuestionsState(), sessions: [], now: now)
        unread.problem = "The store is busy."
        model.show(unread)
        XCTAssertEqual(poster.standing, ["s-promo", "s-other"], "nothing is known yet")
        stops(since: start.addingTimeInterval(-3600))
        XCTAssertEqual(poster.standing, ["s-promo"], "answered while Brow was closed")
        XCTAssertEqual(poster.posted, [])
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

    /// As whoever wakes a session with an answer counts it: one that is kept until the reset is
    /// not said to arrive now, and nobody is asked for it.
    func testAnAccountIsFullWhenItsSessionsAreNotWokenWithAnAnswerAnyMore() {
        func fullUntil(_ used: Double) -> Date? {
            let account = DiscoveredAccount(organizationUuid: "org-a", email: "work@example.com", tier: nil, configDir: "/made-up/work", aliasDirs: [], tokenExpiresAt: nil)
            let snapshot = LimitSnapshot(organizationUuid: "org-a", fetchedAt: now, fiveHour: CapturedWindow(usedPercentage: used, resetsAt: "2026-10-15T18:40:00Z"),
                                         sevenDay: nil, weeklyScoped: nil, weeklyScopedModel: nil)
            let row = AccountRow(account: account, name: "Work", snapshot: snapshot, status: .ok, tokenStatus: "valid")
            return QuestionsHost.surroundings(accounts: [row], state: nil, mayAsk: true, now: Date(timeIntervalSince1970: 1_792_065_600)).fullUntil["/made-up/work"]
        }
        XCTAssertNil(fullUntil(AccountQueue.threshold))
        XCTAssertNil(fullUntil(AccountQueue.empty - 1))
        XCTAssertNotNil(fullUntil(AccountQueue.empty))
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
        // XCTest makes its cases long before it runs them, and `start` is from then.
        now = Date()
        stops(since: Date().addingTimeInterval(-StandstillNotices.after + 0.3))
        XCTAssertEqual(poster.posted, [])
        now = Date().addingTimeInterval(1)
        let end = Date().addingTimeInterval(30)
        while poster.posted.isEmpty, Date() < end { try? await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertEqual(poster.posted.count, 1)
    }
}
