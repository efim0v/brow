// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import XCTest
@testable import GroveCore

/// The account a closed session opens on.
final class ResumeAccountTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private let opus = ModelFamily("opus")!, sonnet = ModelFamily("sonnet")!

    private func week(_ used: Double, resets: TimeInterval? = 86_400) -> AccountQueue.Reading.Window {
        .init(.week, used: used, resetsAt: resets.map { now.addingTimeInterval($0) })
    }
    private func reading(_ windows: AccountQueue.Reading.Window..., signedIn: Bool = true,
                         credits: AccountQueue.Reading.Credits? = nil) -> AccountQueue.Reading {
        .init(isSignedIn: signedIn, windows: windows, credits: credits)
    }
    private func pick(_ readings: [String: AccountQueue.Reading], queue: AccountQueue? = nil, models: Set<ModelFamily> = [],
                      blocked: Set<String> = [], asking: Set<String> = []) -> String {
        AccountQueue.toResume(own: "/a/pear", queue: queue, offered: ["/a/pear", "/a/plum", "/a/fig", "/a/quince"], readings: readings,
                              models: models, blocked: blocked, asking: asking, now: now)
    }

    func testItsOwnAccountWhileThatHasRoom() {
        XCTAssertEqual(pick(["/a/pear": reading(week(94)), "/a/plum": reading(week(1))]), "/a/pear")
        XCTAssertEqual(pick(["/a/pear": reading(week(94)), "/a/plum": reading(week(1))], queue: AccountQueue(["/a/plum", "/a/pear"])), "/a/pear")
    }

    func testAnAccountNobodyHasReadIsNoReasonToLeaveNorAPlaceToGo() {
        XCTAssertEqual(pick(["/a/plum": reading(week(1))]), "/a/pear")
        XCTAssertEqual(pick(["/a/pear": reading(week(99))]), "/a/pear")
        XCTAssertEqual(pick(["/a/pear": reading(week(99)), "/a/plum": reading()]), "/a/pear", "signed in, and no number yet")
    }

    func testWithoutAQueueTheOneWithTheMostRoom() {
        let five = AccountQueue.Reading.Window(.fiveHour, used: 60, resetsAt: now.addingTimeInterval(3_600))
        XCTAssertEqual(pick(["/a/pear": reading(week(99)), "/a/plum": reading(week(10), five), "/a/fig": reading(week(40)),
                             "/a/quince": reading(week(97))]), "/a/fig", "by the limit nearest its end")
        XCTAssertEqual(pick(["/a/pear": reading(week(99)), "/a/plum": reading(week(40)), "/a/fig": reading(week(40))]), "/a/plum", "the first of equals")
        XCTAssertEqual(pick(["/a/pear": reading(week(99)), "/a/plum": reading(week(40)), "/a/fig": reading(week(100, resets: -60))]), "/a/fig",
                       "its limit has begun anew")
    }

    func testWithAQueueTheNextOfIt() {
        let queue = AccountQueue(["/a/pear", "/a/plum", "/a/fig"])
        let readings = ["/a/pear": reading(week(99)), "/a/plum": reading(week(80)), "/a/fig": reading(week(5)), "/a/quince": reading(week(0))]
        XCTAssertEqual(pick(readings, queue: queue), "/a/plum")
        XCTAssertEqual(pick(readings, queue: queue, blocked: ["/a/plum"]), "/a/fig")
        XCTAssertEqual(pick(["/a/pear": reading(week(99)), "/a/plum": reading(week(98)), "/a/quince": reading(week(0))], queue: queue), "/a/pear",
                       "nobody outside the queue is asked")
    }

    func testAnotherModelsWeekDoesNotCount() {
        let readings = ["/a/pear": reading(week(20), .init(.model(opus), used: 100, resetsAt: now.addingTimeInterval(60))), "/a/plum": reading(week(30))]
        XCTAssertEqual(pick(readings, models: [sonnet]), "/a/pear")
        XCTAssertEqual(pick(readings, models: [opus]), "/a/plum")
    }

    func testASignedOutAccountIsLeftAndNeverTaken() {
        XCTAssertEqual(pick(["/a/pear": reading(signedIn: false), "/a/plum": reading(week(0), signedIn: false), "/a/fig": reading(week(50))]), "/a/fig")
    }

    func testAnAccountWithAQuestionInTheWayIsNotTaken() {
        XCTAssertEqual(pick(["/a/pear": reading(week(99)), "/a/plum": reading(week(0)), "/a/fig": reading(week(50))], blocked: ["/a/plum"]), "/a/fig")
    }

    /// The queue ends on usage credits: with nobody left, it goes on where the queue says, the
    /// last of it.
    func testAQueueThatEndsOnCreditsGoesToItsLastAccount() {
        let readings = ["/a/pear": reading(week(100), credits: .on), "/a/plum": reading(week(100), credits: .on)]
        XCTAssertEqual(pick(readings, queue: AccountQueue(["/a/pear", "/a/plum"], endsOnCredits: true)), "/a/plum")
        XCTAssertEqual(pick(readings, queue: AccountQueue(["/a/plum", "/a/pear"], endsOnCredits: true)), "/a/pear")
        XCTAssertEqual(pick(readings, queue: AccountQueue(["/a/pear", "/a/plum"])), "/a/pear", "and stays when it does not")
    }

    /// A question of Claude Code's is answered in the terminal: such an account comes after those
    /// without one, and before staying where nothing goes on.
    func testAnAccountThatAsksFirstComesAfterThoseThatDoNot() {
        let full = reading(week(99)), free = reading(week(0)), half = reading(week(50))
        XCTAssertEqual(pick(["/a/pear": full, "/a/plum": free, "/a/fig": half], asking: ["/a/plum"]), "/a/fig")
        XCTAssertEqual(pick(["/a/pear": full, "/a/plum": free], asking: ["/a/plum"]), "/a/plum")
        XCTAssertEqual(pick(["/a/pear": half, "/a/plum": free], asking: ["/a/plum"]), "/a/pear")
        let queue = AccountQueue(["/a/pear", "/a/plum", "/a/fig"], endsOnCredits: true)
        XCTAssertEqual(pick(["/a/pear": full, "/a/plum": free, "/a/fig": half], queue: queue, asking: ["/a/plum"]), "/a/fig")
        let paid = reading(week(99), credits: .on)
        XCTAssertEqual(pick(["/a/pear": full, "/a/plum": free, "/a/fig": paid], queue: queue, asking: ["/a/plum"]), "/a/plum", "before money is spent")
        XCTAssertEqual(pick(["/a/pear": full, "/a/plum": full, "/a/fig": paid], queue: queue, asking: ["/a/plum"]), "/a/fig")
    }
}
