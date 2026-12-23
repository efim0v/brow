// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Foundation
import GroveCore

/// The work behind the Stats tab: one count at a time for each repository of a project, and
/// what the counts so far have found. A count is of the branch and folders asked for when it
/// started; one that is asked for something else is cancelled and its answer is not used.
@MainActor
final class StatsWork {
    struct Key: Hashable {
        let project: UUID
        let repo: String
    }

    /// What is asked of a count.
    struct Plan: Equatable {
        let branch: String?
        let excludedFolders: Set<String>
        let listsFiles: Bool

        /// Whether a count for this plan answers `other` too.
        func covers(_ other: Plan) -> Bool {
            branch == other.branch && excludedFolders == other.excludedFolders && (listsFiles || !other.listsFiles)
        }
    }

    struct Run {
        let id: Int
        let plan: Plan
        let task: Task<Void, Never>
        /// When its progress was last shown.
        var shownAt = Date.distantPast
    }

    var service = GitStatsService()
    var runs: [Key: Run] = [:]
    var lastRun = 0
    /// Looks for repositories going on now.
    var searches = 0
    /// The last numbers of every branch seen since launch: picked again, they are shown at
    /// once and checked after.
    var known: [Key: [String: RepoStats]] = [:]
    /// Projects whose saved numbers were asked for.
    var loaded: Set<UUID> = []
    /// Reads the other branches' commits while nothing else is to be done.
    var preparing: Task<Void, Never>?
    var downloads: [String: Task<Void, Never>] = [:]
    var askedAboutDownload = false
    var saving: Task<Void, Never>?
    private var caches: [String: RepoStatsCache] = [:]

    /// One per repository, whatever project or branch is counted.
    func cache(for repoPath: String, in store: CodeStatsStore) -> RepoStatsCache {
        if let cache = caches[repoPath] { return cache }
        let cache = store.cache(repoPath: repoPath)
        caches[repoPath] = cache
        return cache
    }

    func forget(repos: [String]) {
        for path in repos { caches[path] = nil }
    }
}

/// Fetching the files a partial clone lacks, which the user asked for.
public enum StatsDownload: Equatable, Sendable {
    case running
    case failed(String)
}

// MARK: - Code stats

extension AppState {
    /// ~/Library/Application Support/Grove/stats in the app.
    private var statsStore: CodeStatsStore { CodeStatsStore(dir: URL(fileURLWithPath: folders.stats)) }

    /// How long the history's progress stays before the next step is shown: every step draws
    /// the page again.
    private static let progressInterval: TimeInterval = 0.2

    /// Shows what the tab showed last time. For the first frame, so it reads the file here
    /// and now: a few hundred kilobytes, once per project.
    public func showSavedStats(projectID: UUID) {
        guard statsWork.loaded.insert(projectID).inserted, repoStats[projectID] == nil,
              let saved = statsStore.load(projectID: projectID) else { return }
        selectedStatsBranchByRepo.merge(saved.branches) { chosen, _ in chosen }
        guard !saved.repos.isEmpty else { return }
        for repo in saved.repos {
            statsWork.known[.init(project: projectID, repo: repo.repoPath)] = [repo.defaultBranch: repo]
        }
        showStats(saved.repos, projectID: projectID, at: saved.repos.map(\.stats.scannedAt).max() ?? Date())
    }

    /// Counts every repository of the project whose files, branch or commits changed since
    /// they were last counted, all at once, and shows each number as it comes. A repository
    /// being counted for the same thing already is waited for, not counted twice.
    /// `listingFiles`: `statsFiles` is needed too. No-op for an unknown id.
    public func refreshCodeStats(projectID: UUID, listingFiles: Bool = false) async {
        guard let project = config.projects.first(where: { $0.id == projectID }) else { return }
        showSavedStats(projectID: projectID)
        statsWork.searches += 1
        showStatsScanning()
        let service = statsWork.service
        let repos = await Task.detached(priority: .userInitiated) {
            await service.repositories(projectPath: project.path, scanDepth: project.scanDepth,
                                       excluded: Set(project.excludedRepos))
        }.value
        statsWork.searches -= 1
        // Removed, or with other folders, since the look began. On a disk that is not there
        // nothing is found, which does not make the project empty.
        guard let project = config.projects.first(where: { $0.id == projectID }),
              !repos.isEmpty || repoStats[projectID] == nil || FileManager.default.fileExists(atPath: project.path)
        else { return showStatsScanning() }
        let found = Set(repos.map(\.path))
        let shown = repoStats[projectID]
        let left = (shown ?? []).filter { found.contains($0.repoPath) }
        // A repository taken out of the project does not come back with what is still running.
        for (key, run) in statsWork.runs where key.project == projectID && !found.contains(key.repo) {
            run.task.cancel()
            statsWork.runs[key] = nil
        }
        for repo in shown ?? [] where !found.contains(repo.repoPath) { stopStatsDownload(repoPath: repo.repoPath) }
        if shown.map({ $0.count != left.count }) ?? repos.isEmpty { showStats(left, projectID: projectID) }
        let tasks = repos.map { countStats(of: $0, in: project, listingFiles: listingFiles) }
        showStatsScanning()
        for task in tasks { await task.value }
    }

