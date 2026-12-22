// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import XCTest
@testable import GroveCore

/// Who is calling, what its limits are, and waiting for them.
final class McpLimitsTests: XCTestCase {
    private func limits(_ answer: [String: Any]) -> [String: [String: Any]] {
        Dictionary(uniqueKeysWithValues: (answer["limits"] as? [[String: Any]] ?? []).map { ($0["limit"] as! String, $0) })
    }

    // MARK: - The caller

    func testTheCallerIsTheProcessThatStartedTheServer() throws {
        let home = try McpHome()
        let work = try home.account("work", org: "org-work")
        try home.account("default", org: "org-home")
        try home.session("s-9", in: work)
        // A bare environment, as CLAUDE_CODE_MCP_ALLOWLIST_ENV leaves it.
        home.environment = [:]
        let caller = try XCTUnwrap(home.context.caller())
        XCTAssertEqual(caller.configDir, work)
        XCTAssertEqual(caller.session?.sessionId, "s-9", "from the record, which /clear and /resume keep right")

        // The process is what counts; a folder in the environment only says where to look first.
        home.environment = ["CLAUDE_CONFIG_DIR": home.home + "/.claude", "CLAUDE_CODE_SESSION_ID": "s-1"]
        XCTAssertEqual(home.context.caller()?.configDir, work)
    }

    func testARecordOfAnEarlierProcessIsNotTheCaller() throws {
        let home = try McpHome()
        let work = try home.account("work", org: "org-work")
        try home.session("dead", in: work)
        home.environment = ["CLAUDE_CONFIG_DIR": work + "/"]
        let caller = try XCTUnwrap(home.context.caller())
        XCTAssertEqual(caller.configDir, work)
        XCTAssertNil(caller.session, "known by the environment alone: enough to read numbers, not to act")
    }

    func testWithoutAnyEvidenceThereIsNoCaller() throws {
        let home = try McpHome()
        try home.account("default", org: "org-home")
        XCTAssertEqual(home.context.caller()?.configDir, home.home + "/.claude", "Claude Code names no folder for the default account")
        home.environment = [:]
        XCTAssertNil(home.context.caller(), "a guess could show another account's numbers")
        XCTAssertEqual(McpServer(context: home.context).call("limits")["isError"] as? Bool, true)
        home.environment = ["CLAUDE_CODE_SESSION_ID": "s-1"]
        home.parent = 1
        XCTAssertNil(home.context.caller(), "the session is gone")
    }

    // MARK: - limits

    func testLimitsOfTheCallersOwnAccount() throws {
        let home = try McpHome()
        try home.session(in: try home.account("work", org: "org-work"))
        try home.account("other", org: "org-other")
        try home.reading(org: "org-work", five: (62, 2), week: (40.4, 54), fable: (88, 54), order: 2)
        try home.reading(org: "org-other", week: (1, 1))

        let result = McpServer(context: home.context).call("limits")
        let answer = result.structured
        XCTAssertEqual(answer["account"] as? String, "Account 3")
        XCTAssertEqual(answer["read"] as? String, "14s ago")
        XCTAssertNil(answer["note"])
        XCTAssertNil(answer["next_account"])
        let all = limits(answer)
        XCTAssertEqual(Set(all.keys), ["5-hour", "week", "Fable week"])
        XCTAssertEqual(all["5-hour"]?["used"] as? Int, 62)
        XCTAssertEqual(all["5-hour"]?["resets"] as? String, "2026-12-22T21:00+03:00", "in the user's zone")
        XCTAssertEqual(all["5-hour"]?["in"] as? String, "2h 0m")
        XCTAssertEqual(all["week"]?["in"] as? String, "2d 6h")
        XCTAssertFalse(result.text.contains("@"), "no email goes into a conversation")
        XCTAssertLessThan(result.text.utf8.count, 400, "every byte is paid for in tokens")
    }

