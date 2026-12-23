// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Foundation
import GroveCore

// The projects' repositories: when they are looked at, and how what is found reaches the
// screens. Local only: git, transcripts, records. Per-account limits are Brow's.

extension ProjectConfig {
    /// Whether a scan of `other` looks at the same folders by the same rules.
    func isScanned(like other: ProjectConfig) -> Bool {
        path == other.path && workspacesRoot == other.workspacesRoot && name == other.name
            && scanDepth == other.scanDepth && excludedRepos == other.excludedRepos
            && baseBranchOverrides == other.baseBranchOverrides
    }
}

extension AppState {
    /// Between two looks at every project while the panel stays open: git's own files are
    /// watched (`RepoWatch`), and this finds what no event told of.
    nonisolated static let fullScanInterval: TimeInterval = 5 * 60

    /// Everything read again: the captures, the sessions and every project. Returns when all
    /// of it is on screen; each part shows as soon as it is there.
    ///
    /// The projects are scanned at the same time, the selected one ahead of the others in
    /// every queue. A project that is being scanned already is not scanned twice.
    public func refresh() async {
        let started = Date()
        lastFullScanAt = started
        repoWatch.scanningEverything()
        let running = config.projects.map { scan($0.id) }
        async let usage: Void = refreshUsage(now: started)
        async let sessions: Void = refreshSessionIndex()
        for scan in running { await scan.value }
        await usage
        await sessions
        await reconcileTranscripts()
        lastRefreshAt = Date()
    }

    /// What the panel does on opening and every 15 s while it is open: the captures and the
    /// sessions, and of the projects only the one in front, only what no file of git's
    /// tells — the files changed in its checkouts, the sessions in them. A project with
    /// nothing to show yet, or whose folder was missing, is looked for each time; all the
    /// projects when the last full look was `fullScanInterval` ago.
    public func refreshTick(now: Date = Date()) async {
        guard let lastFullScanAt, now.timeIntervalSince(lastFullScanAt) < Self.fullScanInterval else {
            return await refresh()
        }
        let running = config.projects.filter { snapshots[$0.id] == nil }.map { scan($0.id) }
        async let usage: Void = refreshUsage(now: now)
        async let sessions: Void = refreshSessionIndex()
        if case .project(let id) = route { await lookAgain(at: id) }
        for scan in running { await scan.value }
        await usage
        await sessions
        await reconcileTranscripts()
        lastRefreshAt = Date()
    }

    /// Scans one project and returns when the result is shown. `fresh`: something in it is
    /// known to have changed just now, which a scan that started earlier may have missed.
    public func scanProject(_ id: UUID, fresh: Bool = false) async {
        await scan(id, fresh: fresh).value
    }

    @discardableResult
    func scan(_ id: UUID, fresh: Bool = false) -> Task<Void, Never> {
        scans.scan(id, fresh: fresh, priority: id == selectedProjectID ? .userInitiated : .medium) { [weak self] in
            await self?.runScan(id)
        }
    }

