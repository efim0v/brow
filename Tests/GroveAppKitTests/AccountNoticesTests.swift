// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import GroveCore
import XCTest
@testable import GroveAppKit

/// What the queue says of an account's usage credits.
@MainActor
final class AccountNoticesTests: XCTestCase {
    private let utc = TimeZone(identifier: "UTC")!
    /// Wednesday, 23:40.
    private let now = ISO8601DateFormatter().date(from: "2026-12-23T23:40:00Z")!
    private func at(_ text: String) -> Date { ISO8601DateFormatter().date(from: text)! }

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
