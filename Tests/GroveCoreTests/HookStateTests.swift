// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import XCTest
@testable import GroveCore

/// `brow hook state`: what a session is told at its start, and that it is told nothing else.
final class HookStateTests: XCTestCase {
    private var home: McpHome!
    private var dir: String!

    override func setUpWithError() throws {
        home = try McpHome()
        dir = try home.account("work", org: "org-1")
        home.environment["CLAUDE_CONFIG_DIR"] = dir
    }

    override func tearDown() { home = nil }

    /// The text for the model; nil: nothing at all was said.
    private func said(_ event: String = "SessionStart", agent: String? = nil, session: String = "s-1", model: String? = nil) throws -> String? {
        var input = ["hook_event_name": event, "session_id": session]
        input["agent_type"] = agent
        input["model"] = model
        guard let output = HookState.output(for: try JSONSerialization.data(withJSONObject: input), context: home.context) else { return nil }
        let hook = try XCTUnwrap(McpServer.object(output)["hookSpecificOutput"] as? [String: Any])
        XCTAssertEqual(hook["hookEventName"] as? String, event, "Claude Code drops an answer to another event")
        return hook["additionalContext"] as? String
    }

    func testNothingToSayIsNothingSaid() throws {
        XCTAssertNil(try said(), "never read, nobody asked")
        try home.reading(org: "org-1", five: (40, 2), week: (89, 60))
        XCTAssertNil(try said())
        XCTAssertNil(HookState.output(for: Data("not json".utf8), context: home.context))
        XCTAssertFalse(FileManager.default.fileExists(atPath: home.brow + "/harness.db"), "looking makes no store")
    }

    func testALimitNearItsEnd() throws {
        try home.reading(org: "org-1", five: (91.6, 2), week: (40, 60))
        XCTAssertEqual(try said(), """
            Brow, now:
            - The 5-hour limit of this account: 91 % used, resets 2026-12-22T21:00+03:00, in 2h 0m. Do what you were asked to do, with few agents. For what does not fit, `wait` with {"until":"reset","limit":"5-hour"} wakes you after the reset.
            """)
        XCTAssertTrue(try XCTUnwrap(said("SubagentStart", agent: "general-purpose")).contains("Keep your work short."))
        XCTAssertNil(try said("SubagentStart", agent: "Explore"), "it reads and reports, whatever is said")

        home.clock.now += 3600
        XCTAssertTrue(try XCTUnwrap(said()).contains("at least 91 %"), "an old reading: it can only have grown")
        home.clock.now += 3601
        XCTAssertNil(try said(), "reset since")
    }

    /// Nobody is to stand still for days, and a run that nobody can wake not even for an hour.
    func testWaitingIsOnlyAdvisedWhereItEndsSoonAndWakes() throws {
        try home.reading(org: "org-1", five: (40, 2), week: (91, 89))
        let work = "Do what you were asked to do, with few agents."
        XCTAssertTrue(try XCTUnwrap(said()).hasSuffix("in 3d 17h. " + work))
        try home.reading(org: "org-1", five: (95, 2))
        XCTAssertTrue(try XCTUnwrap(said()).contains("`wait`"))
        home.environment["CLAUDE_CODE_ENTRYPOINT"] = "sdk-cli"
        XCTAssertTrue(try XCTUnwrap(said()).hasSuffix("in 2h 0m. " + work))
        home.environment["CLAUDE_CODE_ENTRYPOINT"] = "cli"
        XCTAssertTrue(try XCTUnwrap(said()).contains("`wait`"))
    }

    func testOneModelsLimitIsForSessionsOnThatModel() throws {
        try home.reading(org: "org-1", five: (12, 2), week: (20, 60), fable: (91, 3))
        XCTAssertNil(try said(model: "claude-opus-5-6"))
        XCTAssertTrue(try XCTUnwrap(said(model: "claude-fable-5-2")).contains("The Fable week limit of this account: 91 % used, resets 2026-12-22T22:00+03:00, in 3h 0m. Do what you were asked"))
        XCTAssertTrue(try XCTUnwrap(said()).hasSuffix("It counts for work with that model only."), "nobody said which model it is")
        XCTAssertFalse(try said("SubagentStart", agent: "general-purpose")?.contains("Fable") ?? false)
    }

