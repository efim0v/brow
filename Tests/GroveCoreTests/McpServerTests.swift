// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import XCTest
@testable import GroveCore

/// The protocol of `brow mcp`, in the shapes Claude Code 2.1.355 was seen to send.
final class McpServerTests: XCTestCase {
    private func echo(_ group: McpGroup = .limits, name: String = "echo") -> McpTool {
        McpTool(name: name, group: group, title: "Echo", summary: "Says it back.", readOnly: true,
                call: { arguments, _ in .answer(["said": arguments["say"] as? String ?? "line\nbreak"]) })
    }

    func testTheNewProtocolHasNoHandshake() throws {
        let server = McpServer(context: try McpHome().context)
        let discovered = server.result("server/discover", meta: McpServer.modern)
        XCTAssertEqual(discovered["supportedVersions"] as? [String], ["2026-07-28"])
        XCTAssertEqual(discovered["resultType"] as? String, "complete")
        XCTAssertEqual(discovered["cacheScope"] as? String, "private")
        let extensions = (discovered["capabilities"] as? [String: Any])?["extensions"] as? [String: Any]
        XCTAssertNotNil(extensions?["io.modelcontextprotocol/tasks"], "without it Claude Code makes no task of a wait")

        let list = server.result("tools/list", meta: McpServer.modern)
        XCTAssertEqual((list["tools"] as? [[String: Any]])?.compactMap { $0["name"] as? String }, ["limits", "wait", "ask", "answers", "progress", "around", "send", "reserve", "release"])
        XCTAssertEqual(list["resultType"] as? String, "complete")
        XCTAssertNotNil(list["ttlMs"])
    }