    /// Counts `repoPath` on `branch` from now on. Whatever is being counted of it for another
    /// branch is stopped and never shown; the other repositories go on. The numbers of a
    /// branch seen before are shown at once.
    public func setStatsBranch(projectID: UUID, repoPath: String, branch: String) {
        guard selectedStatsBranchByRepo[repoPath] != branch else { return }
        selectedStatsBranchByRepo[repoPath] = branch
        guard let project = config.projects.first(where: { $0.id == projectID }) else { return }
        let repo = RepoInfo(path: repoPath, dirName: (repoPath as NSString).lastPathComponent)
        _ = countStats(of: repo, in: project, listingFiles: false)
        if let seen = statsWork.known[.init(project: projectID, repo: repoPath)]?[branch] { showStats(seen, projectID: projectID) }
        showStatsScanning()
        saveStats(projectID: projectID)
    }

    /// Reads the commits of the project's other branches, so that the next pick is ready.
    /// Goes on for as long as its caller waits, gives way to any count, and starts again when
    /// that is done. Not on Low Power Mode: nobody asked for it yet.
    public func prepareStatsBranches(projectID: UUID) async {
        while !Task.isCancelled, !ProcessInfo.processInfo.isLowPowerModeEnabled {
            while let run = statsWork.runs.values.first { await run.task.value }
            // Between the last count's end and here another may have begun, or the tab closed.
            guard !Task.isCancelled, statsWork.runs.isEmpty else { continue }
            let service = statsWork.service
            let repos = (repoStats[projectID] ?? []).map { repo in
                (RepoInfo(path: repo.repoPath, dirName: repo.repoName), statsWork.cache(for: repo.repoPath, in: statsStore))
            }
            // Not `.background`: on a Mac full of agents that would never have its turn.
            let work = Task.detached(priority: .utility) {
                for (repo, cache) in repos where !Task.isCancelled { await service.prepareAllBranches(of: repo, cache: cache) }
            }
            statsWork.preparing = work
            await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
            if !work.isCancelled { return }
        }
    }

    /// Excludes (or re-includes) a project-root-relative folder from the count: changes
    /// `ProjectConfig.statsIgnoredFolders`, saves it and counts again — which reads no file a
    /// second time. No-op for an unknown id, or when the requested state already holds.
    public func setStatsFolderExcluded(projectID: UUID, relativePath: String, excluded: Bool) {
        guard let i = config.projects.firstIndex(where: { $0.id == projectID }) else { return }
        var folders = config.projects[i].statsIgnoredFolders
        guard folders.contains(relativePath) != excluded else { return }
        if excluded { folders.append(relativePath) } else { folders.removeAll { $0 == relativePath } }
        config.projects[i].statsIgnoredFolders = folders
        persist()
        for repo in repoStats[projectID] ?? [] {
            _ = countStats(of: RepoInfo(path: repo.repoPath, dirName: repo.repoName), in: config.projects[i], listingFiles: true)
        }
        showStatsScanning()
    }

