// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import GroveCore
import XCTest
@testable import GroveAppKit

/// What the queue's screens say of an account, and what they make of clicks.
final class QueueModelTests: XCTestCase {
    private let utc = TimeZone(identifier: "UTC")!
    /// Wednesday, 23:40.
    private let now = ISO8601DateFormatter().date(from: "2026-12-23T23:40:00Z")!
    private func at(_ text: String) -> Date { ISO8601DateFormatter().date(from: text)! }

    private func limits(fiveHour: (Double, String)? = nil, week: (Double, String)? = nil,
                        scoped: [AccountLimits.Scoped] = []) -> AccountLimits {
        AccountLimits(fiveHour: fiveHour?.0, weekly: week?.0, stale: false, fiveHourResetsAt: fiveHour.map { at($0.1) },
                      weeklyResetsAt: week.map { at($0.1) }, scoped: scoped)
    }

    private func standing(_ limits: AccountLimits?, signedOut: Bool = false, obstacle: AccountReadiness.Obstacle? = nil,
                          models: Set<ModelFamily> = [], others: AccountStanding.Others = .init()) -> AccountStanding {
        .of(limits: limits, isSignedOut: signedOut, obstacle: obstacle, models: models, others: others, now: now)
    }

    private func line(_ standing: AccountStanding) -> String { standing.line(name: "Personal", plan: "Max", now: now, timeZone: utc) }

    /// With one account there is nothing to click.
    func testTheOnlyAccountIsNotAskedForAnOrder() {
        XCTAssertEqual(QueueWords.withoutQueue(on: "Work"), "Click the accounts this session may go on with after Work, in the order to use them.")
        XCTAssertEqual(QueueWords.withoutQueue(on: "Work", hasOthers: false),
                       "There is no other account to go on with. You can add one in Settings › Accounts.")
    }

    func testAnAccountWithRoomSaysItsPlanAndWhenItsNearestLimitResets() {
        let free = standing(limits(fiveHour: (12, "2026-12-24T03:00:00Z"), week: (34, "2026-12-27T17:00:00Z")))
        XCTAssertEqual(free.place, .ready)
        XCTAssertEqual(free.meter, .init(label: "week", used: 34))
        XCTAssertEqual(line(free), "Max · resets Sun 17:00")
        XCTAssertTrue(free.canTake)
    }

    /// The limit nearest its end is the one shown, and only the ones that count for the session.
    func testTheMeterIsTheFullestLimitThatCountsForTheSession() {
        let opus = AccountLimits.Scoped(model: "Opus", used: 97, resetsAt: at("2026-12-26T09:00:00Z"), readAt: now)
        let account = limits(fiveHour: (61, "2026-12-24T01:00:00Z"), week: (40, "2026-12-27T17:00:00Z"), scoped: [opus])
        XCTAssertEqual(standing(account).meter, AccountStanding.Meter(label: "5h", used: 61))
        XCTAssertTrue(standing(account).canTake)
        let forOpus = standing(account, models: [ModelFamily("Opus")!])
        XCTAssertEqual(forOpus.meter, AccountStanding.Meter(label: "Opus", used: 97))
        XCTAssertEqual(line(forOpus), "full until Sat 09:00")
        XCTAssertFalse(forOpus.canTake)
    }

    /// Room only when the last of its full limits has begun anew.
    func testAFullAccountSaysUntilWhen() {
        let full = standing(limits(fiveHour: (100, "2026-12-24T01:00:00Z"), week: (95, "2026-12-24T07:00:00Z")))
        XCTAssertEqual(full.place, .full(until: at("2026-12-24T07:00:00Z")))
        XCTAssertEqual(line(full), "full until Thu 07:00")
        XCTAssertEqual(standing(AccountLimits(fiveHour: nil, weekly: 100, stale: false)).place, .full(until: nil))
    }

    func testAnAccountWhoseLimitHasResetSinceItWasReadIsFree() {
        let free = standing(limits(week: (100, "2026-12-23T07:00:00Z")))
        XCTAssertEqual(free.place, .free(since: at("2026-12-23T07:00:00Z")))
        XCTAssertEqual(line(free), "free since 07:00")
        XCTAssertEqual(free.meter?.used, 0)
        XCTAssertTrue(free.canTake)
    }

