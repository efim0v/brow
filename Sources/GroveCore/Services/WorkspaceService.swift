// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Foundation

// MARK: - Snapshot model

public struct WorkspaceRepoState: Sendable, Codable {
    public let repo: RepoInfo
    public let entry: WorktreeEntry
    public let meta: WorktreeMeta?
    public let scanError: String?

    public init(repo: RepoInfo, entry: WorktreeEntry, meta: WorktreeMeta?, scanError: String?) {
        self.repo = repo
        self.entry = entry
        self.meta = meta
        self.scanError = scanError
    }
}

public struct FeatureWorkspace: Sendable {
    public let name: String
    public let umbrellaPath: String
    /// The workspace's own checkouts: one worktree per repo, DIRECTLY under the
    /// umbrella (`<umbrella>/<repo>`).
    public let repos: [WorkspaceRepoState]
    /// Worktrees registered DEEPER under the umbrella — `<umbrella>/wt/<x>`,
    /// `<umbrella>/wt-spec/<y>` — the ones agent workflows and hand-made `git
    /// worktree add` leave behind. They belong to the workspace's area, not to its
    /// repo row: one workspace here carried 28 of them, and drawn as repo chips they
    /// were 32 unreadable slivers on one line. Listed under their own fold.
    public let nestedWorktrees: [WorkspaceRepoState]
    /// Stacking parent; nil = forked from base. DERIVED from git, never stored.
    public let parentName: String?
    public let sessions: [ClaudeSession]
    public let liveProcesses: [LiveProcess]
    public let cmuxWorkspaces: [CmuxWorkspace]

    public init(name: String, umbrellaPath: String, repos: [WorkspaceRepoState],
                nestedWorktrees: [WorkspaceRepoState] = [],
                parentName: String?, sessions: [ClaudeSession],
                liveProcesses: [LiveProcess], cmuxWorkspaces: [CmuxWorkspace]) {
        self.name = name
        self.umbrellaPath = umbrellaPath
        self.repos = repos
        self.nestedWorktrees = nestedWorktrees
        self.parentName = parentName
        self.sessions = sessions
        self.liveProcesses = liveProcesses
        self.cmuxWorkspaces = cmuxWorkspaces
    }
}

public struct LooseWorktree: Sendable {
    public let repo: RepoInfo
    public let entry: WorktreeEntry
    public let meta: WorktreeMeta?
    public let sessions: [ClaudeSession]
    public let liveProcesses: [LiveProcess]
    public let cmuxWorkspaces: [CmuxWorkspace]

    public init(repo: RepoInfo, entry: WorktreeEntry, meta: WorktreeMeta?,
                sessions: [ClaudeSession], liveProcesses: [LiveProcess],
                cmuxWorkspaces: [CmuxWorkspace]) {
        self.repo = repo
        self.entry = entry
        self.meta = meta
        self.sessions = sessions
        self.liveProcesses = liveProcesses
        self.cmuxWorkspaces = cmuxWorkspaces
    }
}

public struct ProjectSnapshot: Sendable {
    public let project: ProjectConfig
    public let repos: [RepoInfo]
    public let workspaces: [FeatureWorkspace]
    public let loose: [LooseWorktree]
    public let errors: [String]

    public init(project: ProjectConfig, repos: [RepoInfo], workspaces: [FeatureWorkspace],
                loose: [LooseWorktree], errors: [String]) {
        self.project = project
        self.repos = repos
        self.workspaces = workspaces
        self.loose = loose
        self.errors = errors
    }
}

extension LooseWorktree {
    /// Nothing of anyone's is in it: no session, nothing running, no cmux workspace. What an
    /// agent or a script made and left.
    public var isQuiet: Bool { sessions.isEmpty && liveProcesses.isEmpty && cmuxWorkspaces.isEmpty }
}

public extension ProjectSnapshot {
    /// The cmux workspaces in any of its folders, each once.
    var cmuxWorkspaces: [CmuxWorkspace] {
        (workspaces.flatMap(\.cmuxWorkspaces) + loose.flatMap(\.cmuxWorkspaces)).reduce(into: []) { all, workspace in
            if !all.contains(workspace) { all.append(workspace) }
        }
    }

    /// A checkout the panel shows with its numbers.
    internal struct Numbered {
        let repo: RepoInfo
        let entry: WorktreeEntry
        let meta: WorktreeMeta
    }

    internal var numbered: [Numbered] {
        workspaces.flatMap(\.repos).compactMap { state in
            state.meta.map { Numbered(repo: state.repo, entry: state.entry, meta: $0) }
        } + loose.compactMap { worktree in
            worktree.meta.map { Numbered(repo: worktree.repo, entry: worktree.entry, meta: $0) }
        }
    }

