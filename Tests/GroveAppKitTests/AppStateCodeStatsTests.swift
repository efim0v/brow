// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Combine
import XCTest
import GroveCore
@testable import GroveAppKit

@MainActor
final class AppStateCodeStatsTests: XCTestCase {
    private var root: URL!
    private var statsDir: URL!
    private var configURL: URL!
    private var projectDir: URL!
    private var project: ProjectConfig!

    // Layout built in setUp under <root>/project — a REAL git repo (the stats are now
    // GIT-derived: GitStatsService counts the repo's tracked+untracked-not-ignored file
    // set and reads history from `git log`):
    //   main.swift             3 code, 1 comment, 1 blank
    //   sub/deep.swift         1 code
    //   vendor/lib.swift       2 code   (excludable via a .gitignore entry)
    // All committed at a pinned date so the git-derived history is deterministic.
    private let commitDate = "2025-03-04T12:00:00Z"

    override func setUp() async throws {
        // Skip when git is unavailable (the stats path now shells out to git).
        let probe = Process()
        probe.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        probe.arguments = ["git", "--version"]
        probe.standardOutput = FileHandle.nullDevice
        probe.standardError = FileHandle.nullDevice
        try? probe.run(); probe.waitUntilExit()
        try XCTSkipUnless(probe.terminationStatus == 0, "git not available")

        root = try FixtureLite.tempDir("appstate-codestats")
        statsDir = root.appendingPathComponent("stats")
        projectDir = root.appendingPathComponent("project")
        let fm = FileManager.default
        try fm.createDirectory(at: projectDir.appendingPathComponent("sub"), withIntermediateDirectories: true)
        try fm.createDirectory(at: projectDir.appendingPathComponent("vendor"), withIntermediateDirectories: true)
        try "import Foundation\n// a comment\n\nlet x = 1\nprint(x)\n"
            .write(to: projectDir.appendingPathComponent("main.swift"), atomically: true, encoding: .utf8)
        try "let d = 1\n"
            .write(to: projectDir.appendingPathComponent("sub/deep.swift"), atomically: true, encoding: .utf8)
        try "let v = 1\nlet v2 = 2\n"
            .write(to: projectDir.appendingPathComponent("vendor/lib.swift"), atomically: true, encoding: .utf8)

        // Make it a git repo and commit everything at a pinned date.
        try FixtureLite.sh("git init -q -b main", cwd: projectDir)
        try FixtureLite.sh("git config user.email t@t && git config user.name t", cwd: projectDir)
        let env = "GIT_AUTHOR_DATE='\(commitDate)' GIT_COMMITTER_DATE='\(commitDate)'"
        try FixtureLite.sh("\(env) git add -A && \(env) git commit -qm c1", cwd: projectDir)

        project = ProjectConfig(name: "project", path: projectDir.path)
        configURL = root.appendingPathComponent("config.json")
        try ConfigStore(url: configURL).save(GroveConfig(
            version: 1, workspacesRootTemplate: "~/Workspaces/{project}",
            projects: [project],
            accounts: [AccountConfig(name: "default", configDir: "~/.claude")]))
    }

    private func makeState(git: (any CommandRunning)? = nil) -> AppState {
        let state = AppState(configStore: ConfigStore(url: configURL))
        if let git { state.statsWork.service = GitStatsService(runner: git) }
        state.folders.stats = statsDir.path
        return state
    }

    private func reloadedConfig() -> GroveConfig {
        ConfigStore(url: configURL).load().config
    }

    /// `git add -A && git commit` in the project repo at a fixed date.
    private func commitAll(_ message: String, date: String) throws {
        let env = "GIT_AUTHOR_DATE='\(date)' GIT_COMMITTER_DATE='\(date)'"
        try FixtureLite.sh("\(env) git add -A && \(env) git commit -qm \(message)", cwd: projectDir)
    }

    // MARK: - refreshCodeStats

