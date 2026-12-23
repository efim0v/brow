// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import XCTest
@testable import GroveCore

/// What a session had running and waiting when it was ended, in the records Claude Code 2.1.356
/// leaves.
final class CutOffTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_792_000_000)
    private func time(_ seconds: Double) -> String { start.addingTimeInterval(seconds).formatted(.iso8601) }

    private func record(_ object: [String: Any], at seconds: Double) -> String {
        var object = object
        object["timestamp"] = time(seconds)
        return String(decoding: try! JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes]), as: UTF8.self)
    }
    private func call(_ id: String, _ command: String, tool: String = "Bash", background: Bool = false, at seconds: Double) -> String {
        var input: [String: Any] = ["command": command]
        if background { input["run_in_background"] = true }
        return record(["type": "assistant", "message": ["role": "assistant", "content": [["type": "tool_use", "id": id, "name": tool, "input": input]]]], at: seconds)
    }
    /// `task`: the call goes on in the background as this.
    private func answer(_ id: String, task: String? = nil, at seconds: Double) -> String {
        record(["type": "user", "toolUseResult": task.map { ["backgroundTaskId": $0] } ?? ["stdout": ""],
                "message": ["role": "user", "content": [["type": "tool_result", "tool_use_id": id, "content": "…"]]]], at: seconds)
    }
    private func notice(_ id: String, task: String, _ status: String, at seconds: Double) -> String {
        record(["type": "queue-operation", "operation": "enqueue",
                "content": "<task-notification>\n<task-id>\(task)</task-id>\n<tool-use-id>\(id)</tool-use-id>\n<status>\(status)</status>\n</task-notification>"],
               at: seconds)
    }
    private func queued(_ operation: String, _ content: String? = nil, reason: String? = nil, at seconds: Double) -> String {
        var object: [String: Any] = ["type": "queue-operation", "operation": operation]
        object["content"] = content
        object["reason"] = reason
        return record(object, at: seconds)
    }
    private func prompt(_ text: String, at seconds: Double) -> String {
        record(["type": "user", "origin": ["kind": "human"], "message": ["role": "user", "content": text]], at: seconds)
    }
    /// As Claude Code starts one.
    private func shell(_ command: String) -> String {
        "source /x/shell-snapshots/snapshot-zsh-1.sh 2>/dev/null || true && eval '"
            + command.replacingOccurrences(of: "'", with: "'\"'\"'") + "' < /dev/null && pwd -P >| /tmp/cwd"
    }

    private func read(_ lines: [String], ending: Double? = 100, shells: [String] = [], hasOthers: Bool = false) throws -> CutOff {
        let file = try Fixture.tempDir("cut-off").appendingPathComponent("A.jsonl")
        try Data((lines.joined(separator: "\n") + "\n").utf8).write(to: file)
        return CutOff.read(transcript: file.path, since: start, ending: ending.map { start.addingTimeInterval($0) }, shells: shells, hasOthers: hasOthers)
    }

    // MARK: - Commands

    /// Whatever the end has stopped, Claude Code says itself, also of a command nobody had asked
    /// to be put in the background. What ended before that is no news.
    func testTheEndsOwnWordNamesWhatItStopped() throws {
        // What was sent to the API is written down again, without a date.
        let sent = #"{"type":"api-request-blob","sessionId":"A","hash":"x","message":{"role":"assistant","content":[{"type":"tool_use","id":"t1","name":"Bash","input":{"command":"npm run dev","run_in_background":true}}]}}"#
        let lines = [
            call("t0", "echo old", background: true, at: -10), answer("t0", task: "b0", at: -9),
            call("t1", "npm run dev", background: true, at: 1), answer("t1", task: "b1", at: 2),
            call("t2", "make boats", at: 3), answer("t2", task: "b2", at: 4),
            call("t3", "tail -f tide.log", tool: "Monitor", at: 5),
            call("t4", "sleep 5", background: true, at: 6), answer("t4", task: "b4", at: 7), notice("t4", task: "b4", "completed", at: 12), sent,
            call("t5", "sleep 6", background: true, at: 8), answer("t5", task: "b5", at: 9), notice("t5", task: "b5", "killed", at: 13),
            notice("t1", task: "b1", "killed", at: 101), notice("t2", task: "b2", "killed", at: 101), notice("t3", task: "b3", "stopped", at: 101),
            notice("agents-own", task: "b9", "killed", at: 101),
        ]
        XCTAssertEqual(try read(lines).commands, ["npm run dev", "make boats", "tail -f tide.log"])
        XCTAssertEqual(try read(lines, ending: nil).commands, [], "while it runs, nothing has been stopped by its end")
    }

    /// Killed the hard way it says nothing, and the shells that were under it do.
    func testWithoutAWordTheShellsSayWhatRan() throws {
        let lines = [
            call("t1", "npm run dev", background: true, at: 1), answer("t1", task: "b1", at: 2),
            call("t2", "make 'big boats'", at: 3), answer("t2", task: "b2", at: 4),
            call("t3", "sleep 5", background: true, at: 5), answer("t3", task: "b3", at: 6), notice("t3", task: "b3", "completed", at: 9),
            call("t4", "npm test", at: 10),
        ]
        let shells = ["npm run dev", "make 'big boats'", "sleep 5", "npm test"].map(shell)
        for ending in [100, nil] as [Double?] {
            XCTAssertEqual(try read(lines, ending: ending, shells: shells, hasOthers: true).commands, ["npm run dev", "make 'big boats'"])
        }
    }

    /// Started with "!", it is in no record before it is over.
    func testAShellNoCallExplainsIsTheUsers() throws {
        let lines = [call("t1", "npm test", at: 1), answer("t1", at: 2), call("t2", "git log", at: 3)]
        let shells = [shell("npm test"), shell("git log"), "node /x/statusline.js", "npx some-server"]
        XCTAssertEqual(try read(lines, shells: shells).usersCommands, ["npm test"], "Claude's own was over; the hook's and the server's are none")
        XCTAssertEqual(try read(lines, shells: shells, hasOthers: true).usersCommands, [])
        XCTAssertEqual(CutOff.command(ofShell: shell("echo 'low tide' && sleep 60")), "echo 'low tide' && sleep 60")
    }

    // MARK: - Messages

    func testWhatWasTypedAndNotDeliveredIsWaitingWhole() throws {
        let long = "Paint the mast\n\n" + String(repeating: "and the hull ", count: 400) + "green"
        let waiting = [prompt("Paint the boat", at: 1), queued("enqueue", long, at: 5), queued("enqueue", "[Image #1] like this", at: 6)]
        XCTAssertEqual(try read(waiting).messages, [long, "[Image #1] like this"])
        XCTAssertEqual(try read(waiting + [queued("popAll", at: 7)]).messages, [], "taken back into the input box")
        XCTAssertEqual(try read(waiting + [queued("remove", long, at: 7)]).messages, ["[Image #1] like this"])
        XCTAssertEqual(try read(waiting + [queued("dequeue", at: 7), prompt(long, at: 8)]).messages, ["[Image #1] like this"])
        let absorbed = record(["type": "attachment", "attachment": ["type": "queued_command", "prompt": long, "commandMode": "prompt", "origin": ["kind": "human"]]], at: 8)
        XCTAssertEqual(try read(waiting + [queued("remove", long, reason: "absorbed_mid_turn", at: 7), absorbed]).messages, ["[Image #1] like this"])
    }

    func testWhatClaudeCodeQueuesAndWhatOnlyItCanRunAreNoMessages() throws {
        let cut = try read([prompt("Paint the boat", at: 1), queued("enqueue", "<agent-message from=\"x\">Aye</agent-message>", at: 2),
                            notice("t1", task: "b1", "completed", at: 3), queued("enqueue", "/deploy the harbor", at: 4),
                            queued("enqueue", "/Users/pear/mast.txt is the plan", at: 5)])
        XCTAssertEqual(cut.messages, ["/Users/pear/mast.txt is the plan"])
        XCTAssertEqual(cut.waitingCommands, ["/deploy"])
    }

    /// Of a process before this one: its user has seen it gone, and has gone on.
    func testAMessageOfAnEarlierProcessIsNotDeliveredNow() throws {
        XCTAssertEqual(try read([prompt("Paint the boat", at: -20), queued("enqueue", "And the mast", at: -10)]).messages, [])
    }
}
