// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import XCTest
@testable import GroveCore

final class MovedSessionTests: XCTestCase {
    private func transcript(_ lines: [String]) throws -> String {
        let file = try Fixture.tempDir("moved").appendingPathComponent("A.jsonl")
        try Data((lines.joined(separator: "\n") + "\n").utf8).write(to: file)
        return file.path
    }

    private func reply(effort: String, sidechain: Bool = false, tool: String? = nil) -> String {
        let content = tool.map { #"{"type":"tool_use","id":"t","name":"Bash","input":\#($0)}"# } ?? #"{"type":"text","text":"Aye."}"#
        return #"{"type":"assistant","isSidechain":\#(sidechain),"effort":"\#(effort)","timestamp":"2026-10-15T00:00:00.000Z","#
            + #""message":{"role":"assistant","model":"claude-haiku-5-5","content":[\#(content)]}}"#
    }

    func testTheNewestWordOnEachThingCounts() throws {
        let path = try transcript([
            #"{"type":"permission-mode","permissionMode":"plan","sessionId":"A"}"#, reply(effort: "low"),
            #"{"type":"api-request-route","credential":"login"}"#,
            #"{"type":"permission-mode","permissionMode":"acceptEdits","sessionId":"A"}"#, reply(effort: "high"),
            reply(effort: "max", sidechain: true),
        ])
        let state = TranscriptState.read(path: path)
        XCTAssertEqual(state.now.effort, "high", "a subagent's effort is not the session's")
        XCTAssertEqual(state.now.permissionMode, "acceptEdits")
        XCTAssertEqual(state.credential, "login")
    }

    func testBackgroundCommandsAreNamedInTheSessionsOwnWords() throws {
        func tool(_ command: String, background: Bool = true) -> String {
            let data = try! JSONSerialization.data(withJSONObject: ["command": command, "run_in_background": background],
                                                   options: [.sortedKeys, .withoutEscapingSlashes])
            return String(decoding: data, as: UTF8.self)
        }
        let path = try transcript([
            reply(effort: "low", tool: tool("npm run dev")), reply(effort: "low", tool: tool("echo 'low tide' && sleep 60")),
            reply(effort: "low", tool: tool("make boats")), reply(effort: "low", tool: tool("ls", background: false)),
            reply(effort: "low", sidechain: true, tool: tool("tail -f gulls.log")),
        ])
        let running = ["/bin/zsh -c source x && eval 'echo '\"'\"'low tide'\"'\"' && sleep 60' < /dev/null",
                       "/bin/zsh -c source x && eval 'npm run dev' < /dev/null", "/bin/zsh -c eval 'tail -f gulls.log'",
                       "/bin/zsh -c eval 'ls'"]
        XCTAssertEqual(TranscriptState.backgroundCommands(transcript: path, running: running), ["npm run dev", "echo 'low tide' && sleep 60"])
        XCTAssertEqual(TranscriptState.backgroundCommands(transcript: path, running: []), [])
    }

    // MARK: - What the session is told

    func testThePromptNamesWhatWasStopped() {
        let prompt = ContinuePrompt(moved: true, hasAgents: true, hasWorkflows: true, stoppedCommands: ["npm run dev"]).text
        XCTAssertEqual(prompt, "The session was moved to another account by Brow. Everything that was running was stopped."
            + " Continue the work: resume each background agent of this session that was stopped with SendMessage from where it stopped"
            + " (do not start new ones), relaunch stopped workflows with resumeFromRunId, restart background commands that are still needed,"
            + " then go on with the task you were on. Background commands that were stopped: `npm run dev`.")
    }

    /// Told of agents it never had, a session went looking for them among the user's others.
    func testThePromptSpeaksOfNothingThatWasNotThere() {
        XCTAssertEqual(ContinuePrompt(moved: false).text, "The session was restarted by Brow. Everything that was running was stopped."
            + " Continue the work: go on with the task you were on.")
    }

    func testAgentsAreSeenByWhatTheyLeaveBesideTheTranscript() throws {
        let path = try transcript([reply(effort: "low")])
        XCTAssertFalse(ContinuePrompt(moved: true, transcript: path).hasAgents)
        try FileManager.default.createDirectory(atPath: String(path.dropLast(6)) + "/subagents", withIntermediateDirectories: true)
        let prompt = ContinuePrompt(moved: true, transcript: path)
        XCTAssertTrue(prompt.hasAgents)
        XCTAssertFalse(prompt.hasWorkflows)
    }

    func testManyOrLongCommandsStayShort() {
        let text = ContinuePrompt(moved: true, stoppedCommands: (1...8).map { "serve \($0)\n  " + String(repeating: "z", count: 400) }).text
        XCTAssertTrue(text.contains("`serve 4 zzz"))
        XCTAssertFalse(text.contains("serve 3 "))
        XCTAssertTrue(text.hasSuffix("and 3 more."))
        XCTAssertLessThan(text.count, 1500)
    }
}
