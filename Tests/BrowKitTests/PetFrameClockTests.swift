// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import AppKit
import QuartzCore
import XCTest
@testable import BrowKit

/// The pet's frame clock: a display link at exactly the rate `PetFramePolicy` asks for, paused while it asks
/// for none. The views here are on no display, so no link fires; what the link costs in a real window is
/// `PetPerformanceTests.testTheWindowWakesAtThePetsRateNotTheDisplays`.
@MainActor
final class PetFrameClockTests: XCTestCase {
    private func exactly(_ fps: Float) -> CAFrameRateRange {
        CAFrameRateRange(minimum: fps, maximum: fps, preferred: fps)
    }

    /// Each rate is the link's: paused pauses it, `fps` pins it to that rate, `native` leaves the display's
    /// own.
    func testTheLinkRunsAtTheRateAndPausesWithIt() throws {
        let clock = PetFrameClock()
        clock.attach(to: NSView())
        let link = try XCTUnwrap(clock.link)
        XCTAssertTrue(link.isPaused, "a new clock draws nothing")
        clock.rate = .fps(10)
        XCTAssertFalse(link.isPaused)
        XCTAssertEqual(link.preferredFrameRateRange, exactly(10))
        clock.rate = .fps(30)
        XCTAssertEqual(link.preferredFrameRateRange, exactly(30))
        clock.rate = .native
        XCTAssertFalse(link.isPaused)
        XCTAssertEqual(link.preferredFrameRateRange, .default, "the display's own rate")
        clock.rate = .paused
        XCTAssertTrue(link.isPaused)
    }

    /// The rate the layer had before the panel attached its clock is the link's from the start.
    func testALinkAttachedLaterStartsAtTheRate() throws {
        let layer = PetLayer()
        layer.rate = .fps(15)
        XCTAssertNil(layer.clock.link)
        layer.clock.attach(to: NSView())
        let link = try XCTUnwrap(layer.clock.link)
        XCTAssertFalse(link.isPaused)
        XCTAssertEqual(link.preferredFrameRateRange, exactly(15))
    }

    /// The layer's rate is its clock's, whoever sets it.
    func testTheLayersRateIsItsClocks() {
        let layer = PetLayer()
        XCTAssertEqual(layer.clock.rate, .paused)
        layer.rate = .fps(30)
        XCTAssertEqual(layer.clock.rate, .fps(30))
        layer.rate = .native
        XCTAssertEqual(layer.clock.rate, .native)
        layer.rate = .paused
        XCTAssertEqual(layer.clock.rate, .paused)
    }
}