    func testTheOldHandshakeEchoesAKnownVersionAndNothingOfTheNewOne() throws {
        let server = McpServer(context: try McpHome().context)
        for version in ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"] {
            XCTAssertEqual(server.result("initialize", ["protocolVersion": version])["protocolVersion"] as? String, version)
        }
        let other = server.result("initialize", ["protocolVersion": "1999-01-01"])
        XCTAssertEqual(other["protocolVersion"] as? String, "2025-11-25")
        XCTAssertEqual((other["serverInfo"] as? [String: Any])?["version"] as? String, BrowVersion.current)
        XCTAssertNil(other["resultType"])
        XCTAssertNil(server.result("tools/list")["ttlMs"])
    }

    func testAVersionItDoesNotKnowIsRefusedWithTheOnesItDoes() throws {
        let answer = McpServer(context: try McpHome().context)
            .ask("tools/list", meta: ["io.modelcontextprotocol/protocolVersion": "2099-01-01"])
        let error = try XCTUnwrap(answer["error"] as? [String: Any])
        XCTAssertEqual(error["code"] as? Int, -32022)
        let data = try XCTUnwrap(error["data"] as? [String: Any])
        XCTAssertEqual(data["requested"] as? String, "2099-01-01")
        XCTAssertEqual((data["supported"] as? [String])?.first, "2026-07-28")
    }

    func testErrorsAndSilence() throws {
        let server = McpServer(context: try McpHome().context)
        func code(_ text: String) -> Int? {
            (server.receive(Data(text.utf8)).first.map(McpServer.object)?["error"] as? [String: Any])?["code"] as? Int
        }
        XCTAssertEqual(code("not json"), -32700)
        XCTAssertEqual(code("[1]"), -32600)
        XCTAssertEqual(code(#"{"jsonrpc":"2.0","id":1,"method":"resources/list"}"#), -32601)
        XCTAssertEqual(code(#"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"nope"}}"#), -32602)
        XCTAssertEqual(code(#"{"jsonrpc":"2.0","id":1,"method":"tasks/get","params":{"taskId":"nope"}}"#), -32602)
        for quiet in ["", "  \r", #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#, #"{"jsonrpc":"2.0","id":9,"result":{}}"#] {
            XCTAssertEqual(server.receive(Data(quiet.utf8)), [], quiet)
        }
        XCTAssertEqual(server.ask("ping", id: "a-7")["id"] as? String, "a-7", "an id comes back as it came")
    }

    func testAnAnswerIsOneLineWithTheSameInBothParts() throws {
        let server = McpServer(context: try McpHome().context, tools: [echo()])
        let line = try XCTUnwrap(server.receive(Data(#"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"echo"}}"#.utf8)).first)
        XCTAssertFalse(line.contains(0x0A))
        let result = try XCTUnwrap(McpServer.object(line)["result"] as? [String: Any])
        XCTAssertEqual(result.structured["said"] as? String, "line\nbreak")
        XCTAssertEqual(McpServer.object(Data(result.text.utf8))["said"] as? String, "line\nbreak")
    }

    func testAGroupSwitchedOffIsNotListedAndNotCalled() throws {
        let home = try McpHome()
        let switches = McpSwitches(folder: home.brow)
        let server = McpServer(context: home.context, tools: [echo(), echo(.messages, name: "call")])
        func listed() -> [String] { (server.result("tools/list")["tools"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String } }

        XCTAssertEqual(listed(), ["echo", "call"], "all are on until the user says otherwise")
        try switches.set(.messages, on: false)
        XCTAssertEqual(listed(), ["echo"], "a running server follows the switch")
        try switches.set(.messages, on: true)
        XCTAssertEqual(listed(), ["echo", "call"])

        try switches.set(.limits, on: false)
        XCTAssertEqual(listed(), ["call"])
        let refused = server.call("echo")
        XCTAssertEqual(refused["isError"] as? Bool, true, "the session may still have the old list")
        XCTAssertTrue(refused.text.contains("switched `echo` off"))
        XCTAssertFalse(server.instructions.contains("limits"), "nor is the model told of tools that are off")
        XCTAssertTrue(switches.isOn(.messages), "one switch leaves the others as they are")
    }

    /// The switch as a whole: a session that is open keeps its list, and is refused.
    func testSwitchedOffAltogether() throws {
        let home = try McpHome()
        let switches = McpSwitches(folder: home.brow)
        let server = McpServer(context: home.context, tools: [echo()])
        XCTAssertFalse(switches.letsClaudeIn, "nobody has asked for it")
        XCTAssertNotNil(server.call("echo").structured["said"], "but whoever runs the server may use it")
        try switches.letClaudeIn(false)
        XCTAssertEqual(server.call("echo")["isError"] as? Bool, true)
        XCTAssertEqual(server.instructions, "")
        try switches.letClaudeIn(true)
        XCTAssertNotNil(server.call("echo").structured["said"])
        XCTAssertFalse(switches.crossesModes)
        try switches.setCrossesModes(true)
        try switches.set(account: "/a", .out)
        XCTAssertEqual([switches.account("/a"), switches.account("/b")], [.out, nil])
        XCTAssertTrue(switches.crossesModes && switches.letsClaudeIn)
    }

    /// The file with what the user has switched off is cut short: nothing comes back on.
    func testSwitchesThatCannotBeReadAreOff() throws {
        let home = try McpHome()
        let switches = McpSwitches(folder: home.brow)
        try switches.letClaudeIn(true)
        XCTAssertTrue(switches.isOn(.limits))
        let file = URL(fileURLWithPath: home.brow + "/mcp.json")
        try Data(contentsOf: file).dropLast().write(to: file)
        XCTAssertFalse(switches.letsClaudeIn || McpGroup.allCases.contains(where: switches.isOn))
    }

    /// The user's own words and everybody else's: without the first sentence a smaller model
    /// does not trust what wakes it.
    func testTheInstructionsSayWhoSetBrowUpAndWhoWrites() throws {
        let home = try McpHome()
        let server = McpServer(context: home.context, tools: [echo(), echo(.messages, name: "send")])
        XCTAssertTrue(server.instructions.contains("the user has set it up for you"))
        XCTAssertTrue(server.instructions.contains("Their other sessions may write to you through it"))
        try McpSwitches(folder: home.brow).set(.messages, on: false)
        XCTAssertFalse(server.instructions.contains("write to you"))
    }

    /// `claude -p` ends with its turn: it is promised nothing that comes later.
    func testARunThatNobodyWakesIsPromisedNothing() throws {
        let home = try McpHome()
        let tools = McpTools.all + [echo(.messages, name: "reserve")]
        XCTAssertTrue(McpServer(context: home.context, tools: tools).instructions.contains("comes back by itself"))
        home.environment["CLAUDE_CODE_ENTRYPOINT"] = "sdk-cli"
        let instructions = McpServer(context: home.context, tools: tools).instructions
        for promise in ["comes back by itself", "`wait`", "woken"] { XCTAssertFalse(instructions.contains(promise), promise) }
        XCTAssertTrue(instructions.contains("This run ends with its turn"))
    }

    /// An editor and the desktop app keep a session open, and Brow has no way to wake it there: it
    /// is told where to look instead.
    func testASessionNobodyWakesIsToldWhereToLook() throws {
        let home = try McpHome()
        for entry in ["claude-vscode", "claude-desktop"] {
            home.environment["CLAUDE_CODE_ENTRYPOINT"] = entry
            let instructions = McpServer(context: home.context, tools: McpTools.all).instructions
            for promise in ["by itself.", "woken", "wakes", "This run ends"] { XCTAssertFalse(instructions.contains(promise), promise) }
            for way in ["Brow cannot wake you here", "call `reserve` again", "Look with `answers`", "`wait` for a reset"] { XCTAssertTrue(instructions.contains(way), way) }
            XCTAssertLessThan(instructions.count, 2250)
        }
    }

    /// Every session pays for these before it has done anything.
    func testWhatEverySessionPaysStaysSmall() throws {
        let server = McpServer(context: try McpHome().context)
        let list = try JSONSerialization.data(withJSONObject: try XCTUnwrap(server.result("tools/list")["tools"]))
        XCTAssertLessThan(list.count, 6500)
        XCTAssertLessThan(server.instructions.count, 2200)
        XCTAssertLessThan(server.instructions.count, McpServer.longestInstructions, "Claude Code cuts it off there")
        XCTAssertTrue(server.instructions.hasSuffix("the skill `brow:brow`."))
        for name in McpTools.all.map(\.name) where name != "answers" {
            XCTAssertTrue(server.instructions.contains("`\(name)`"), name)
        }
    }
}
