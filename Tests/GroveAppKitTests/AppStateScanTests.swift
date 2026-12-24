// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import XCTest
import GroveCore
@testable import GroveAppKit

@MainActor
final class AppStateScanTests: XCTestCase {
    // Layout built in setUp:
    //   <root>/project/alpha             main checkout on `main`
    //   <root>/workspaces/feat-x/alpha   worktree on feat/x, one commit ahead of main
    //   <root>/claude-home               account configDir that simply does not exist
    //                                    -> zero sessions, zero live processes
    private var root: URL!
    private var configURL: URL!
    private var project: ProjectConfig!

    override func setUp() async throws {
        root = try FixtureLite.tempDir("appstate-scan")
        let projectDir = root.appendingPathComponent("project", isDirectory: true)
        let workspacesRoot = root.appendingPathComponent("workspaces", isDirectory: true)
        try FileManager.default.createDirectory(at: projectDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: workspacesRoot, withIntermediateDirectories: true)

        let repo = try FixtureLite.makeRepo(in: projectDir, name: "alpha")
        let worktree = workspacesRoot.appendingPathComponent("feat-x/alpha", isDirectory: true)
        try FixtureLite.addWorktree(repo: repo, branch: "feat/x", from: "main", at: worktree)
        try FixtureLite.commit(repo: worktree, file: "x.txt", content: "x\n", message: "feature work")

        project = ProjectConfig(name: "project", path: projectDir.path,
                                workspacesRoot: workspacesRoot.path)
        configURL = root.appendingPathComponent("config.json")
        try ConfigStore(url: configURL).save(GroveConfig(
            version: 1, workspacesRootTemplate: "~/Workspaces/{project}",
            projects: [project],
            accounts: [AccountConfig(name: "test",
                                     configDir: root.appendingPathComponent("claude-home").path)]))
    }

    private func makeState() -> AppState {
        let state = AppState(configStore: ConfigStore(url: configURL))
        state.cmuxOverride = stubbedCmux()   // unit tests must never invoke real cmux
        return state
    }

    func testRefreshScansSelectedProjectIntoSnapshots() async throws {
        let state = makeState()
        XCTAssertNil(state.selectedSnapshot)

        await state.refresh()

        XCTAssertFalse(state.isScanning)
        let snapshot = try XCTUnwrap(state.selectedSnapshot)
        XCTAssertEqual(snapshot.repos.map { $0.dirName }, ["alpha"])
        XCTAssertEqual(snapshot.workspaces.map { $0.name }, ["feat-x"])
        XCTAssertTrue(snapshot.loose.isEmpty)
        XCTAssertTrue(snapshot.errors.isEmpty)

        let ws = try XCTUnwrap(snapshot.workspaces.first)
        XCTAssertNil(ws.parentName)
        XCTAssertEqual(ws.repos.count, 1)
        XCTAssertEqual(ws.repos.first?.entry.branch, "feat/x")
        XCTAssertEqual(ws.repos.first?.meta?.baseBranch, "main")
        XCTAssertEqual(ws.repos.first?.meta?.ahead, 1)
        XCTAssertEqual(ws.repos.first?.meta?.behind, 0)
        XCTAssertTrue(ws.sessions.isEmpty)
        XCTAssertTrue(ws.liveProcesses.isEmpty)
    }

    func testRefreshScansAllConfiguredProjectsEvenWithoutSelection() async {
        let state = makeState()
        state.selectedProjectID = nil
        await state.refresh()
        // Every configured project now gets a snapshot (so its card shows the
        // "N repos · M ws" count), not only the selected one.
        XCTAssertFalse(state.config.projects.isEmpty)
        XCTAssertEqual(state.snapshots.count, state.config.projects.count)
        XCTAssertFalse(state.isScanning)
    }

    func testRefreshedSnapshotFeedsTreeModel() async throws {
        let state = makeState()
        await state.refresh()
        let snapshot = try XCTUnwrap(state.selectedSnapshot)
        let rows = buildWorkspaceTree(snapshot, now: Date())
        XCTAssertEqual(rows.map { $0.name }, ["feat-x"])
        XCTAssertEqual(rows.first?.depth, 0)
        XCTAssertEqual(rows.first?.badges.ageBucket, .fresh)
    }

    // MARK: - One scan at a time, and what it leaves on screen

    /// Git as it is, its calls counted; held at the door while `holding`, refused with `refusing`.
    private final class CountingGit: CommandRunning, @unchecked Sendable {
        private let lock = NSLock()
        private var recorded: [[String]] = []
        private var held = false
        private let base = GitRunner()
        var calls: [[String]] { lock.withLock { recorded } }
        var holding: Bool {
            get { lock.withLock { held } }
            set { lock.withLock { held = newValue } }
        }
        func reset() { lock.withLock { recorded = [] } }