    /// With the counts of changed files of `previous` where this one has none yet: a scan
    /// that starts again must not take the marks off the rows until it gets to them.
    func keepingChangeCounts(of previous: ProjectSnapshot) -> ProjectSnapshot {
        let known = Dictionary(previous.numbered.map { ($0.entry.path, $0.meta.dirtyCount) }, uniquingKeysWith: { $1 })
        return mapMetas { path, meta in
            meta.dirtyCount == nil ? meta.with(dirtyCount: known[path] ?? nil) : meta
        }
    }

    /// With the counts of changed files read since (`WorkspaceService.changeCounts(in:)`).
    func with(changeCounts counts: [String: Int?]) -> ProjectSnapshot {
        mapMetas { path, meta in counts[path].map { meta.with(dirtyCount: $0) } ?? meta }
    }

    /// The same project with each checkout's numbers put through `change`.
    internal func mapMetas(_ change: (String, WorktreeMeta) -> WorktreeMeta) -> ProjectSnapshot {
        ProjectSnapshot(project: project, repos: repos, workspaces: workspaces.map { workspace in
            FeatureWorkspace(name: workspace.name, umbrellaPath: workspace.umbrellaPath, repos: workspace.repos.map { state in
                WorkspaceRepoState(repo: state.repo, entry: state.entry,
                                   meta: state.meta.map { change(state.entry.path, $0) }, scanError: state.scanError)
            }, nestedWorktrees: workspace.nestedWorktrees, parentName: workspace.parentName, sessions: workspace.sessions,
               liveProcesses: workspace.liveProcesses, cmuxWorkspaces: workspace.cmuxWorkspaces)
        }, loose: loose, errors: errors).mapLoose { worktree in worktree.meta.map { change(worktree.entry.path, $0) } }
    }

    internal func mapLoose(_ meta: (LooseWorktree) -> WorktreeMeta?) -> ProjectSnapshot {
        ProjectSnapshot(project: project, repos: repos, workspaces: workspaces, loose: loose.map { worktree in
            LooseWorktree(repo: worktree.repo, entry: worktree.entry, meta: meta(worktree), sessions: worktree.sessions,
                          liveProcesses: worktree.liveProcesses, cmuxWorkspaces: worktree.cmuxWorkspaces)
        }, errors: errors)
    }
}

public struct CreatedArtifact: Sendable {
    public let repoPath: String
    public let worktreePath: String
    public let branch: String
    public let branchWasCreated: Bool

    public init(repoPath: String, worktreePath: String, branch: String, branchWasCreated: Bool) {
        self.repoPath = repoPath
        self.worktreePath = worktreePath
        self.branch = branch
        self.branchWasCreated = branchWasCreated
    }
}

public struct CreationReport: Sendable {
    public let artifacts: [CreatedArtifact]
    public let logLines: [String]
    public let failure: String?

    public init(artifacts: [CreatedArtifact], logLines: [String], failure: String?) {
        self.artifacts = artifacts
        self.logLines = logLines
        self.failure = failure
    }
}

// MARK: - Parent resolution (pure)

/// Deepest fork point wins; on equal depth the alphabetically first name wins.
public func resolveParentName(candidates: [(name: String, depth: Int)]) -> String? {
    candidates
        .sorted { lhs, rhs in
            if lhs.depth != rhs.depth { return lhs.depth > rhs.depth }
            return lhs.name < rhs.name
        }
        .first?.name
}

// MARK: - WorkspaceService

public struct WorkspaceService: Sendable {
    let git: GitService
    let claude: ClaudeService
    let cmux: CmuxService
    let config: GroveConfig

    public init(git: GitService, claude: ClaudeService, cmux: CmuxService, config: GroveConfig) {
        self.git = git
        self.claude = claude
        self.cmux = cmux
        self.config = config
    }

    public func workspacesRoot(for project: ProjectConfig) -> String {
        let raw = project.workspacesRoot
            ?? config.workspacesRootTemplate.replacingOccurrences(of: "{project}", with: project.name)
        return expandTilde(raw)
    }

    /// Foundation-canonical form of a path so comparisons survive macOS
    /// /var -> /private/var symlinks (see canonicalPath in Paths.swift).
    private func canonical(_ path: String) -> String {
        canonicalPath(path)
    }

    /// Result of listing one repo's worktrees inside the scan task group.
    ///
    /// WORKAROUND (Swift 6.3.2 release builds): this used to be the bare tuple
    /// `(RepoInfo, [WorktreeEntry], String?)` with the child task returning
    /// `(repo, try await git.worktrees(repo: repo), nil)` inside a do/catch.
    /// Under -O that exact closure shape is miscompiled: the child's future
    /// result is silently dropped (scan saw ZERO worktrees -> zero workspaces)
    /// and the CLI intermittently aborts with
    /// "libc++abi: Pure virtual function called!" in
    /// swift::AsyncTask::completeFuture. Reproduced with a pure-Swift
    /// CommandRunning stub (no Process/AsyncStream involved), so the trigger is
    /// the closure/result shape, not ProcessRunner. A named Sendable result
    /// struct + hoisting the awaited call into a local avoids the broken
    /// codegen. Regression-covered by ScanWorktreeCollectionTests (release CI).
    struct WorktreeScanResult: Sendable {
        let repo: RepoInfo
        let entries: [WorktreeEntry]
        let error: String?
    }