    /// Fetches the files a partial clone's history needs, then reads it. The one thing here
    /// that uses the network and writes to the repository.
    public func downloadStatsHistory(projectID: UUID, repoPath: String) {
        guard statsWork.downloads[repoPath] == nil,
              let repo = repoStats[projectID]?.first(where: { $0.repoPath == repoPath }) else { return }
        statsDownloads[repoPath] = .running
        let service = statsWork.service
        let cache = statsWork.cache(for: repoPath, in: statsStore)
        let info = RepoInfo(path: repoPath, dirName: repo.repoName)
        let pick = selectedStatsBranchByRepo[repoPath]
        statsWork.downloads[repoPath] = Task { [weak self] in
            var problem: String?
            do { problem = try await service.downloadHistory(of: info, branch: repo.defaultBranch, cache: cache) } catch {}   // stopped
            guard let self else { return }
            statsWork.downloads[repoPath] = nil
            statsDownloads[repoPath] = nil
            // Taken out of the project meanwhile, or the project itself was.
            guard repoStats[projectID]?.contains(where: { $0.repoPath == repoPath }) == true,
                  let project = config.projects.first(where: { $0.id == projectID }) else { return }
            if let problem {
                // Not told of a branch picked since.
                if selectedStatsBranchByRepo[repoPath] == pick { statsDownloads[repoPath] = .failed(problem) }
                return
            }
            _ = countStats(of: info, in: project, listingFiles: false)
            showStatsScanning()
        }
    }

    public func stopStatsDownload(repoPath: String) {
        statsWork.downloads[repoPath]?.cancel()
    }

    /// Stops the project's counts and forgets its numbers, on disk too.
    func forgetStats(projectID: UUID) {
        // Not shown since launch, it is known only to its file.
        let repos = (repoStats[projectID] ?? statsStore.load(projectID: projectID)?.repos ?? []).map(\.repoPath)
        var stopped: [Task<Void, Never>] = []
        for (key, run) in statsWork.runs where key.project == projectID {
            run.task.cancel()
            stopped.append(run.task)
            statsWork.runs[key] = nil
        }
        if let preparing = statsWork.preparing {
            preparing.cancel()
            stopped.append(preparing)
        }
        for path in repos {
            stopStatsDownload(repoPath: path)
            statsDownloads[path] = nil
            selectedStatsBranchByRepo[path] = nil
            statsBranchesByRepo[path] = nil
        }
        statsWork.known = statsWork.known.filter { $0.key.project != projectID }
        statsWork.forget(repos: repos)
        codeStats[projectID] = nil
        codeStatsHistory[projectID] = nil
        repoStats[projectID] = nil
        statsFiles[projectID] = nil
        showStatsScanning()
        // A count that is stopped keeps what it read, on disk too: the files go after that.
        writeStats(after: stopped) { $0.delete(projectID: projectID, repoPaths: repos) }
    }

    // MARK: One count

    /// Starts counting `repo` as it is asked for now, unless that is being done.
    private func countStats(of repo: RepoInfo, in project: ProjectConfig, listingFiles: Bool) -> Task<Void, Never> {
        // A download that failed was told of; from here on the page says what the count finds.
        if case .failed = statsDownloads[repo.path] { statsDownloads[repo.path] = nil }
        let key = StatsWork.Key(project: project.id, repo: repo.path)
        let plan = StatsWork.Plan(branch: selectedStatsBranchByRepo[repo.path],
                                  excludedFolders: Set(project.statsIgnoredFolders), listsFiles: listingFiles)
        if let run = statsWork.runs[key] {
            if run.plan.covers(plan) { return run.task }
            run.task.cancel()
        }
        statsWork.preparing?.cancel()
        statsWork.lastRun += 1
        let id = statsWork.lastRun
        let service = statsWork.service
        let cache = statsWork.cache(for: repo.path, in: statsStore)
        // The numbers shown now know what they were counted from; `known` may lack the files.
        var known = statsWork.known[key] ?? [:]
        if let shown = repoStats[project.id]?.first(where: { $0.repoPath == repo.path }) { known[shown.defaultBranch] = shown }
        let task = Task.detached(priority: .userInitiated) { [weak self, known] in
            let stats = try? await service.count(
                repo, projectPath: project.path, branch: plan.branch, excludedFolders: plan.excludedFolders,
                known: known, listingFiles: plan.listsFiles, cache: cache
            ) { [weak self] in await self?.statsFound($0, by: id, key) }
            await self?.statsCounted(stats, by: id, key)
        }
        statsWork.runs[key] = StatsWork.Run(id: id, plan: plan, task: task)
        return task
    }