    func testRefreshCodeStatsTalliesAggregateAndGitHistory() async throws {
        let state = makeState()
        XCTAssertNil(state.codeStats[project.id])

        await state.refreshCodeStats(projectID: project.id)

        XCTAssertFalse(state.isStatsScanning)
        let stats = try XCTUnwrap(state.codeStats[project.id])
        // main.swift (3 code, 1 comment, 1 blank) + deep.swift (1) + vendor/lib (2).
        XCTAssertEqual(stats.totalFiles, 3)
        XCTAssertEqual(stats.code, 6)

        // Per-repo breakdown is now published (one repo: the project itself).
        let repos = try XCTUnwrap(state.repoStats[project.id])
        XCTAssertEqual(repos.count, 1)
        XCTAssertEqual(repos.first?.stats.code, 6)

        // History is GIT-derived: one commit-day -> one point whose totalLines is the
        // cumulative net lines added in that commit (6 code + 2 non-code lines = 8).
        let history = try XCTUnwrap(state.codeStatsHistory[project.id])
        XCTAssertEqual(history.count, 1)
        let point = try XCTUnwrap(history.first)
        XCTAssertGreaterThan(point.totalLines, 0)
        XCTAssertEqual(point.totalLines, point.code, "history points carry net lines as totalLines==code")
    }

    func testRefreshCodeStatsHistoryIsGitDerivedAndStableAcrossScans() async throws {
        let state = makeState()
        await state.refreshCodeStats(projectID: project.id)
        let first = try XCTUnwrap(state.codeStatsHistory[project.id])

        // A second scan yields the SAME git history — it's
        // authoritative and OVERWRITTEN each scan, not append-only. No new commits ->
        // identical series. Persisted to the store and reloaded by a fresh instance.
        let state2 = makeState()
        await state2.refreshCodeStats(projectID: project.id)
        let second = try XCTUnwrap(state2.codeStatsHistory[project.id])
        XCTAssertEqual(second, first, "git history is stable when no commits were added")
        XCTAssertEqual(second.count, 1)
    }

    func testRefreshCodeStatsHistoryGrowsWithNewCommitDay() async throws {
        let state = makeState()
        await state.refreshCodeStats(projectID: project.id)
        XCTAssertEqual(state.codeStatsHistory[project.id]?.count, 1)

        // A new commit on a LATER calendar day adds a second history point.
        try "let n = 1\n".write(to: projectDir.appendingPathComponent("new.swift"),
                                atomically: true, encoding: .utf8)
        try commitAll("c2", date: "2025-03-05T12:00:00Z")
        await state.refreshCodeStats(projectID: project.id)
        let history = try XCTUnwrap(state.codeStatsHistory[project.id])
        XCTAssertEqual(history.count, 2, "a commit on a new day appends a history point")
        XCTAssertGreaterThan(history[1].totalLines, history[0].totalLines)
        XCTAssertEqual(state.codeStats[project.id]?.code, 7)  // + new.swift (1)
    }

    func testRefreshCodeStatsPublishesStatsFilesMatchingAggregate() async throws {
        let state = makeState()
        await state.refreshCodeStats(projectID: project.id)

        let files = try XCTUnwrap(state.statsFiles[project.id])
        let stats = try XCTUnwrap(state.codeStats[project.id])
        // One entry per counted file; project-relative paths.
        XCTAssertEqual(files.count, stats.totalFiles)
        XCTAssertEqual(Set(files.map(\.path)),
                       ["main.swift", "sub/deep.swift", "vendor/lib.swift"])
        // Per-file lines sum to the aggregate total.
        let sum = files.reduce(0) { $0 + $1.lines }
        XCTAssertEqual(sum, stats.code + stats.comment + stats.blank)
    }

    func testSetStatsFolderExcludedTriggersRescanThatShrinksCountAndFiles() async throws {
        let state = makeState()
        await state.refreshCodeStats(projectID: project.id)
        XCTAssertEqual(state.codeStats[project.id]?.code, 6)
        XCTAssertEqual(state.statsFiles[project.id]?.count, 3)

        // Excluding the `sub` folder fires an automatic rescan (no explicit refresh).
        state.setStatsFolderExcluded(projectID: project.id, relativePath: "sub", excluded: true)

        // Poll for the rescan Task to settle: sub/deep.swift (1 code) drops -> code 5.
        try await waitUntil { state.codeStats[self.project.id]?.code == 5 }
        XCTAssertEqual(state.codeStats[project.id]?.code, 5, "sub/deep.swift (1 code) excluded")
        let files = try XCTUnwrap(state.statsFiles[project.id])
        // The excluded folder's files STAY in the per-file list (flagged isExcluded)
        // so the settings tree keeps the folder + its re-include toggle reachable —
        // the count still shrank because excluded files don't reach the totals.
        XCTAssertEqual(files.count, 3, "excluded files remain in the list, flagged")
        let subFile = try XCTUnwrap(files.first { $0.path.hasPrefix("sub/") })
        XCTAssertTrue(subFile.isExcluded, "the excluded folder's file is flagged")
        // And the tree the settings page builds still surfaces the `sub` folder as an
        // excluded-but-re-includable node (enabled toggle: NOT excluded-by-ancestor).
        let nodes = buildFileTreeNodes(files: files, ignoredFolders: ["sub"])
        let subNode = try XCTUnwrap(nodes.first { $0.relativePath == "sub" })
        XCTAssertTrue(subNode.isExcluded)
        XCTAssertFalse(subNode.excludedByAncestor, "directly excluded -> toggle stays enabled")

        // Re-including restores them to the count.
        state.setStatsFolderExcluded(projectID: project.id, relativePath: "sub", excluded: false)
        try await waitUntil { state.codeStats[self.project.id]?.code == 6 }
        XCTAssertEqual(state.statsFiles[project.id]?.count, 3)
        XCTAssertFalse(state.statsFiles[project.id]?.contains { $0.isExcluded } ?? true)
    }

