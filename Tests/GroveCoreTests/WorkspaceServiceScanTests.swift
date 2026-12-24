// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import XCTest
@testable import GroveCore

final class WorkspaceServiceScanTests: XCTestCase {

    // MARK: - workspacesRoot template resolution

    func testWorkspacesRootUsesTemplateSubstitution() {
        let project = ProjectConfig(name: "myproj", path: "/tmp/myproj")
        var config = GroveConfig.defaultConfig
        config.workspacesRootTemplate = "~/Workspaces/{project}"
        config.projects = [project]
        config.accounts = []
        let service = WorkspaceService(git: GitService(), claude: ClaudeService(),
                                       cmux: CmuxService(), config: config)
        XCTAssertEqual(service.workspacesRoot(for: project), expandTilde("~/Workspaces/myproj"))
    }

    func testWorkspacesRootOverrideWins() {
        var project = ProjectConfig(name: "myproj", path: "/tmp/myproj")
        project.workspacesRoot = "~/CustomRoot/special"
        var config = GroveConfig.defaultConfig
        config.workspacesRootTemplate = "~/Workspaces/{project}"
        config.projects = [project]
        config.accounts = []
        let service = WorkspaceService(git: GitService(), claude: ClaudeService(),
                                       cmux: CmuxService(), config: config)
        XCTAssertEqual(service.workspacesRoot(for: project), expandTilde("~/CustomRoot/special"))
    }

    // MARK: - full scan fixture