    /// Whether git has worktrees of this repo written down, beside its main checkout. Read
    /// from the folder git keeps them in: most repositories of most projects have none, and
    /// there is then nothing to ask git about them.
    static func hasLinkedWorktrees(_ repo: RepoInfo) -> Bool {
        let entries = try? FileManager.default.contentsOfDirectory(atPath: repo.path + "/.git/worktrees")
        return entries?.contains { !$0.hasPrefix(".") } ?? false
    }

    /// Lists worktrees of every repo in parallel. Failures degrade to error
    /// strings ("worktrees <dir>: <error>"), never throw.
    func collectWorktrees(repos: [RepoInfo]) async -> (byRepo: [RepoInfo: [WorktreeEntry]], errors: [String]) {
        let git = self.git
        var byRepo: [RepoInfo: [WorktreeEntry]] = [:]
        var errors: [String] = []
        await withTaskGroup(of: WorktreeScanResult.self) { group in
            for repo in repos {
                group.addTask {
                    do {
                        let entries = try await git.worktrees(repo: repo)
                        return WorktreeScanResult(repo: repo, entries: entries, error: nil)
                    } catch {
                        return WorktreeScanResult(repo: repo, entries: [], error: String(describing: error))
                    }
                }
            }
            for await result in group {
                byRepo[result.repo] = result.entries
                if let error = result.error {
                    errors.append("worktrees \(result.repo.dirName): \(error)")
                }
            }
        }
        return (byRepo, errors)
    }

    /// Everything there is to know about a project: `list`, then the changed files and
    /// where each branch left its base. For the command line, which prints it all at once;
    /// the panel shows `list` first.
    public func scan(project: ProjectConfig) async throws -> ProjectSnapshot {
        let listed = try await list(project: project)
        let counted = listed.with(changeCounts: try await changeCounts(in: listed))
        let git = self.git
        var forks: [String: ForkPoint] = [:]
        await withTaskGroup(of: ForkPoint.self) { group in
            for state in counted.numbered {
                group.addTask {
                    let fork = await git.forkPoint(repoPath: state.repo.path, of: state.entry.branch ?? state.entry.head,
                                                   from: state.meta.baseBranch)
                    return ForkPoint(path: state.entry.path, commit: fork?.commit, date: fork?.date)
                }
            }
            for await fork in group { forks[fork.path] = fork }
        }
        try Task.checkCancellation()
        return counted.mapMetas { path, meta in
            forks[path].map { meta.with(forkPoint: $0.commit, forkDate: $0.date) } ?? meta
        }
    }

    /// Named for the same reason as `WorktreeScanResult`.
    private struct ForkPoint: Sendable {
        let path: String
        let commit: String?
        let date: Date?
    }