    func testTheNameIsTheOneSetInSettings() throws {
        let home = try McpHome()
        try home.session(in: try home.account("work", org: "org-work"))
        try home.reading(org: "org-work", week: (40, 54))
        try home.write(["accounts": ["org-work": ["name": " Studio "]]], to: home.brow + "/config.json")
        XCTAssertEqual(McpServer(context: home.context).call("limits").structured["account"] as? String, "Studio")
    }

    func testTheNextAccountOfTheQueue() throws {
        let home = try McpHome()
        try home.session(in: try home.account("work", org: "org-work"))
        home.next = try home.account("spare", org: "org-spare")
        try home.reading(org: "org-work", week: (97, 54))
        try home.reading(org: "org-spare", week: (3, 100), noFive: true, order: 1)
        let server = McpServer(context: home.context)
        let next = try XCTUnwrap(server.call("limits").structured["next_account"] as? [String: Any])
        XCTAssertEqual(next["account"] as? String, "Account 2")
        XCTAssertEqual(limits(next)["week"]?["used"] as? Int, 3)
        XCTAssertEqual(next["no_5_hour_limit"] as? Bool, true, "said, so that nobody paces for a limit that is not there")
    }

    func testAnOldReadingSaysSo() throws {
        let home = try McpHome()
        try home.session(in: try home.account("work", org: "org-work"))
        try home.reading(org: "org-work", five: (62, -1), week: (40, 54), age: 3 * 3600)
        let server = McpServer(context: home.context)
        XCTAssertTrue((server.call("limits").structured["note"] as? String ?? "").contains("Brow is running"))

        try home.browWrote(ago: 3 * 3600)
        let answer = server.call("limits").structured
        XCTAssertEqual(answer["read"] as? String, "3h 0m ago")
        XCTAssertTrue((answer["note"] as? String ?? "").contains("Brow is not running"))
        let five = try XCTUnwrap(limits(answer)["5-hour"])
        XCTAssertEqual(five["used"] as? String, "unknown: reset 1h 0m ago, after this reading", "62 was true before the reset, and 0 is a guess")
        XCTAssertNil(five["resets"])
    }

    func testNoReadingAtAll() throws {
        let home = try McpHome()
        try home.session(in: try home.account("work", org: "org-work"))
        let answer = McpServer(context: home.context).call("limits")
        XCTAssertEqual(answer["isError"] as? Bool, true)
        XCTAssertTrue(answer.text.contains("open Brow"))
    }