    func testScanClassifiesGroupsAndStacks() async throws {
        // One resolved temp base; every fixture path derives from it so that
        // string comparisons line up with scan's canonical form.
        let base = try Fixture.tempDir("scan").resolvingSymlinksInPath()
        let fm = FileManager.default
        let projectDir = base.appendingPathComponent("project")
        let wsRoot = base.appendingPathComponent("workspaces")
        let claudeDir = base.appendingPathComponent("claude-account")
        try fm.createDirectory(at: projectDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: wsRoot, withIntermediateDirectories: true)

        // -- repos r1, r2 inside the project
        let r1 = try Fixture.makeRepo(in: projectDir, name: "r1")
        let r2 = try Fixture.makeRepo(in: projectDir, name: "r2")

        // -- workspace alpha: worktrees of r1 + r2 on feat/alpha, forked from main
        let alphaUmbrella = wsRoot.appendingPathComponent("alpha")
        try Fixture.addWorktree(repo: r1, branch: "feat/alpha", from: "main",
                                at: alphaUmbrella.appendingPathComponent("r1"))
        try Fixture.addWorktree(repo: r2, branch: "feat/alpha", from: "main",
                                at: alphaUmbrella.appendingPathComponent("r2"))

        // one commit on alpha in r1 BEFORE forking beta -> fork-point depth becomes 1
        try Fixture.commit(repo: alphaUmbrella.appendingPathComponent("r1"),
                           file: "alpha.txt", content: "alpha work", message: "alpha: work")

        // -- workspace beta: forked FROM feat/alpha, r1 only, two own commits
        let betaUmbrella = wsRoot.appendingPathComponent("beta")
        try Fixture.addWorktree(repo: r1, branch: "feat/beta", from: "feat/alpha",
                                at: betaUmbrella.appendingPathComponent("r1"))
        try Fixture.commit(repo: betaUmbrella.appendingPathComponent("r1"),
                           file: "beta1.txt", content: "b1", message: "beta: one")
        try Fixture.commit(repo: betaUmbrella.appendingPathComponent("r1"),
                           file: "beta2.txt", content: "b2", message: "beta: two")

        // -- a worktree parked DEEPER inside alpha (what agent workflows leave):
        //    alpha/wt/r1-extra — part of alpha's area, not one of its repo checkouts.
        try Fixture.addWorktree(repo: r1, branch: "feat/alpha-extra", from: "feat/alpha",
                                at: alphaUmbrella.appendingPathComponent("wt").appendingPathComponent("r1-extra"))

        // -- loose worktree gamma under r1/.worktrees/gamma (outside workspaces root)
        try Fixture.addWorktree(repo: r1, branch: "gamma", from: "main",
                                at: r1.appendingPathComponent(".worktrees").appendingPathComponent("gamma"))

        // -- claude session fixture: one jsonl whose cwd is the alpha umbrella
        let umbrella = alphaUmbrella.path
        let sessionDir = claudeDir
            .appendingPathComponent("projects")
            .appendingPathComponent(ClaudeService.mangle(umbrella))
        try fm.createDirectory(at: sessionDir, withIntermediateDirectories: true)
        let jsonl = """
        {"type":"user","sessionId":"x","cwd":"\(umbrella)","gitBranch":"feat/alpha","message":{"role":"user","content":"Start alpha work"}}
        {"type":"ai-title","aiTitle":"Alpha feature"}
        """
        try jsonl.write(to: sessionDir.appendingPathComponent("x.jsonl"),
                        atomically: true, encoding: .utf8)

        // -- cmux: MockRunner-backed service returning one workspace inside the alpha umbrella
        let cmuxJSON = """
        [{"id":"cmux-1","title":"alpha","current_directory":"\(umbrella)/r1"}]
        """
        let mock = MockRunner(results: [ProcessResult(exitCode: 0, stdout: cmuxJSON, stderr: "")])
        let cmuxService = CmuxService(runner: mock, cmuxPath: "/opt/fake/cmux")

        // -- config + service (REAL GitService, REAL ClaudeService)
        var project = ProjectConfig(name: "scanproj", path: projectDir.path)
        project.workspacesRoot = wsRoot.path
        var config = GroveConfig.defaultConfig
        config.projects = [project]
        config.accounts = [AccountConfig(name: "default", configDir: claudeDir.path)]
        let service = WorkspaceService(git: GitService(), claude: ClaudeService(),
                                       cmux: cmuxService, config: config)

        let snapshot = try await service.scan(project: project)

        // -- repos discovered, no errors anywhere
        XCTAssertEqual(Set(snapshot.repos.map(\.dirName)), ["r1", "r2"])
        XCTAssertEqual(snapshot.errors, [])

        // -- workspaces grouped by umbrella subdir name
        XCTAssertEqual(snapshot.workspaces.map(\.name).sorted(), ["alpha", "beta"])
        guard let alpha = snapshot.workspaces.first(where: { $0.name == "alpha" }),
              let beta = snapshot.workspaces.first(where: { $0.name == "beta" }) else {
            XCTFail("missing alpha/beta workspaces")
            return
        }
        XCTAssertEqual(alpha.umbrellaPath, umbrella)
        XCTAssertEqual(Set(alpha.repos.map(\.repo.dirName)), ["r1", "r2"])
        XCTAssertEqual(beta.repos.map(\.repo.dirName), ["r1"])
        // -- the parked worktree is listed under alpha's fold, not among its repos
        XCTAssertEqual(alpha.nestedWorktrees.map(\.entry.branch), ["feat/alpha-extra"])
        XCTAssertTrue(alpha.nestedWorktrees[0].entry.path.hasSuffix("/alpha/wt/r1-extra"))
        XCTAssertEqual(beta.nestedWorktrees, [])

        // -- stacking: alpha is a root, beta is stacked on alpha
        XCTAssertNil(alpha.parentName)
        XCTAssertEqual(beta.parentName, "alpha")

        // -- beta meta is relative to feat/alpha, NOT main
        let betaR1 = try XCTUnwrap(beta.repos.first)
        let betaMeta = try XCTUnwrap(betaR1.meta)
        XCTAssertEqual(betaMeta.baseBranch, "feat/alpha")
        XCTAssertEqual(betaMeta.ahead, 2)        // beta-only commits; would be 3 against main
        XCTAssertEqual(betaMeta.behind, 0)
        let alphaR1 = try XCTUnwrap(alpha.repos.first(where: { $0.repo.dirName == "r1" }))
        XCTAssertEqual(betaMeta.forkPoint, alphaR1.entry.head)

        // -- alpha meta is relative to main
        let alphaMeta = try XCTUnwrap(alphaR1.meta)
        XCTAssertEqual(alphaMeta.baseBranch, "main")
        XCTAssertEqual(alphaMeta.ahead, 1)

        // -- loose worktree gamma
        XCTAssertEqual(snapshot.loose.count, 1)
        let gamma = try XCTUnwrap(snapshot.loose.first)
        XCTAssertEqual(gamma.repo.dirName, "r1")
        XCTAssertEqual(gamma.entry.branch, "gamma")
        XCTAssertTrue(gamma.entry.path.hasSuffix("/.worktrees/gamma"))
        XCTAssertEqual(gamma.sessions, [])
        XCTAssertEqual(gamma.cmuxWorkspaces, [])

        // -- sessions attached to alpha only
        XCTAssertEqual(alpha.sessions.count, 1)
        XCTAssertEqual(alpha.sessions.first?.cwd, umbrella)
        XCTAssertEqual(alpha.sessions.first?.id, "x")
        XCTAssertEqual(alpha.sessions.first?.accountName, "default")
        XCTAssertEqual(alpha.liveProcesses, [])
        XCTAssertEqual(beta.sessions, [])

        // -- cmux matched to alpha only (current_directory inside the umbrella)
        XCTAssertEqual(alpha.cmuxWorkspaces,
                       [CmuxWorkspace(id: "cmux-1", title: "alpha", currentDirectory: umbrella + "/r1")])
        XCTAssertEqual(beta.cmuxWorkspaces, [])
    }

