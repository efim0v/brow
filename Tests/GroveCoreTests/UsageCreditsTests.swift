// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import XCTest
@testable import GroveCore

/// The usage credits in the reply with the limits: read, kept with the snapshot, and handed to
/// the queue's rule. The replies are written after real ones, with invented amounts.
final class UsageCreditsTests: XCTestCase {
    private struct Canned: UsageFetching {
        let body: String
        func fetch(_ request: URLRequest) async throws -> (Data, Int) { (Data(body.utf8), 200) }
    }
    private struct Token: CredentialsReading {
        func token(configDir: String) -> ClaudeToken? { ClaudeToken(value: "made-up", expiresAt: nil) }
    }
    private let now = Date(timeIntervalSince1970: 1_798_000_000)

    /// The reply's two parts, beside a week.
    private func usage(extra: String? = nil, spend: String? = nil) async throws -> OAuthUsage {
        let parts = [#""seven_day":{"utilization":97.0,"resets_at":"2026-12-24T07:00:00Z"}"#, extra.map { #""extra_usage":\#($0)"# }, spend.map { #""spend":\#($0)"# }]
        let client = OAuthUsageClient(fetcher: Canned(body: "{" + parts.compactMap { $0 }.joined(separator: ",") + "}"), userAgent: nil, credentials: Token())
        return try await client.usage(configDir: "/made-up", now: now)
    }

    private let on = #"{"is_enabled":true,"user_disabled":false,"monthly_limit":5000,"used_credits":1200,"currency":"USD","decimal_places":2,"disabled_reason":null,"spend_limit_reached":false}"#
    private let money = #"{"enabled":true,"used":{"amount_minor":1240,"currency":"USD","exponent":2},"limit":{"amount_minor":5000,"currency":"USD","exponent":2}}"#

    func testCreditsThatAreOnComeWithTheirAmounts() async throws {
        let old = try await usage(extra: on).credits
        XCTAssertEqual(old, UsageCredits(isOn: true, spent: 12, limit: 50, currency: "USD"))
        XCTAssertEqual(old?.amounts, "12 of 50 USD spent")
        let new = try await usage(extra: on, spend: money).credits
        XCTAssertEqual(new?.amounts, "12.40 of 50 USD spent", "the newer part says it to the cent")
        XCTAssertEqual(new?.state, .on)
        let unlimited = try await usage(extra: on.replacingOccurrences(of: "5000", with: "null")).credits
        XCTAssertEqual(unlimited?.amounts, "12 USD spent")
    }

    func testOffIsOff() async throws {
        for extra in [on.replacingOccurrences(of: #""is_enabled":true"#, with: #""is_enabled":false"#),
                      on.replacingOccurrences(of: #""user_disabled":false"#, with: #""user_disabled":true"#),
                      on.replacingOccurrences(of: #""disabled_reason":null"#, with: #""disabled_reason":"org_level_disabled""#)] {
            let credits = try await usage(extra: extra).credits
            XCTAssertEqual(credits, UsageCredits(isOn: false), extra)
            XCTAssertEqual(credits?.state, .off)
        }
        let spend = try await usage(spend: #"{"enabled":false,"used":{"amount_minor":0,"currency":"USD","exponent":2},"limit":null}"#).credits
        XCTAssertEqual(spend, UsageCredits(isOn: false), "a reply with the newer part alone")
    }

    func testNothingLeftIsNotOn() async throws {
        for extra in [on.replacingOccurrences(of: #""spend_limit_reached":false"#, with: #""spend_limit_reached":true"#),
                      on.replacingOccurrences(of: #""disabled_reason":null"#, with: #""disabled_reason":"out_of_credits""#)] {
            let credits = try await usage(extra: extra).credits
            XCTAssertEqual(credits?.isUsedUp, true, extra)
            XCTAssertEqual(credits?.canPay, false)
            XCTAssertEqual(credits?.state, .spent(until: nil))
        }
    }

    func testAReplyThatSaysNothingLeavesItOpen() async throws {
        for (extra, spend) in [(nil, nil), ("null", "null"), (#"{"utilization":null}"#, nil)] as [(String?, String?)] {
            let read = try await usage(extra: extra, spend: spend)
            XCTAssertNil(read.credits)
            XCTAssertEqual(read.sevenDay?.utilization, 97)
        }
    }

    /// Kept over a relaunch, in the pacing file and beside the snapshot, and not lost when a
    /// session's status line brings newer numbers.
    func testTheyAreKeptWithTheReading() throws {
        let usage = OAuthUsage(fiveHour: nil, sevenDay: OAuthWindow(utilization: 97, resetsAt: "2026-12-24T07:00:00Z"), sevenDaySonnet: nil, sevenDayOpus: nil,
                               credits: UsageCredits(isOn: true, spent: 12.4, limit: 50, currency: "USD"))
        XCTAssertEqual(try JSONDecoder().decode(OAuthUsage.self, from: JSONEncoder().encode(usage)), usage)
        let snapshot = try XCTUnwrap(LimitSnapshot(organizationUuid: "org-spare", usage: usage, now: now))
        XCTAssertEqual(snapshot.credits, usage.credits)
        let store = LimitSnapshotStore(directory: try Fixture.tempDir("credits").path)
        try store.saveFile(LimitsFile(snapshots: ["org-spare": snapshot], accounts: []))
        XCTAssertEqual(store.loadFile().snapshots["org-spare"], snapshot)
        let capture = StatuslineReading(readAt: now, fiveHour: nil, sevenDay: CapturedWindow(usedPercentage: 98, resetsAt: "2026-12-24T07:00:00Z"))
        XCTAssertEqual(snapshot.merging(capture).credits, usage.credits)
    }

    /// `brow queue --next` and the `limits` tool read what Brow has written down.
    func testTheCommandLineKnowsThemToo() throws {
        let home = try McpHome()
        let spare = try home.account("spare", org: "org-spare")
        XCTAssertNil(AccountQueue.Reading.last(configDir: spare, context: home.context)?.credits)
        for (credits, state) in [(UsageCredits(isOn: true, spent: 12, limit: 50, currency: "USD"), AccountQueue.Reading.Credits.on), (UsageCredits(isOn: false), .off)] {
            let snapshot = LimitSnapshot(organizationUuid: "org-spare", fetchedAt: home.clock.now, fiveHour: nil,
                                         sevenDay: CapturedWindow(usedPercentage: 100, resetsAt: nil), scoped: [], credits: credits)
            try LimitSnapshotStore(directory: home.brow).saveFile(LimitsFile(snapshots: ["org-spare": snapshot], accounts: []))
            XCTAssertEqual(AccountQueue.Reading.last(configDir: spare, context: home.context)?.credits, state)
        }
    }
}