    /// With Brow closed, Claude Code's own status line may know more than Brow's last file.
    func testAStatusLineCaptureStandsInForAClosedBrow() throws {
        let home = try McpHome()
        let work = try home.account("work", org: "org-work")
        try home.session(in: work)
        try home.reading(org: "org-work", week: (40, 54), fable: (88, 54), age: 3 * 3600)
        try home.browWrote(ago: 3 * 3600)
        let iso = ISO8601DateFormatter()
        let transcript = home.home + "/s-1.jsonl"
        try Data(#"{"type":"assistant","timestamp":"\#(iso.string(from: home.clock.now.addingTimeInterval(-61)))","message":{"model":"x"}}"#.utf8 + [0x0A])
            .write(to: URL(fileURLWithPath: transcript))
        try FileManager.default.createDirectory(atPath: work + "/grove/usage", withIntermediateDirectories: true)
        try home.write(["capturedAt": iso.string(from: home.clock.now.addingTimeInterval(-60)),
                        "raw": ["session_id": "s-1", "transcript_path": transcript,
                                "rate_limits": ["seven_day": ["used_percentage": 55, "resets_at": home.clock.now.timeIntervalSince1970 + 54 * 3600]]] as [String: Any]],
                       to: work + "/grove/usage/s-1.json")

        let answer = McpServer(context: home.context).call("limits").structured
        XCTAssertEqual(limits(answer)["week"]?["used"] as? Int, 55)
        XCTAssertEqual(answer["read"] as? String, "1m ago")
        XCTAssertEqual(limits(answer)["Fable week"]?["read"] as? String, "3h 0m ago", "a status line has no such number")
        XCTAssertTrue((answer["note"] as? String ?? "").contains("status line"))
    }

    // MARK: - wait

    private func waiting(_ arguments: [String: Any], five: (Double, Double)? = nil, week: (Double, Double)? = nil,
                         fable: (Double, Double)? = nil) throws -> (home: McpHome, server: McpServer, task: [String: Any]) {
        let home = try McpHome()
        try home.session(in: try home.account("work", org: "org-work"))
        try home.reading(org: "org-work", five: five, week: week, fable: fable)
        let server = McpServer(context: home.context)
        return (home, server, server.call("wait", arguments, meta: McpServer.modern))
    }

    func testAWaitIsATaskThatEndsAtTheReset() throws {
        let (home, server, task) = try waiting(["until": "reset"], five: (99, 2), week: (40, 54))
        XCTAssertEqual(task["resultType"] as? String, "task", "the call returns at once")
        XCTAssertEqual(task["status"] as? String, "working")
        XCTAssertEqual(task["statusMessage"] as? String, "Until 2026-12-22T21:00+03:00")
        XCTAssertEqual(task["pollIntervalMs"] as? Int, 60_000)
        let id = try XCTUnwrap(task["taskId"] as? String)
        XCTAssertLessThan(id.count, 128)
        XCTAssertNil(server.nextTick, "the client asks; the server itself has nothing to wake for")

        home.clock.now += 2 * 3600 - 10
        // A new server, as after a resume: the id is all it has.
        let later = McpServer(context: home.context)
        XCTAssertEqual(later.result("tasks/get", ["taskId": id], meta: McpServer.modern)["pollIntervalMs"] as? Int, 10_000)
        home.clock.now += 11
        let ended = later.result("tasks/get", ["taskId": id], meta: McpServer.modern)
        XCTAssertEqual(ended["status"] as? String, "completed")
        XCTAssertEqual(ended["createdAt"] as? String, task["createdAt"] as? String)
        XCTAssertEqual((ended["result"] as? [String: Any])?.structured["done"] as? String, "The 5-hour limit has reset. Go on.")
    }

    func testWhichResetIsWaitedFor() throws {
        func status(_ arguments: [String: Any] = [:], five: (Double, Double)?, week: (Double, Double)?) throws -> String? {
            try waiting(arguments.merging(["until": "reset"]) { a, _ in a }, five: five, week: week, fable: (100, 30)).task["statusMessage"] as? String
        }
        XCTAssertEqual(try status(five: (10, 2), week: (40, 54)), "Until 2026-12-22T21:00+03:00", "none is full: the next one")
        XCTAssertEqual(try status(five: (10, 2), week: (96, 54)), "Until 2026-12-25T01:00+03:00", "the full one")
        XCTAssertEqual(try status(five: (100, 2), week: (96, 54)), "Until 2026-12-25T01:00+03:00", "both full: room comes with the later")
        XCTAssertEqual(try status(["limit": "fable week"], five: (10, 2), week: (40, 54)), "Until 2026-12-24T01:00+03:00", "one model's, only by name")
        let wrong = try waiting(["until": "reset", "limit": "month"], week: (40, 54)).task
        XCTAssertEqual(wrong["isError"] as? Bool, true)
        XCTAssertTrue(wrong.text.contains("\"week\""), "says what there is")
    }

    func testAWaitEndsEarlyWhenItsReasonIsGone() throws {
        func end(_ change: (McpHome) throws -> Void) throws -> String? {
            let (home, server, task) = try waiting(["until": "reset"], week: (99, 54))
            try change(home)
            let now = server.result("tasks/get", ["taskId": task["taskId"]!], meta: McpServer.modern)
            return (now["result"] as? [String: Any])?.structured["done"] as? String
        }
        XCTAssertNil(try end { _ in })
        XCTAssertEqual(try end { try $0.reading(org: "org-work", week: (0, 168)) }, "The week limit has reset early. Go on.")
        XCTAssertEqual(try end { try $0.account("work", org: "org-new"); try $0.reading(org: "org-new", week: (5, 90), order: 1) },
                       "This session now runs as Account 2. Call `limits`, then go on.")
    }

    func testWaitingForATime() throws {
        func status(_ until: String) throws -> String? { try waiting(["until": until]).task["statusMessage"] as? String }
        // It is 19:00 for the user.
        XCTAssertEqual(try status("21:30"), "Until 2026-12-22T21:30+03:00")
        XCTAssertEqual(try status("7:00"), "Until 2026-12-23T07:00+03:00", "the next seven o'clock")
        XCTAssertEqual(try status("2026-12-24T07:00"), "Until 2026-12-24T07:00+03:00", "without a zone, the user's")
        XCTAssertEqual(try status("2026-12-24T07:00+01:00"), "Until 2026-12-24T09:00+03:00")
        XCTAssertEqual(try status("2026-12-24T07:00:00Z"), "Until 2026-12-24T10:00+03:00")
        for wrong in ["soon", "25:00", "2026-12-22T18:00"] {
            XCTAssertEqual(try waiting(["until": wrong]).task["isError"] as? Bool, true, wrong)
        }
    }

    func testACancelledWaitStaysCancelled() throws {
        let (_, server, task) = try waiting(["until": "21:30"])
        let id = ["taskId": task["taskId"]!]
        _ = server.result("tasks/cancel", id, meta: McpServer.modern)
        XCTAssertEqual(server.result("tasks/get", id, meta: McpServer.modern)["status"] as? String, "cancelled")
    }

    /// A client without tasks: the call stays open, says now and then that it lives, and ends.
    func testWithoutTasksTheCallStaysOpen() throws {
        let home = try McpHome()
        try home.session(in: try home.account("work", org: "org-work"))
        let server = McpServer(context: home.context)
        func open(_ id: Int) -> [String: Any] {
            server.ask("tools/call", ["name": "wait", "arguments": ["until": "19:10"]], id: id, meta: ["progressToken": 5])
        }
        XCTAssertTrue(open(7).isEmpty)
        XCTAssertTrue(open(8).isEmpty)
        XCTAssertNotNil(server.nextTick)
        XCTAssertFalse(server.ask("ping").isEmpty, "the server answers others meanwhile")
        XCTAssertTrue(server.receive(Data(#"{"jsonrpc":"2.0","method":"notifications/cancelled","params":{"requestId":8}}"#.utf8)).isEmpty)

        var said: [[String: Any]] = []
        while let next = server.nextTick, said.count < 20 {
            home.clock.now = next
            said += server.tick().map(McpServer.object)
        }
        XCTAssertEqual(said.dropLast().map { $0["method"] as? String }, ["notifications/progress"], "one after five minutes of ten")
        XCTAssertEqual((said.first?["params"] as? [String: Any])?["progressToken"] as? Int, 5)
        XCTAssertEqual(said.last?["id"] as? Int, 7, "the cancelled call gets no answer")
        XCTAssertEqual((said.last?["result"] as? [String: Any])?.structured["done"] as? String, "It is 2026-12-22T19:10+03:00. Go on.")
        XCTAssertNil(server.nextTick)
    }

    func testAnOpenCallEndsBeforeClaudeCodeCutsItOff() throws {
        let home = try McpHome()
        let server = McpServer(context: home.context)
        XCTAssertTrue(server.ask("tools/call", ["name": "wait", "arguments": ["until": "2026-12-30T07:00"]], id: 7).isEmpty)
        home.clock.now += 24 * 3600
        let answer = try XCTUnwrap(server.tick().first.map(McpServer.object)?["result"] as? [String: Any]).structured
        XCTAssertEqual(answer["done"] as? Bool, false)
        XCTAssertNil(server.nextTick)
    }
}