    /// A project's repos, its workspaces and worktrees with their branches, sessions and
    /// distances — everything but the files changed in each (`changeCounts(in:)`), which take
    /// longer than the rest together. A worktree nested in a workspace is its path and its
    /// branch: agents leave them by the hundred, and their numbers are read when their fold
    /// is opened (`numbers(of:project:)`).
    ///
    /// A failure is a line in the snapshot's `errors`. Throws only `CancellationError`: half
    /// a scan is not a smaller project.
    ///
    /// `knownCmux`: cmux's workspaces as they were last seen, taken in place of asking it,
    /// where nobody is looking. Asking cmux may bring up the system's question whether Brow
    /// may control it, which must not greet the user at launch.
    public func list(project: ProjectConfig, knownCmux: [CmuxWorkspace]? = nil) async throws -> ProjectSnapshot {
        async let surroundings = surroundings(knownCmux: knownCmux)
        var errors: [String] = []
        let git = self.git
        let root = canonical(workspacesRoot(for: project))
        let rootPrefix = root.hasSuffix("/") ? root : root + "/"
        let projectPath = canonical(project.path)

        // The workspaces root is excluded from discovery (spec §2): worktree
        // checkouts inside it must never be mistaken for project repos.
        let repos = await git.discoverRepos(projectPath: projectPath,
                                            scanDepth: project.scanDepth,
                                            excluded: Set(project.excludedRepos).union([root]))
        let (worktreesByRepo, worktreeErrors) = await collectWorktrees(repos: repos.filter(Self.hasLinkedWorktrees))
        errors.append(contentsOf: worktreeErrors)

        // Classify non-main worktrees: under workspaces root -> feature workspace member
        // (grouped by umbrella subdir name); anything else -> loose.
        struct Member {
            let repo: RepoInfo
            let entry: WorktreeEntry
            /// Deeper than `<umbrella>/<dir>`: a worktree parked inside the workspace.
            let nested: Bool
        }
        var membersByName: [String: [Member]] = [:]
        var looseMembers: [Member] = []
        for repo in repos {
            for entry in worktreesByRepo[repo] ?? [] where !entry.isMain {
                let path = canonical(entry.path)
                if path.hasPrefix(rootPrefix) {
                    let components = path.dropFirst(rootPrefix.count).split(separator: "/")
                    let name = components.first.map(String.init) ?? ""
                    if name.isEmpty { continue }
                    membersByName[name, default: []].append(Member(repo: repo, entry: entry,
                                                                  nested: components.count > 2))
                } else {
                    looseMembers.append(Member(repo: repo, entry: entry, nested: false))
                }
            }
        }

        // Each repo's base (override -> origin/HEAD -> main/master/dev), and which of the
        // workspaces' own checkouts build on which.
        let names = membersByName.keys.sorted()
        var directByRepo: [RepoInfo: [(workspace: String, entry: WorktreeEntry)]] = [:]
        for name in names {
            for member in membersByName[name] ?? [] where !member.nested {
                directByRepo[member.repo, default: []].append((name, member.entry))
            }
        }
        var baseByRepo: [RepoInfo: String] = [:]
        var stackingByRepo: [RepoInfo: [String: [(tip: String, depth: Int)]]] = [:]
        await withTaskGroup(of: RepoBase.self) { group in
            for repo in Set(directByRepo.keys).union(looseMembers.map(\.repo)) {
                let tips = (directByRepo[repo] ?? []).filter { $0.entry.branch != nil }.map(\.entry.head)
                let override = project.baseBranchOverrides[repo.dirName]
                group.addTask {
                    let base = await git.baseBranch(repo: repo, override: override)
                    let stacking = await git.stacking(repoPath: repo.path, tips: tips, base: base)
                    return RepoBase(repo: repo, base: base, stacking: stacking)
                }
            }
            for await found in group {
                baseByRepo[found.repo] = found.base
                stackingByRepo[found.repo] = found.stacking
            }
        }

        // Stacking: B is stacked on A when, in a shared repo, B's history contains
        // commits that are A's OWN — merge-base(B, A) lies off `base` (base does not
        // contain it) and is not B's own tip (merge-base is symmetric; the tip check
        // rejects the reverse direction — an ancestor is not a child). Depth = the
        // commits off base up to that merge base.
        //
        // NOT "merge-base(B, A) differs from merge-base(B, base)": two workspaces
        // forked from base at different times share a merge-base that IS on base
        // (the older fork point), and that differs from the younger one's own fork
        // point — so three siblings read as a staircase, each "stacked" on the one
        // forked before it. A candidate whose branch has since been merged into
        // base drops out the same way: nothing of it is off base any more.
        var parentByName: [String: String] = [:]
        for childName in names {
            var candidates: [(name: String, depth: Int)] = []
            for member in membersByName[childName] ?? [] where !member.nested && member.entry.branch != nil {
                for shared in stackingByRepo[member.repo]?[member.entry.head] ?? [] {
                    for candidate in names where candidate != childName {
                        let first = directByRepo[member.repo]?.first { $0.workspace == candidate }?.entry
                        guard first?.branch != nil, first?.head == shared.tip else { continue }
                        candidates.append((name: candidate, depth: shared.depth))
                    }
                }
            }
            if let parent = resolveParentName(candidates: candidates) {
                parentByName[childName] = parent
            }
        }

        // What each checkout is measured against: the parent's branch when its workspace is
        // stacked, the repo's base otherwise.
        var measured: [RepoInfo: [(entry: WorktreeEntry, base: String)]] = [:]
        for (repo, direct) in directByRepo {
            let base = baseByRepo[repo] ?? "main"
            measured[repo] = direct.map { name, entry in
                let parentBranch = parentByName[name].flatMap { parent in
                    direct.first { $0.workspace == parent }?.entry.branch
                }
                return (entry, parentBranch ?? base)
            }
        }

        let around = await surroundings
        if let error = around.cmuxError { errors.append(error) }
        let loose = looseMembers.sorted(by: { $0.entry.path < $1.entry.path }).map { member in
            attaching(around, to: LooseWorktree(repo: member.repo, entry: member.entry, meta: nil, sessions: [],
                                                liveProcesses: [], cmuxWorkspaces: []))
        }
        // A worktree no session ran in and nothing runs in is one line of a count, not a
        // row with its numbers: no git for it. A project can hold a hundred of them.
        for worktree in loose where !worktree.isQuiet {
            measured[worktree.repo, default: []].append((worktree.entry, baseByRepo[worktree.repo] ?? "main"))
        }
        var metas: [String: WorktreeMeta] = [:]
        await withTaskGroup(of: [String: WorktreeMeta].self) { group in
            for (repo, worktrees) in measured {
                group.addTask { await git.metas(repoPath: repo.path, worktrees: worktrees) }
            }
            for await found in group { metas.merge(found) { $1 } }
        }

        let workspaces = names.map { name in
            var repoStates: [WorkspaceRepoState] = []
            var nestedStates: [WorkspaceRepoState] = []
            let members = (membersByName[name] ?? []).sorted {
                ($0.repo.dirName, $0.entry.path) < ($1.repo.dirName, $1.entry.path)
            }
            for member in members {
                let state = WorkspaceRepoState(repo: member.repo, entry: member.entry,
                                               meta: member.nested ? nil : metas[member.entry.path], scanError: nil)
                if member.nested { nestedStates.append(state) } else { repoStates.append(state) }
            }
            return attaching(around, to: FeatureWorkspace(name: name, umbrellaPath: rootPrefix + name, repos: repoStates,
                                                          nestedWorktrees: nestedStates, parentName: parentByName[name],
                                                          sessions: [], liveProcesses: [], cmuxWorkspaces: []))
        }
        try Task.checkCancellation()
        return ProjectSnapshot(project: project, repos: repos, workspaces: workspaces, loose: loose, errors: errors)
            .mapLoose { $0.isQuiet ? nil : metas[$0.entry.path] }
    }

