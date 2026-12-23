// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import XCTest
import GroveCore
@testable import BrowKit

final class LimitsAggregateTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_700_000_000)
    private func acct(_ org: String, tier: String?) -> DiscoveredAccount {
        DiscoveredAccount(organizationUuid: org, email: nil, tier: tier, configDir: "/\(org)", aliasDirs: [], tokenExpiresAt: nil)
    }
    private func snap(_ org: String, five: Double?, seven: Double?, scoped: (Double, String)? = nil, at: Date? = nil) -> LimitSnapshot {
        LimitSnapshot(organizationUuid: org, fetchedAt: at ?? t0,
                      fiveHour: five.map { CapturedWindow(usedPercentage: $0, resetsAt: nil) },
                      sevenDay: seven.map { CapturedWindow(usedPercentage: $0, resetsAt: nil) },
                      weeklyScoped: scoped.map { CapturedWindow(usedPercentage: $0.0, resetsAt: nil) },
                      weeklyScopedModel: scoped?.1)
    }

    func testSingleAccountPassesThrough() throws {
        let agg = LimitsAggregate.compute(accounts: [acct("a", tier: "default_claude_max_20x")],
                                          snapshots: ["a": snap("a", five: 32, seven: 68, scoped: (98, "Fable"))], now: t0)
        XCTAssertEqual(try XCTUnwrap(agg.fiveHour), 32, accuracy: 0.001)
        XCTAssertEqual(agg.weekly, 68, accuracy: 0.001)
        XCTAssertEqual(agg.weeklyScoped?.percentage ?? -1, 98, accuracy: 0.001)
        XCTAssertEqual(agg.weeklyScoped?.model, "Fable")
        XCTAssertFalse(agg.stale)
    }

    func testTierWeighting() throws {
        // 20x at 50 % and Pro (1x) at 0 % → remaining = 20·0.5 + 1·1 = 11 of 21 → used 47.6 %.
        let agg = LimitsAggregate.compute(accounts: [acct("big", tier: "default_claude_max_20x"), acct("small", tier: "default_claude_pro")],
                                          snapshots: ["big": snap("big", five: 50, seven: 50), "small": snap("small", five: 0, seven: 0)], now: t0)
        XCTAssertEqual(try XCTUnwrap(agg.fiveHour), 100 * (1 - 11.0 / 21.0), accuracy: 0.01)
    }

    func testAbsentWindowCountsAsZeroUsed() throws {
        let agg = LimitsAggregate.compute(accounts: [acct("a", tier: nil), acct("b", tier: nil)],
                                          snapshots: ["a": snap("a", five: 100, seven: 10), "b": snap("b", five: nil, seven: 10)], now: t0)
        XCTAssertEqual(try XCTUnwrap(agg.fiveHour), 50, accuracy: 0.001)
    }

    func testAccountWithoutSnapshotIsLeftOutButStale() throws {
        // No reading yet is not "0 % used": the account stays out of the numbers, and
        // the stale flag (the grey dot) is what says one is missing.
        let agg = LimitsAggregate.compute(accounts: [acct("a", tier: nil), acct("b", tier: nil)],
                                          snapshots: ["a": snap("a", five: 40, seven: 40)], now: t0)
        XCTAssertEqual(try XCTUnwrap(agg.fiveHour), 40, accuracy: 0.001)
        XCTAssertEqual(agg.weekly, 40, accuracy: 0.001)
        XCTAssertTrue(agg.stale)
        XCTAssertTrue(agg.leftEar.stale)
    }

    func testUnreadAccountDoesNotOutweighTheMeasuredOne() {
        // Pro at 90 % beside a Max 20x with no reading (just added, Keychain item
        // withheld) used to read 4 %: twenty units of capacity nobody had measured
        // counted as unused.
        let agg = LimitsAggregate.compute(accounts: [acct("pro", tier: "default_claude_pro"), acct("max", tier: "default_claude_max_20x")],
                                          snapshots: ["pro": snap("pro", five: 90, seven: 90)], now: t0)
        XCTAssertEqual(agg.leftEar.usedPercentage, 90, accuracy: 0.001)
        XCTAssertEqual(agg.rightEar?.usedPercentage ?? -1, 90, accuracy: 0.001)
        XCTAssertEqual(agg.leftEar.severity, .critical)
        XCTAssertTrue(agg.hasData)
    }

    func testWindowNotStartedCountsButNoReadingDoesNot() throws {
        // "mid" has a reading with no 5-hour window open: 0 % used, at its weight.
        // "max" has no reading at all and stays out.
        // 5h: remaining = 1·0.1 + 5·1 = 5.1 of 6 → used 15 %.
        // Weekly: remaining = 1·0.5 + 5·0.9 = 5 of 6 → used 16.7 %.
        let agg = LimitsAggregate.compute(accounts: [acct("pro", tier: "default_claude_pro"), acct("mid", tier: "default_claude_max_5x"),
                                                     acct("max", tier: "default_claude_max_20x")],
                                          snapshots: ["pro": snap("pro", five: 90, seven: 50), "mid": snap("mid", five: nil, seven: 10)], now: t0)
        XCTAssertEqual(try XCTUnwrap(agg.fiveHour), 100 * (1 - 5.1 / 6), accuracy: 0.01)
        XCTAssertEqual(agg.weekly, 100 * (1 - 5.0 / 6), accuracy: 0.01)
    }

    private func without(_ org: String, seven: Double, scoped: (Double, String)? = nil) -> LimitSnapshot {
        LimitSnapshot(organizationUuid: org, fetchedAt: t0, fiveHour: nil,
                      sevenDay: CapturedWindow(usedPercentage: seven, resetsAt: nil),
                      weeklyScoped: scoped.map { CapturedWindow(usedPercentage: $0.0, resetsAt: nil) },
                      weeklyScopedModel: scoped?.1, noFiveHourLimit: true)
    }

    /// An account with no 5-hour limit is not one with 0 % used: it stays out of that figure.
    func testAnAccountWithoutTheFiveHourLimitIsLeftOutOfIt() throws {
        let accounts = [acct("a", tier: "default_claude_pro"), acct("u", tier: "default_claude_max_20x")]
        let agg = LimitsAggregate.compute(accounts: accounts,
                                          snapshots: ["a": snap("a", five: 80, seven: 0), "u": without("u", seven: 50)], now: t0)
        XCTAssertEqual(try XCTUnwrap(agg.fiveHour), 80, accuracy: 0.001)
        XCTAssertNil(agg.leftEar.caption)
        // The week still counts it, at Ultra's ten to Pro's one.
        XCTAssertEqual(agg.weekly, 100 * (1 - 6.0 / 11), accuracy: 0.001)
    }

    /// Nobody has the window: the left readout is the week and says so, and the right one
    /// has only a model's week to show, or nothing.
    func testWithoutAnyFiveHourLimitTheLeftReadoutIsTheWeek() {
        let account = [acct("u", tier: "default_claude_max_20x")]
        let plain = LimitsAggregate.compute(accounts: account, snapshots: ["u": without("u", seven: 72)], now: t0)
        XCTAssertNil(plain.fiveHour)
        XCTAssertEqual(plain.leftEar, EarReadout(usedPercentage: plain.weekly, modelInitial: nil, severity: .warning,
                                                 stale: false, caption: "week"))
        XCTAssertEqual(plain.weekly, 72, accuracy: 0.001)
        XCTAssertNil(plain.rightEar)
        let fable = LimitsAggregate.compute(accounts: account,
                                            snapshots: ["u": without("u", seven: 72, scoped: (10, "Fable"))], now: t0)
        XCTAssertEqual(fable.rightEar?.usedPercentage ?? -1, 10, accuracy: 0.001)
        XCTAssertEqual(fable.rightEar?.modelInitial, "F")
        let unread = LimitsAggregate.compute(accounts: account, snapshots: [:], now: t0)
        XCTAssertEqual(unread.fiveHour, 0, "no reading says nothing about the limit")
    }

    func testStaleWhenAnySnapshotOld() {
        let agg = LimitsAggregate.compute(accounts: [acct("a", tier: nil)],
                                          snapshots: ["a": snap("a", five: 1, seven: 1, at: t0.addingTimeInterval(-200))], now: t0)
        XCTAssertTrue(agg.stale)
    }

    func testRightEarPicksStricterWeeklyWithInitial() {
        let agg = LimitsAggregate.compute(accounts: [acct("a", tier: nil)],
                                          snapshots: ["a": snap("a", five: 0, seven: 68, scoped: (98, "Fable"))], now: t0)
        XCTAssertEqual(agg.rightEar?.usedPercentage ?? -1, 98, accuracy: 0.001)
        XCTAssertEqual(agg.rightEar?.modelInitial, "F")
        XCTAssertEqual(agg.rightEar?.severity, .critical)
        let agg2 = LimitsAggregate.compute(accounts: [acct("a", tier: nil)],
                                           snapshots: ["a": snap("a", five: 0, seven: 68, scoped: (10, "Opus"))], now: t0)
        XCTAssertEqual(agg2.rightEar?.usedPercentage ?? -1, 68, accuracy: 0.001)
        XCTAssertNil(agg2.rightEar?.modelInitial)
        XCTAssertEqual(agg2.rightEar?.severity, .ok)
    }

    func testScopedAggregateOnlyOverAccountsThatHaveIt() {
        let agg = LimitsAggregate.compute(accounts: [acct("a", tier: nil), acct("b", tier: nil)],
                                          snapshots: ["a": snap("a", five: 0, seven: 0, scoped: (90, "Fable")), "b": snap("b", five: 0, seven: 0)], now: t0)
        XCTAssertEqual(agg.weeklyScoped?.percentage ?? -1, 90, accuracy: 0.001)
    }

    func testScopedModelLabelIsFromNewestSnapshot() {
        let agg = LimitsAggregate.compute(accounts: [acct("a", tier: nil), acct("b", tier: nil)],
                                          snapshots: ["a": snap("a", five: 0, seven: 0, scoped: (50, "Opus"), at: t0.addingTimeInterval(-10)),
                                                      "b": snap("b", five: 0, seven: 0, scoped: (50, "Fable"), at: t0)], now: t0)
        XCTAssertEqual(agg.weeklyScoped?.model, "Fable")
    }

    func testSeverityThresholds() {
        XCTAssertEqual(LimitsAggregate.severity(69.9), .ok)
        XCTAssertEqual(LimitsAggregate.severity(70), .warning)
        XCTAssertEqual(LimitsAggregate.severity(89.9), .warning)
        XCTAssertEqual(LimitsAggregate.severity(90), .critical)
    }

    func testNoSnapshotsMeansNoData() {
        // The ears show "—" off this flag: an account we have never fetched must not
        // read as a confident 0 %.
        XCTAssertFalse(LimitsAggregate.compute(accounts: [acct("a", tier: nil)], snapshots: [:], now: t0).hasData)
        XCTAssertFalse(LimitsAggregate.compute(accounts: [], snapshots: [:], now: t0).hasData)
        // One snapshot among several accounts is still data — a very old one included.
        XCTAssertTrue(LimitsAggregate.compute(accounts: [acct("a", tier: nil), acct("b", tier: nil)],
                                              snapshots: ["b": snap("b", five: 1, seven: 1, at: t0.addingTimeInterval(-86400))],
                                              now: t0).hasData)
    }

    func testNoAccountsIsZeroAndStale() {
        let agg = LimitsAggregate.compute(accounts: [], snapshots: [:], now: t0)
        XCTAssertEqual(agg.fiveHour, 0)
        XCTAssertTrue(agg.stale)
        XCTAssertNil(agg.weeklyScoped)
    }
}