    func testWhatStandsInTheWayComesBeforeTheNumbers() {
        let room = limits(week: (8, "2026-12-28T09:00:00Z"))
        XCTAssertEqual(line(standing(room, signedOut: true)), "not signed in")
        XCTAssertEqual(line(standing(room, obstacle: .untrusted(folder: "/ws"))), "open this folder once as Personal")
        XCTAssertEqual(line(standing(room, obstacle: .neverOpened)), "open Claude Code once as Personal")
        XCTAssertEqual(line(standing(nil)), "limits not read yet")
        XCTAssertFalse(standing(nil).canTake)
    }

    func testWhoElseUsesTheAccountIsSaid() {
        let room = limits(week: (8, "2026-12-28T09:00:00Z"))
        XCTAssertEqual(line(standing(room, others: .init(running: 2))), "Max · 2 sessions run on it now")
        XCTAssertEqual(line(standing(room, others: .init(running: 1))), "Max · 1 session runs on it now")
        XCTAssertEqual(line(standing(room, others: .init(queued: 1))), "Max · next for 1 more session")
        XCTAssertEqual(line(standing(limits(week: (100, "2026-12-24T07:00:00Z")), others: .init(queued: 3))),
                       "full until Thu 07:00", "nothing beside the one thing that counts")
    }

    func testTimesAreShortAndUnambiguous() {
        XCTAssertEqual(QueueClock.time(at("2026-12-23T07:00:00Z"), now: now, timeZone: utc), "07:00")
        XCTAssertEqual(QueueClock.time(at("2026-12-24T07:00:00Z"), now: now, timeZone: utc), "Thu 07:00")
        XCTAssertEqual(QueueClock.time(at("2026-12-30T07:00:00Z"), now: now, timeZone: utc), "30 Dec")
    }

    // MARK: - The order

    func testAClickAddsAtTheEndAndTakesOut() {
        var order = QueueOrder([], current: "work")
        XCTAssertEqual(order.accounts, ["work"])
        XCTAssertFalse(order.isQueue, "one account alone is no queue")
        order.toggle("personal")
        order.toggle("team")
        XCTAssertEqual(order.accounts, ["work", "personal", "team"])
        XCTAssertTrue(order.isQueue)
        order.toggle("personal")
        XCTAssertEqual(order.accounts, ["work", "team"])
        order.toggle("work")
        XCTAssertEqual(order.accounts, ["work", "team"], "the session runs there")
    }

    func testTheHandlePutsAnAccountAnywhere() {
        var order = QueueOrder(["work", "personal", "team"], current: "work")
        order.move("team", to: 0)
        XCTAssertEqual(order.accounts, ["team", "work", "personal"])
        order.move("team", to: 9)
        XCTAssertEqual(order.accounts, ["work", "personal", "team"])
        order.move("work", to: 1)
        XCTAssertEqual(order.upcoming, ["team", "personal"], "down the queue, then from the top")
    }

    func testUsageCreditsNeedAnAccountBeforeThem() {
        var order = QueueOrder([])
        order.toggleCredits()
        XCTAssertFalse(order.endsOnCredits)
        order.toggle("work")
        order.toggleCredits()
        XCTAssertTrue(order.isQueue, "one account and its credits are two steps")
        order.toggle("work")
        XCTAssertFalse(order.endsOnCredits)
    }

    // MARK: - What there is to say

    private func reading(_ used: Double, until: String) -> AccountQueue.Reading {
        .init(windows: [.init(.week, used: used, resetsAt: at(until))])
    }

    private func advice(_ queue: AccountQueue?, _ readings: [String: AccountQueue.Reading], isLive: Bool = true) -> QueueAdvice {
        .of(queue: queue, offered: ["/spare", "/work", "/personal"], current: "/work", isLive: isLive, readings: readings, models: [], now: now)
    }

    func testTheMoveIsOfferedFromNinetyFivePerCent() {
        let personal = reading(34, until: "2026-12-27T17:00:00Z")
        let queue = AccountQueue(["/work", "/personal"])
        XCTAssertEqual(advice(queue, ["/work": reading(94.9, until: "2026-12-25T12:00:00Z"), "/personal": personal]), .none)
        let full = reading(95, until: "2026-12-25T12:00:00Z")
        XCTAssertEqual(advice(queue, ["/work": full, "/personal": personal]), .move(to: "/personal"))
        XCTAssertEqual(advice(queue, ["/work": full, "/personal": personal], isLive: false), .none, "nothing runs there")
    }