    // MARK: - setStatsBranch (Stats-tab branch switcher)

    func testSetStatsBranchUpdatesDictAndRescansWithOverride() async throws {
        let state = makeState()
        // Branch `alt` off main and add a commit ON A LATER DAY so its history has an
        // extra point the default (main) history lacks.
        try FixtureLite.sh("git -C \(shellQuote(projectDir.path)) checkout -qb alt")
        try "let a = 2\n".write(to: projectDir.appendingPathComponent("alt.swift"),
                               atomically: true, encoding: .utf8)
        try commitAll("alt-commit", date: "2025-03-07T12:00:00Z")
        // Leave HEAD on main so the working tree (and current LOC) match the default.
        try FixtureLite.sh("git -C \(shellQuote(projectDir.path)) checkout -q main")

        await state.refreshCodeStats(projectID: project.id)
        // Default scan resolves to main: one commit-day, branch reported as main.
        let repoPath = try XCTUnwrap(state.repoStats[project.id]?.first?.repoPath)
        XCTAssertEqual(state.repoStats[project.id]?.first?.defaultBranch, "main")
        XCTAssertEqual(state.codeStatsHistory[project.id]?.count, 1)

        // Switch the branch: the dict updates and a rescan fires (no explicit refresh).
        state.setStatsBranch(projectID: project.id, repoPath: repoPath, branch: "alt")
        XCTAssertEqual(state.selectedStatsBranchByRepo[repoPath], "alt",
                       "override recorded immediately")

        // The rescan settles with the override applied: effective branch is `alt` and
        // its history now carries the extra commit-day -> 2 points. The lines are shown
        // before the history is there, so the name alone says nothing of the second.
        try await waitUntil { state.repoStats[self.project.id]?.first?.historyState == .complete && !state.isStatsScanning }
        XCTAssertEqual(state.repoStats[project.id]?.first?.defaultBranch, "alt")
        XCTAssertEqual(state.codeStatsHistory[project.id]?.count, 2,
                       "alt branch's extra commit-day shows up in the rescanned history")
        // The picker's options came with the count, the newest commit first.
        XCTAssertEqual(state.statsBranchesByRepo[repoPath]?.map(\.name), ["alt", "main"])
    }

    // MARK: - The latest pick wins

    /// git, with some commands held back until the test lets them go, and a count of those asked for.
    private final class HeldGit: CommandRunning, @unchecked Sendable {
        private let lock = NSLock()
        private var asked: [String] = []
        /// Commands with this argument wait: until released, or until they are cancelled.
        private var held: String?
        private(set) var cancelled = 0
        /// Commands with this argument take too long.
        private var late: String?

        func delay(_ argument: String?) { lock.withLock { late = argument } }
        var commands: [String] { lock.withLock { asked } }
        func hold(_ argument: String?) { lock.withLock { held = argument } }
        func forget() { lock.withLock { asked = [] } }

        func run(_ executable: String, _ args: [String], cwd: String?, env: [String: String]?, timeout: TimeInterval) async throws -> ProcessResult {
            try await ProcessRunner().run(executable, args, cwd: cwd, env: env, timeout: timeout)
        }