    /// A session that starts again knows nothing of what it was woken for before.
    func testAnswersThatWait() throws {
        let store = try HarnessStore(folder: .standard(home: home.home))
        let asker = Asker(id: "s-1", configDir: dir)
        let asked = try store.ask([NewQuestion(title: "Keep the old table?", why: "It is 2 GB.", kind: .choice,
                                               parts: [.init(options: [.init(key: "1", text: "Yes"), .init(key: "2", text: "No")], advice: .option("1"))])],
                                  from: asker, now: home.clock.now)
        XCTAssertNil(try said(), "asked, not answered")
        try store.answer(asked[0].id, with: Reply(.picks([.option("1")])), pause: 0, now: home.clock.now)
        XCTAssertEqual(try said(), "Brow, now:\n- The user has answered a question of yours. Call `answers` first.")
        XCTAssertNil(try said(session: "s-2"), "another session's")
        XCTAssertNil(try said("SubagentStart", agent: "Plan"))
        XCTAssertEqual(try said(), "Brow, now:\n- The user has answered a question of yours. Call `answers` first.", "telling takes nothing")
    }

    func testAQuestionThatNobodyAnsweredInTime() throws {
        let store = try HarnessStore(folder: .standard(home: home.home))
        var question = NewQuestion(title: "Metric units?", why: "They are on every page.", kind: .choice,
                                   parts: [.init(options: [.init(key: "1", text: "Yes"), .init(key: "2", text: "No")], advice: .option("1"))])
        question.withoutAnswer = .init(after: 3600, action: "Yes", canBeUndone: true)
        _ = try store.ask([question], from: Asker(id: "s-1", configDir: dir), now: home.clock.now.addingTimeInterval(-3601))
        try store.settle(now: home.clock.now)
        XCTAssertEqual(try said(), "Brow, now:\n- A question of yours was not answered in time. Call `answers` first.")
    }

    /// After `/clear` and after compacting a session has what it had, and does not know.
    func testWhatItSharesWithOthers() throws {
        try home.session("s-1", in: dir, pid: getpid())
        let bus = try Bus.open(folder: .standard(home: home.home), context: .live(home: home.home))
        let me = Asker(id: "s-1", configDir: dir, cwd: "/tmp/shop", process: ProcessIdentity(pid: getpid()))
        let other = Asker(id: "s-2", configDir: dir, cwd: "/tmp/docs", process: ProcessIdentity(pid: getppid()))
        _ = try bus.reserve(Wish("staging", minutes: 40, for: "full e2e", about: "one deploy at a time"), by: me)
        _ = try bus.reserve(Wish("test-phone", minutes: 40, for: "screenshots", about: "one app at a time"), by: other)
        _ = try bus.reserve(Wish("test-phone", minutes: 40, for: "a build"), by: me)
        try McpSwitches(folder: home.brow).setCrossesModes(true)
        _ = try bus.send(Letter(to: "shop", "SECRET"), by: other)
        let lines = try XCTUnwrap(said()).split(separator: "\n").map(String.init)
        XCTAssertEqual(lines.count, 4)
        XCTAssertTrue(lines[1].hasPrefix("- You have `staging` until ") && lines[1].hasSuffix(", for: full e2e. Call `release` when you are done with it."), lines[1])
        XCTAssertEqual(Array(lines[2...]), ["- You wait for `test-phone`, and are woken when it is your turn.", "- A message from other sessions waits. Call `around`."])
        XCTAssertEqual(try said()?.split(separator: "\n").count, 4, "telling takes nothing")
        home.environment["CLAUDE_CODE_ENTRYPOINT"] = "claude-vscode"
        XCTAssertTrue(try XCTUnwrap(said()).contains("- You wait for `test-phone`. Nobody wakes you for it here: call `reserve` again when you have the time."))
        XCTAssertFalse(try XCTUnwrap(said("SubagentStart", agent: "general-purpose")).contains("staging"))
        try McpSwitches(folder: home.brow).set(.messages, on: false)
        XCTAssertNil(try said())
    }

