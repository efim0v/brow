// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import XCTest
import GroveCore
@testable import GroveAppKit

/// `workspaces-cache.json`: the list and the projects as they were, on the first frame of
/// the next launch — and nothing in it that could be acted on or that Settings keeps off
/// the screen.
@MainActor
final class WorkspacesCacheTests: XCTestCase {
    private var root: URL!
    private var configURL: URL!
    private var project: ProjectConfig!
    private var file: URL { root.appendingPathComponent("workspaces-cache.json") }

    override func setUpWithError() throws {
        root = try FixtureLite.tempDir("workspaces-cache")
        configURL = root.appendingPathComponent("config.json")
        project = ProjectConfig(name: "acme-shop", path: root.appendingPathComponent("acme-shop").path,
                                workspacesRoot: root.appendingPathComponent("ws").path)
        try save([project])
    }

    private func save(_ projects: [ProjectConfig]) throws {
        try ConfigStore(url: configURL).save(GroveConfig(version: 1, workspacesRootTemplate: "~/Workspaces/{project}",
                                                         projects: projects, accounts: []))
    }

    private func makeState() -> AppState {
        let state = AppState(configStore: ConfigStore(url: configURL))
        state.cmuxOverride = stubbedCmux()
        return state
    }

    private var preview: SessionPreview {
        SessionPreview(prompt: "the secret prompt", reply: "the secret reply", tool: "Bash", title: "Webhook suite",
                       turn: .tool, at: Date(timeIntervalSince1970: 1_800_000_000), pendingInput: "the secret command",
                       question: "the secret question", sender: .peer("agent-1"), gitBranch: "feat/x", model: "claude-opus-4-8",
                       owner: SessionLogin(accountUuid: "made-up-login", organizationUuid: nil))
    }

    private func row(_ id: String, title: String, preview: SessionPreview?) -> ProjectSessionRow {
        ProjectSessionRow(sessionId: id, title: title, cwd: project.path, location: "main", accountName: "work",
                          lastActivity: Date(timeIntervalSince1970: 1_800_000_100), state: .working,
                          cmuxWorkspaceId: "ws-9", preview: preview, gitBranch: "feat/x", transcriptPath: "/t/\(id).jsonl")
    }

    private func snapshot() -> ProjectSnapshot {
        let repo = RepoInfo(path: project.path + "/app", dirName: "app")
        let meta = WorktreeMeta(baseBranch: "main", forkPoint: nil, forkDate: nil, ahead: 3, behind: 1, dirtyCount: 2,
                                lastCommitDate: Date(timeIntervalSince1970: 1_800_000_000), lastCommitSubject: "work")
        func state(_ path: String, meta: WorktreeMeta?) -> WorkspaceRepoState {
            WorkspaceRepoState(repo: repo, entry: WorktreeEntry(path: path, branch: "feat/x", head: "abc", isMain: false),
                               meta: meta, scanError: nil)
        }
        let session = ClaudeSession(id: "s-1", cwd: "/ws/x", title: "Webhook suite", lastActivity: Date(timeIntervalSince1970: 1),
                                    accountName: "work", gitBranch: nil, preview: preview)
        let live = LiveProcess(pid: 4242, sessionId: "s-1", cwd: "/ws/x", status: "busy", accountName: "work")
        let cmux = CmuxWorkspace(id: "ws-9", title: "the cmux title", currentDirectory: "/ws/x")
        return ProjectSnapshot(project: project, repos: [repo], workspaces: [
            FeatureWorkspace(name: "x", umbrellaPath: "/ws/x", repos: [state("/ws/x/app", meta: meta)],
                             nestedWorktrees: [state("/ws/x/wt/a", meta: nil)], parentName: nil, sessions: [session],
                             liveProcesses: [live], cmuxWorkspaces: [cmux]),
        ], loose: [LooseWorktree(repo: repo, entry: state("/other", meta: nil).entry, meta: meta, sessions: [session],
                                 liveProcesses: [live], cmuxWorkspaces: [cmux])], errors: ["cmux: not there"])
    }