        func runData(_ executable: String, _ args: [String], stdin: Data?, cwd: String?, env: [String: String]?, timeout: TimeInterval) async throws -> ProcessOutput {
            lock.withLock { asked += args }
            do {
                while let held = lock.withLock({ held }), args.contains(held) { try await Task.sleep(nanoseconds: 5_000_000) }
            } catch {
                lock.withLock { cancelled += 1 }
                throw error
            }
            if let late = lock.withLock({ late }), args.contains(late) { throw GroveError.timeout(command: "git") }
            return try await ProcessRunner().runData(executable, args, stdin: stdin, cwd: cwd, env: env, timeout: timeout)
        }
    }

    /// `other` off main, never checked out: 6 code lines in main, 1 more in `other`.
    private func makeOtherBranch(_ name: String = "other") throws {
        try FixtureLite.sh("git checkout -qb \(name)", cwd: projectDir)
        try "let \(name) = 1\n".write(to: projectDir.appendingPathComponent("\(name).swift"), atomically: true, encoding: .utf8)
        try commitAll(name, date: "2025-03-07T12:00:00Z")
        try FixtureLite.sh("git checkout -q main", cwd: projectDir)
    }

    private func shownBranch(_ state: AppState) -> String? { state.repoStats[project.id]?.first?.defaultBranch }

    /// Picked while another branch is being counted: 0.5 finished the old count first, showed
    /// it, and only then began the new one.
    func testPickDuringACountStopsItAndShowsOnlyThePick() async throws {
        try makeOtherBranch()
        let git = HeldGit()
        let state = makeState(git: git)
        git.hold("diff-tree")   // main's history does not end
        let first = Task { await state.refreshCodeStats(projectID: project.id) }
        try await waitUntil { git.commands.contains("diff-tree") }
        let repoPath = try XCTUnwrap(state.repoStats[project.id]?.first?.repoPath)
        XCTAssertEqual(state.codeStats[project.id]?.code, 6, "the lines do not wait for the history")

        var shownAfterPick: Set<String> = []
        let watch = state.$repoStats.dropFirst().sink { shownAfterPick.formUnion(($0[self.project.id] ?? []).map(\.defaultBranch)) }
        state.setStatsBranch(projectID: project.id, repoPath: repoPath, branch: "other")
        let picked = Date()
        XCTAssertEqual(state.selectedStatsBranchByRepo[repoPath], "other", "the picker shows it at once")
        try await waitUntil { git.cancelled > 0 }
        XCTAssertLessThan(Date().timeIntervalSince(picked), 0.1, "the old count is gone")
        git.hold(nil)
        try await waitUntil { !state.isStatsScanning }
        await first.value
        withExtendedLifetime(watch) {}
        XCTAssertEqual(shownAfterPick, ["other"], "nothing of the old branch after the pick")
        XCTAssertEqual(state.codeStats[project.id]?.code, 7)
        XCTAssertEqual(state.codeStatsHistory[project.id]?.count, 2)
    }

    func testOnlyTheLastOfQuickPicksIsShown() async throws {
        for name in ["a", "b", "c"] { try makeOtherBranch(name) }
        let state = makeState()
        await state.refreshCodeStats(projectID: project.id)
        let repoPath = try XCTUnwrap(state.repoStats[project.id]?.first?.repoPath)
        var shown: Set<String> = []
        let watch = state.$repoStats.dropFirst().sink { shown.formUnion(($0[self.project.id] ?? []).map(\.defaultBranch)) }
        for name in ["a", "b", "c"] { state.setStatsBranch(projectID: project.id, repoPath: repoPath, branch: name) }
        try await waitUntil { !state.isStatsScanning }
        withExtendedLifetime(watch) {}
        XCTAssertEqual(shown, ["c"])
    }

    /// Back to a branch seen before: its numbers are there in the same turn, before any git.
    func testBranchSeenBeforeIsShownAtOnce() async throws {
        try makeOtherBranch()
        let git = HeldGit()
        let state = makeState(git: git)
        await state.refreshCodeStats(projectID: project.id)
        let repoPath = try XCTUnwrap(state.repoStats[project.id]?.first?.repoPath)
        state.setStatsBranch(projectID: project.id, repoPath: repoPath, branch: "other")
        XCTAssertEqual(shownBranch(state), "main", "nothing of it is known yet, so the old numbers stay for now")
        try await waitUntil { !state.isStatsScanning }
        XCTAssertEqual(shownBranch(state), "other")
        git.forget()
        state.setStatsBranch(projectID: project.id, repoPath: repoPath, branch: "main")
        XCTAssertEqual(shownBranch(state), "main")
        XCTAssertEqual(state.codeStats[project.id]?.code, 6)
        try await waitUntil { !state.isStatsScanning }
        XCTAssertFalse(git.commands.contains("diff-tree") || git.commands.contains("cat-file"), "nothing is read twice")
    }