    func testWithoutAQueueTheFirstAccountWithRoomIsOffered() {
        let full = reading(100, until: "2026-12-24T07:00:00Z")
        XCTAssertEqual(advice(nil, ["/work": full, "/spare": full, "/personal": reading(3, until: "2026-12-27T17:00:00Z")]), .move(to: "/personal"))
        XCTAssertEqual(advice(nil, ["/work": full, "/spare": full, "/personal": full]), .stuck, "it has no queue to wait in")
    }

    func testWhenNobodyHasRoomItWaitsForTheFirstReset() {
        let queue = AccountQueue(["/work", "/personal"])
        let readings = ["/work": reading(100, until: "2026-12-24T07:00:00Z"), "/personal": reading(99, until: "2026-12-26T09:00:00Z")]
        XCTAssertEqual(advice(queue, readings), .waits(for: "/work", until: at("2026-12-24T07:00:00Z")))
        XCTAssertEqual(advice(AccountQueue(["/personal", "/work"], endsOnCredits: true), readings), .spendsCredits(areOn: false))
    }

    // MARK: - The move in words

    private func question(_ state: SessionState, _ preview: SessionPreview? = nil, background: Bool = false) -> String? {
        SessionMove.question(state: state, preview: preview, hasBackgroundCommand: background, to: "Personal")
    }

    func testASessionInTheMiddleOfSomethingIsAskedAbout() {
        let running = SessionPreview(prompt: "p", reply: nil, tool: "Bash", title: nil, turn: .tool, at: nil, pendingInput: "npm test")
        XCTAssertEqual(question(.working, running), "This stops “npm test”, and Claude continues on Personal.")
        XCTAssertEqual(question(.working), "Claude is working: this stops its turn, and it continues on Personal.")
        XCTAssertNotNil(question(.needsPermission, running))
        XCTAssertNotNil(question(.asksYou))
        XCTAssertNil(question(.yourTurn), "it waits for its user: nothing is lost")
        XCTAssertNotNil(question(.yourTurn, background: true))
        func asked(_ state: SessionState, _ preview: SessionPreview? = nil, _ work: StoppedWork, full: String? = nil) -> String? {
            SessionMove.question(state: state, preview: preview, work: work, hasBackgroundCommand: false, full: full, to: "Personal")
        }
        let work = StoppedWork(agents: 1, hasLoop: true, commands: ["make", "tail -f log", "top"])
        XCTAssertEqual(asked(.working, running, work), "This stops “npm test”, 1 agent, “make”, 2 more commands and its loop. Claude takes this up again on Personal.")
        XCTAssertEqual(asked(.working, nil, StoppedWork(hasWorkflow: true)), "Claude is working: this stops its turn and a workflow. Claude takes this up again on Personal.")
        XCTAssertEqual(asked(.yourTurn, nil, StoppedWork(), full: "Personal is full"),
                       "Personal is full: the session would soon stand still there. Move it all the same?")
        let alarm = "Claude Code 2.1.360 is new. Brow's test copy lost: the goal."
        XCTAssertEqual(SessionMove.question(state: .yourTurn, preview: nil, hasBackgroundCommand: false, alarm: alarm, to: "Personal"),
                       alarm + " Move it all the same?", "also when nothing else is in the way")
        XCTAssertEqual(SessionMove.question(state: .working, preview: nil, hasBackgroundCommand: false, alarm: alarm, to: "Personal"),
                       alarm + " Claude is working: this stops its turn, and it continues on Personal.")
    }

    func testAMoveThatIsDoneSaysWhenAndHowLongItTook() {
        XCTAssertEqual(SessionMove.movedText(from: "Work", at: now, pause: 3.2, now: now.addingTimeInterval(20), timeZone: utc), "Moved from Work just now")
        XCTAssertEqual(SessionMove.movedText(from: "Work", at: at("2026-12-23T02:14:00Z"), pause: 3.2, now: now, timeZone: utc),
                       "Moved from Work at 02:14 · 3 s pause")
    }

    func testTheLaunchFormSaysWhatWillHappen() {
        XCTAssertEqual([true, false].map { LaunchFormScreen.button(isResume: $0) }, ["Resume", "Start session"], "the word every other button has for it")
        XCTAssertEqual(LaunchFormScreen.hint([]), "Click the account to start on.")
        XCTAssertEqual(LaunchFormScreen.hint(["Work"]), "Starts on Work.")
        XCTAssertEqual(LaunchFormScreen.hint(["Work"], alarm: "It rains."), "Starts on Work. It rains.")
        XCTAssertEqual(LaunchFormScreen.hint(["Work", "Personal", "Team"]), "Starts on Work. Next in its queue: Personal, then Team.")
    }
}