    // MARK: - degrade contract: scan never throws, failures accumulate in snapshot.errors

    func testScanRecordsCmuxFailureAsErrorAndStillReturnsWorkspaces() async throws {
        let base = try Fixture.tempDir("scan-cmux-fail").resolvingSymlinksInPath()
        let projectDir = base.appendingPathComponent("project")
        let wsRoot = base.appendingPathComponent("workspaces")
        try FileManager.default.createDirectory(at: projectDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: wsRoot, withIntermediateDirectories: true)

        let r1 = try Fixture.makeRepo(in: projectDir, name: "r1")
        try Fixture.addWorktree(repo: r1, branch: "feat/alpha", from: "main",
                                at: wsRoot.appendingPathComponent("alpha").appendingPathComponent("r1"))

        // cmux exits non-zero -> runOK throws GroveError.processFailed inside listWorkspaces.
        let mock = MockRunner(results: [ProcessResult(exitCode: 1, stdout: "", stderr: "cmux exploded")])
        let cmuxService = CmuxService(runner: mock, cmuxPath: "/opt/fake/cmux")

        var project = ProjectConfig(name: "scanproj", path: projectDir.path)
        project.workspacesRoot = wsRoot.path
        var config = GroveConfig.defaultConfig
        config.projects = [project]
        config.accounts = []
        let service = WorkspaceService(git: GitService(), claude: ClaudeService(),
                                       cmux: cmuxService, config: config)

        let snapshot = try await service.scan(project: project)

        // The failure is recorded, never thrown ...
        XCTAssertEqual(snapshot.errors.count, 1)
        XCTAssertTrue(snapshot.errors.first?.hasPrefix("cmux:") ?? false,
                      "cmux failure must be recorded as a 'cmux:' snapshot error, got: \(snapshot.errors)")
        // ... and the rest of the snapshot is still fully assembled.
        XCTAssertEqual(snapshot.repos.map(\.dirName), ["r1"])
        XCTAssertEqual(snapshot.workspaces.map(\.name), ["alpha"])
        XCTAssertEqual(snapshot.workspaces.first?.cmuxWorkspaces, [])
    }

    func testScanRecordsWorktreeListFailureAsError() async throws {
        let base = try Fixture.tempDir("scan-wt-fail").resolvingSymlinksInPath()
        let projectDir = base.appendingPathComponent("project")
        try FileManager.default.createDirectory(at: projectDir, withIntermediateDirectories: true)
        let r1 = try Fixture.makeRepo(in: projectDir, name: "r1")
        // Without a worktree of its own a repo is not asked for them at all.
        try Fixture.addWorktree(repo: r1, branch: "feat/x", from: "main", at: base.appendingPathComponent("wt"))

        // Repo discovery is filesystem-based, so r1 is still found; the FIRST
        // runner call is `git worktree list --porcelain`, which fails here ->
        // worktrees(repo:) throws -> scan degrades to errors.append.
        let gitMock = MockRunner(results: [ProcessResult(exitCode: 1, stdout: "", stderr: "boom")])
        let cmuxMock = MockRunner(results: [ProcessResult(exitCode: 0, stdout: "[]", stderr: "")])

        var project = ProjectConfig(name: "scanproj", path: projectDir.path)
        project.workspacesRoot = base.appendingPathComponent("workspaces").path
        var config = GroveConfig.defaultConfig
        config.projects = [project]
        config.accounts = []
        let service = WorkspaceService(git: GitService(runner: gitMock), claude: ClaudeService(),
                                       cmux: CmuxService(runner: cmuxMock, cmuxPath: "/opt/fake/cmux"),
                                       config: config)

        let snapshot = try await service.scan(project: project)

        XCTAssertEqual(snapshot.repos.map(\.dirName), ["r1"])
        XCTAssertEqual(snapshot.errors.count, 1)
        XCTAssertTrue(snapshot.errors.first?.hasPrefix("worktrees r1:") ?? false,
                      "worktree listing failure must be recorded as a 'worktrees r1:' snapshot error, got: \(snapshot.errors)")
        XCTAssertEqual(snapshot.workspaces.count, 0)
        XCTAssertEqual(snapshot.loose.count, 0)
    }