    /// Named for the same reason as `WorktreeScanResult`.
    private struct RepoBase: Sendable {
        let repo: RepoInfo
        let base: String
        let stacking: [String: [(tip: String, depth: Int)]]
    }

    // MARK: - Changed files

    private struct ChangeCount: Sendable {
        let path: String
        let count: Int?
    }

    private func countChanges(at paths: [String]) async -> [String: Int?] {
        let git = self.git
        var counts: [String: Int?] = [:]
        await withTaskGroup(of: ChangeCount.self) { group in
            for path in paths {
                // Behind every listing still to come (`ProcessLimiter`).
                group.addTask(priority: .utility) {
                    let count = await git.dirtyCount(worktreePath: path)
                    return ChangeCount(path: path, count: count)
                }
            }
            for await found in group { counts.updateValue(found.count, forKey: found.path) }
        }
        return counts
    }

    /// The files changed in each checkout `snapshot` shows numbers for, by its path; nil for
    /// one git would not say it of. For `ProjectSnapshot.with(changeCounts:)`, of whichever
    /// snapshot is shown by the time they are counted.
    public func changeCounts(in snapshot: ProjectSnapshot) async throws -> [String: Int?] {
        try await changeCounts(of: snapshot.numbered.map(\.entry))
    }

    /// The same for these checkouts.
    public func changeCounts(of checkouts: [WorktreeEntry]) async throws -> [String: Int?] {
        let counts = await countChanges(at: checkouts.map(\.path))
        try Task.checkCancellation()
        return counts
    }

    /// The distances of worktrees nested in a workspace, by path, for the fold that lists
    /// them; the files changed in them (`changeCounts(of:)`) take longer and come after. The
    /// repos' bases are read again: a fold can be opened long after the scan.
    public func numbers(of nested: [WorkspaceRepoState], project: ProjectConfig) async throws -> [String: WorktreeMeta] {
        let git = self.git
        var metas: [String: WorktreeMeta] = [:]
        await withTaskGroup(of: [String: WorktreeMeta].self) { group in
            for (repo, states) in Dictionary(grouping: nested, by: \.repo) {
                let override = project.baseBranchOverrides[repo.dirName]
                let entries = states.map(\.entry)
                group.addTask {
                    let base = await git.baseBranch(repo: repo, override: override)
                    return await git.metas(repoPath: repo.path, worktrees: entries.map { ($0, base) })
                }
            }
            for await found in group { metas.merge(found) { $1 } }
        }
        try Task.checkCancellation()
        return metas
    }

    // MARK: - Sessions

    /// What runs on this Mac now, wherever it is: read once for any number of projects.
    public struct Surroundings: Sendable {
        let live: [LiveProcess]
        let cmux: [CmuxWorkspace]
        /// Why cmux could not be asked, as the snapshot's `errors` say it.
        let cmuxError: String?
    }

    public func surroundings(knownCmux: [CmuxWorkspace]? = nil) async -> Surroundings {
        // ONE liveness snapshot, from the single source of truth (file records ∪ process
        // table). Filtered per path by the session's id membership OR its cwd, since
        // resumed table entries carry an id but no cwd, while fresh ones carry a cwd but
        // no id.
        let live = claude.allLiveProcesses(accounts: config.accounts)
        if let knownCmux { return Surroundings(live: live, cmux: knownCmux, cmuxError: nil) }
        do {
            return Surroundings(live: live, cmux: try await cmux.listWorkspaces(), cmuxError: nil)
        } catch {
            return Surroundings(live: live, cmux: [], cmuxError: Self.cmuxErrorPrefix + "\(error)")
        }
    }

    private static let cmuxErrorPrefix = "cmux: "