    /// Whether a project's folder is there: a file of its name is none.
    nonisolated static func isFolder(_ path: String) -> Bool {
        var isFolder: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isFolder) && isFolder.boolValue
    }

    private func runScan(_ id: UUID) async {
        guard let index = config.projects.firstIndex(where: { $0.id == id }) else { return }
        let project = config.projects[index]
        let started = Date()
        let path = expandTilde(project.path)
        // Off the main actor: a folder on a network disk can take its time to say no.
        let isThere = await Task.detached(priority: .userInitiated) { Self.isFolder(path) }.value
        guard !Task.isCancelled else { return }
        guard isThere else {
            if !missingProjects.contains(id) { missingProjects.insert(id) }
            if snapshots[id] != nil { snapshots[id] = nil }
            return
        }
        if missingProjects.contains(id) { missingProjects.remove(id) }

        let service = workspaceService
        do {
            let listed = try await service.list(project: project,
                                                knownCmux: isPanelOpen ? nil : snapshots[id]?.cmuxWorkspaces ?? [])
            let listedAfter = Date().timeIntervalSince(started)
            show(snapshots[id].map { listed.keepingChangeCounts(of: $0) } ?? listed)
            let counts = try await service.changeCounts(in: listed)
            try Task.checkCancellation()
            // Onto whatever is shown by now: its sessions may have been read again meanwhile.
            if let shown = snapshots[id] { show(shown.with(changeCounts: counts)) }
            GroveLog.perf.info("""
                scan project \(index + 1, privacy: .public): \(listed.repos.count, privacy: .public) repos, \
                \(listed.workspaces.count, privacy: .public) workspaces, listed \(Int(listedAfter * 1000), privacy: .public)ms, \
                all \(Int(Date().timeIntervalSince(started) * 1000), privacy: .public)ms
                """)
        } catch {
            // Cancelled (the project was removed, the engine stopped): what is shown stays.
        }
    }

    /// Puts a snapshot on screen, if it says anything new.
    private func show(_ snapshot: ProjectSnapshot) {
        let id = snapshot.project.id
        // Not of a project removed meanwhile, or by rules that are not its any more: the scan
        // by the new ones follows.
        guard !Task.isCancelled, let current = config.projects.first(where: { $0.id == id }),
              snapshot.project.isScanned(like: current) else { return }
        snapshotEdition += 1
        guard snapshots[id] != snapshot else { return }
        snapshots[id] = snapshot
        repoWatch.reposChanged()
        saveCacheSoon()
    }

    /// The project in front, without listing its worktrees again: its sessions, and the
    /// files changed in the checkouts it shows.
    private func lookAgain(at id: UUID) async {
        guard let shown = snapshots[id], !scans.isScanning(id) else { return }
        let edition = snapshotEdition
        let service = workspaceService
        async let counts = try? service.changeCounts(in: shown)
        let around = await service.surroundings()
        let attached = await Task.detached(priority: .utility) { service.attaching(around, to: shown) }.value
        let counted = attached.with(changeCounts: await counts ?? [:])
        // A scan has shown something newer meanwhile.
        guard edition == snapshotEdition, snapshots[id] != nil else { return }
        show(counted)
        // A worktree nobody had worked in was listed without its numbers, and now someone does.
        if counted.loose.contains(where: { $0.meta == nil && !$0.isQuiet }) { scan(id) }
    }

    /// What an open fold shows of a nested worktree.
    struct NestedNumbers: Equatable {
        var meta: WorktreeMeta
        /// The commit it was on when its changed files were counted; nil: not since the fold
        /// opened.
        var countedAt: String?
    }

    /// How many worktrees' changed files are counted between two updates of an open fold.
    nonisolated static let nestedCountsAtOnce = 16

    /// The numbers of a workspace's nested worktrees, for the fold that lists them, by path:
    /// handed to `show` as they come. The distances first, one call for all branches of a
    /// repository; then the files changed, from the top of the list down — git can need a
    /// quarter of a second for each, and there can be hundreds. `known`: what the fold shows already. Of a
    /// worktree on the same commit as then, the files are not counted again.
    /// Ends with the task it is called from.
    func readNumbers(of nested: [WorkspaceRepoState], known: [String: NestedNumbers],
                     show: ([String: NestedNumbers]) -> Void) async {
        guard let project = selectedProject else { return }
        let service = workspaceService
        do {
            let metas = try await service.numbers(of: nested, project: project)
            var numbers: [String: NestedNumbers] = [:]
            for entry in nested.map(\.entry) {
                guard let meta = metas[entry.path] else { continue }
                let before = known[entry.path]
                numbers[entry.path] = NestedNumbers(meta: meta.with(dirtyCount: before?.meta.dirtyCount),
                                                    countedAt: before?.countedAt == entry.head ? entry.head : nil)
            }
            show(numbers)
            var due = nested.map(\.entry).filter { numbers[$0.path].map { $0.countedAt == nil } ?? false }[...]
            while !due.isEmpty {
                let next = due.prefix(Self.nestedCountsAtOnce)
                due = due.dropFirst(next.count)
                let counts = try await service.changeCounts(of: Array(next))
                for entry in next {
                    numbers[entry.path]?.meta = metas[entry.path]!.with(dirtyCount: counts[entry.path] ?? nil)
                    numbers[entry.path]?.countedAt = entry.head
                }
                show(numbers)
            }
        } catch {
            // Cancelled: the fold closed, or has other worktrees to show.
        }
    }

    /// The list has rows for the first time since the launch: how long that took.
    func noteFirstRows(from source: String) {
        guard !hasHadRows, recentSessionsByProject.values.contains(where: { !$0.isEmpty }) else { return }
        hasHadRows = true
        guard let launched = SessionRegistry.startDate(of: ProcessInfo.processInfo.processIdentifier) else { return }
        GroveLog.perf.info("launch to first rows, from \(source, privacy: .public): \(Int(Date().timeIntervalSince(launched) * 1000), privacy: .public)ms")
    }
}
