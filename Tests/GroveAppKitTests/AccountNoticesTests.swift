// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import GroveCore
import XCTest
@testable import GroveAppKit

/// What the queue says of an account's usage credits, and of a sign-in that is about to end.
@MainActor
final class AccountNoticesTests: XCTestCase {
    private let utc = TimeZone(identifier: "UTC")!
    /// Wednesday, 23:40.
    private let now = ISO8601DateFormatter().date(from: "2026-12-23T23:40:00Z")!
    private func at(_ text: String) -> Date { ISO8601DateFormatter().date(from: text)! }

    // MARK: - The end of a sign-in

    private func words(_ end: String) -> String? {
        AccountLimits.SignIn(endsAt: at(end), command: "claude auth login").words(now: now, timeZone: utc)
    }

    func testItIsSaidFromTwoDaysBefore() {
        XCTAssertNil(words("2026-12-26T00:00:00Z"))
        XCTAssertEqual(words("2026-12-25T20:00:00Z"), "sign in again by Friday")
        XCTAssertEqual(words("2026-12-25T02:00:00Z"), "sign in again by Fri 02:00", "on Friday it would be too late")
        XCTAssertEqual(words("2026-12-24T22:10:00Z"), "sign in again by Thu 22:10", "the last day has its time")
        XCTAssertEqual(words("2026-12-23T23:55:00Z"), "sign in again by 23:55")
        XCTAssertEqual(words("2026-12-23T23:00:00Z"), "sign in again")
    }

    private func standing(week: Double, signInEnds end: String, signedOut: Bool = false) -> AccountStanding {
        .of(limits: AccountLimits(fiveHour: nil, weekly: week, stale: false, weeklyResetsAt: at("2026-12-27T17:00:00Z"),
                                  signIn: .init(endsAt: at(end), command: "claude auth login")),
            isSignedOut: signedOut, obstacle: nil, models: [], others: .init(running: 2), now: now)
    }
    private func line(_ standing: AccountStanding) -> String { standing.line(name: "Spare", plan: "Max", now: now, timeZone: utc) }

    func testTheRowOfAnAccountWithRoomSaysIt() {
        XCTAssertEqual(line(standing(week: 8, signInEnds: "2026-12-25T20:00:00Z")), "Max · sign in again by Friday")
        XCTAssertEqual(line(standing(week: 8, signInEnds: "2027-01-20T20:00:00Z")), "Max · 2 sessions run on it now")
        XCTAssertEqual(line(standing(week: 100, signInEnds: "2026-12-25T20:00:00Z")), "full until Sun 17:00", "one thing at a time")
        XCTAssertEqual(line(standing(week: 8, signInEnds: "2026-12-23T20:00:00Z", signedOut: true)), "not signed in · 2 sessions run on it now")
        var asks = standing(week: 8, signInEnds: "2026-12-25T20:00:00Z")
        asks.asks = .bypassNotAccepted
        XCTAssertEqual(line(asks), "asks first about skipping permissions · sign in again by Friday", "both want something of the user")
    }

    func testOnlyTheNextHoursPutItBehindTheOthers() {
        XCTAssertTrue(standing(week: 8, signInEnds: "2026-12-24T09:00:00Z").comesLast(now))
        XCTAssertFalse(standing(week: 8, signInEnds: "2026-12-25T20:00:00Z").comesLast(now))
        let limits = AccountLimits(fiveHour: nil, weekly: 8, stale: false, signIn: .init(endsAt: at("2026-12-24T09:00:00Z"), command: ""))
        XCTAssertEqual(limits.reading(isSignedOut: false, credits: nil).signInEndsAt, at("2026-12-24T09:00:00Z"), "the engine's rule gets the day")
    }

