// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import GroveCore
import XCTest
@testable import GroveAppKit

/// How the queue puts a moment into words.
@MainActor
final class AccountNoticesTests: XCTestCase {
    private let utc = TimeZone(identifier: "UTC")!
    /// Wednesday, 23:40.
    private let now = ISO8601DateFormatter().date(from: "2026-12-23T23:40:00Z")!
    private func at(_ text: String) -> Date { ISO8601DateFormatter().date(from: text)! }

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