    /// A pick in one repository leaves the count of another alone.
    func testPickCancelsOnlyItsOwnRepository() async throws {
        let parent = root.appendingPathComponent("both")
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        try makeOtherBranch()
        try FixtureLite.sh("cp -R \(shellQuote(projectDir.path)) one && cp -R \(shellQuote(projectDir.path)) two", cwd: parent)
        let both = ProjectConfig(name: "both", path: parent.path)
        let git = HeldGit()
        let state = makeState(git: git)
        state.config.projects.append(both)
        git.hold("diff-tree")
        let refresh = Task { await state.refreshCodeStats(projectID: both.id) }
        try await waitUntil { git.commands.filter { $0 == "diff-tree" }.count == 2 }
        let one = try XCTUnwrap(state.repoStats[both.id]?.first { $0.repoName == "one" }?.repoPath)
        state.setStatsBranch(projectID: both.id, repoPath: one, branch: "other")
        try await waitUntil { git.commands.filter { $0 == "diff-tree" }.count == 3 }
        XCTAssertEqual(git.cancelled, 1)
        git.hold(nil)
        await refresh.value
        try await waitUntil { !state.isStatsScanning }
        XCTAssertEqual(state.repoStats[both.id]?.map(\.defaultBranch), ["other", "main"])
        XCTAssertEqual(state.repoStats[both.id]?.map(\.stats.code), [7, 6])
    }

    /// Taken out of the project while it is counted: the count ends, and does not put it back.
    func testExcludedRepositoryDoesNotComeBack() async throws {
        let parent = root.appendingPathComponent("both")
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        try FixtureLite.sh("cp -R \(shellQuote(projectDir.path)) one && cp -R \(shellQuote(projectDir.path)) two", cwd: parent)
        let both = ProjectConfig(name: "both", path: parent.path)
        let git = HeldGit()
        let state = makeState(git: git)
        state.config.projects.append(both)
        git.hold("diff-tree")
        let refresh = Task { await state.refreshCodeStats(projectID: both.id) }
        try await waitUntil { git.commands.filter { $0 == "diff-tree" }.count == 2 }
        state.config.projects[1].excludedRepos = ["one"]
        let next = Task { await state.refreshCodeStats(projectID: both.id) }
        try await waitUntil { state.repoStats[both.id]?.count == 1 }
        git.hold(nil)
        await refresh.value
        await next.value
        XCTAssertEqual(git.cancelled, 1)
        XCTAssertEqual(state.repoStats[both.id]?.map(\.repoName), ["two"])
        XCTAssertFalse(state.isStatsScanning)
    }

    /// The branch picked was deleted since: the count is of the current one, and says so.
    func testPickOfADeletedBranchIsDropped() async throws {
        try makeOtherBranch()
        let state = makeState()
        await state.refreshCodeStats(projectID: project.id)
        let repoPath = try XCTUnwrap(state.repoStats[project.id]?.first?.repoPath)
        state.setStatsBranch(projectID: project.id, repoPath: repoPath, branch: "other")
        try await waitUntil { !state.isStatsScanning }
        try FixtureLite.sh("git branch -qD other", cwd: projectDir)
        await state.refreshCodeStats(projectID: project.id)
        XCTAssertEqual(shownBranch(state), "main")
        XCTAssertNil(state.selectedStatsBranchByRepo[repoPath])
    }

    // MARK: - After a relaunch

    func testNumbersAndPickAreThereBeforeAnythingIsCounted() async throws {
        try makeOtherBranch()
        let state = makeState()
        await state.refreshCodeStats(projectID: project.id)
        let repoPath = try XCTUnwrap(state.repoStats[project.id]?.first?.repoPath)
        state.setStatsBranch(projectID: project.id, repoPath: repoPath, branch: "other")
        try await waitUntil { !state.isStatsScanning }
        await state.statsWork.saving?.value

        let git = HeldGit()
        let next = makeState(git: git)
        next.showSavedStats(projectID: project.id)
        XCTAssertEqual(shownBranch(next), "other")
        XCTAssertEqual(next.selectedStatsBranchByRepo[repoPath], "other")
        XCTAssertEqual(next.codeStats[project.id]?.code, 7)
        XCTAssertEqual(next.codeStatsHistory[project.id], state.codeStatsHistory[project.id])
        XCTAssertEqual(git.commands, [])

        var published = 0
        let watch = next.$repoStats.dropFirst().sink { _ in published += 1 }
        await next.refreshCodeStats(projectID: project.id)
        withExtendedLifetime(watch) {}
        XCTAssertEqual(published, 0, "nothing changed, nothing is drawn again")
        XCTAssertFalse(git.commands.contains("diff-tree") || git.commands.contains("cat-file"))
    }

