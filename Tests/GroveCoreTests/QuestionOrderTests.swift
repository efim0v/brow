// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import XCTest
@testable import GroveCore

/// What stands still, in which order the user is asked, and how long it takes.
final class QuestionOrderTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_790_000_000)

    private func question(_ id: String, _ session: String?, holds: Bool = false, minutes: Int? = 1, askedAgo: TimeInterval = 60,
                          later: TimeInterval? = nil, origin: Question.Origin = .brow) -> Question {
        var question = Question(id: id, origin: origin, session: session, kind: .choice, title: id, parts: [.init()], revision: "1")
        question.holds = holds
        question.minutes = minutes
        question.askedAt = now.addingTimeInterval(-askedAgo)
        question.laterUntil = later.map(now.addingTimeInterval)
        return question
    }

    func testStandsStillIsAMarkAndASessionThatDoesNotWork() {
        let holding = [question("a", "s", holds: true)]
        func standing(_ session: AskingSession, _ questions: [Question]? = nil) -> QuestionGroup.Standing {
            QuestionOrder.standing(of: session, questions: questions ?? holding, now: now)
        }
        XCTAssertEqual(standing(.init(id: "s", state: .yourTurn)), .standsStill)
        XCTAssertEqual(standing(.init(id: "s", state: .needsPermission)), .standsStill)
        XCTAssertEqual(standing(.init(id: "s", state: .closed)), .standsStill)
        XCTAssertEqual(standing(.init(id: "s", state: .working)), .canWait, "it goes on, whatever its agent marked")
        XCTAssertEqual(standing(.init(id: "s", state: .yourTurn, worksInBackground: true)), .canWait, "its subagents work")
        XCTAssertEqual(standing(.init(id: "s", state: .yourTurn), [question("a", "s")]), .canWait, "nothing is held up")
        XCTAssertEqual(standing(.init(id: "s", state: nil)), .canWait, "what is not known is not claimed")
        XCTAssertEqual(standing(.init(id: "s", state: .closed, closedSince: now.addingTimeInterval(-4 * 86_400))), .fromClosed)
        XCTAssertEqual(standing(.init(id: "s", state: .closed, closedSince: now.addingTimeInterval(-2 * 86_400))), .standsStill)
    }

    func testTheOrder() {
        let questions = [
            question("old", "field-notes", askedAgo: 9_000), question("new", "docs-cleanup", askedAgo: 10),
            question("long", "media-upload", holds: true, minutes: 5), question("quick", "checkout", holds: true, minutes: 2),
            question("full", "offline-sync", holds: true, minutes: 1), question("gone", "archive", holds: true, askedAgo: 99_999),
        ]
        let groups = QuestionOrder.groups(questions, sessions: [
            .init(id: "field-notes", state: .working), .init(id: "docs-cleanup", state: .yourTurn), .init(id: "media-upload", state: .yourTurn),
            .init(id: "checkout", state: .yourTurn), .init(id: "offline-sync", state: .yourTurn, fullUntil: now.addingTimeInterval(3600)),
            .init(id: "archive", state: .closed, closedSince: now.addingTimeInterval(-10 * 86_400)),
        ], now: now)
        XCTAssertEqual(groups.map(\.session.id), ["checkout", "media-upload", "offline-sync", "field-notes", "docs-cleanup", "archive"])
        XCTAssertEqual(QuestionOrder.standingStill(groups), 3, "sessions, not questions")
    }

    /// Nobody saw it close, so what is known of it has to do: when it last spoke, when it asked.
    func testAClosedSessionNobodySawFoldsAsWell() {
        let day: TimeInterval = 86_400
        let questions = [question("a", "old", holds: true, askedAgo: 9 * day), question("b", "spoke", holds: true, askedAgo: 9 * day),
                         question("c", "asked", holds: true, askedAgo: day), question("d", "lives", holds: true, askedAgo: 9 * day)]
        let groups = QuestionOrder.groups(questions, sessions: [.init(id: "lives", state: .yourTurn)],
                                          lastSeen: ["old": now.addingTimeInterval(-8 * day), "spoke": now.addingTimeInterval(-day)], now: now)
        XCTAssertEqual(groups.filter { $0.standing == .fromClosed }.map(\.session.id), ["old"])
        XCTAssertEqual(QuestionOrder.standingStill(groups), 3)
    }

    func testAFullAccountCountsOnlyUntilItsReset() {
        let questions = [question("a", "one", holds: true, minutes: 1), question("b", "two", holds: true, minutes: 2)]
        let groups = QuestionOrder.groups(questions, sessions: [
            .init(id: "one", state: .yourTurn, fullUntil: now.addingTimeInterval(-1)), .init(id: "two", state: .yourTurn),
        ], now: now)
        XCTAssertEqual(groups.map(\.session.id), ["one", "two"])
    }

    func testInsideASessionWhatHoldsUpWorkComesFirst() {
        let groups = QuestionOrder.groups([
            question("first", "s", askedAgo: 300), question("held", "s", holds: true, askedAgo: 100), question("second", "s", askedAgo: 200),
        ], sessions: [.init(id: "s", state: .yourTurn)], now: now)
        XCTAssertEqual(groups.map { $0.questions.map(\.id) }, [["held", "first", "second"]])
    }

    func testWhatWasPutOffIsNotThere() {
        let questions = [question("a", "s", holds: true, later: 60), question("b", "s", later: -60)]
        let groups = QuestionOrder.groups(questions, sessions: [.init(id: "s", state: .yourTurn)], now: now)
        XCTAssertEqual(groups.map { $0.questions.map(\.id) }, [["b"]])
        XCTAssertEqual(groups.first?.standing, .canWait, "with the holding question put off, it leaves the count")
    }

    func testTwoTreesWithoutASessionAreTwoGroups() {
        let groups = QuestionOrder.groups([
            question("a", nil, holds: true, origin: .tree(folder: "/t", source: "lease", leaf: "a")),
            question("b", nil, holds: true, origin: .tree(folder: "/t", source: "shop", leaf: "b")),
        ], sessions: [], now: now)
        XCTAssertEqual(groups.count, 2)
        XCTAssertEqual(groups.map(\.standing), [.canWait, .canWait])
    }

    func testMinutes() {
        XCTAssertEqual(question("a", "s", minutes: 7).estimate, 7)
        var several = question("a", "s", minutes: nil)
        several.parts = [.init(), .init(), .init()]
        XCTAssertEqual(several.estimate, 3)
        several.kind = .check
        XCTAssertEqual(several.estimate, 2)
        let group = QuestionOrder.groups([question("a", "s", minutes: 7), question("b", "s", minutes: 2)], sessions: [], now: now)[0]
        XCTAssertEqual(group.minutes, 9)
    }

    func testWhatCanBeAcceptedTogether() {
        var one = question("a", "s")
        XCTAssertFalse(one.canBeAcceptedAsAdvised, "nothing is recommended")
        one.parts = [.init(advice: .text("Two months"))]
        XCTAssertTrue(one.canBeAcceptedAsAdvised)
        one.holds = true
        XCTAssertFalse(one.canBeAcceptedAsAdvised, "an important one is read by itself")
        one.holds = false
        one.kind = .approval
        XCTAssertFalse(one.canBeAcceptedAsAdvised, "a yes is given one by one")
        one.kind = .choice
        one.parts.append(.init(title: "And then?"))
        XCTAssertFalse(one.canBeAcceptedAsAdvised, "one part has no recommendation")
    }
}
