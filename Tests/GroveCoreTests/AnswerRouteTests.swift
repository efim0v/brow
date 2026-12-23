// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import XCTest
@testable import GroveCore

/// How an answer reaches its session. That it does is `BusWaiterTests`' to show.
final class AnswerRouteTests: XCTestCase {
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
        func way(_ state: SessionState, waiting: Bool = false, hears: Bool = false, full: TimeInterval? = nil) -> AnswerRoute {
            AnswerRoute.decide(for: Recipient(id: "s", state: state, hasWaitingCall: waiting, hears: hears, fullUntil: full.map(now.addingTimeInterval)), now: now)
        }
        XCTAssertEqual(way(.closed, waiting: true, hears: true), .nextStart)
        XCTAssertEqual(way(.working, waiting: true, hears: true), .waitingCall)
        XCTAssertEqual(way(.working, waiting: true, full: 60), .waitingCall)
        XCTAssertEqual(way(.needsPermission, hears: true), .afterDialog)
        XCTAssertEqual(way(.asksYou, hears: true), .afterDialog)
        XCTAssertEqual(way(.yourTurn, hears: true, full: 60), .atReset(now.addingTimeInterval(60)))
        XCTAssertEqual(way(.yourTurn, hears: true, full: -60), .message)
        XCTAssertEqual(way(.yourTurn, hears: true), .message)
        XCTAssertEqual(way(.working, hears: true), .message)
        XCTAssertEqual(way(.yourTurn), .wake)
        XCTAssertEqual(way(.working), .nextCall)
    }

    private func answered(at seconds: TimeInterval) throws {
        let id = try store.ask([HarnessFixture.choice("Zanzibar or Quito?")], from: media, now: fixture.at(0))[0].id
        try store.answer(id, with: Reply(.picks([.option("2")]), note: "secret note"), now: fixture.at(seconds))
    }

    func testTheLineSaysHowManyAndNothingElse() throws {
        try answered(at: 0)
        XCTAssertNil(try store.claimKnock(for: media.id, now: fixture.at(5)), "it can still be undone")
        XCTAssertEqual(try store.claimKnock(for: media.id, now: fixture.at(10))?.text, "Brow: 1 answer from the user waits. Call \"answers\".")
        XCTAssertEqual(Knock(answers: 2, at: fixture.start, again: false).text, "Brow: 2 answers from the user wait. Call \"answers\".")
    }

    func testItIsToldOnceAndOnceMore() throws {
        try answered(at: 0)
        let lines = try [10.0, 11, 300, 609, 611, 700, 5_000].compactMap { try store.claimKnock(for: media.id, now: fixture.at($0))?.text }
        XCTAssertEqual(lines, ["Brow: 1 answer from the user waits. Call \"answers\".", "Brow: 1 answer from the user still waits. Call \"answers\"."])
    }

    /// It comes the same way, but it is the session's own decision and not the user's word.
    func testWhatNobodyAnsweredInTimeIsNotCalledTheUsersAnswer() throws {
        var question = HarnessFixture.choice("Metric units?")
        question.withoutAnswer = .init(after: 3600, action: "Keep 25 MB", canBeUndone: true)
        _ = try store.ask([question], from: media, now: fixture.at(0))
        try store.settle(now: fixture.at(3601))
        XCTAssertEqual(try store.claimKnock(for: media.id, now: fixture.at(3601))?.text, "Brow: 1 question of yours was not answered in time. Call \"answers\".")
        for hasTools in [true, false] {
            let prompt = try XCTUnwrap(store.startPrompt(for: media, hasTools: hasTools, now: fixture.at(3602))).text
            XCTAssertTrue(prompt.hasPrefix("1 question you left in Brow was not answered in time."), prompt)
        }
        // With one the user has answered, that one is told of.
        try answered(at: 3700)
        XCTAssertEqual(try store.claimKnock(for: media.id, now: fixture.at(5000))?.text, "Brow: 1 answer from the user waits. Call \"answers\".")
        XCTAssertEqual(try store.takeAnswers(for: media, now: fixture.at(5001)).count, 2, "one call brings both")
    }

    func testAReadAnswerIsNotToldAbout() throws {
        try answered(at: 0)
        _ = try store.takeAnswers(for: media, now: fixture.at(20))
        XCTAssertNil(try store.claimKnock(for: media.id, now: fixture.at(30)))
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
        try store.started(with: prompt, now: fixture.at(60))
        XCTAssertEqual(try store.waitingAnswers(for: media.id, now: fixture.at(60)), 1)
        let rest = try XCTUnwrap(store.startPrompt(for: media, hasTools: false, now: fixture.at(61)))
        XCTAssertTrue(rest.text.contains("Which names?") && !rest.text.contains("25 MB"), rest.text)
        try store.started(with: rest, now: fixture.at(62))
        XCTAssertNil(try store.startPrompt(for: media, hasTools: false, now: fixture.at(63)))
    }
}