    /// Something a count found on its way. Not shown once another count took its place: the
    /// pick that replaced it was made here, on the main actor, so none can slip through.
    private func statsFound(_ finding: GitStatsService.Finding, by id: Int, _ key: StatsWork.Key) {
        guard let run = statsWork.runs[key], run.id == id else { return }
        switch finding {
        case .branches(let branches):
            if statsBranchesByRepo[key.repo] != branches { statsBranchesByRepo[key.repo] = branches }
        case .numbers(let stats):
            if case .reading(let done, _) = stats.historyState, done > 0,
               Date().timeIntervalSince(run.shownAt) < Self.progressInterval { return }
            statsWork.runs[key]?.shownAt = Date()
            showStats(stats, projectID: key.project)
        }
    }

    /// The end of a count: its answer, or nil when it was cancelled.
    private func statsCounted(_ stats: RepoStats?, by id: Int, _ key: StatsWork.Key) {
        guard let run = statsWork.runs[key], run.id == id else { return }
        statsWork.runs[key] = nil
        if let stats {
            // The branch picked was deleted, and the count fell back to the current one.
            if let pick = run.plan.branch, stats.defaultBranch != pick { selectedStatsBranchByRepo[key.repo] = nil }
            showStats(stats, projectID: key.project)
            if [stats.linesState, stats.historyState].contains(where: { $0 == .notDownloaded || $0 == .partial }) { askWhetherHistoryCanBeDownloaded(key) }
        }
        showStatsScanning()
        if !statsWork.runs.keys.contains(where: { $0.project == key.project }) { saveStats(projectID: key.project) }
    }

    private func askWhetherHistoryCanBeDownloaded(_ key: StatsWork.Key) {
        guard !statsWork.askedAboutDownload else { return }
        statsWork.askedAboutDownload = true
        let service = statsWork.service
        Task { [weak self] in
            let answer = await service.canDownloadHistory(of: RepoInfo(path: key.repo, dirName: ""))
            self?.canDownloadStatsHistory = answer
            // No answer is not a no: the next count that needs it asks again.
            if answer == nil { self?.statsWork.askedAboutDownload = false }
        }
    }

    // MARK: Showing and saving

    /// Puts one repository's numbers in their place among the project's.
    private func showStats(_ stats: RepoStats, projectID: UUID) {
        var seen = stats
        seen.files = nil
        statsWork.known[.init(project: projectID, repo: stats.repoPath), default: [:]][stats.defaultBranch] = seen
        var repos = repoStats[projectID] ?? []
        if let index = repos.firstIndex(where: { $0.repoPath == stats.repoPath }) {
            let shown = repos[index]
            guard shown != stats else { return }
            repos[index] = stats
            // How far the history is, and what went wrong, are not in the sums.
            if shown.stats == stats.stats, shown.history == stats.history, shown.files == stats.files {
                repoStats[projectID] = repos
                return
            }
        } else {
            repos.append(stats)
            repos.sort { $0.repoPath < $1.repoPath }
        }
        showStats(repos, projectID: projectID)
    }

    /// Shows a project's numbers and their sum. Each time a new `scannedAt`: the page's own
    /// sums are kept by it.
    private func showStats(_ repos: [RepoStats], projectID: UUID, at now: Date = Date()) {
        let sum = GitStatsService.aggregate(repos, now: now)
        repoStats[projectID] = repos
        codeStats[projectID] = sum.aggregate
        codeStatsHistory[projectID] = sum.aggregateHistory
        // The list of files is whole or it is not there.
        let files = repos.compactMap(\.files)
        statsFiles[projectID] = files.count == repos.count ? files.flatMap { $0 } : nil
    }

    private func showStatsScanning() {
        let scanning = statsWork.searches > 0 || !statsWork.runs.isEmpty
        if isStatsScanning != scanning { isStatsScanning = scanning }
    }

    private func saveStats(projectID: UUID) {
        guard let repos = repoStats[projectID] else { return }
        let paths = Set(repos.map(\.repoPath))
        let saved = SavedCodeStats(repos: repos, branches: selectedStatsBranchByRepo.filter { paths.contains($0.key) })
        writeStats { try? $0.save(projectID: projectID, saved) }
    }

    /// One write after another, off the main actor.
    private func writeStats(after tasks: [Task<Void, Never>] = [], _ write: @escaping @Sendable (CodeStatsStore) -> Void) {
        let store = statsStore
        statsWork.saving = Task.detached(priority: .utility) { [before = statsWork.saving] in
            await before?.value
            for task in tasks { await task.value }
            write(store)
        }
    }
}