    // MARK: - what a scan costs

    /// Counts git's calls and lets them through.
    private final class CountingRunner: CommandRunning, @unchecked Sendable {
        private let lock = NSLock()
        private var recorded: [[String]] = []
        private let base = GitRunner()
        /// Args git is to refuse, as an older one would.
        var refusing: String?

        var calls: [[String]] { lock.withLock { recorded } }
        func reset() { lock.withLock { recorded = [] } }

        func run(_ executable: String, _ args: [String], cwd: String?, env: [String: String]?,
                 timeout: TimeInterval) async throws -> ProcessResult {
            lock.withLock { recorded.append(args) }
            if let refusing, args.contains(where: { $0.contains(refusing) }) {
                return ProcessResult(exitCode: 128, stdout: "", stderr: "fatal: unknown field name: \(refusing)")
            }
            return try await base.run(executable, args, cwd: cwd, env: env, timeout: timeout)
        }
    }

    /// A project of `workspaces` workspaces of one repo, the first of them holding `nested`
    /// worktrees below it, beside `idle` repos with no worktree at all.
    private func countedProject(workspaces: Int, nested: Int, idle: Int) throws
        -> (service: WorkspaceService, project: ProjectConfig, runner: CountingRunner, root: URL) {
        let base = try Fixture.tempDir("scan-cost").resolvingSymlinksInPath()
        let projectDir = base.appendingPathComponent("project")
        let wsRoot = base.appendingPathComponent("workspaces")
        try FileManager.default.createDirectory(at: projectDir, withIntermediateDirectories: true)
        let repo = try Fixture.makeRepo(in: projectDir, name: "app")
        // A repo with no worktree is a copy of this one, made before it has any.
        for index in 0..<idle {
            try FileManager.default.copyItem(at: repo, to: projectDir.appendingPathComponent("idle-\(index)"))
        }
        try Fixture.sh((0..<workspaces).map { index in
            let checkout = shellQuote(wsRoot.appendingPathComponent("ws-\(index)/app").path)
            return """
                git worktree add -q -b feat/ws-\(index) \(checkout) main && printf x > \(checkout)/ws-\(index).txt &&
                git -C \(checkout) add ws-\(index).txt && git -C \(checkout) commit -qm 'work \(index)'
                """
        }.joined(separator: " &&\n"), cwd: repo)
        try addNested(nested, to: repo, at: wsRoot.appendingPathComponent("ws-0/wt"))
        var project = ProjectConfig(name: "counted", path: projectDir.path)
        project.workspacesRoot = wsRoot.path
        var config = GroveConfig.defaultConfig
        config.projects = [project]
        config.accounts = []
        let runner = CountingRunner()
        let cmux = CmuxService(runner: MockRunner(results: []), cmuxPath: "/opt/fake/cmux")
        return (WorkspaceService(git: GitService(runner: runner), claude: ClaudeService(), cmux: cmux, config: config),
                project, runner, wsRoot)
    }

