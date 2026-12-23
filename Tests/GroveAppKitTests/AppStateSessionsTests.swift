// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import XCTest
import GroveCore
@testable import GroveAppKit

@MainActor
final class AppStateSessionsTests: XCTestCase {
    private var root: URL!
    private var configURL: URL!

    override func setUp() async throws {
        root = try FixtureLite.tempDir("appstate-sessions")
        configURL = root.appendingPathComponent("config.json")
    }

    private func makeState(_ runner: ScriptedRunner) -> AppState {
        let state = AppState(configStore: ConfigStore(url: configURL))
        state.fileExists = { _ in true }   // the folders and transcripts here are made up
        state.cmuxOverride = stubbedCmux(runner)
        state.folders.canonicalDir = root.appendingPathComponent("canonical").path
        return state
    }

    // MARK: - openSession

    func testOpenSessionGoSelectsCmuxWorkspace() async throws {
        let runner = ScriptedRunner(responses: ["ping": .ok("PONG")])
        let state = makeState(runner)
        state.config.accounts = [AccountConfig(name: "default", configDir: root.appendingPathComponent("x").path)]
        let row = ProjectSessionRow(sessionId: "s1", title: "T", cwd: "/ws/a", location: "a",
                                    accountName: "default", lastActivity: Date(),
                                    state: .working, cmuxWorkspaceId: "ws-9")
        state.allLiveProcessesOverride = [LiveProcess(pid: 7, sessionId: "s1", cwd: "/ws/a", status: "busy", accountName: "default")]
        await state.openSession(row)
        XCTAssertNil(state.actionError)
        XCTAssertEqual(runner.calls(startingWith: "select-workspace").first?.args,
                       ["select-workspace", "--workspace", "ws-9"])
        XCTAssertTrue(runner.calls(startingWith: "new-workspace").isEmpty)
    }

    func testOpenSessionClosedPresentsLaunchSheetThenResumes() async throws {
        let runner = ScriptedRunner(responses: ["ping": .ok("PONG")])
        let state = makeState(runner)
        state.config.accounts = [AccountConfig(name: "work", configDir: root.appendingPathComponent("grove-work").path)]
        let row = ProjectSessionRow(sessionId: "abc", title: "T", cwd: "/ws/a", location: "a",
                                    accountName: "work", lastActivity: Date(),
                                    state: .closed, cmuxWorkspaceId: nil)
        // A closed session now opens the launch sheet (no process spawned yet).
        await state.openSession(row)
        XCTAssertTrue(runner.calls(startingWith: "new-workspace").isEmpty)
        let req = try XCTUnwrap(state.launchRequest)
        XCTAssertEqual(req.sessionId, "abc")
        XCTAssertEqual(req.account, "work")
        XCTAssertEqual(req.target, .cmux)
        // Confirming the sheet performs the cmux launch with --resume.
        await state.confirmLaunch(req)
        XCTAssertNil(state.launchRequest)
        let newCalls = runner.calls(startingWith: "new-workspace")
        XCTAssertEqual(newCalls.count, 1)
        let args = newCalls[0].args
        let commandIndex = try XCTUnwrap(args.firstIndex(of: "--command"))
        XCTAssertTrue(args[commandIndex + 1].contains("--resume 'abc'"), args[commandIndex + 1])
    }

    // MARK: - The truth at the click

