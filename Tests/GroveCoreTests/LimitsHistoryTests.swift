// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import XCTest
@testable import GroveCore

final class LimitsHistoryTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_792_065_600)
    private var dir: String!
    private var file: String { dir + "/limits-history.jsonl" }

    override func setUpWithError() throws { dir = try Fixture.tempDir("history").path + "/Brow" }

    private func reading(_ org: String = "org-a", at seconds: TimeInterval, week: Double, reset: String = "2026-10-20T12:00:00Z",
                         scoped: [(String, Double)] = []) -> LimitSnapshot {
        LimitSnapshot(organizationUuid: org, fetchedAt: t0.addingTimeInterval(seconds), fiveHour: nil,
                      sevenDay: CapturedWindow(usedPercentage: week, resetsAt: reset),
                      scoped: scoped.map { ScopedLimit(model: $0.0, window: CapturedWindow(usedPercentage: $0.1, resetsAt: nil)) },
                      noFiveHourLimit: true)
    }

    private func weeks() -> [Double?] { LimitsHistory.entries(directory: dir).map(\.week) }

    func testALineIsWrittenOnlyWhenAValueOrAResetChanges() async {
        let history = LimitsHistory(directory: dir)
        await history.record([reading(at: 0, week: 40, scoped: [("Fable", 7), ("Opus", 2)])], now: t0)
        // Read again; the endpoint's other spelling of the reset; another active model.
        await history.record([reading(at: 60, week: 40, reset: "2026-10-20T11:59:59.64+00:00",
                                      scoped: [("Opus", 2), ("Fable", 7)])], now: t0)
        XCTAssertEqual(weeks(), [40])
        await history.record([reading(at: 120, week: 41, scoped: [("Fable", 7), ("Opus", 2)])], now: t0)
        await history.record([reading(at: 180, week: 41, scoped: [("Fable", 8), ("Opus", 2)])], now: t0)
        await history.record([reading(at: 240, week: 41, reset: "2026-10-27T12:00:00Z", scoped: [("Fable", 8), ("Opus", 2)])], now: t0)
        XCTAssertEqual(LimitsHistory.entries(directory: dir).map(\.t), [0, 120, 180, 240].map { 1_792_065_600 + $0 })
        // The next launch goes on from the last line, not from nothing.
        await LimitsHistory(directory: dir).record(
            [reading(at: 300, week: 41, reset: "2026-10-27T12:00:00Z", scoped: [("Fable", 8), ("Opus", 2)]),
             reading("org-b", at: 300, week: 5)], now: t0)
        XCTAssertEqual(LimitsHistory.entries(directory: dir).map(\.org), ["org-a", "org-a", "org-a", "org-a", "org-b"])
    }

    func testTwoWeeksAreKeptForTheUserAlone() async throws {
        let day = 86_400.0
        let first = LimitsHistory(directory: dir)
        await first.record([reading(at: 0, week: 1)], now: t0)
        await first.record([reading(at: 10 * day, week: 2)], now: t0.addingTimeInterval(10 * day))
        await first.record([reading(at: 15 * day, week: 3)], now: t0.addingTimeInterval(15 * day))
        XCTAssertEqual(weeks(), [2, 3], "the running app trims too")
        let mode = try FileManager.default.attributesOfItem(atPath: file)[.posixPermissions] as? Int
        XCTAssertEqual(mode, 0o600)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir), ["limits-history.jsonl"])
    }

    func testAWriteCutShortCostsOneLine() async throws {
        await LimitsHistory(directory: dir).record([reading(at: 0, week: 1)], now: t0)
        let handle = try XCTUnwrap(FileHandle(forWritingAtPath: file))
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(#"{"org":"org-a","t":17"#.utf8))
        await LimitsHistory(directory: dir).record([reading(at: 60, week: 2)], now: t0)
        XCTAssertEqual(weeks(), [1, 2])
    }

    /// What a line may say, spelled out: a new field is a decision about a file on disk.
    func testALineNamesTheAccountByItsOrganisationAlone() async throws {
        await LimitsHistory(directory: dir).record([reading(at: 0, week: 40, scoped: [("Fable", 7)])], now: t0)
        XCTAssertEqual(try String(contentsOfFile: file, encoding: .utf8),
                       #"{"noFive":true,"org":"org-a","scoped":[{"model":"Fable","used":7}],"t":1792065600,"week":40,"weekReset":1792497600}"# + "\n")
    }
}
