// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import XCTest
@testable import GroveCore

final class DateFormatsTests: XCTestCase {
    private let noon = Date(timeIntervalSince1970: 1_798_027_200)       // Wed 23 Dec 2026, 12:00 UTC

    func testOneIsMadeOnceForEachPatternLanguageAndZone() {
        let tokyo = TimeZone(identifier: "Asia/Tokyo")!, york = TimeZone(identifier: "America/New_York")!
        let made = DateFormats.formatter("EEE HH:mm", timeZone: tokyo)
        XCTAssertTrue(made === DateFormats.formatter("EEE HH:mm", timeZone: tokyo))
        for other in [DateFormats.formatter("EEE HH:mm", timeZone: york), DateFormats.formatter("HH:mm", timeZone: tokyo),
                      DateFormats.formatter("EEE HH:mm", locale: "en_GB", timeZone: tokyo),
                      DateFormats.formatter("EEE HH:mm", timeZone: tokyo, calendar: .iso8601)] { XCTAssertFalse(made === other) }
        XCTAssertEqual(DateFormats.text(noon, "EEE HH:mm", timeZone: tokyo), "Wed 21:00")
        XCTAssertEqual(DateFormats.text(noon, "EEE HH:mm", timeZone: york), "Wed 07:00")
    }

    /// The system's change reaches the app as `NSTimeZone.resetSystemTimeZone` (`PetSenses`).
    func testAMacThatMovesWritesTheTimesOfItsNewZone() {
        let former = ProcessInfo.processInfo.environment["TZ"]
        func move(to zone: String?) {
            if let zone { setenv("TZ", zone, 1) } else { unsetenv("TZ") }
            NSTimeZone.resetSystemTimeZone()
        }
        defer { move(to: former) }
        move(to: "Asia/Tokyo")
        XCTAssertEqual(DateFormats.text(noon, "HH:mm"), "21:00")
        move(to: "America/New_York")
        XCTAssertEqual(DateFormats.text(noon, "HH:mm"), "07:00")
    }
}
