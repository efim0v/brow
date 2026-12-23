// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import XCTest
@testable import BrowKit

/// The pet's everyday face: pushed further where it is small, and something small happening often enough
/// to be seen.
final class PetExpressionTests: XCTestCase {
    /// At the strip's size an expression is pushed further than in the panel, twice as large.
    func testExpressionsAreStrongerAtTheStripsSize() {
        func raised(_ size: Double) -> PetBody {
            var p = PetBody()
            p.size = size; p.browLiftL = 1; p.browTiltL = -0.3; p.smile = 1; p.browTiltR = 0.25
            PetRigExpression.raise(&p)
            return p
        }
        XCTAssertGreaterThan(raised(1).browLiftL, 1.25)
        XCTAssertLessThan(raised(1).browTiltL, -0.35)
        XCTAssertEqual(raised(1).browTiltR, 0.25, "hopeful never turns into sad")
        XCTAssertEqual(raised(2).browLiftL, 1)
        XCTAssertEqual(raised(2).smile, 1)
    }

    /// A small habit about every 14 s, never two within 6 s.
    func testASmallHabitComesEveryFourteenSeconds() {
        let times = PetRigIdle.smalls.recent(at: 600, lookBack: 600, seed: 7).map(\.at)
        XCTAssertGreaterThanOrEqual(times.count, 40)
        for (a, b) in zip(times, times.dropFirst()) { XCTAssertGreaterThanOrEqual(b - a, 6) }
    }
}