    /// `snapshot` with its sessions, live processes and cmux workspaces read again, and
    /// nothing else: no git.
    public func attaching(_ around: Surroundings, to snapshot: ProjectSnapshot) -> ProjectSnapshot {
        ProjectSnapshot(project: snapshot.project, repos: snapshot.repos,
                        workspaces: snapshot.workspaces.map { attaching(around, to: $0) },
                        loose: snapshot.loose.map { attaching(around, to: $0) },
                        errors: snapshot.errors.filter { !$0.hasPrefix(Self.cmuxErrorPrefix) }
                            + [around.cmuxError].compactMap { $0 })
    }

    private func attaching(_ around: Surroundings, to workspace: FeatureWorkspace) -> FeatureWorkspace {
        let umbrella = workspace.umbrellaPath
        let sessions = claude.sessions(for: umbrella, accounts: config.accounts)
        let ids = Set(sessions.map(\.id))
        let live = around.live.filter { process in
            if !process.sessionId.isEmpty && ids.contains(process.sessionId) { return true }
            let cwd = canonical(process.cwd)
            return !process.cwd.isEmpty && (cwd == umbrella || cwd.hasPrefix(umbrella + "/"))
        }.map { attributeAccount($0, sessions: sessions) }
        return FeatureWorkspace(name: workspace.name, umbrellaPath: umbrella, repos: workspace.repos,
                                nestedWorktrees: workspace.nestedWorktrees, parentName: workspace.parentName,
                                sessions: sessions, liveProcesses: live,
                                cmuxWorkspaces: around.cmux.filter { $0.isIn(umbrella, deep: true) })
    }

    private func attaching(_ around: Surroundings, to worktree: LooseWorktree) -> LooseWorktree {
        let cwd = canonical(worktree.entry.path)
        let sessions = claude.sessions(for: cwd, accounts: config.accounts)
        let ids = Set(sessions.map(\.id))
        let live = around.live.filter { process in
            (!process.sessionId.isEmpty && ids.contains(process.sessionId)) || canonical(process.cwd) == cwd
        }.map { attributeAccount($0, sessions: sessions) }
        // cmux matching for loose worktrees: exact directory equality (spec §2:
        // all Claude/cmux actions are available for loose worktrees too).
        return LooseWorktree(repo: worktree.repo, entry: worktree.entry, meta: worktree.meta, sessions: sessions,
                             liveProcesses: live,
                             cmuxWorkspaces: around.cmux.filter { $0.isIn(cwd, deep: false) })
    }

    /// A table-derived LiveProcess carries no account (ps can't tell which). Attribute
    /// it to the account of a matching session in its container (by id, else the
    /// container's first session) so per-account live counts include it.
    private func attributeAccount(_ p: LiveProcess, sessions: [ClaudeSession]) -> LiveProcess {
        guard p.accountName.isEmpty else { return p }
        let account = sessions.first { $0.id == p.sessionId }?.accountName
            ?? sessions.first?.accountName ?? ""
        return LiveProcess(pid: p.pid, sessionId: p.sessionId, cwd: p.cwd,
                           status: p.status, accountName: account, startedAt: p.startedAt, configDir: p.configDir)
    }

    // MARK: - Creation