        func run(_ executable: String, _ args: [String], cwd: String?, env: [String: String]?,
                 timeout: TimeInterval) async throws -> ProcessResult {
            lock.withLock { recorded.append(args) }
            while holding {
                try Task.checkCancellation()
                try await Task.sleep(nanoseconds: 5_000_000)
            }
            return try await base.run(executable, args, cwd: cwd, env: env, timeout: timeout)
        }
    }

    private func eventually(_ timeout: TimeInterval = 30, _ condition: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        return condition()
    }

    private var worktree: URL { root.appendingPathComponent("workspaces/feat-x/alpha") }

    /// The refresh loop, ⌘R and opening the project used to run a scan each.
    func testSeveralRequestsAreOneScan() async throws {
        let state = makeState(), git = CountingGit()
        state.git = GitService(runner: git)
        await state.refresh()
        let once = git.calls.count
        XCTAssertGreaterThan(once, 0)
        git.reset()
        git.holding = true
        async let first: Void = state.refresh()
        async let second: Void = state.refresh()
        state.open(.project(project.id))
        let started = await eventually { !git.calls.isEmpty }
        XCTAssertTrue(started)
        XCTAssertTrue(state.isScanning)
        git.holding = false
        _ = await (first, second)
        await state.refreshTask?.value
        XCTAssertEqual(git.calls.count, once, "\(git.calls)")
        XCTAssertFalse(state.isScanning)
    }

    /// The branches show before the files of any checkout have been looked at.
    func testTheListShowsBeforeTheChangedFilesAreCounted() async throws {
        try "changed".write(to: worktree.appendingPathComponent("x.txt"), atomically: true, encoding: .utf8)
        let state = makeState()
        final class SlowStatus: CommandRunning, @unchecked Sendable {
            let base = GitRunner()
            let lock = NSLock()
            private var isOpen = false
            func open() { lock.withLock { isOpen = true } }
            func run(_ executable: String, _ args: [String], cwd: String?, env: [String: String]?,
                     timeout: TimeInterval) async throws -> ProcessResult {
                while args.contains("status"), !lock.withLock({ isOpen }) { try await Task.sleep(nanoseconds: 5_000_000) }
                return try await base.run(executable, args, cwd: cwd, env: env, timeout: timeout)
            }
        }
        let git = SlowStatus()
        state.git = GitService(runner: git)
        let scan = state.scan(project.id)
        let listed = await eventually { state.selectedSnapshot != nil }
        XCTAssertTrue(listed)
        let meta = try XCTUnwrap(state.selectedSnapshot?.workspaces.first?.repos.first?.meta)
        XCTAssertEqual(meta.ahead, 1)
        XCTAssertNil(meta.dirtyCount, "not known yet, and not shown as clean")
        XCTAssertNil(badges(for: try XCTUnwrap(state.selectedSnapshot?.workspaces.first), now: Date()).dirtyTotal)
        git.open()
        await scan.value
        XCTAssertEqual(state.selectedSnapshot?.workspaces.first?.repos.first?.meta?.dirtyCount, 1)
    }

    /// A scan cut short used to be shown as a project with nothing in it.
    func testACancelledScanLeavesWhatWasShown() async throws {
        let state = makeState(), git = CountingGit()
        state.git = GitService(runner: git)
        await state.refresh()
        let shown = try XCTUnwrap(state.selectedSnapshot)
        git.reset()
        git.holding = true
        let scan = state.scan(project.id)
        let started = await eventually { !git.calls.isEmpty }
        XCTAssertTrue(started)
        state.scans.cancelAll()
        git.holding = false
        await scan.value
        XCTAssertEqual(state.selectedSnapshot, shown)
        XCTAssertFalse(state.isScanning)
    }