    /// `count` worktrees with a branch each, `agent-0` on `agent/0` and so on. git makes the first; the
    /// others are copies of it in git's own layout, the folder and what `.git/worktrees` keeps of it,
    /// for a fraction of the time. `git worktree list` reads them like the first.
    private func addNested(_ count: Int, to repo: URL, at folder: URL) throws {
        guard count > 0 else { return }
        let fm = FileManager.default, first = folder.appendingPathComponent("agent-0")
        try Fixture.addWorktree(repo: repo, branch: "agent/0", from: "feat/ws-0", at: first)
        let branches = (1..<max(1, count)).map { "create refs/heads/agent/\($0) refs/heads/feat/ws-0\n" }.joined()
        try Fixture.sh("printf %s \(shellQuote(branches)) | git update-ref --stdin", cwd: repo)
        for index in 1..<max(1, count) {
            let checkout = folder.appendingPathComponent("agent-\(index)")
            let kept = repo.appendingPathComponent(".git/worktrees/agent-\(index)")
            try fm.copyItem(at: first, to: checkout)
            try fm.copyItem(at: repo.appendingPathComponent(".git/worktrees/agent-0"), to: kept)
            try Data("gitdir: \(kept.path)\n".utf8).write(to: checkout.appendingPathComponent(".git"))
            try Data("\(checkout.path)/.git\n".utf8).write(to: kept.appendingPathComponent("gitdir"))
            try Data("ref: refs/heads/agent/\(index)\n".utf8).write(to: kept.appendingPathComponent("HEAD"))
        }
    }

    /// The guard on what a scan costs. One project here had 421 worktrees left by agents
    /// inside its workspaces, and five git calls for each of them made its scan two minutes
    /// long; a list has to cost the same however many there are.
    func testNestedWorktreesAddNoGitCalls() async throws {
        let few = try countedProject(workspaces: 3, nested: 1, idle: 0)
        let many = try countedProject(workspaces: 3, nested: 25, idle: 4)
        let fewListed = try await few.service.list(project: few.project)
        let manyListed = try await many.service.list(project: many.project)
        XCTAssertEqual(fewListed.workspaces[0].nestedWorktrees.count, 1)
        XCTAssertEqual(manyListed.workspaces[0].nestedWorktrees.count, 25)
        XCTAssertEqual(manyListed.workspaces[0].nestedWorktrees[0].entry.branch, "agent/0", "its path and branch are there")
        XCTAssertNil(manyListed.workspaces[0].nestedWorktrees[0].meta, "and its numbers are not")
        XCTAssertEqual(many.runner.calls.count, few.runner.calls.count, "\(many.runner.calls)")
        XCTAssertLessThanOrEqual(many.runner.calls.count, 5, "one repo with worktrees, however many: \(many.runner.calls)")
        XCTAssertFalse(many.runner.calls.contains { $0.contains { $0.contains("idle") } },
                       "a repo with no worktrees is not asked about them")
        XCTAssertFalse(many.runner.calls.contains { $0.contains("status") }, "the files are looked at after the list is up")

        many.runner.reset()
        let counted = manyListed.with(changeCounts: try await many.service.changeCounts(in: manyListed))
        XCTAssertEqual(many.runner.calls.count, 3, "one status for each of the workspaces' own checkouts")
        XCTAssertEqual(counted.workspaces.compactMap { $0.repos.first?.meta?.dirtyCount }, [0, 0, 0])
    }

    /// More workspaces cost no more calls either: branches are compared in one go, not in pairs.
    func testWorkspacesAddNoGitCallsToTheList() async throws {
        let few = try countedProject(workspaces: 2, nested: 0, idle: 0)
        let many = try countedProject(workspaces: 9, nested: 0, idle: 0)
        _ = try await few.service.list(project: few.project)
        let listed = try await many.service.list(project: many.project)
        XCTAssertEqual(listed.workspaces.compactMap { $0.repos.first?.meta?.ahead }, Array(repeating: 1, count: 9))
        XCTAssertEqual(many.runner.calls.count, few.runner.calls.count)
    }