    private func fill(_ state: AppState) {
        state.recentSessionsByProject = [project.id: [row("s-1", title: "Webhook suite", preview: preview),
                                                      row("s-untitled", title: "the secret prompt", preview: nil)]]
        state.sessionCountByProject = [project.id: 17]
        state.snapshots = [project.id: snapshot()]
    }

    private func text() throws -> String { try String(contentsOf: file, encoding: .utf8) }

    func testTheNextLaunchStartsWithTheList() throws {
        let before = makeState()
        fill(before)
        before.flushCache()

        let state = makeState()
        let rows = try XCTUnwrap(state.recentSessionsByProject[project.id])
        XCTAssertEqual(rows.map(\.sessionId), ["s-1", "s-untitled"])
        XCTAssertEqual(rows[0].preview?.prompt, "the secret prompt")
        XCTAssertEqual(rows[0].preview?.sender, .peer("agent-1"))
        XCTAssertEqual(state.sessionCountByProject[project.id], 17)
        let restored = try XCTUnwrap(state.snapshots[project.id])
        XCTAssertEqual(restored.workspaces[0].repos, snapshot().workspaces[0].repos)
        XCTAssertEqual(restored.workspaces[0].nestedWorktrees.map(\.entry.path), ["/ws/x/wt/a"])
        XCTAssertEqual(restored.loose[0].meta?.ahead, 3)
        XCTAssertFalse(state.hasIndex)
        XCTAssertNil(state.lastRefreshAt, "a picture from the disk is not a refresh")
    }

    /// The list from the last launch had found a prompt far from its transcript's end. The first
    /// reading of this one has not yet, and must not put an older prompt in its place; a
    /// conversation that went on since shows what is known of it.
    func testThePromptFoundBeforeStaysUntilItIsFoundAgain() throws {
        let at = Date(timeIntervalSince1970: 1_800_000_000)
        func preview(_ prompt: String, at: Date, peer: String? = nil, isSettled: Bool) -> SessionPreview {
            SessionPreview(prompt: prompt, reply: "Done.", tool: nil, title: nil, turn: .answered, at: at,
                           peer: peer, isSettled: isSettled)
        }
        let found = preview("Newest", at: at, peer: "atlas", isSettled: true)
        let open = preview("Known so far", at: at, isSettled: false)
        let before = makeState()
        before.recentSessionsByProject = [project.id: [row("s-1", title: "Newest", preview: found),
                                                       row("s-2", title: "Known so far", preview: open)]]
        before.flushCache()
        let state = makeState()
        XCTAssertEqual(state.recentSessionsByProject[project.id]?.map(\.preview), [found, open], "as they were")

        func index(_ preview: SessionPreview) -> SessionIndex {
            SessionIndex(rows: [project.id: [row("s-1", title: preview.prompt ?? "", preview: preview)]],
                         counts: [project.id: 1], byProject: [:], other: [], otherFolders: [], live: [])
        }
        state.apply(index(open))
        XCTAssertEqual(state.recentSessionsByProject[project.id]?.first?.preview, found)
        XCTAssertEqual(state.recentSessionsByProject[project.id]?.first?.title, "Newest")
        XCTAssertEqual(index(open).unsettled, ["/t/s-1.jsonl"], "it is still searched")
        let later = preview("Asked since", at: at.addingTimeInterval(60), isSettled: false)
        state.apply(index(later))
        XCTAssertEqual(state.recentSessionsByProject[project.id]?.first?.preview, later)
    }

    /// What ran then may not run now: nothing restored looks alive, and the file does not
    /// even say that it was.
    func testNothingRestoredRuns() throws {
        let before = makeState()
        fill(before)
        before.liveSessions = snapshot().workspaces[0].liveProcesses
        before.flushCache()
        let state = makeState()
        XCTAssertEqual(state.recentSessionsByProject[project.id]?.map(\.state), [.closed, .closed])
        XCTAssertEqual(state.recentSessionsByProject[project.id]?.compactMap(\.cmuxWorkspaceId), [])
        let restored = try XCTUnwrap(state.snapshots[project.id])
        XCTAssertEqual(restored.workspaces[0].liveProcesses, [])
        XCTAssertEqual(restored.workspaces[0].cmuxWorkspaces, [])
        XCTAssertEqual(restored.loose[0].liveProcesses, [])
        XCTAssertEqual(restored.errors, [])
        XCTAssertEqual(state.liveSessions, [])
        XCTAssertEqual(state.needsYouCount, 0)
        let written = try text()
        for word in ["4242", "ws-9", "the cmux title", "busy", "made-up-login"] {
            XCTAssertFalse(written.contains(word), word)
        }
    }

