// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import XCTest
@testable import GroveCore

/// A capture is dated by the response its numbers came with, never by when the status line
/// was drawn: an idle session draws it again and asks Anthropic nothing.
final class StatuslineSourceTests: XCTestCase {
    private var dir: String!
    private let t0 = Date(timeIntervalSince1970: 1_792_065_600)

    override func setUpWithError() throws {
        dir = try Fixture.tempDir("captures").path
        try FileManager.default.createDirectory(atPath: dir + "/grove/usage", withIntermediateDirectories: true)
    }

    private func at(_ seconds: TimeInterval) -> Date { t0.addingTimeInterval(seconds) }

    /// The file the wrapper writes. `response`: when the transcript's last answer was
    /// written; nil leaves the session without a transcript. `laterResponse`: one after it.
    private func draw(_ session: String = "s1", at drawn: TimeInterval, week: Double?, five: Double? = nil,
                      apiMs: Double = 1000, response: TimeInterval? = nil, laterResponse: TimeInterval? = nil) throws {
        var limits: [String: Any] = [:]
        if let week { limits["seven_day"] = ["used_percentage": week, "resets_at": 1_792_500_000] }
        if let five { limits["five_hour"] = ["used_percentage": five, "resets_at": 1_792_080_000] }
        let transcript = dir + "/\(session).jsonl"
        if let response {
            let format = ISO8601DateFormatter()
            format.formatOptions.insert(.withFractionalSeconds)
            let lines = [response, laterResponse].compactMap { $0 }.map { answered in
                #"{"type":"assistant","timestamp":"\#(format.string(from: at(answered)))","message":{"model":"claude-opus-5-6","content":[{"type":"text","text":"Done."}]}}"#
            } + [
                #"{"type":"assistant","timestamp":"2027-01-01T00:00:00Z","isApiErrorMessage":true,"message":{"model":"<synthetic>","content":[]}}"#,
                #"{"type":"user","timestamp":"2027-01-01T00:00:00Z","message":{"content":"next"}}"#,
            ]
            try (lines.joined(separator: "\n") + "\n").write(toFile: transcript, atomically: true, encoding: .utf8)
        }
        let raw: [String: Any] = ["session_id": session, "transcript_path": transcript, "rate_limits": limits,
                                  "cost": ["total_cost_usd": 1.5, "total_api_duration_ms": apiMs]]
        let object: [String: Any] = ["capturedAt": ISO8601DateFormatter().string(from: at(drawn)), "raw": raw]
        try JSONSerialization.data(withJSONObject: object)
            .write(to: URL(fileURLWithPath: dir + "/grove/usage/\(session).json"))
    }

    private func latest(_ source: FileStatuslineCaptures, newerThan: TimeInterval? = nil) -> StatuslineReading? {
        source.latest(configDirs: [dir], newerThan: newerThan.map(at))
    }

    func testAFirstLookDatesTheCaptureByTheLastAnswer() throws {
        try draw(at: 7200, week: 40, response: 60)
        XCTAssertEqual(latest(FileStatuslineCaptures())?.readAt, at(60), "drawn two hours after the answer")
    }

    /// The folder was another account's until its login; what is known is when Claude Code
    /// last asked whose it is.
    func testACaptureFromBeforeTheFoldersLoginIsAnotherAccounts() throws {
        try Data(#"{"oauthAccount":{"organizationUuid":"org","profileFetchedAt":\#(Int(at(500).timeIntervalSince1970 * 1000))}}"#.utf8)
            .write(to: URL(fileURLWithPath: dir + "/.claude.json"))
        let source = FileStatuslineCaptures()
        try draw(at: 7200, week: 93, response: 60)
        XCTAssertNil(latest(source))
        try draw(at: 7300, week: 5, apiMs: 2000, response: 7290)
        XCTAssertEqual(latest(source)?.sevenDay?.usedPercentage, 5)
    }

    func testARedrawIsNotAReading() throws {
        let source = FileStatuslineCaptures()
        try draw(at: 100, week: 40, response: 60)
        _ = latest(source)
        try draw(at: 7200, week: 40, response: 60)
        XCTAssertEqual(latest(source)?.readAt, at(60))
        XCTAssertNil(latest(source, newerThan: 3600), "an endpoint reading made since stays")
    }

    /// Claude Code leaves a window out of the line once it has reset, whoever draws it.
    func testAWindowDroppedAtItsResetIsNotAReading() throws {
        let source = FileStatuslineCaptures()
        try draw(at: 100, week: 40, five: 20, response: 60)
        _ = latest(source)
        try draw(at: 18_000, week: 40, response: 60)
        XCTAssertEqual(latest(source)?.readAt, at(60))
        XCTAssertNil(latest(source, newerThan: 15_000), "an endpoint reading made since stays")
        // The next answer is one, with or without the window.
        try draw(at: 18_100, week: 40, apiMs: 2000, response: 60)
        XCTAssertEqual(latest(source)?.readAt, at(18_100))
        try draw(at: 18_200, week: 40, five: 1, apiMs: 3000, response: 60)
        XCTAssertEqual(latest(source)?.readAt, at(18_200))
    }

    /// The transcript goes on under another account: its answers date nothing of the first's.
    func testAnAnswerFromAfterTheLineWasDrawnDoesNotDateIt() throws {
        try draw(at: 14_400, week: 40, response: 60, laterResponse: 16_200)
        XCTAssertEqual(latest(FileStatuslineCaptures())?.readAt, at(60))
        // The capture's time has no fraction, the answer's does.
        try draw("s2", at: 20_000, week: 41, response: 19_000, laterResponse: 20_000.4)
        XCTAssertEqual(latest(FileStatuslineCaptures())?.readAt, at(20_000))
    }

    func testANewResponseIsAReadingWithTheSameNumbersOrNewOnes() throws {
        let source = FileStatuslineCaptures()
        try draw(at: 100, week: 40, response: 60)
        _ = latest(source)
        try draw(at: 200, week: 41, response: 60)
        XCTAssertEqual(latest(source)?.readAt, at(200), "the limits moved")
        try draw(at: 300, week: 41, apiMs: 2000, response: 60)
        XCTAssertEqual(latest(source)?.readAt, at(300), "an answer came, the limits read the same")
        try draw(at: 400, week: 41, apiMs: 2000, response: 60)
        XCTAssertEqual(latest(source)?.readAt, at(300))
    }

    func testACaptureNothingCanDateIsNotUsed() throws {
        let source = FileStatuslineCaptures()
        try draw(at: 100, week: 40)
        XCTAssertNil(latest(source))
        try draw(at: 200, week: 41)
        XCTAssertEqual(latest(source)?.readAt, at(200), "from its next answer on it is")
    }

    /// The most recently drawn session is not the one with the newest numbers.
    func testTheNewestReadingWinsAcrossSessions() throws {
        try draw("idle", at: 9000, week: 12, response: 60)
        try draw("busy", at: 5000, week: 55, response: 4990)
        let reading = latest(FileStatuslineCaptures())
        XCTAssertEqual(reading?.sevenDay?.usedPercentage, 55)
        XCTAssertEqual(reading?.readAt, at(4990))
        try draw("empty", at: 9500, week: nil, response: 9400)
        XCTAssertEqual(latest(FileStatuslineCaptures())?.sevenDay?.usedPercentage, 55, "no limits, no reading")
    }
}