    /// The file list is not saved; Stats Settings gets it all the same.
    func testStatsSettingsGetsItsFilesAfterARelaunch() async throws {
        let state = makeState()
        await state.refreshCodeStats(projectID: project.id)
        await state.statsWork.saving?.value
        let next = makeState()
        await next.refreshCodeStats(projectID: project.id)
        XCTAssertNil(next.statsFiles[project.id])
        await next.refreshCodeStats(projectID: project.id, listingFiles: true)
        XCTAssertEqual(next.statsFiles[project.id]?.count, 3)
    }

    /// A project on a disk that is not mounted: what is known of it stays.
    func testMissingFolderKeepsTheNumbers() async throws {
        let state = makeState()
        await state.refreshCodeStats(projectID: project.id)
        try FileManager.default.moveItem(at: projectDir, to: root.appendingPathComponent("away"))
        await state.refreshCodeStats(projectID: project.id)
        XCTAssertEqual(state.codeStats[project.id]?.code, 6)
        XCTAssertFalse(state.isStatsScanning)
    }

    // MARK: - A partial clone

    /// A project with one repository, a clone without its old files.
    private func partialClone() throws -> ProjectConfig {
        let folder = root.appendingPathComponent("clones")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try "let more = 1\n".write(to: projectDir.appendingPathComponent("main.swift"), atomically: true, encoding: .utf8)
        try commitAll("c2", date: "2025-03-05T12:00:00Z")
        try FixtureLite.sh("git config uploadpack.allowFilter true && git config uploadpack.allowAnySHA1InWant true", cwd: projectDir)
        try FixtureLite.sh("git clone -q --filter=blob:none file://\(projectDir.path) partial", cwd: folder)
        return ProjectConfig(name: "clones", path: folder.path)
    }

    func testHistoryOfAPartialCloneIsDownloadedOnRequest() async throws {
        let clone = try partialClone()
        let state = makeState()
        state.config.projects.append(clone)
        await state.refreshCodeStats(projectID: clone.id)
        let repo = try XCTUnwrap(state.repoStats[clone.id]?.first)
        XCTAssertEqual(repo.historyState, .notDownloaded)
        XCTAssertEqual(repo.stats.code, 4)
        try await waitUntil { state.canDownloadStatsHistory != nil }
        try XCTSkipUnless(state.canDownloadStatsHistory == true, "this git has no backfill")

        state.downloadStatsHistory(projectID: clone.id, repoPath: repo.repoPath)
        XCTAssertEqual(state.statsDownloads[repo.repoPath], .running)
        try await waitUntil(timeout: 20) { state.statsDownloads.isEmpty && !state.isStatsScanning }
        XCTAssertEqual(state.repoStats[clone.id]?.first?.historyState, .complete)
        XCTAssertEqual(state.codeStatsHistory[clone.id]?.map(\.totalLines), [8, 4])
    }

    /// Told until something else is asked of the repository, and not for ever after.
    func testFailedDownloadIsToldOnce() async throws {
        let clone = try partialClone()
        try FixtureLite.sh("git -C partial branch other", cwd: URL(fileURLWithPath: clone.path))
        let git = HeldGit()
        git.delay("backfill")
        let state = makeState(git: git)
        state.config.projects.append(clone)
        await state.refreshCodeStats(projectID: clone.id)
        let path = try XCTUnwrap(state.repoStats[clone.id]?.first?.repoPath)
        func failDownload() async throws {
            state.downloadStatsHistory(projectID: clone.id, repoPath: path)
            try await waitUntil { state.statsDownloads[path] != .running }
            XCTAssertEqual(state.statsDownloads[path], .failed("The download took too long."))
        }
        try await failDownload()
        state.setStatsBranch(projectID: clone.id, repoPath: path, branch: "other")
        XCTAssertNil(state.statsDownloads[path], "another branch")
        try await waitUntil { !state.isStatsScanning }
        try await failDownload()
        await state.refreshCodeStats(projectID: clone.id)
        XCTAssertNil(state.statsDownloads[path], "a new count")

        // One that fails after a pick is not told of the branch picked.
        git.hold("backfill")
        state.downloadStatsHistory(projectID: clone.id, repoPath: path)
        state.setStatsBranch(projectID: clone.id, repoPath: path, branch: "main")
        git.hold(nil)
        try await waitUntil { state.statsDownloads[path] != .running && !state.isStatsScanning }
        XCTAssertNil(state.statsDownloads[path])

        try await failDownload()
        state.removeProject(id: clone.id)
        XCTAssertNil(state.statsDownloads[path], "nothing is left of a removed project")
    }

