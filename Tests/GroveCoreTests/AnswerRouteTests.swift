// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import XCTest
@testable import GroveCore

/// How an answer reaches its session. The terminal here is a list of lines: no test sends
/// anything to a session.
final class AnswerRouteTests: XCTestCase {
    private final class Paper: SessionTerminal, @unchecked Sendable {
        var takes = true
        var breaks = false
        private(set) var lines: [String] = []

        func canTakeLine(session: String) -> Bool { takes }
        func put(line: String, session: String) throws {
            if breaks { throw HarnessError.failed("gone") }
            lines.append(session + " ← " + line)
        }
    }

    private var fixture: HarnessFixture!
    private var store: HarnessStore!
    private let media = Asker(id: "media-upload")

    override func setUpWithError() throws {
        fixture = try HarnessFixture()
        store = try fixture.store()
    }

    override func tearDown() {
        store = nil
        fixture = nil
    }

    func testTheWay() {
        let now = fixture.start
        let paper = Paper()
        func way(_ state: SessionState, waiting: Bool = false, full: TimeInterval? = nil, terminal: SessionTerminal? = nil) -> AnswerRoute {
            AnswerRoute.decide(for: Recipient(id: "s", state: state, hasWaitingCall: waiting, fullUntil: full.map(now.addingTimeInterval)),
                               terminal: terminal, now: now)
        }
        XCTAssertEqual(way(.closed, waiting: true, terminal: paper), .nextStart)
        XCTAssertEqual(way(.working, waiting: true, terminal: paper), .waitingCall)
        XCTAssertEqual(way(.working, waiting: true, full: 60), .waitingCall)
        XCTAssertEqual(way(.needsPermission, terminal: paper), .afterDialog, "a line now would answer the dialog")
        XCTAssertEqual(way(.asksYou, terminal: paper), .afterDialog)
        XCTAssertEqual(way(.yourTurn, full: 60, terminal: paper), .atReset(now.addingTimeInterval(60)))
        XCTAssertEqual(way(.yourTurn, full: -60, terminal: paper), .message)
        XCTAssertEqual(way(.yourTurn, terminal: paper), .message)
        XCTAssertEqual(way(.working, terminal: paper), .message)
        XCTAssertEqual(way(.yourTurn), .wake)
        XCTAssertEqual(way(.working), .nextCall)
        paper.takes = false
        XCTAssertEqual(way(.yourTurn, terminal: paper), .wake)
        XCTAssertEqual(way(.working, terminal: paper), .nextCall)
    }

    private func answered(at seconds: TimeInterval) throws {
        let id = try store.ask([HarnessFixture.choice("Zanzibar or Quito?")], from: media, now: fixture.at(0))[0].id
        try store.answer(id, with: Reply(.picks([.option("2")]), note: "secret note"), now: fixture.at(seconds))
    }

    func testTheLineSaysHowManyAndNothingElse() throws {
        try answered(at: 0)
        let paper = Paper()
        let recipient = Recipient(id: media.id, state: .yourTurn)
        XCTAssertNil(try store.tell(recipient, through: paper, now: fixture.at(5)), "it can still be undone")
        XCTAssertEqual(try store.tell(recipient, through: paper, now: fixture.at(10)), .message)
        XCTAssertEqual(paper.lines.count, 1)
        XCTAssertTrue(paper.lines[0].contains("1 answer from the user is waiting"), paper.lines[0])
        for secret in ["Zanzibar", "Quito", "secret", "25 MB"] { XCTAssertFalse(paper.lines[0].contains(secret)) }
    }

    func testItIsToldOnceAndOnceMoreInOtherWords() throws {
        try answered(at: 0)
        let paper = Paper()
        let recipient = Recipient(id: media.id, state: .yourTurn)
        for seconds in [10.0, 11, 300, 609, 611, 700, 5_000] { _ = try store.tell(recipient, through: paper, now: fixture.at(seconds)) }
        XCTAssertEqual(paper.lines.count, 2)
        XCTAssertEqual(Set(paper.lines).count, 2, "Claude Code drops a message that repeats another")
        XCTAssertTrue(paper.lines[1].contains("still waits"), paper.lines[1])
    }

    func testAReadAnswerIsNotToldAbout() throws {
        try answered(at: 0)
        _ = try store.takeAnswers(for: media, now: fixture.at(20))
        let paper = Paper()
        XCTAssertNil(try store.tell(Recipient(id: media.id, state: .yourTurn), through: paper, now: fixture.at(30)))
        XCTAssertEqual(paper.lines, [])
    }

    func testALineThatDidNotGetThroughIsTriedAgain() throws {
        try answered(at: 0)
        let paper = Paper()
        paper.breaks = true
        let recipient = Recipient(id: media.id, state: .yourTurn)
        XCTAssertThrowsError(try store.tell(recipient, through: paper, now: fixture.at(20)))
        paper.breaks = false
        XCTAssertEqual(try store.tell(recipient, through: paper, now: fixture.at(21)), .message)
        XCTAssertTrue(paper.lines[0].contains("is waiting"), "for the session it is the first one")
    }

    func testAFullAccountIsNotKnockedOn() throws {
        try answered(at: 0)
        let paper = Paper()
        var recipient = Recipient(id: media.id, state: .yourTurn, fullUntil: fixture.at(1_000))
        XCTAssertEqual(try store.tell(recipient, through: paper, now: fixture.at(20)), .atReset(fixture.at(1_000)))
        XCTAssertEqual(paper.lines, [])
        recipient.fullUntil = fixture.at(1_000)
        XCTAssertEqual(try store.tell(recipient, through: paper, now: fixture.at(1_001)), .message)
        XCTAssertEqual(paper.lines.count, 1)
    }

    func testTheNextStartCarriesTheAnswers() throws {
        XCTAssertNil(try store.startPrompt(for: media, hasTools: true, now: fixture.at(0)))
        try answered(at: 0)
        let withTools = try XCTUnwrap(store.startPrompt(for: media, hasTools: true, now: fixture.at(20))).text
        XCTAssertTrue(withTools.contains("\"answers\" tool"), withTools)
        XCTAssertFalse(withTools.contains("25 MB"))
        XCTAssertEqual(try store.waitingAnswers(for: media.id, now: fixture.at(20)), 1, "it has not read them yet")
        let prompt = try XCTUnwrap(store.startPrompt(for: media, hasTools: false, now: fixture.at(21))), without = prompt.text
        XCTAssertTrue(without.contains("Keep 25 MB") && without.contains("secret note") && without.contains("Zanzibar or Quito?"), without)
        // The start failed: they wait. An answer given meanwhile is not in the prompt, and waits on.
        XCTAssertEqual(try store.startPrompt(for: media, hasTools: false, now: fixture.at(22)), prompt)
        XCTAssertEqual(try store.waitingAnswers(for: media.id, now: fixture.at(22)), 1)
        let other = try store.ask([HarnessFixture.choice("Which names?")], from: media, now: fixture.at(23))
        try store.answer(other[0].id, with: Reply(.picks([.option("1")])), now: fixture.at(24))
        try store.started(media, with: prompt, now: fixture.at(60))
        XCTAssertEqual(try store.waitingAnswers(for: media.id, now: fixture.at(60)), 1)
        let rest = try XCTUnwrap(store.startPrompt(for: media, hasTools: false, now: fixture.at(61)))
        XCTAssertTrue(rest.text.contains("Which names?") && !rest.text.contains("25 MB"), rest.text)
        try store.started(media, with: rest, now: fixture.at(62))
        XCTAssertNil(try store.startPrompt(for: media, hasTools: false, now: fixture.at(63)))
    }
}