    /// A scan with the panel closed does not ask cmux; what was known of it stays.
    func testAScanNobodyLooksAtKeepsTheCmuxWorkspaces() async throws {
        let state = makeState()
        let runner = ScriptedRunner(responses: ["rpc": .ok(
            #"{"workspaces": [{"id": "ws-1", "title": "t", "current_directory": "\#(worktree.path)"}]}"#)])
        state.cmuxOverride = stubbedCmux(runner)
        await state.scanProject(project.id)
        XCTAssertEqual(runner.calls, [], "a launch does not ask")
        XCTAssertEqual(state.selectedSnapshot?.cmuxWorkspaces, [])
        state.isPanelOpen = true
        await state.scanProject(project.id)
        state.isPanelOpen = false
        XCTAssertEqual(state.selectedSnapshot?.workspaces.first?.cmuxWorkspaces.map(\.id), ["ws-1"])
        await state.scanProject(project.id)
        XCTAssertEqual(state.selectedSnapshot?.workspaces.first?.cmuxWorkspaces.map(\.id), ["ws-1"])
        XCTAssertEqual(runner.calls.count, 1)
    }

    /// Other rules given while the first scan runs: its answer is to a question no longer
    /// asked, and is not shown.
    func testRulesChangedDuringAScanAreTheOnesShown() async throws {
        let state = makeState(), git = CountingGit()
        state.git = GitService(runner: git)
        git.holding = true
        let first = state.scan(project.id)
        let started = await eventually { !git.calls.isEmpty }
        XCTAssertTrue(started)
        var changed = project!
        changed.excludedRepos = ["alpha"]
        state.updateProject(changed)
        git.holding = false
        await first.value
        XCTAssertNil(state.selectedSnapshot, "nothing by the old rules")
        let shown = await eventually { state.selectedSnapshot != nil }
        XCTAssertTrue(shown)
        XCTAssertEqual(state.selectedSnapshot?.repos.map(\.dirName), [])
    }

    /// An open fold fills from the top, a few worktrees at a time, and after a commit in one
    /// of them counts that one's files again and no other's.
    func testAnOpenFoldFillsAsItGoesAndFollowsCommits() async throws {
        let count = AppState.nestedCountsAtOnce + 4
        let repo = root.appendingPathComponent("project/alpha")
        func nested(_ i: Int) -> URL { root.appendingPathComponent(String(format: "workspaces/feat-x/wt/n%02d", i)) }
        for i in 0..<count { try FixtureLite.addWorktree(repo: repo, branch: "n/\(i)", from: "main", at: nested(i)) }
        try "new".write(to: nested(0).appendingPathComponent("new.txt"), atomically: true, encoding: .utf8)
        let state = makeState(), git = CountingGit()
        state.git = GitService(runner: git)
        await state.scanProject(project.id)
        func worktrees() -> [WorkspaceRepoState] { state.selectedSnapshot?.workspaces.first?.nestedWorktrees ?? [] }
        XCTAssertEqual(worktrees().count, count)
        func statuses() -> Int { git.calls.filter { $0.contains("status") }.count }

        git.reset()
        var shown: [[String: AppState.NestedNumbers]] = []
        await state.readNumbers(of: worktrees(), known: [:]) { shown.append($0) }
        XCTAssertEqual(shown.map { $0.values.filter { $0.meta.dirtyCount != nil }.count },
                       [0, AppState.nestedCountsAtOnce, count])
        XCTAssertEqual(shown[1][worktrees()[0].entry.path]?.meta.dirtyCount, 1, "from the top")
        XCTAssertEqual(statuses(), count)

        try FixtureLite.commit(repo: nested(3), file: "x.txt", content: "x", message: "work")
        await state.scanProject(project.id)
        git.reset()
        let known = try XCTUnwrap(shown.last)
        shown = []
        await state.readNumbers(of: worktrees(), known: known) { shown.append($0) }
        XCTAssertEqual(statuses(), 1, "\(git.calls)")
        XCTAssertEqual(shown.last?[worktrees()[3].entry.path]?.meta.ahead, 1)
        XCTAssertEqual(shown.first?.values.filter { $0.meta.dirtyCount == nil }.count, 0, "no mark goes away meanwhile")
    }

    /// The panel's 15 s look asks git for nothing on the list, and only for changed files on
    /// a project's page.
    func testTheTickDoesNotScanAgain() async throws {
        let state = makeState(), git = CountingGit()
        state.git = GitService(runner: git)
        await state.refreshTick()
        XCTAssertNotNil(state.selectedSnapshot, "the first look is a full one")
        git.reset()
        await state.refreshTick()
        XCTAssertEqual(git.calls, [])

        try "changed".write(to: worktree.appendingPathComponent("x.txt"), atomically: true, encoding: .utf8)
        state.route = .project(project.id)
        await state.refreshTick()
        XCTAssertEqual(git.calls.count, 1, "one status for the one checkout: \(git.calls)")
        XCTAssertEqual(state.selectedSnapshot?.workspaces.first?.repos.first?.meta?.dirtyCount, 1)

        git.reset()
        await state.refreshTick(now: Date().addingTimeInterval(AppState.fullScanInterval))
        XCTAssertTrue(git.calls.contains { $0.contains("worktree") }, "the safety net, every few minutes")
    }

    /// A project whose folder is not there: said, never scanned, and back when it is back.
    func testAMissingFolderCostsNoScanAndCanBeRemoved() async throws {
        var gone = ProjectConfig(name: "gone", path: root.appendingPathComponent("not-here").path)
        gone.workspacesRoot = root.appendingPathComponent("gone-ws").path
        try ConfigStore(url: configURL).save(GroveConfig(version: 1, workspacesRootTemplate: "~/Workspaces/{project}",
                                                         projects: [gone], accounts: []))
        let state = makeState(), git = CountingGit()
        state.git = GitService(runner: git)
        await state.refresh()
        XCTAssertEqual(state.missingProjects, [gone.id])
        XCTAssertNil(state.snapshots[gone.id])
        XCTAssertEqual(git.calls, [])

        // Its disk is back by the time Remove is clicked: it stays.
        try FileManager.default.createDirectory(atPath: gone.path, withIntermediateDirectories: true)
        await state.removeMissingProject(id: gone.id)
        XCTAssertEqual(state.config.projects.map(\.id), [gone.id])
        XCTAssertEqual(state.missingProjects, [])
        XCTAssertNotNil(state.snapshots[gone.id])

        try FileManager.default.removeItem(atPath: gone.path)
        await state.refresh()
        XCTAssertEqual(state.missingProjects, [gone.id])
        // A file by its name is no folder either.
        try Data().write(to: URL(fileURLWithPath: gone.path))
        await state.removeMissingProject(id: gone.id)
        XCTAssertEqual(state.config.projects, [])
        XCTAssertEqual(ConfigStore(url: configURL).load().config.projects, [])
    }

    // MARK: - Git's own events

    /// A commit made elsewhere shows by itself while the panel is open, and one made while it
    /// was closed when it opens again — with no look at the clock in either.
    func testACommitShowsWithoutARescanOnTheClock() async throws {
        let state = makeState()
        await state.refresh()
        func ahead() -> Int? { state.selectedSnapshot?.workspaces.first?.repos.first?.meta?.ahead }
        XCTAssertEqual(ahead(), 1)

        state.isPanelOpen = true
        try FixtureLite.commit(repo: worktree, file: "y.txt", content: "y\n", message: "while open")
        let whileOpen = await eventually { ahead() == 2 }
        XCTAssertTrue(whileOpen, "\(String(describing: ahead()))")

        state.isPanelOpen = false
        try await Task.sleep(nanoseconds: 300_000_000)
        try FixtureLite.commit(repo: worktree, file: "z.txt", content: "z\n", message: "while closed")
        try await Task.sleep(nanoseconds: 1_200_000_000)      // nothing is to happen
        XCTAssertEqual(ahead(), 2, "a closed panel listens to nothing")
        state.isPanelOpen = true
        defer { state.isPanelOpen = false }
        let afterwards = await eventually { ahead() == 3 }
        XCTAssertTrue(afterwards, "\(String(describing: ahead()))")
    }

    func testOnlyWhatAScanReadsAsksForOne() {
        for path in ["HEAD", "packed-refs", "refs/heads/feat/x", "refs/remotes/origin/main", "worktrees",
                     "worktrees/feat-x", "worktrees/feat-x/HEAD", "worktrees/feat-x/gitdir"] {
            XCTAssertTrue(RepoWatch.matters(Substring(path)), path)
        }
        for path in ["", "index", "logs/HEAD", "objects/ab/cdef", "refs/heads/feat/x.lock", "HEAD.lock", "COMMIT_EDITMSG",
                     "worktrees/feat-x/index", "worktrees/feat-x/logs/HEAD", "worktrees/feat-x/index.lock"] {
            XCTAssertFalse(RepoWatch.matters(Substring(path)), path)
        }
    }

    // MARK: - The launch

    /// The engine reads the sessions and the projects as it starts, not when the panel first
    /// opens.
    func testTheEngineReadsEverythingAtLaunch() async throws {
        let state = makeState()
        let engine = WorkspacesEngine(state: state)
        engine.startEngine()
        await engine.launchWork?.value
        XCTAssertNotNil(state.selectedSnapshot)
        XCTAssertTrue(state.hasIndex)
        XCTAssertNotNil(state.lastRefreshAt)
        XCTAssertFalse(state.isPanelOpen)
        engine.stopEngine()
        XCTAssertTrue(FileManager.default.fileExists(atPath: state.folders.cacheFile.path), "left for the next launch")
    }
}