    func testTheFileIsItsOwnersAlone() throws {
        let state = makeState()
        fill(state)
        state.flushCache()
        let mode = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int
        XCTAssertEqual(mode, 0o600)
        // And again over a file with another mode.
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
        state.sessionCountByProject = [project.id: 18]
        state.flushCache()
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int, 0o600)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path).filter { $0.contains("cache") },
                       ["workspaces-cache.json"], "no temporary file is left")
    }

    /// "Show message previews" off: no word of a conversation reaches the disk, the title of
    /// an unnamed session — its prompt — included; and what was there goes at once.
    func testWithoutPreviewsNoWordOfAConversationIsSaved() throws {
        let state = makeState()
        fill(state)
        state.flushCache()
        XCTAssertTrue(try text().contains("the secret prompt"), "fixture check")
        state.showsMessagePreviews = false
        state.flushCache()
        let written = try text()
        XCTAssertFalse(written.contains("secret"), written)
        XCTAssertTrue(written.contains("Webhook suite"), "the session's name stays: the rows show it")
        let next = makeState()
        XCTAssertEqual(next.recentSessionsByProject[project.id]?.map(\.title), ["Webhook suite", "s-untitl"])
    }

    /// Turned off between two launches: the state is made from the old file, and rewrites it
    /// the moment it is told.
    func testTurnedOffBeforeALaunchTheOldFileIsRewritten() throws {
        let before = makeState()
        fill(before)
        before.flushCache()
        let state = makeState()
        state.showsMessagePreviews = false
        state.flushCache()
        XCTAssertFalse(try text().contains("secret"))
    }

    func testAnotherVersionAnUnreadableFileAndAMovedProjectAreNotUsed() throws {
        let state = makeState()
        fill(state)
        state.flushCache()
        let good = try text()

        try good.replacingOccurrences(of: "\"version\":1", with: "\"version\":999").write(to: file, atomically: true, encoding: .utf8)
        XCTAssertTrue(makeState().recentSessionsByProject.isEmpty)
        try "{ half a file".write(to: file, atomically: true, encoding: .utf8)
        XCTAssertTrue(makeState().recentSessionsByProject.isEmpty)

        try good.write(to: file, atomically: true, encoding: .utf8)
        XCTAssertFalse(makeState().recentSessionsByProject.isEmpty)
        var moved = project!
        moved.path = root.appendingPathComponent("elsewhere").path
        try save([moved])
        XCTAssertTrue(makeState().recentSessionsByProject.isEmpty, "its rows are of another folder")
        var deeper = project!
        deeper.scanDepth += 1
        try save([deeper])
        XCTAssertFalse(makeState().recentSessionsByProject.isEmpty)
        XCTAssertTrue(makeState().snapshots.isEmpty, "a scan by other rules is not this project's")
    }

    /// The last project removed takes its conversations off the disk with it.
    func testTheLastProjectRemovedLeavesNothingInTheFile() async throws {
        let before = makeState()
        fill(before)
        before.flushCache()
        let state = makeState()
        state.removeProject(id: project.id)
        XCTAssertNotNil(state.cacheSave, "written without waiting for the next change")
        state.flushCache()
        XCTAssertFalse(try text().contains("secret"))
        XCTAssertFalse(try text().contains("acme-shop"))
    }

    /// Stopping before anything was read must not trade a good file for an empty one.
    func testNothingReadLeavesTheFile() throws {
        let state = makeState()
        fill(state)
        state.flushCache()
        let good = try text()
        try FileManager.default.moveItem(at: file, to: root.appendingPathComponent("aside"))
        let empty = makeState()
        try FileManager.default.moveItem(at: root.appendingPathComponent("aside"), to: file)
        empty.flushCache()
        XCTAssertEqual(try text(), good)
    }
}
