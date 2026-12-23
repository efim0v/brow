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

    // MARK: - What the session has chosen

    private func answer(_ model: String, _ effort: String, at time: String = "00:00:00") -> String {
        #"{"type":"assistant","effort":"\#(effort)","timestamp":"2026-10-15T\#(time).000Z","#
            + #""message":{"role":"assistant","model":"\#(model)","content":[{"type":"text","text":"Aye."}]}}"#
    }
    private func attachment(_ content: String, at time: String = "00:00:00") -> String {
        #"{"type":"attachment","timestamp":"2026-10-15T\#(time).000Z","attachment":\#(content)}"#
    }
    private func output(_ words: String, at time: String = "00:00:00") -> String {
        #"{"type":"user","timestamp":"2026-10-15T\#(time).000Z","message":{"role":"user","content":"<local-command-stdout>\#(words)</local-command-stdout>"}}"#
    }
    private let typed = #"{"type":"user","origin":{"kind":"human"},"message":{"role":"user","content":"Paint the boat"}}"#
    private let called = #"{"type":"user","origin":{"kind":"human"},"message":{"role":"user","content":"<command-message>shelfkit:shout</command-message>\n<command-name>/shelfkit:shout</command-name>"}}"#
    private let instructions = #"{"type":"user","isMeta":true,"message":{"role":"user","content":[{"type":"text","text":"Shout."}]}}"#
    private let result = #"{"type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"t","content":"ok"}]}}"#
    private let turnOver = #"{"type":"system","subtype":"turn_duration","durationMs":12}"#
    private let skill = #"{"type":"command_permissions","allowedTools":[]}"#
    private let skillWithModel = #"{"type":"command_permissions","allowedTools":[],"model":"claude-sonnet-5-6"}"#

    private func now(_ lines: [String], since: String? = nil) throws -> ClaudeLaunchFlags.Now {
        TranscriptState.read(path: try transcript(lines), since: since.flatMap { parseISODate("2026-10-15T\($0).000Z") }).now
    }

    /// A command or a skill may have a model and an effort of its own, for that turn alone.
    func testAnAnswerOnASkillsModelSaysNothingAboutTheSessions() throws {
        let before = [typed, answer("claude-haiku-5-5", "medium"), turnOver]
        for after in [[called, instructions, attachment(skillWithModel), answer("claude-sonnet-5-6", "low"), turnOver],
                      // One with only an effort of its own leaves the same record without a word on it.
                      [called, instructions, attachment(skill), answer("claude-haiku-5-5", "low"), turnOver],
                      // Stopped in the middle: nothing says that the turn is over.
                      [called, instructions, attachment(skillWithModel), answer("claude-sonnet-5-6", "low"), result],
                      [typed, attachment(#"{"type":"ultrathink_effort"}"#), answer("claude-haiku-5-5", "xhigh"), turnOver],
                      // Called by Claude itself, half way through a turn that had begun as usual.
                      [typed, answer("claude-haiku-5-5", "medium"), result, attachment(skillWithModel), answer("claude-sonnet-5-6", "low")]] {
            let now = try now(before + after)
            XCTAssertEqual([now.model, now.effort], ["claude-haiku-5-5", "medium"])
            let next = try self.now(before + after + [typed, answer("claude-haiku-5-5", "high")])
            XCTAssertEqual(next.effort, "high")
        }
        XCTAssertNil(try now([called, attachment(skillWithModel), answer("claude-sonnet-5-6", "low")]).model, "and then the start's own flags count")
    }

    /// An answer names its model without the window it runs in.
    func testTheModelIsTheOneTheSessionNamesInFull() throws {
        func model(_ id: String) -> String { attachment(#"{"type":"model","identity":{"modelId":"\#(id)","marketingName":"x"},"text":"x"}"#) }
        let now = try now([typed, model("claude-haiku-5-5"), answer("claude-haiku-5-5", "low"), typed, model("claude-opus-5-5[1m]"), answer("claude-opus-5-5", "low")])
        XCTAssertEqual(now.model, "claude-opus-5-5[1m]")
        XCTAssertTrue(now.isModelExact)
        XCTAssertFalse(now.isModelChosen, "Claude Code goes back to it by itself")
    }

    func testAChoiceNoPromptHasFollowedYetCounts() throws {
        let before = [typed, attachment(#"{"type":"model","identity":{"modelId":"claude-haiku-5-5"}}"#), answer("claude-haiku-5-5", "medium"), turnOver]
        let changed = try now(before + [
            output(#"Set model to \u001b[1mOpus 4.8 (1M context)\u001b[22m and saved as your default for new sessions"#),
            output("Set effort level to max (this session only): Maximum capability · Ultracode on"),
        ])
        XCTAssertEqual(changed.model, "claude-opus-4-8[1m]")
        XCTAssertTrue(changed.isModelChosen)
        XCTAssertEqual(changed.effort, "max")
        XCTAssertEqual(changed.ultracode, true)
        XCTAssertEqual(try now(before + [output("Set model to `Sonnet 5.6` for this session only")]).model, "claude-sonnet-5-6")
        XCTAssertEqual(try now(before + [output("Set model to `Opus 5.6 (default)`")]).model, "claude-opus-5-6")
        for words in ["Kept model as `Opus 5.6`", "Set model to `Harbour`", "Set effort later"] {
            let same = try now(before + [output(words)])
            XCTAssertEqual([same.model, same.effort], ["claude-haiku-5-5", "medium"], words)
            XCTAssertFalse(same.isModelChosen)
        }
        let both = try now(before + [output("Set effort level to ultracode (this session only): xhigh + dynamic workflow orchestration")])
        XCTAssertEqual(both.effort, "xhigh")
        XCTAssertEqual(both.ultracode, true)
        XCTAssertEqual(try now(before + [output("Ultracode off. Effort stays medium.")]).ultracode, false)
    }

    /// The effort, ultracode and an added folder hold for one process. What it was started with is
    /// the later word then.
    func testWhatWasChosenForAnEarlierProcessHoldsNoMore() throws {
        let folders = attachment(#"{"type":"environment","snapshot":{"additionalWorkingDirectories":["/x/field-notes"]}}"#, at: "00:00:01")
        let lines = [typed, folders, attachment(#"{"type":"ultra_effort_enter","reminderType":"full"}"#),
                     answer("claude-haiku-5-5", "low"), turnOver, output(#"Added \u001b[1m/x/gulls\u001b[22m as a working directory for this session"#, at: "00:00:02")]
        let same = try now(lines, since: "00:00:00")
        XCTAssertEqual(same.folders, ["/x/field-notes"])
        XCTAssertEqual(same.newFolders, ["/x/gulls"])
        XCTAssertEqual(same.ultracode, true)
        XCTAssertEqual(same.effort, "low")
        let later = try now(lines, since: "01:00:00")
        XCTAssertNil(later.folders)
        XCTAssertEqual(later.newFolders, [])
        XCTAssertNil(later.ultracode)
        XCTAssertNil(later.effort)
        XCTAssertEqual(later.earlierEffort, "low")
        XCTAssertEqual(later.model, "claude-haiku-5-5", "the model is the conversation's")
    }

    func testTheWorktreeIsTheOneTheSessionIsInNow() throws {
        func state(_ session: String) -> String { #"{"type":"worktree-state","worktreeSession":\#(session),"sessionId":"A"}"# }
        let entered = state(#"{"originalCwd":"/x/acme-shop","worktreePath":"/x/acme-shop/.claude/worktrees/blue+lamp","worktreeName":"blue+lamp"}"#)
        let worktree = try XCTUnwrap(now([entered, typed]).worktree)
        XCTAssertEqual(worktree.name, "blue/lamp", "as `--worktree` takes it")
        XCTAssertEqual(worktree.origin, "/x/acme-shop")
        XCTAssertNil(try now([entered, typed, state("null")]).worktree, "left with ExitWorktree")
        XCTAssertNil(try XCTUnwrap(now([state(#"{"originalCwd":"/x/acme-shop","worktreePath":"/x/trees/lamp"}"#)]).worktree).name,
                     "one the flag does not find")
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

    func testMonitorsAreNamedLikeCommands() throws {
        let path = try transcript([#"{"type":"assistant","message":{"role":"assistant","content":[{"type":"tool_use","id":"t","name":"Monitor","input":{"command":"tail -f tide.log","description":"the tide"}}]}}"#])
        XCTAssertEqual(TranscriptState.backgroundCommands(transcript: path, running: ["/bin/zsh -c eval 'tail -f tide.log'"]), ["tail -f tide.log"])
    }

    /// Two transcripts of three have no record of the mode. What stood in the flags at the start
    /// is no answer: a session taken out of bypass would have come back in it.
    func testWithoutARecordTheModeIsTheOneOfTheLastTypedPrompt() throws {
        func prompt(_ mode: String, _ kind: String) -> String {
            #"{"type":"user","permissionMode":"\#(mode)","origin":{"kind":"\#(kind)"},"message":{"role":"user","content":"Go on"}}"#
        }
        let path = try transcript([prompt("bypassPermissions", "human"), prompt("plan", "human"), prompt("default", "task-notification")])
        XCTAssertEqual(TranscriptState.read(path: path).now.permissionMode, "plan")
    }

    func testARequestWithoutAWordOnItsLoginSaysNothing() throws {
        func route(_ credential: String) -> String { #"{"type":"api-request-route","credential":"\#(credential)"}"# }
        XCTAssertEqual(TranscriptState.read(path: try transcript([route("login"), route("unrecorded")])).credential, "login")
        XCTAssertNil(TranscriptState.read(path: try transcript([route("unrecorded")])).credential)
        XCTAssertEqual(TranscriptState.read(path: try transcript([route("login"), route("api_key")])).credential, "api_key")
    }

    // MARK: - What the session is told

    /// The turn begins before the session's servers are there.
    private static let end = " MCP servers are still connecting as you read this: when one of their tools is missing, look for it again"
        + " with ToolSearch, for up to a minute, before you do without it. Then go on with the task you were on."

    func testThePromptNamesWhatWasStopped() {
        var work = OpenWork(agents: [.init(id: "a1", what: "Paint the hull", parent: nil), .init(id: "a2", what: "Mix the paint", parent: "a1")])
        work.hasWorkflows = true
        let text = ContinuePrompt(moved: true, work: work, stoppedCommands: ["npm run dev"],
                                  leftRunning: [.init(pid: 42, command: "python3 -m http.server")]).text
        XCTAssertEqual(text, "The session was moved to another account by Brow. Everything that was running was stopped."
            + " Agents that were stopped in the middle: \"Paint the hull\" (a1), \"Mix the paint\" (a2, started by"
            + " agent a1). Resume each of yours with SendMessage to its id, from where it stopped; do not start new ones. An agent does not"
            + " know that the agents it started were stopped: tell it in your message which of its own were, with their ids, and that it has"
            + " to resume them with SendMessage and wait for them. Relaunch a workflow that was running with resumeFromRunId. Background"
            + " commands and monitors that were stopped: `npm run dev`. Nothing starts them again by itself: start each of them again now, as"
            + " you had started it, unless what it was for is done. Processes you had started that run"
            + " still: `python3 -m http.server` (pid 42). Do not start them a second time." + Self.end)
    }

    func testThePromptNamesWhatTheSessionWaitedFor() {
        let text = ContinuePrompt(moved: true, work: OpenWork(hasWakeup: true, hasWait: true, goal: "every boat is painted")).text
        XCTAssertTrue(text.contains("call ScheduleWakeup again"))
        XCTAssertTrue(text.contains("call `limits` first, and `wait` again"))
        XCTAssertTrue(text.contains("The goal set for this session still stands: \"every boat is painted\"."))
    }

    /// Told of agents it never had, a session went looking for them among the user's others.
    func testThePromptSpeaksOfNothingThatWasNotThere() {
        XCTAssertEqual(ContinuePrompt(moved: false).text, "The session was restarted by Brow. Everything that was running was stopped." + Self.end)
    }

    /// It said that its job was gone, and made it a second time.
    func testThePromptSaysWhatIsStillThere() {
        var prompt = ContinuePrompt(moved: true)
        prompt.hasJobs = true
        prompt.filesFolder = "/x/projects/-harbor/B"
        XCTAssertTrue(prompt.text.contains(" Your scheduled jobs are still set: do not create them again."))
        XCTAssertTrue(prompt.text.contains(" The files kept beside this conversation are now under /x/projects/-harbor/B; paths under the old folder are refused."))
    }

    /// Whether to run it again is nobody's business but the user's.
    func testACommandOfTheUsersOwnIsOnlyReported() {
        var prompt = ContinuePrompt(moved: true, usersCommands: ["npm test"], isWorking: false)
        XCTAssertEqual(prompt.text, "The session was moved to another account by Brow. Everything that was running was stopped. A command the user"
            + " had started with \"!\" was stopped before it ended: `npm test`. Do not run it; tell the user in one line that it was stopped and"
            + " has to be started again.", "and there is nothing to go on with")
        prompt.isWorking = true
        XCTAssertTrue(prompt.text.hasSuffix("Then go on with the task you were on."))
    }

    func testWhatWasTypedAheadComesLastAndWhole() {
        let long = "Paint the mast\n" + String(repeating: "and the hull ", count: 100)
        let text = ContinuePrompt(moved: true, messages: [long, "[Image #2] like this"], images: [1: "/x/1.png", 2: "/x/2.png"]).text
        XCTAssertTrue(text.hasSuffix(" Then go on with the task you were on. The user had typed this and you have not seen it yet. Do it as well:\n\n"
            + long + "\n\n[Image #2] like this\n([Image #2] is the file /x/2.png)"))
        XCTAssertNil(TranscriptTail.promptLine(text), "still nobody's prompt")
    }

    func testManyOrLongCommandsStayShort() {
        let text = ContinuePrompt(moved: true, stoppedCommands: (1...20).map { "serve \($0)\n  " + String(repeating: "z", count: 400) }).text
        XCTAssertTrue(text.contains("`serve 9 zzz"))
        XCTAssertFalse(text.contains("serve 8 "))
        XCTAssertTrue(text.contains(" and 8 more."))
        XCTAssertLessThan(text.count, 3200)
    }

    /// A card shows what its user asked last. What moved the session is not it.
    func testWhatAMoveWritesIsNobodysPrompt() throws {
        for text in [ContinuePrompt(moved: true).text, ContinuePrompt(moved: false).text] { XCTAssertNil(TranscriptTail.promptLine(text)) }
        XCTAssertNil(TranscriptTail.promptLine("<command-name>/rename</command-name><command-args>Harbor</command-args>"))
        XCTAssertEqual(TranscriptTail.promptLine("The session was moved, why?"), "The session was moved, why?")
        func said(_ role: String, _ text: String, _ second: Int) -> String {
            #"{"type":"\#(role)","timestamp":"2026-10-15T00:00:0\#(second).000Z","message":{"role":"\#(role)","model":"m","content":"\#(text)"}}"#
        }
        let path = try transcript([said("user", "Paint the boat", 1),
                                   said("user", "<command-name>/rename</command-name><command-args>Harbor</command-args>", 5),
                                   #"{"type":"last-prompt","lastPrompt":"/rename Harbor"}"#])
        let preview = try XCTUnwrap(TranscriptTail.preview(path: path))
        XCTAssertEqual(preview.prompt, "Paint the boat")
        XCTAssertEqual(preview.at, parseISODate("2026-10-15T00:00:01.000Z"), "nor does it bring the session to the top")
    }
}