    /// Whether git can download is asked again when it was too busy to say.
    func testUnansweredQuestionAboutTheDownloadIsAskedAgain() async throws {
        let clone = try partialClone()
        let git = HeldGit()
        git.delay("backfill")
        let state = makeState(git: git)
        state.config.projects.append(clone)
        await state.refreshCodeStats(projectID: clone.id)
        try await waitUntil { git.commands.contains("backfill") && !state.statsWork.askedAboutDownload }
        XCTAssertNil(state.canDownloadStatsHistory)
        git.delay(nil)
        await state.refreshCodeStats(projectID: clone.id)
        try await waitUntil { state.canDownloadStatsHistory != nil }
    }

    // MARK: - Reading ahead

    /// The other branches are read while the tab is open, and stop for a count at once.
    func testOtherBranchesAreReadAheadAndGiveWay() async throws {
        try makeOtherBranch()
        let git = HeldGit()
        let state = makeState(git: git)
        await state.refreshCodeStats(projectID: project.id)
        git.forget()
        git.hold("diff-tree")
        let tab = Task { await state.prepareStatsBranches(projectID: project.id) }
        try await waitUntil { git.commands.contains("diff-tree") }
        XCTAssertFalse(state.isStatsScanning, "nothing the user waits for")
        await state.refreshCodeStats(projectID: project.id)
        XCTAssertEqual(git.cancelled, 1, "it gave way")
        git.hold(nil)
        await tab.value   // and went on after

        git.forget()
        let repoPath = try XCTUnwrap(state.repoStats[project.id]?.first?.repoPath)
        state.setStatsBranch(projectID: project.id, repoPath: repoPath, branch: "other")
        try await waitUntil { !state.isStatsScanning }
        XCTAssertEqual(state.codeStatsHistory[project.id]?.count, 2)
        XCTAssertFalse(git.commands.contains("diff-tree"), "its commits were read ahead")
    }

    func testReadingAheadEndsWithTheTab() async throws {
        try makeOtherBranch()
        let git = HeldGit()
        let state = makeState(git: git)
        await state.refreshCodeStats(projectID: project.id)
        git.forget()
        git.hold("diff-tree")
        let tab = Task { await state.prepareStatsBranches(projectID: project.id) }
        try await waitUntil { git.commands.contains("diff-tree") }
        tab.cancel()
        await tab.value
        XCTAssertEqual(git.cancelled, 1)
    }

    func testRemoveProjectClearsStatsBranchOverrides() async throws {
        let state = makeState()
        await state.refreshCodeStats(projectID: project.id)
        let repoPath = try XCTUnwrap(state.repoStats[project.id]?.first?.repoPath)

        state.setStatsBranch(projectID: project.id, repoPath: repoPath, branch: "main")
        XCTAssertEqual(state.selectedStatsBranchByRepo[repoPath], "main")
        // Let the rescan triggered by setStatsBranch settle before tearing down.
        try await waitUntil { !state.isStatsScanning }

        state.removeProject(id: project.id)
        XCTAssertNil(state.selectedStatsBranchByRepo[repoPath],
                     "branch override cleared on removeProject")
    }