    /// A list can be a launch old (`workspaces-cache.json`), where every row reads closed. Each
    /// action asks what runs now, and never starts a second `claude` on one transcript.
    private func staleWorld() -> (state: AppState, runner: ScriptedRunner, ref: SessionRef) {
        let runner = ScriptedRunner(responses: [
            "ping": .ok("PONG"),
            "rpc": .ok(#"{"workspaces": [{"id": "ws-live", "title": "t", "current_directory": "/ws/a"}]}"#),
        ])
        let state = makeState(runner)
        state.config.accounts = [AccountConfig(name: "work", configDir: root.appendingPathComponent("work").path)]
        state.cmuxHookFile = root.appendingPathComponent("no-hooks.json").path
        let ref = SessionRef(sessionId: "s1", cwd: "/ws/a", accountName: "work", title: "T", isLive: false, lastActivity: Date())
        return (state, runner, ref)
    }

    private let running = LiveProcess(pid: 7, sessionId: "s1", cwd: "/ws/a", status: "busy", accountName: "work")

    private func wait(for condition: () -> Bool) async {
        for _ in 0..<200 where !condition() { try? await Task.sleep(nanoseconds: 10_000_000) }
    }

    func testResumeOnARowThatRunsByNowGoesToIt() async throws {
        let (state, runner, ref) = staleWorld()
        state.allLiveProcessesOverride = [running]
        SessionMenu.primary(ref, state: state)
        await wait { !runner.calls(startingWith: "select-workspace").isEmpty || state.actionError != nil }
        XCTAssertNil(state.actionError)
        XCTAssertEqual(runner.calls(startingWith: "select-workspace").first?.args, ["select-workspace", "--workspace", "ws-live"])
        XCTAssertTrue(runner.calls(startingWith: "new-workspace").isEmpty, "no second claude")
    }

    func testGoOnARowThatHasEndedAsksHowToResume() async throws {
        let (state, runner, ref) = staleWorld()
        state.allLiveProcessesOverride = []
        SessionMenu.primary(SessionRef(sessionId: ref.sessionId, cwd: ref.cwd, accountName: ref.accountName, title: ref.title,
                                       isLive: true, lastActivity: ref.lastActivity), state: state)
        await wait { state.launchRequest != nil }
        XCTAssertEqual(state.launchRequest?.sessionId, "s1")
        XCTAssertTrue(runner.calls(startingWith: "select-workspace").isEmpty)
        XCTAssertTrue(runner.calls(startingWith: "new-workspace").isEmpty)
    }

    func testTheLaunchFormGoesToASessionStartedWhileItWasOpen() async throws {
        let (state, runner, ref) = staleWorld()
        state.beginConfigure(session: ref.session)
        let request = try XCTUnwrap(state.launchRequest)
        state.allLiveProcessesOverride = [running]
        await state.confirmLaunch(request)
        XCTAssertEqual(runner.calls(startingWith: "select-workspace").count, 1)
        XCTAssertTrue(runner.calls(startingWith: "new-workspace").isEmpty)
    }

    /// "Resume as" another account, from a row that knows nothing of it running: under that
    /// account already, it is gone to; under a third, refused as before. The same from the
    /// launch form.
    func testResumeAsAnotherAccountNeverStartsASecondClaude() async throws {
        let (state, runner, ref) = staleWorld()
        let canonical = state.folders.canonicalDir
        state.config.accounts = [AccountConfig(name: "work", configDir: root.appendingPathComponent("work").path),
                                 AccountConfig(name: "main", configDir: canonical),
                                 AccountConfig(name: "third", configDir: root.appendingPathComponent("third").path)]
        let main = state.config.accounts[1]
        func runs(as name: String) -> [LiveProcess] {
            [LiveProcess(pid: 7, sessionId: "s1", cwd: "/ws/a", status: "busy", accountName: name)]
        }
        state.beginConfigure(session: ref.session)
        var request = try XCTUnwrap(state.launchRequest)
        request.account = "main"

        state.allLiveProcessesOverride = runs(as: "main")
        await state.resumeSession(ref.session, as: main)
        XCTAssertEqual(runner.calls(startingWith: "select-workspace").count, 1)
        await state.confirmLaunch(request)
        XCTAssertEqual(runner.calls(startingWith: "select-workspace").count, 2)
        XCTAssertNil(state.actionError)

        state.allLiveProcessesOverride = runs(as: "third")
        await state.resumeSession(ref.session, as: main)
        XCTAssertTrue(try XCTUnwrap(state.actionError).contains("live under"))
        state.actionError = nil
        await state.confirmLaunch(request)
        XCTAssertTrue(try XCTUnwrap(state.actionError).contains("live under"))
        XCTAssertEqual(runner.calls(startingWith: "select-workspace").count, 2, "and nothing else came to the front")
        XCTAssertTrue(runner.calls(startingWith: "new-workspace").isEmpty)
    }

    /// The cmux button on a card that knows of no cmux workspace, as every card after a launch:
    /// cmux is asked at the click, and a second one opened only where there is none.
    func testTheCmuxButtonAsksCmuxAtTheClick() async throws {
        let (state, runner, _) = staleWorld()
        await state.goToCmux(in: "/ws/a", title: "a", known: [])
        XCTAssertEqual(runner.calls(startingWith: "select-workspace").map(\.args), [["select-workspace", "--workspace", "ws-live"]])
        XCTAssertTrue(runner.calls(startingWith: "new-workspace").isEmpty)

        // The card shows one that has gone since.
        await state.goToCmux(in: "/ws/b", title: "b", known: [CmuxWorkspace(id: "ws-old", title: "", currentDirectory: "/ws/b")])
        XCTAssertEqual(runner.calls(startingWith: "select-workspace").count, 1)
        XCTAssertEqual(runner.calls(startingWith: "new-workspace").first?.args.contains("/ws/b"), true)

        state.fileExists = { _ in false }
        await state.goToCmux(in: "/ws/c", title: "c", known: [])
        XCTAssertNotNil(state.actionError)
        XCTAssertEqual(runner.calls(startingWith: "new-workspace").count, 1)
    }

    func testAWorkspacesResumeGoesToASessionThatRunsByNow() async throws {
        let (state, runner, ref) = staleWorld()
        state.allLiveProcessesOverride = [running]
        await state.goToSession(ref.session, fallbackCwd: "/ws/a", fallbackTitle: "a", account: state.config.accounts[0])
        XCTAssertEqual(runner.calls(startingWith: "select-workspace").count, 1)
        XCTAssertTrue(runner.calls(startingWith: "new-workspace").isEmpty)
    }

    /// The real read, not the tests' list: a record written since the rows were made.
    func testARecordWrittenSinceIsSeen() async throws {
        let (state, runner, ref) = staleWorld()
        let sessions = root.appendingPathComponent("work/sessions")
        try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        try Data(#"{"pid": 4242, "sessionId": "s1", "cwd": "/ws/a", "status": "busy", "kind": "interactive", "entrypoint": "cli"}"#.utf8)
            .write(to: sessions.appendingPathComponent("4242.json"))
        state.liveProcessValidatorOverride = { _ in true }
        await state.resumeSession(ref.session, as: state.config.accounts[0])
        XCTAssertEqual(runner.calls(startingWith: "select-workspace").count, 1)
        XCTAssertTrue(runner.calls(startingWith: "new-workspace").isEmpty)
        XCTAssertEqual(state.liveSessions.map(\.sessionId), ["s1"], "and the list is brought up to it")
    }

    /// A folder or a transcript that is gone by now: said, and nothing launched in its place.
    func testNothingStartsInAFolderOrFromATranscriptThatIsGone() async throws {
        let (state, runner, ref) = staleWorld()
        state.allLiveProcessesOverride = []
        let account = state.config.accounts[0]
        let folder = root.appendingPathComponent("ws-a")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        state.fileExists = { FileManager.default.fileExists(atPath: $0) }

        await state.resumeSession(ref.session, as: account)
        XCTAssertTrue(try XCTUnwrap(state.actionError).contains("/ws/a is not there"), "\(state.actionError ?? "")")
        state.actionError = nil
        await state.launchClaude(cwd: "/ws/a", title: "a", account: account, resume: nil)
        XCTAssertNotNil(state.actionError)
        state.actionError = nil
        await state.openCmuxShell(cwd: "/ws/a", title: "a")
        XCTAssertNotNil(state.actionError)

        let here = ClaudeSession(id: "s1", cwd: folder.path, title: nil, lastActivity: Date(), accountName: "work", gitBranch: nil)
        await state.resumeSession(here, as: account)
        XCTAssertEqual(state.actionError, AppState.transcriptIsGone)
        XCTAssertTrue(runner.calls(startingWith: "new-workspace").isEmpty)

        // It is there after all, in the folder of the worktree the session started in.
        state.actionError = nil
        let elsewhere = root.appendingPathComponent("work/projects/-started-here")
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        try Data((#"{"type":"user","cwd":"/started/here","sessionId":"s1","message":{"role":"user","content":"hi"}}"# + "\n").utf8)
            .write(to: elsewhere.appendingPathComponent("s1.jsonl"))
        await state.resumeSession(here, as: account)
        XCTAssertNil(state.actionError)
        XCTAssertEqual(runner.calls(startingWith: "new-workspace").count, 1)
    }

    // MARK: - beginNew (New Claude opens the launch sheet)

    func testBeginNewPresentsSheetSeededFromProjectDefaults() async throws {
        let runner = ScriptedRunner(responses: ["ping": .ok("PONG")])
        let state = makeState(runner)
        state.config.accounts = [AccountConfig(name: "work", configDir: root.appendingPathComponent("grove-work").path)]
        state.config.projects = [ProjectConfig(name: "demo", path: "/ws",
                                               defaultModel: "opus", defaultEffort: "high")]
        let account = state.config.accounts[0]

        state.beginNew(cwd: "/ws/feature-a", title: "feature-a", account: account)

        // No process is spawned — only the sheet is presented.
        XCTAssertTrue(runner.calls(startingWith: "new-workspace").isEmpty)
        let req = try XCTUnwrap(state.launchRequest)
        XCTAssertNil(req.sessionId)                 // fresh session, not a resume
        XCTAssertEqual(req.cwd, "/ws/feature-a")
        XCTAssertEqual(req.title, "feature-a")
        XCTAssertEqual(req.account, "work")
        XCTAssertEqual(req.model, "opus")           // seeded from the owning project
        XCTAssertEqual(req.effort, "high")
        XCTAssertEqual(req.target, .cmux)
    }

    // MARK: - Per-session config (gear) + skip-permissions override

    /// The gear seeds the sheet to RESUME the session, carrying the project's
    /// skip-permissions default and recording the session's origin account.
    func testBeginConfigureSeedsResumeWithProjectSkipPermissions() async throws {
        let runner = ScriptedRunner(responses: ["ping": .ok("PONG")])
        let state = makeState(runner)
        state.config.accounts = [AccountConfig(name: "work", configDir: root.appendingPathComponent("grove-work").path)]
        var project = ProjectConfig(name: "demo", path: "/ws")
        project.dangerouslySkipPermissions = true
        state.config.projects = [project]

        let session = ClaudeSession(id: "s9", cwd: "/ws/feat", title: "Feat",
                                    lastActivity: Date(), accountName: "work", gitBranch: nil)
        state.beginConfigure(session: session)

        let req = try XCTUnwrap(state.launchRequest)
        XCTAssertEqual(req.sessionId, "s9")              // resume, not new
        XCTAssertEqual(req.account, "work")
        XCTAssertEqual(req.originAccount, "work")        // origin recorded for cross-account
        XCTAssertTrue(req.skipPermissions)               // seeded from project default
        XCTAssertTrue(runner.calls(startingWith: "new-workspace").isEmpty)  // nothing spawned yet
    }

    /// The per-launch toggle WINS over the project default in BOTH directions:
    /// ON when the project is off, and OFF when the project is on.
    func testConfirmLaunchHonorsPerLaunchSkipPermissionsOverride() async throws {
        let runner = ScriptedRunner(responses: ["ping": .ok("PONG")])
        let state = makeState(runner)
        state.config.accounts = [AccountConfig(name: "default", configDir: root.appendingPathComponent("x").path)]
        // Project default OFF, but the sheet turns it ON for this one launch.
        state.config.projects = [ProjectConfig(name: "p", path: "/ws")]
        var on = LaunchRequest(sessionId: nil, cwd: "/ws/a", title: "a", account: "default")
        on.skipPermissions = true
        await state.confirmLaunch(on)
        let onCmd = try cmuxCommand(runner)
        XCTAssertTrue(onCmd.contains("--dangerously-skip-permissions"), onCmd)

        // Project default ON, but the sheet turns it OFF — override must win.
        let runner2 = ScriptedRunner(responses: ["ping": .ok("PONG")])
        let state2 = makeState(runner2)
        state2.config.accounts = [AccountConfig(name: "default", configDir: root.appendingPathComponent("x").path)]
        var proj = ProjectConfig(name: "p", path: "/ws")
        proj.dangerouslySkipPermissions = true
        state2.config.projects = [proj]
        var off = LaunchRequest(sessionId: nil, cwd: "/ws/a", title: "a", account: "default")
        off.skipPermissions = false
        await state2.confirmLaunch(off)
        let offCmd = try cmuxCommand(runner2)
        XCTAssertFalse(offCmd.contains("--dangerously-skip-permissions"), offCmd)
    }

    /// Extracts the cmux `--command` string from the first new-workspace call.
    private func cmuxCommand(_ runner: ScriptedRunner) throws -> String {
        let call = try XCTUnwrap(runner.calls(startingWith: "new-workspace").first)
        let i = try XCTUnwrap(call.args.firstIndex(of: "--command"))
        return call.args[i + 1]
    }

    // MARK: - refreshSessionIndex

    func testRefreshSessionIndexPopulatesRecentSessionsPerProject() async throws {
        let configDir = try FixtureLite.tempDir("session-index-claude")
        let projectRoot = "/Users/x/Projects/demo"
        let cwd = projectRoot + "/ws-a"
        let dir = configDir.appendingPathComponent("projects")
            .appendingPathComponent(ClaudeService.mangle(cwd))
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let lines = [
            #"{"type":"user","cwd":"\#(cwd)","sessionId":"sess-1","gitBranch":"main"}"#,
            #"{"type":"ai-title","aiTitle":"Demo work"}"#,
        ]
        try lines.joined(separator: "\n")
            .write(to: dir.appendingPathComponent("sess-1.jsonl"), atomically: true, encoding: .utf8)

        let state = makeState(ScriptedRunner(responses: ["ping": .ok("PONG")]))
        state.config.accounts = [AccountConfig(name: "default", configDir: configDir.path)]
        let project = ProjectConfig(name: "demo", path: projectRoot)
        state.config.projects = [project]
        // Empty cmux hook map (point at a nonexistent file, not the real one).
        state.cmuxHookFile = configDir.appendingPathComponent("no-hook.json").path

        await state.refreshSessionIndex()

        let rows = try XCTUnwrap(state.recentSessionsByProject[project.id])
        XCTAssertEqual(rows.map(\.sessionId), ["sess-1"])
        XCTAssertEqual(rows.first?.title, "Demo work")
        XCTAssertEqual(rows.first?.state, .closed)     // no live process in the fixture
        XCTAssertNil(rows.first?.cmuxWorkspaceId)
    }
}