    /// The numbers of a fold: read when it opens, for the worktrees in it.
    func testANestedFoldsNumbersAreReadWhenAsked() async throws {
        let made = try countedProject(workspaces: 1, nested: 3, idle: 0)
        let checkout = made.root.appendingPathComponent("ws-0/wt/agent-1")
        try Fixture.commit(repo: checkout, file: "own.txt", content: "1", message: "agent work")
        try "2".write(to: checkout.appendingPathComponent("new.txt"), atomically: true, encoding: .utf8)
        let listed = try await made.service.list(project: made.project)
        let nested = listed.workspaces[0].nestedWorktrees
        made.runner.reset()
        let numbers = try await made.service.numbers(of: nested, project: made.project)
        let changes = try await made.service.changeCounts(of: nested.map(\.entry))
        XCTAssertEqual(numbers.count, 3)
        let agent = try XCTUnwrap(numbers.first { $0.key.hasSuffix("agent-1") }?.value)
        XCTAssertEqual(agent.ahead, 2, "against the repo's base: the workspace's commit and its own")
        XCTAssertNil(agent.dirtyCount, "the files are looked at after")
        XCTAssertEqual(changes.first { $0.key.hasSuffix("agent-1") }?.value, 1)
        XCTAssertEqual(changes.first { $0.key.hasSuffix("agent-0") }?.value, 0)
        XCTAssertLessThanOrEqual(made.runner.calls.count, 5, "the base, the numbers in one call, a status each")
    }

    /// The same project read with a git that has no `%(ahead-behind)` (older than 2.41)
    /// comes out the same, call by call.
    func testAnOlderGitGivesTheSameScan() async throws {
        let made = try countedProject(workspaces: 3, nested: 2, idle: 1)
        // One stacked on another, and one on no branch.
        let repo = URL(fileURLWithPath: made.project.path).appendingPathComponent("app")
        let stacked = made.root.appendingPathComponent("ws-stacked/app")
        try Fixture.addWorktree(repo: repo, branch: "feat/stacked", from: "feat/ws-1", at: stacked)
        try Fixture.commit(repo: stacked, file: "s.txt", content: "s", message: "on top")
        let detached = made.root.appendingPathComponent("ws-detached/app")
        try Fixture.sh("git -C \(shellQuote(repo.path)) worktree add -q --detach \(shellQuote(detached.path)) feat/ws-2")
        // An integration branch ahead of main, so both comparisons of the base are made too.
        try Fixture.sh("git -C \(shellQuote(repo.path)) checkout -q -b dev")
        try Fixture.commit(repo: repo, file: "dev.txt", content: "d", message: "dev work")

        let now = try await made.service.scan(project: made.project)
        let fastCalls = made.runner.calls.count
        made.runner.reset()
        made.runner.refusing = "ahead-behind"
        let older = try await made.service.scan(project: made.project)
        XCTAssertGreaterThan(made.runner.calls.count, fastCalls, "fixture check: the other way was taken")
        XCTAssertEqual(older, now)
        let stackedMeta = try XCTUnwrap(now.workspaces.first { $0.name == "ws-stacked" })
        XCTAssertEqual(stackedMeta.parentName, "ws-1")
        XCTAssertEqual(stackedMeta.repos.first?.meta?.baseBranch, "feat/ws-1")
        XCTAssertEqual(stackedMeta.repos.first?.meta?.ahead, 1)
        let plain = try XCTUnwrap(now.workspaces.first { $0.name == "ws-0" }?.repos.first?.meta)
        XCTAssertEqual(plain.baseBranch, "dev")
        XCTAssertEqual([plain.ahead, plain.behind], [1, 1])
        XCTAssertEqual(now.workspaces.first { $0.name == "ws-detached" }?.repos.first?.meta?.ahead, 1)
    }

    /// Git that can't look into a checkout leaves its count unknown, not zero; and a list
    /// read again keeps the counts already known until it has new ones.
    func testAnUnknownCountIsNotAZero() async throws {
        let made = try countedProject(workspaces: 1, nested: 0, idle: 0)
        let checkout = made.root.appendingPathComponent("ws-0/app")
        try "2".write(to: checkout.appendingPathComponent("new.txt"), atomically: true, encoding: .utf8)
        let listed = try await made.service.list(project: made.project)
        XCTAssertNotNil(listed.workspaces[0].repos[0].meta)
        XCTAssertNil(listed.workspaces[0].repos[0].meta?.dirtyCount, "nobody has looked yet")
        let counted = listed.with(changeCounts: try await made.service.changeCounts(in: listed))
        XCTAssertEqual(counted.workspaces[0].repos[0].meta?.dirtyCount, 1)
        XCTAssertEqual(listed.keepingChangeCounts(of: counted).workspaces[0].repos[0].meta?.dirtyCount, 1)
        made.runner.refusing = "status"
        let refused = counted.with(changeCounts: try await made.service.changeCounts(in: counted))
        XCTAssertNil(refused.workspaces[0].repos[0].meta?.dirtyCount as Int?)
        XCTAssertFalse(renderSnapshotTree(refused).contains("✓"))
    }