    public func createWorkspace(project: ProjectConfig, name: String, branch: String,
                                repos: [RepoInfo], forkFrom parent: FeatureWorkspace?,
                                startPointOverrides: [String: String] = [:]) async -> CreationReport {
        var logLines: [String] = []
        var artifacts: [CreatedArtifact] = []
        let fm = FileManager.default

        // 1. Validate the name BEFORE touching the filesystem or git.
        guard name.range(of: "^[A-Za-z0-9._-]+$", options: .regularExpression) != nil else {
            return CreationReport(artifacts: [], logLines: ["invalid workspace name: \(name)"],
                                  failure: GroveError.invalidWorkspaceName(name).description)
        }

        // The picture this was asked from may be older than the disk: the repos have to be
        // there, and the parent is on whatever branch its checkouts are on now.
        for repo in repos where !fm.fileExists(atPath: repo.path) {
            return CreationReport(artifacts: [], logLines: ["no repository at \(repo.path)"],
                                  failure: "\(repo.dirName) is not at \(repo.path) any more")
        }
        var parentBranches: [String: String] = [:]
        for state in parent?.repos ?? [] where repos.contains(where: { $0.path == state.repo.path })
            && startPointOverrides[state.repo.dirName] == nil {
            guard fm.fileExists(atPath: state.entry.path) else {
                return CreationReport(artifacts: [], logLines: ["no checkout at \(state.entry.path)"],
                                      failure: "\(parent?.name ?? "the parent") has no checkout of \(state.repo.dirName) any more")
            }
            let branch = await git.checkedOutBranch(at: state.entry.path)
            // In the middle of a rebase, say. Starting from the base instead would leave out
            // the parent's work and look like a success.
            if branch == nil, let shown = state.entry.branch {
                return CreationReport(artifacts: [], logLines: ["\(state.entry.path) is on no branch, it was on \(shown)"],
                                      failure: "\(parent?.name ?? "the parent")'s checkout of \(state.repo.dirName) is on no branch now "
                                          + "(a rebase, or a detached HEAD). Put it back on one, or choose another start point.")
            }
            parentBranches[state.repo.path] = branch
        }

        let root = workspacesRoot(for: project)
        let umbrella = (root as NSString).appendingPathComponent(name)

        // 2. The umbrella must not already host a workspace (checked BEFORE any git op).
        //    A directory entry inside the umbrella means an existing workspace -> refuse.
        //    A stray plain FILE does not constitute a workspace; git itself will refuse
        //    to overwrite it when adding the worktree for that repo.
        var isDir: ObjCBool = false
        if fm.fileExists(atPath: umbrella, isDirectory: &isDir) {
            if !isDir.boolValue {
                return CreationReport(artifacts: [], logLines: ["a file exists at \(umbrella)"],
                                      failure: GroveError.workspaceExists(umbrella).description)
            }
            let entries = (try? fm.contentsOfDirectory(atPath: umbrella)) ?? []
            for entry in entries {
                var entryIsDir: ObjCBool = false
                let entryPath = (umbrella as NSString).appendingPathComponent(entry)
                if fm.fileExists(atPath: entryPath, isDirectory: &entryIsDir), entryIsDir.boolValue {
                    return CreationReport(artifacts: [], logLines: ["umbrella already contains \(entry)/"],
                                          failure: GroveError.workspaceExists(umbrella).description)
                }
            }
        } else {
            do {
                try fm.createDirectory(atPath: umbrella, withIntermediateDirectories: true)
            } catch {
                return CreationReport(artifacts: [], logLines: [],
                                      failure: "cannot create \(umbrella): \(error.localizedDescription)")
            }
        }
        logLines.append("umbrella: \(umbrella)")

        // 3. Sequentially add one worktree per repo; stop on the first failure.
        for repo in repos {
            let base = await git.baseBranch(repo: repo, override: project.baseBranchOverrides[repo.dirName])
            var startPoint = base
            if let parentBranch = parentBranches[repo.path] { startPoint = parentBranch }
            // startPointOverrides[dirName] takes highest precedence over both
            // the base branch and any stacking-parent branch.
            if let override = startPointOverrides[repo.dirName] {
                startPoint = override
            }
            let worktreePath = (umbrella as NSString).appendingPathComponent(repo.dirName)
            let exists = await git.branchExists(repoPath: repo.path, branch)
            let createBranch = !exists
            // A start point git cannot resolve goes in as origin/<name> when origin has
            // that branch (see resolveStartPoint), otherwise as typed: git then rejects
            // it, or makes up a local branch of that name from another remote.
            var unresolvedStartPoint: String?
            if createBranch {
                if let resolved = await git.resolveStartPoint(repoPath: repo.path, startPoint) {
                    startPoint = resolved
                } else {
                    unresolvedStartPoint = startPoint
                }
            }
            do {
                try await git.addWorktree(repoPath: repo.path, branch: branch, startPoint: startPoint,
                                          at: worktreePath, createBranch: createBranch)
                // Exit 0 does not prove the worktree is on `branch` (issue #26). If it is
                // not, the checkout is this run's own: roll it back and stop, as for a
                // failed add.
                let checkedOut = await git.checkedOutBranch(at: worktreePath)
                guard checkedOut == branch else {
                    let problem = "git checked out \(checkedOut ?? "a detached HEAD"), not \(branch)"
                    logLines.append("[\(repo.dirName)] worktree add failed: \(problem)")
                    // The branch the add created goes too: one git made up, named after the
                    // start point nothing resolved, or else `branch` when it was new.
                    let madeUp = unresolvedStartPoint.flatMap { $0 == checkedOut ? $0 : nil }
                    logLines += await rollback([CreatedArtifact(
                        repoPath: repo.path, worktreePath: worktreePath,
                        branch: madeUp ?? branch, branchWasCreated: madeUp != nil || createBranch)])
                    return CreationReport(artifacts: artifacts, logLines: logLines,
                                          failure: "worktree add failed in \(repo.dirName): \(problem)")
                }
                artifacts.append(CreatedArtifact(repoPath: repo.path, worktreePath: worktreePath,
                                                 branch: branch, branchWasCreated: createBranch))
                logLines.append("[\(repo.dirName)] worktree \(worktreePath) on \(branch) from \(startPoint)")
            } catch {
                logLines.append("[\(repo.dirName)] worktree add failed: \(error)")
                // `git worktree add -b` creates the branch BEFORE validating the
                // target path, so a failed add can leave the new branch behind.
                // Best-effort delete so the failed repo contributes no artifacts.
                if createBranch, await git.branchExists(repoPath: repo.path, branch) {
                    if (try? await git.deleteBranch(repoPath: repo.path, branch)) != nil {
                        logLines.append("[\(repo.dirName)] removed stray branch \(branch)")
                    }
                }
                return CreationReport(artifacts: artifacts, logLines: logLines,
                                      failure: "worktree add failed in \(repo.dirName): \(error)")
            }
        }

        // 3.5 Seed files from the project's containing dir into the new workspace.
        //     Non-fatal: missing sources / failures are logged, never abort creation.
        //     Never overwrites an existing destination.
        for seed in project.seedFiles {
            let src = (expandTilde(project.path) as NSString).appendingPathComponent(seed.source)
            guard fm.fileExists(atPath: src) else {
                logLines.append("[seed] source not found: \(seed.source)")
                continue
            }
            let base = (seed.source as NSString).lastPathComponent
            let destinations: [String]
            switch seed.dest {
            case .umbrella:
                destinations = [(umbrella as NSString).appendingPathComponent(base)]
            case .eachRepo:
                destinations = artifacts.map {
                    ($0.worktreePath as NSString).appendingPathComponent(base)
                }
            }
            for dst in destinations {
                if fm.fileExists(atPath: dst) {
                    logLines.append("[seed] exists, skipped: \(dst)")
                    continue
                }
                do {
                    try fm.createDirectory(atPath: (dst as NSString).deletingLastPathComponent,
                                           withIntermediateDirectories: true)
                    switch seed.mode {
                    case .copy:    try fm.copyItem(atPath: src, toPath: dst)
                    case .symlink: try fm.createSymbolicLink(atPath: dst, withDestinationPath: src)
                    }
                    logLines.append("[seed] \(seed.mode.rawValue) \(seed.source) -> \(dst)")
                } catch {
                    logLines.append("[seed] failed \(seed.source): \(error.localizedDescription)")
                }
            }
        }

        // 4. Post-create hooks, concurrently; failures are logged, never fatal.
        let hooks = project.postCreateHooks
        let hookJobs: [(dirName: String, command: String, cwd: String)] = artifacts.compactMap { artifact in
            let dirName = (artifact.worktreePath as NSString).lastPathComponent
            guard let command = hooks[dirName] else { return nil }
            return (dirName, command, artifact.worktreePath)
        }
        if !hookJobs.isEmpty {
            let hookLines = await withTaskGroup(of: [String].self) { group -> [String] in
                for job in hookJobs {
                    group.addTask {
                        let runner = ProcessRunner()
                        var lines = ["[\(job.dirName)] hook: \(job.command)"]
                        do {
                            let result = try await runner.run("/bin/zsh", ["-lc", job.command],
                                                              cwd: job.cwd, env: nil, timeout: 300)
                            let out = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
                            let err = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
                            if !out.isEmpty { lines.append("[\(job.dirName)] \(out)") }
                            if !err.isEmpty { lines.append("[\(job.dirName)] \(err)") }
                            if result.exitCode != 0 {
                                lines.append("[\(job.dirName)] hook failed with exit \(result.exitCode)")
                            } else {
                                lines.append("[\(job.dirName)] hook ok")
                            }
                        } catch {
                            lines.append("[\(job.dirName)] hook error: \(error)")
                        }
                        return lines
                    }
                }
                var collected: [String] = []
                for await lines in group { collected.append(contentsOf: lines) }
                return collected
            }
            logLines.append(contentsOf: hookLines)
        }

        return CreationReport(artifacts: artifacts, logLines: logLines, failure: nil)
    }