    /// Polls `condition` on the main actor until true or a timeout, yielding to let
    /// the rescan `Task` (launched by `setStatsFolderExcluded`) run to completion.
    private func waitUntil(timeout: TimeInterval = 30,
                           _ condition: @escaping () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() > deadline { XCTFail("waitUntil timed out"); return }
            try await Task.sleep(nanoseconds: 20_000_000)  // 20ms
        }
    }

    func testRefreshCodeStatsUnknownProjectIsNoOp() async {
        let state = makeState()
        await state.refreshCodeStats(projectID: UUID())
        XCTAssertTrue(state.codeStats.isEmpty)
        XCTAssertFalse(state.isStatsScanning)
    }

    // MARK: - gitignore exclusion (git's own engine drives what's counted)

    func testGitignoredFolderIsExcludedFromCount() async throws {
        let state = makeState()
        await state.refreshCodeStats(projectID: project.id)
        XCTAssertEqual(state.codeStats[project.id]?.code, 6)

        // .gitignore the vendor folder and commit it -> git stops listing vendor/lib.swift.
        try "vendor/\n".write(to: projectDir.appendingPathComponent(".gitignore"),
                              atomically: true, encoding: .utf8)
        try FixtureLite.sh("git -C \(shellQuote(projectDir.path)) rm -q -r --cached vendor")
        try commitAll("ignore-vendor", date: "2025-03-06T12:00:00Z")

        await state.refreshCodeStats(projectID: project.id)
        let stats = try XCTUnwrap(state.codeStats[project.id])
        XCTAssertEqual(stats.code, 4, "vendor/lib.swift (2 code) excluded via .gitignore")
        // Only recognized-extension files are classified: main.swift + sub/deep.swift.
        // (.gitignore has no recognized extension; vendor/lib.swift is now ignored.)
        XCTAssertEqual(stats.totalFiles, 2)
    }

    // MARK: - setStatsFolderExcluded (picker config persistence + re-scan trigger)

    func testSetStatsFolderExcludedPersistsConfigAndReScans() async throws {
        let state = makeState()
        await state.refreshCodeStats(projectID: project.id)

        state.setStatsFolderExcluded(projectID: project.id, relativePath: "vendor", excluded: true)
        XCTAssertEqual(state.config.projects.first?.statsIgnoredFolders, ["vendor"])
        XCTAssertEqual(reloadedConfig().projects.first?.statsIgnoredFolders, ["vendor"])

        // The toggle now ACTUALLY changes the numbers (the prior bug: it didn't). A
        // path-level exclusion of `vendor` drops vendor/lib.swift (2 code) from the
        // count via the new excludedFolders pass — independent of git's own ignore
        // engine. An explicit re-scan settles to the reduced total.
        await state.refreshCodeStats(projectID: project.id)
        XCTAssertFalse(state.isStatsScanning)
        XCTAssertEqual(state.codeStats[project.id]?.code, 4, "vendor/lib.swift (2 code) excluded by folder toggle")
    }

    func testSetStatsFolderReIncludeRemovesFromConfig() {
        let state = makeState()
        state.setStatsFolderExcluded(projectID: project.id, relativePath: "vendor", excluded: true)
        state.setStatsFolderExcluded(projectID: project.id, relativePath: "vendor", excluded: false)
        XCTAssertEqual(state.config.projects.first?.statsIgnoredFolders, [])
    }

    func testSetStatsFolderExcludedIdempotent() {
        let state = makeState()
        state.setStatsFolderExcluded(projectID: project.id, relativePath: "vendor", excluded: true)
        state.setStatsFolderExcluded(projectID: project.id, relativePath: "vendor", excluded: true)
        XCTAssertEqual(state.config.projects.first?.statsIgnoredFolders, ["vendor"])
    }

    // MARK: - removeProject cleanup

    func testRemoveProjectClearsStatsStateAndDeletesHistoryFile() async {
        let state = makeState()
        await state.refreshCodeStats(projectID: project.id)
        await state.statsWork.saving?.value
        let historyFile = statsDir.appendingPathComponent("\(project.id.uuidString).json")
        XCTAssertTrue(FileManager.default.fileExists(atPath: historyFile.path))

        state.removeProject(id: project.id)

        XCTAssertNil(state.codeStats[project.id])
        XCTAssertNil(state.codeStatsHistory[project.id])
        XCTAssertNil(state.repoStats[project.id])
        await state.statsWork.saving?.value
        XCTAssertFalse(FileManager.default.fileExists(atPath: historyFile.path),
                       "the per-project history file must be deleted on removeProject")
    }

    /// Removed before its Stats were opened since launch: its repositories are known only to
    /// the file.
    func testRemoveProjectNotOpenedSinceLaunchDeletesItsCaches() async throws {
        let first = makeState()
        await first.refreshCodeStats(projectID: project.id)
        await first.statsWork.saving?.value
        let caches = statsDir.appendingPathComponent("repositories").path
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: caches).count, 1)

        let state = makeState()
        state.removeProject(id: project.id)
        await state.statsWork.saving?.value
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: caches), [])
    }
}