    /// A cancelled scan is no scan: it throws instead of answering with a project that has
    /// nothing in it.
    func testACancelledScanThrows() async throws {
        let made = try countedProject(workspaces: 1, nested: 0, idle: 0)
        // The whole scan, and the list alone, which is shown before the rest of it.
        let looks: [@Sendable () async throws -> ProjectSnapshot] = [
            { try await made.service.scan(project: made.project) },
            { try await made.service.list(project: made.project) },
        ]
        for look in looks {
            let scan = Task {
                while !Task.isCancelled { await Task.yield() }
                return try await look()
            }
            scan.cancel()
            switch await scan.result {
            case .success(let snapshot): XCTFail("answered with \(snapshot.workspaces.count) workspaces")
            case .failure(let error): XCTAssertTrue(error is CancellationError, "got \(error)")
            }
        }
    }

    // MARK: - live processes: listed once per scan, filtered per path

    func testScanListsLiveProcessesOncePerScanAndAttachesByCwd() async throws {
        let base = try Fixture.tempDir("scan-live").resolvingSymlinksInPath()
        let fm = FileManager.default
        let projectDir = base.appendingPathComponent("project")
        let wsRoot = base.appendingPathComponent("workspaces")
        let claudeDir = base.appendingPathComponent("claude-account")
        try fm.createDirectory(at: projectDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: wsRoot, withIntermediateDirectories: true)

        // One workspace AND one loose worktree: two distinct attach sites, so a
        // per-site re-listing regression would double the validator call count.
        let r1 = try Fixture.makeRepo(in: projectDir, name: "r1")
        let alphaR1 = wsRoot.appendingPathComponent("alpha").appendingPathComponent("r1")
        try Fixture.addWorktree(repo: r1, branch: "feat/alpha", from: "main", at: alphaR1)
        try Fixture.addWorktree(repo: r1, branch: "gamma", from: "main",
                                at: r1.appendingPathComponent(".worktrees").appendingPathComponent("gamma"))

        // One live-process record whose cwd lies inside the alpha umbrella.
        let sessionsDir = claudeDir.appendingPathComponent("sessions")
        try fm.createDirectory(at: sessionsDir, withIntermediateDirectories: true)
        try #"{"pid":4242,"sessionId":"live-1","cwd":"\#(alphaR1.path)","status":"busy"}"#
            .write(to: sessionsDir.appendingPathComponent("4242.json"), atomically: true, encoding: .utf8)

        let claude = ClaudeService()
        var validatorCalls = 0
        claude.processValidator = { _ in
            validatorCalls += 1
            return true
        }

        let cmuxMock = MockRunner(results: [ProcessResult(exitCode: 0, stdout: "[]", stderr: "")])
        var project = ProjectConfig(name: "scanproj", path: projectDir.path)
        project.workspacesRoot = wsRoot.path
        var config = GroveConfig.defaultConfig
        config.projects = [project]
        config.accounts = [AccountConfig(name: "default", configDir: claudeDir.path)]
        let service = WorkspaceService(git: GitService(), claude: claude,
                                       cmux: CmuxService(runner: cmuxMock, cmuxPath: "/opt/fake/cmux"),
                                       config: config)

        let snapshot = try await service.scan(project: project)

        XCTAssertEqual(snapshot.errors, [])
        XCTAssertEqual(validatorCalls, 1,
                       "liveProcesses is path-independent and must be listed exactly once per scan, " +
                       "not re-listed per workspace/loose worktree")

        // The single snapshot is filtered per path: attached to alpha, not to gamma.
        let alpha = try XCTUnwrap(snapshot.workspaces.first(where: { $0.name == "alpha" }))
        XCTAssertEqual(alpha.liveProcesses,
                       [LiveProcess(pid: 4242, sessionId: "live-1", cwd: alphaR1.path,
                                    status: "busy", accountName: "default", configDir: claudeDir.path)])
        let gamma = try XCTUnwrap(snapshot.loose.first)
        XCTAssertEqual(gamma.liveProcesses, [])
    }
}