    // MARK: - Rollback (only ever touches artifacts of the current creation run)

    public func rollback(_ artifacts: [CreatedArtifact]) async -> [String] {
        var log: [String] = []
        for artifact in artifacts.reversed() {
            do {
                try await git.removeWorktree(repoPath: artifact.repoPath, at: artifact.worktreePath, force: true)
                log.append("removed worktree \(artifact.worktreePath)")
            } catch {
                log.append("failed to remove worktree \(artifact.worktreePath): \(error)")
            }
            if artifact.branchWasCreated {
                do {
                    try await git.deleteBranch(repoPath: artifact.repoPath, artifact.branch)
                    log.append("deleted branch \(artifact.branch) in \(artifact.repoPath)")
                } catch {
                    log.append("failed to delete branch \(artifact.branch): \(error)")
                }
            }
        }
        let fm = FileManager.default
        let umbrellas = Set(artifacts.map { ($0.worktreePath as NSString).deletingLastPathComponent })
        for umbrella in umbrellas.sorted() {
            let entries = ((try? fm.contentsOfDirectory(atPath: umbrella)) ?? []).filter { $0 != ".DS_Store" }
            if entries.isEmpty {
                try? fm.removeItem(atPath: umbrella)
                log.append("removed empty umbrella \(umbrella)")
            } else {
                log.append("kept umbrella \(umbrella) (not empty)")
            }
        }
        return log
    }
}

// Equatable for GroveAppKit presentation models and tests: WorkspaceTreeRow
// (Task 16) embeds FeatureWorkspace; AppState tests (Task 17) compare whole
// ProjectSnapshot values. Same-file extensions so the conformances synthesize.
extension WorkspaceRepoState: Equatable {}
extension FeatureWorkspace: Equatable {}
extension LooseWorktree: Equatable {}
extension ProjectSnapshot: Equatable {}