    func testTheEditorHasTheCommandReady() {
        let signIn = AccountLimits.SignIn(endsAt: at("2026-12-23T20:00:00Z"), command: "claude auth login")
        XCTAssertEqual(QueueWords.signIn(signIn, of: "Spare", now: now), "Spare: sign in again.")
        XCTAssertNil(QueueWords.signIn(.init(endsAt: at("2027-01-20T20:00:00Z"), command: ""), of: "Spare", now: now))
        let soon = QueueWords.signIn(.init(endsAt: now.addingTimeInterval(3 * 3600), command: ""), of: "Spare", now: now)
        XCTAssertTrue(soon?.hasSuffix(". After that a session there stops.") == true, soon ?? "")
    }

    // MARK: - Usage credits

    private let paying = UsageCredits(isOn: true, spent: 12, limit: 50, currency: "USD")

    func testTheLastStepSaysWhatIsKnownOfTheCredits() {
        XCTAssertEqual(QueueWords.creditsLine(nil, on: "Team"), "after the last account, for money")
        XCTAssertEqual(QueueWords.creditsLine(nil, on: "Team", isNamed: true), "after Team, the last of its queue, for money")
        XCTAssertEqual(QueueWords.creditsLine(paying, on: "Team"), "on, after the last account, 12 of 50 USD spent")
        XCTAssertEqual(QueueWords.creditsLine(paying, on: "Team", isNamed: true), "on, after Team, 12 of 50 USD spent")
        XCTAssertEqual(QueueWords.creditsLine(UsageCredits(isOn: true), on: "Team"), "on, after the last account, for money")
        XCTAssertEqual(QueueWords.creditsLine(UsageCredits(isOn: false), on: "Team"), "off on Team")
        XCTAssertEqual(QueueWords.creditsLine(UsageCredits(isOn: true, isUsedUp: true), on: "Team"), "used up on Team")
    }

    func testTheNoteLeadsToAnthropicsPage() {
        XCTAssertEqual(QueueWords.creditsNote(paying, on: "Team").text, "There Anthropic charges for each token: 12 of 50 USD spent this month.")
        let off = QueueWords.creditsNote(UsageCredits(isOn: false), on: "Team")
        XCTAssertEqual(off.text, "Usage credits are off on Team. Brow never turns them on.")
        XCTAssertEqual(off.link, "Turn them on at Anthropic")
        XCTAssertEqual(QueueWords.creditsNote(UsageCredits(isOn: true, isUsedUp: true), on: "Team").text, "The usage credits of Team are used up for now.")
    }

    private final class Limits: AccountLimitsProviding {
        var credits: UsageCredits?
        func limits(forConfigDirs dirs: [String]) -> AccountLimits? { AccountLimits(fiveHour: nil, weekly: 40, stale: false, credits: credits) }
    }

    /// Whoever hands over the limits hands over the credits with them.
    func testTheAdviceTakesTheCreditsFromTheLimits() {
        let limits = Limits()
        XCTAssertNil(limits.credits(forConfigDirs: ["/made-up/work"]))
        limits.credits = paying
        XCTAssertEqual(limits.credits(forConfigDirs: ["/made-up/work"]), .on)
        limits.credits = UsageCredits(isOn: false)
        XCTAssertEqual(limits.credits(forConfigDirs: ["/made-up/work"]), .off)
    }

    // MARK: - When

    /// "at" goes with a time of today and nothing else.
    func testAMomentIsAtATimeOrOnADay() {
        XCTAssertEqual(QueueClock.when(at("2026-12-23T07:00:00Z"), now: now, timeZone: utc), "at 07:00")
        XCTAssertEqual(QueueClock.when(at("2026-12-22T07:00:00Z"), now: now, timeZone: utc), "on Tue 07:00")
        XCTAssertEqual(QueueClock.when(at("2026-12-03T07:00:00Z"), now: now, timeZone: utc), "on 3 Dec")
        XCTAssertEqual(SessionMove.movedText(from: "Work", at: at("2026-12-22T02:14:00Z"), pause: 3.2, now: now, timeZone: utc),
                       "Moved from Work on Tue 02:14 · 3 s pause")
    }
}