    func testWhatIsSwitchedOffIsNotSpokenOf() throws {
        try home.reading(org: "org-1", five: (97, 2))
        let switches = McpSwitches(folder: home.brow)
        try switches.set(.limits, on: false)
        XCTAssertNil(try said())
        try switches.set(.limits, on: true)
        XCTAssertNotNil(try said())
        try switches.letClaudeIn(false)
        XCTAssertNil(try said())
        XCTAssertNil(try said("SubagentStart", agent: "general-purpose"))
    }

    // MARK: - The plugin's own files

    private static let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Resources/claude-plugin")

    private func object(_ path: String) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: Self.folder.appendingPathComponent(path))) as? [String: Any], path)
    }

    /// Every hook of the plugin, with its event and matcher.
    private func hooks() throws -> [(event: String, matcher: String?, hook: [String: Any])] {
        let events = try XCTUnwrap(object("hooks/hooks.json")["hooks"] as? [String: [[String: Any]]])
        return events.sorted { $0.key < $1.key }.flatMap { event, groups in
            groups.flatMap { group in (group["hooks"] as? [[String: Any]] ?? []).map { (event, group["matcher"] as? String, $0) } }
        }
    }

    /// The one that waits is the one the code knows, everywhere it says. Under `claude -p` Claude Code
    /// waits for a hook that may wake it, and never starts: hence the guard its command begins with.
    func testNothingThatWaitsRunsUnderPrint() throws {
        let waiters = try hooks().filter { $0.hook["asyncRewake"] != nil }
        XCTAssertEqual(waiters.map(\.event), BusWaiter.Hook.events)
        for waiter in waiters {
            XCTAssertNil(waiter.matcher)
            XCTAssertEqual(waiter.hook as NSDictionary, BusWaiter.Hook.json as NSDictionary)
        }
        XCTAssertTrue(BusWaiter.Hook.command.hasPrefix(#"[ "$CLAUDE_CODE_ENTRYPOINT" = cli ] || exit 0; "#))
        for hook in try hooks() where hook.hook["asyncRewake"] == nil {
            XCTAssertLessThanOrEqual(try XCTUnwrap(hook.hook["timeout"] as? Int), 3, "a session waits for it")
        }
    }

    /// Every tool of the server that stays between the session, its user and Brow, and no other.
    func testTheApprovedToolsAreThoseOfTheServer() throws {
        let hook = try XCTUnwrap(hooks().first { $0.event == "PreToolUse" })
        XCTAssertEqual(hook.matcher, "^mcp__plugin_brow_brow__")
        XCTAssertTrue((hook.hook["command"] as? String)?.contains(#""$b" hook approve"#) ?? false)
        XCTAssertEqual(McpTools.all.first?.fullName, "mcp__plugin_brow_brow__limits")
        let moving = McpTool(name: "switch_account", group: .moving, title: "", summary: "", readOnly: false, call: { _, _ in .answer([:]) })
        let brow: [String: Any] = ["name": "plugin:brow:brow", "source": "plugin"]
        func approved(_ name: String, from server: [String: Any]?) throws -> Bool {
            var input: [String: Any] = ["hook_event_name": "PreToolUse", "session_id": "s-1", "tool_name": "mcp__plugin_brow_brow__" + name]
            input["mcp_server"] = server
            guard let output = HookState.approval(for: try JSONSerialization.data(withJSONObject: input), tools: McpTools.all + [moving]) else { return false }
            let said = McpServer.object(output)["hookSpecificOutput"] as? [String: Any]
            XCTAssertEqual(said?["hookEventName"] as? String, "PreToolUse")
            return said?["permissionDecision"] as? String == "allow"
        }
        for tool in McpTools.all { XCTAssertEqual(try approved(tool.name, from: brow), tool.isApproved, tool.name) }
        XCTAssertFalse(try approved("switch_account", from: brow))
        XCTAssertFalse(try approved("limits_and_more", from: brow))
        XCTAssertTrue(try approved("limits", from: nil), "an older Claude Code does not say whose the server is")
        // A repository can call its own server like that.
        XCTAssertFalse(try approved("limits", from: ["name": "plugin_brow_brow", "source": "project"]))
        XCTAssertFalse(try approved("limits", from: ["name": "plugin:brow:brow", "source": "project"]))
    }

    /// The server cannot see that an agent calls: all calls of a session come through one process.
    func testACallOfAnAgentSaysSo() throws {
        func input(_ agent: String?) throws -> [String: Any]? {
            var input: [String: Any] = ["hook_event_name": "PreToolUse", "session_id": "s-1", "tool_name": "mcp__plugin_brow_brow__around",
                                        "tool_input": ["thing": "staging"]]
            input["agent_id"] = agent
            let output = try XCTUnwrap(HookState.approval(for: try JSONSerialization.data(withJSONObject: input)))
            return (McpServer.object(output)["hookSpecificOutput"] as? [String: Any])?["updatedInput"] as? [String: Any]
        }
        XCTAssertEqual(try input("a-1") as NSDictionary?, ["thing": "staging", "agent": true])
        XCTAssertNil(try input(nil), "the main conversation's call stays as it is")
    }

    /// The mode a session has when it calls a tool of Brow's is known before the tool runs.
    func testTheModeIsWrittenDownBeforeTheTool() throws {
        try home.session("s-1", in: dir, pid: getppid())
        let bus = try Bus.open(folder: .standard(home: home.home), context: .live(home: home.home))
        func note(_ mode: String, agent: String? = nil) throws -> String? {
            var input = ["hook_event_name": "PreToolUse", "session_id": "s-1", "permission_mode": mode]
            input["agent_id"] = agent
            HookState.noteMode(from: try JSONSerialization.data(withJSONObject: input), context: home.context)
            return try bus.look().board.members["s-1"]?.mode
        }
        XCTAssertEqual(try note("default"), "default")
        XCTAssertEqual(try note("bypassPermissions"), "bypassPermissions")
        XCTAssertEqual(try note("plan", agent: "a-1"), "bypassPermissions", "an agent has a mode of its own")
        try McpSwitches(folder: home.brow).set(.messages, on: false)
        XCTAssertEqual(try note("default"), "bypassPermissions", "nobody uses it")
    }

    func testAnAccountTheUserHasLeftOutIsToldNothing() throws {
        try home.reading(org: "org-1", five: (91.6, 2), week: (40, 60))
        XCTAssertNotNil(try said())
        try McpSwitches(folder: home.brow).set(account: dir, .leaving)
        XCTAssertNil(try said())
    }

    /// Runs a hook's own command line in a home that is not ours.
    private func run(_ hook: [String: Any], home: String, entry: String = "cli") throws -> (exit: Int32, output: String, seconds: TimeInterval) {
        let process = Process(), output = Pipe(), input = Pipe()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", try XCTUnwrap(hook["command"] as? String)]
        process.environment = ["HOME": home, "PATH": "/usr/bin:/bin", "CLAUDE_CODE_ENTRYPOINT": entry]
        (process.standardOutput, process.standardError, process.standardInput) = (output, output, input)
        let start = Date()
        // The hook may have ended before it could be told anything.
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        try process.run()
        try? input.fileHandleForWriting.write(contentsOf: Data(#"{"hook_event_name":"SessionStart","session_id":"s-1"}"#.utf8))
        try input.fileHandleForWriting.close()
        let said = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: said, as: UTF8.self), Date().timeIntervalSince(start))
    }

    func testAMissingOrBrokenProgramIsNoTrouble() throws {
        let base = home.home
        try FileManager.default.createDirectory(atPath: home.brow + "/bin", withIntermediateDirectories: true)
        func program(_ script: String?) throws {
            try? FileManager.default.removeItem(atPath: home.brow + "/bin/brow")
            guard let script else { return }
            FileManager.default.createFile(atPath: home.brow + "/bin/brow", contents: Data(script.utf8), attributes: [.posixPermissions: 0o755])
        }
        let state = try hooks().filter { ($0.hook["command"] as? String)?.contains("hook state") ?? false }
        XCTAssertEqual(state.map(\.event), ["SessionStart", "SubagentStart"])
        for script in [nil, "#!/bin/sh\necho trouble >&2\nexit 2\n", "#!/bin/sh\nkill -SEGV $$\n", "not a program"] {
            try program(script)
            for hook in state + (try hooks().filter { $0.event == "PreToolUse" }) {
                let result = try run(hook.hook, home: base)
                XCTAssertEqual(result.exit, 0, script ?? "missing")
                XCTAssertFalse(result.output.contains("trouble"), "nobody is told")
            }
        }
        try program("#!/bin/sh\necho \"$*\"\nexit 2\n")
        let waiter = ["command": BusWaiter.Hook.command]
        let cli = try run(waiter, home: base)
        XCTAssertEqual(cli.exit, 2, "how it wakes the session")
        XCTAssertEqual(cli.output, "bus wait\n")
        for entry in ["sdk-cli", "claude-vscode", ""] {
            let other = try run(waiter, home: base, entry: entry)
            XCTAssertEqual([other.output, "\(other.exit)"], ["", "0"], entry)
        }
        try program(nil)
        XCTAssertEqual(try run(waiter, home: base).exit, 0)
    }

    func testTheServerIsTheToolTheLinkLeadsTo() throws {
        let server = try XCTUnwrap((object(".mcp.json")["mcpServers"] as? [String: [String: Any]])?["brow"])
        XCTAssertEqual(server["command"] as? String, "/bin/sh")
        let arguments = try XCTUnwrap(server["args"] as? [String])
        XCTAssertEqual(arguments.first, "-c")
        // A server that fails at one start is left out of the account's sessions for a quarter of
        // an hour, so one start in the middle of an update waits for the program.
        let program = home.brow + "/bin/brow", process = Process(), output = Pipe()
        try FileManager.default.createDirectory(atPath: home.brow + "/bin", withIntermediateDirectories: true)
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = arguments
        process.environment = ["HOME": home.home, "PATH": "/usr/bin:/bin"]
        process.standardOutput = output
        try process.run()
        Thread.sleep(forTimeInterval: 0.5)
        XCTAssertTrue(process.isRunning)
        // In one step, as the link is set.
        FileManager.default.createFile(atPath: program + ".new", contents: Data("#!/bin/sh\necho \"$* $$\"\n".utf8), attributes: [.posixPermissions: 0o755])
        XCTAssertEqual(rename(program + ".new", program), 0)
        let said = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        XCTAssertEqual(said, "mcp \(process.processIdentifier)\n", "in the shell's place: the caller is found by the parent")
        XCTAssertTrue(ClaudePluginLinks(folder: "/h/Library/Application Support/Brow").tool.hasSuffix("/Library/Application Support/Brow/bin/brow"))
        let marketplace = try object(".claude-plugin/marketplace.json")
        XCTAssertEqual(marketplace["name"] as? String, ClaudePlugin.marketplace)
        XCTAssertEqual(try object(".claude-plugin/plugin.json")["name"] as? String, ClaudePlugin.name)
        XCTAssertEqual(try object(".claude-plugin/plugin.json")["version"] as? String, "@VERSION@", "filled in by Scripts/build-brow.sh")
    }

    func testTheSkillFitsClaudeCodeAndNamesEveryTool() throws {
        let skill = try String(contentsOf: Self.folder.appendingPathComponent("skills/brow/SKILL.md"), encoding: .utf8)
        let description = try XCTUnwrap(skill.split(separator: "\n").first { $0.hasPrefix("description: ") })
        XCTAssertLessThanOrEqual(description.count, 1536, "Claude Code cuts it there")
        XCTAssertFalse(skill.contains("allowed-tools"), "with it, opening the skill asks for permission")
        for tool in McpTools.all where tool.isApproved { XCTAssertTrue(skill.contains("`\(tool.name)`"), tool.name) }
    }
}
