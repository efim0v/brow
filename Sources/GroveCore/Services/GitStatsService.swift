// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import CryptoKit
import Foundation

// MARK: - Result value types

/// Net-lines-on-a-day point for one repo's default-branch history (CUMULATIVE).
/// `date` is start-of-day in GMT; `netLines` is the running sum of
/// (additions − deletions) over all commits up to and including that day.
public struct RepoHistoryPoint: Sendable, Equatable, Codable {
    public let date: Date          // start-of-day (GMT) midnight
    public let netLines: Int       // cumulative (additions - deletions) through this day
    public let dayAdded: Int       // additions committed ON this day (point-in-day, not cumulative)
    public let dayRemoved: Int     // deletions committed ON this day (point-in-day, not cumulative)
    /// That day's additions/removals classified by language group: `code*` are non-data
    /// languages; `data*` are the Data/Prose languages (Markdown/JSON/YAML/TOML); files of
    /// no known language are in neither. `codeAdded + dataAdded == dayAdded`
    /// and `codeRemoved + dataRemoved == dayRemoved` (the totals are kept whole for the
    /// churn bars, the split feeds the honest Code/Data delta triangles).
    public let codeAdded: Int
    public let codeRemoved: Int
    public let dataAdded: Int
    public let dataRemoved: Int
    public init(date: Date, netLines: Int, dayAdded: Int = 0, dayRemoved: Int = 0,
                codeAdded: Int = 0, codeRemoved: Int = 0,
                dataAdded: Int = 0, dataRemoved: Int = 0) {
        self.date = date
        self.netLines = netLines
        self.dayAdded = dayAdded
        self.dayRemoved = dayRemoved
        self.codeAdded = codeAdded
        self.codeRemoved = codeRemoved
        self.dataAdded = dataAdded
        self.dataRemoved = dataRemoved
    }
}

/// One counted file in a scan, carrying its PROJECT-root-relative path and its
/// classified line total. This is the lightweight per-file list that feeds the
/// settings-page directory+file tree; it is summed/grouped purely in the UI layer.
/// `lines` is the file's total classified lines (code+comment+blank), matching the
/// per-language totals so a sum over the NON-excluded `files` equals the aggregate's
/// `totalLines`.
///
/// A file under a user-excluded folder (`excludedFolders`) is STILL emitted, with
/// `isExcluded == true`, and is kept OUT of the `CodeStats` totals — so the
/// settings tree can still render the excluded folder (and its re-include toggle)
/// while the headline numbers shrink. Files dropped by `.ignorestats` are NOT
/// emitted at all (that exclusion is file-driven config, not UI-toggleable).
public struct StatFileEntry: Sendable, Equatable, Identifiable {
    public let path: String           // project-root-relative (e.g. "nested/r2/a.swift")
    public let lines: Int             // total classified lines (code + comment + blank)
    public let language: String
    public let isDataProse: Bool
    /// True when this file lives under a user-excluded folder: present in the list
    /// (so the tree can show/un-exclude the folder) but excluded from the totals.
    public let isExcluded: Bool
    public var id: String { path }

    public init(path: String, lines: Int, language: String, isDataProse: Bool,
                isExcluded: Bool = false) {
        self.path = path
        self.lines = lines
        self.language = language
        self.isDataProse = isDataProse
        self.isExcluded = isExcluded
    }
}

/// How far one of a repository's numbers has got.
public enum StatsState: Sendable, Equatable, Codable {
    case complete
    /// Being read: `done` of `total` commits so far.
    case reading(done: Int, total: Int)
    /// A partial clone without the files these numbers are made of. The numbers beside it, if
    /// any, are the last whole ones.
    case notDownloaded
    /// A partial clone without some of the files, and never counted whole: the lines beside
    /// it are of the others.
    case partial
    /// Could not be read. The numbers beside it, if any, are the last good ones.
    case failed(String)
}

/// One repository on one branch: its lines now and its history day by day.
public struct RepoStats: Sendable, Equatable, Codable {
    public let repoPath: String        // absolute
    public let repoName: String        // leaf directory name
    /// The branch these numbers are of: the one picked, or the one checked out.
    public let defaultBranch: String
    public internal(set) var stats: CodeStats
    public internal(set) var history: [RepoHistoryPoint]     // cumulative net lines, oldest day first
    /// This repo's counted files, by project-relative path. Listed with the lines, and not
    /// saved: nil until they are counted again, which Stats Settings asks for.
    public var files: [StatFileEntry]?
    public internal(set) var linesState: StatsState
    public internal(set) var historyState: StatsState
    /// What `stats` was counted from; the same key next time means the same numbers. nil
    /// while they are not of every file.
    var linesKey: String?
    /// The same for `history`, once all of it is read.
    var historyKey: String?

    public init(repoPath: String, repoName: String, defaultBranch: String,
                stats: CodeStats, history: [RepoHistoryPoint], files: [StatFileEntry]? = nil,
                linesState: StatsState = .complete, historyState: StatsState = .complete) {
        self.repoPath = repoPath
        self.repoName = repoName
        self.defaultBranch = defaultBranch
        self.stats = stats
        self.history = history
        self.files = files
        self.linesState = linesState
        self.historyState = historyState
    }

    /// The numbers worth showing after a relaunch: without the failure that followed them,
    /// which the next count will meet again or not. nil when no lines were ever counted.
    var lastGood: RepoStats? {
        guard linesKey != nil || stats.totalFiles > 0 else { return nil }
        var good = self
        if case .failed = linesState { good.linesState = linesKey == nil ? .partial : .complete }
        if case .failed = historyState { good.historyState = historyKey == nil ? .reading(done: 0, total: 0) : .complete }
        return good
    }

    private enum CodingKeys: String, CodingKey {
        case repoPath, repoName, defaultBranch, stats, history, linesState, historyState, linesKey, historyKey
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(repoPath: try c.decode(String.self, forKey: .repoPath),
                  repoName: try c.decode(String.self, forKey: .repoName),
                  defaultBranch: try c.decode(String.self, forKey: .defaultBranch),
                  stats: try c.decode(CodeStats.self, forKey: .stats),
                  history: try c.decode([RepoHistoryPoint].self, forKey: .history),
                  linesState: try c.decode(StatsState.self, forKey: .linesState),
                  historyState: try c.decode(StatsState.self, forKey: .historyState))
        linesKey = try c.decodeIfPresent(String.self, forKey: .linesKey)
        historyKey = try c.decodeIfPresent(String.self, forKey: .historyKey)
    }
}

/// Every repository of a project together. Reuses the shapes the screen draws.
public struct ProjectGitStats: Sendable, Equatable {
    public let repos: [RepoStats]            // sorted by repoPath
    public let aggregate: CodeStats          // summed current LOC across repos
    public let aggregateHistory: [CodeStatsPoint]  // summed-per-day series (growth chart)
    public init(repos: [RepoStats], aggregate: CodeStats, aggregateHistory: [CodeStatsPoint]) {
        self.repos = repos
        self.aggregate = aggregate
        self.aggregateHistory = aggregateHistory
    }
}

// MARK: - Service

/// Git-as-source-of-truth code statistics. For one repository on one branch:
///  - the lines now: of the files in the folder the branch is checked out in (tracked, plus
///    untracked and not ignored, by git's own rules), or of its last commit when it is
///    checked out nowhere;
///  - the history: lines added and removed on each day of the branch's commits.
/// What a file's content and a commit hold never changes, so both are read once per
/// repository and kept in a `RepoStatsCache`; the rest is adding up.
public struct GitStatsService: Sendable {
    let runner: any CommandRunning
    let git: GitService

    public init(runner: any CommandRunning = GitRunner()) {
        self.runner = runner
        self.git = GitService(runner: runner)
    }

    /// What `count` finds, as soon as it does.
    public enum Finding: Sendable {
        case branches([BranchTip])
        case numbers(RepoStats)
    }

    // MARK: One repository

    /// Counts `repo` on `pick`, or on its current branch when `pick` is nil or gone. The
    /// lines come first, in a `Finding`, then the history as it is read; the answer is the
    /// last of them. `known`: the last numbers of a branch, by name. What has not changed
    /// since is taken from there, and so are the numbers a failure leaves unread — no
    /// failure passes for an empty repository. `listingFiles`: the answer must hold `files`.
    ///
    /// Throws only `CancellationError`: then what was read so far is in `cache`.
    public func count(_ repo: RepoInfo, projectPath: String, branch pick: String? = nil,
                      excludedFolders: Set<String> = [], known: [String: RepoStats] = [:],
                      listingFiles: Bool = false, now: Date = Date(), cache: RepoStatsCache,
                      found: @escaping @Sendable (Finding) async -> Void = { _ in }) async throws -> RepoStats {
        let reader = RepoStatsReader(runner: runner, path: repo.path, cache: cache)
        defer { cache.save() }
        let target: Target
        do {
            target = try await self.target(of: repo, pick: pick, reader: reader, found: found)
        } catch let failure as StatsFailure {
            let last = if let pick { known[pick] } else { known.values.max { $0.stats.scannedAt < $1.stats.scannedAt } }
            var stats = last ?? RepoStats(repoPath: repo.path, repoName: repo.dirName, defaultBranch: pick ?? "HEAD",
                                          stats: Self.emptyStats(now: now), history: [])
            stats.linesState = failure.state
            stats.historyState = failure.state
            return stats
        }

        let last = known[target.branch]
        var result = last ?? RepoStats(repoPath: repo.path, repoName: repo.dirName, defaultBranch: target.branch,
                                       stats: Self.emptyStats(now: now), history: [],
                                       historyState: .reading(done: 0, total: 0))
        do {
            try await countLines(&result, target.source, reader, projectPath: projectPath,
                                 excludedFolders: excludedFolders, listingFiles: listingFiles, now: now)
        } catch let failure as StatsFailure {
            result.linesState = failure.state
        }
        if result != last { await found(.numbers(result)) }

        guard let tip = target.tip else {
            // No commit yet: an empty history is the whole of it.
            (result.history, result.historyState, result.historyKey) = ([], .complete, nil)
            return result
        }
        let historyKey = reader.historyKey(of: tip)
        if result.historyKey == historyKey, result.historyState == .complete { return result }
        do {
            let lines = result
            let commits = try await reader.history(of: tip) { done, total in
                var partial = lines
                partial.historyState = .reading(done: done, total: total)
                await found(.numbers(partial))
            }
            result.history = Self.bucketHistory(commits: commits)
            result.historyState = .complete
            result.historyKey = historyKey
        } catch let failure as StatsFailure {
            // The history shown stays: an empty one never replaces it.
            result.historyState = failure.state
        }
        return result
    }

    /// Reads the commits of every branch the cache does not have, so that the next pick is
    /// ready. Nothing to say when it cannot: the pick itself will.
    public func prepareAllBranches(of repo: RepoInfo, cache: RepoStatsCache) async {
        guard !cache.lacksHistory else { return }
        try? await RepoStatsReader(runner: runner, path: repo.path, cache: cache).readAllBranches()
        cache.save()
    }

    /// Whether the files a partial clone lacks can be fetched in one go here; nil when git did
    /// not say.
    public func canDownloadHistory(of repo: RepoInfo) async -> Bool? {
        await RepoStatsReader(runner: runner, path: repo.path, cache: RepoStatsCache(file: nil)).canDownload()
    }

    /// Fetches what `branch`'s history needs, from the clone's own remote. Answers why it
    /// could not, nil when it did.
    public func downloadHistory(of repo: RepoInfo, branch: String, cache: RepoStatsCache) async throws -> String? {
        let reader = RepoStatsReader(runner: runner, path: repo.path, cache: cache)
        do {
            guard let tip = try await reader.commit(of: branch) else { return "The branch \(branch) is gone." }
            try await reader.download(tip)
            return nil
        } catch StatsFailure.failed(let reason) {
            return reason
        } catch let error as CancellationError {
            throw error
        } catch {
            return "The download failed."
        }
    }

    private struct Target {
        let branch: String
        let source: RepoStatsReader.Source
        /// The branch's last commit; nil before the first.
        let tip: String?
    }

    /// Which branch, and where its files are. The branch picked, if there still is one of
    /// that name; else the one checked out, which is what the user is working on; else, with
    /// a detached HEAD, the branch the repository's work is measured against.
    private func target(of repo: RepoInfo, pick: String?, reader: RepoStatsReader,
                        found: @Sendable (Finding) async -> Void) async throws -> Target {
        let branches = try await reader.branches()
        await found(.branches(branches))
        if let pick, let branch = branches.first(where: { $0.name == pick }) {
            if branch.isCurrent { return Target(branch: pick, source: .folder(repo.path), tip: branch.commit) }
            // A worktree whose folder was deleted by hand is listed until git prunes it.
            if let worktree = branch.worktree, FileManager.default.fileExists(atPath: worktree) {
                return Target(branch: pick, source: .folder(worktree), tip: branch.commit)
            }
            return Target(branch: pick, source: .commit(branch.commit), tip: branch.commit)
        }
        if let current = branches.first(where: \.isCurrent) {
            return Target(branch: current.name, source: .folder(repo.path), tip: current.commit)
        }
        let base = await git.baseBranch(repo: repo, override: nil)
        // `base` may name a remote branch, so any revision will do.
        if let tip = try await reader.commit(of: base) { return Target(branch: base, source: .folder(repo.path), tip: tip) }
        return Target(branch: "HEAD", source: .folder(repo.path), tip: try await reader.commit(of: "HEAD"))
    }

    /// Fills in the lines, unless nothing they are counted from has changed.
    ///
    /// `excludedFolders` are project-relative; a file in one is left out of the count but
    /// stays in the list, marked, so that Stats Settings can show the folder and take it
    /// back. A file named by an `.ignorestats` list (the syntax of `.gitignore`, for the
    /// folder it is in) is left out of both.
    private func countLines(_ result: inout RepoStats, _ source: RepoStatsReader.Source, _ reader: RepoStatsReader,
                            projectPath: String, excludedFolders: Set<String>, listingFiles: Bool,
                            now: Date) async throws {
        let (listing, contents) = try await reader.files(of: source)
        let ignored = try await reader.ignoreRules(of: listing, source: source)
        let prefix = Self.projectRelativePrefix(repoPath: result.repoPath, projectPath: projectPath)
        let key = Self.key([contents, prefix, "\(CodeStatsEngine.rulesFingerprint)", "\(ignored.frames)"] + excludedFolders.sorted())
        guard result.linesKey != key || result.linesState != .complete || listingFiles && result.files == nil else { return }

        let (lines, missing) = try await reader.lines(of: listing, source: source)
        var totals = [LanguageTotal](repeating: LanguageTotal(), count: CodeStatsEngine.languageTable.count)
        var skippedBinary = 0
        var files: [StatFileEntry] = []
        files.reserveCapacity(listing.files.count)
        for (file, lines) in zip(listing.files, lines) {
            guard let lines else { continue }
            let path = listing.path(file)
            if !ignored.frames.isEmpty, ignored.isIgnored(path: path, isDirectory: false) { continue }
            if lines.isBinary { skippedBinary += 1; continue }
            let projectPath = prefix.isEmpty ? path : prefix + "/" + path
            let isExcluded = excludedFolders.contains { projectPath == $0 || projectPath.hasPrefix($0 + "/") }
            let language = CodeStatsEngine.languageTable[Int(file.language)].name
            files.append(StatFileEntry(path: projectPath, lines: lines.total, language: language,
                                       isDataProse: CodeStatsEngine.isDataProse(language), isExcluded: isExcluded))
            if !isExcluded { totals[Int(file.language)].add(lines) }
        }
        let byLanguage = zip(CodeStatsEngine.languageTable, totals).filter { $1.files > 0 }.map { language, total in
            LanguageStats(language: language.name, files: total.files, code: total.code, comment: total.comment,
                          blank: total.blank, total: total.code + total.comment + total.blank)
        }
        result.files = files
        // A part of the files does not replace a count of them all.
        if missing > 0, result.linesKey != nil {
            result.linesState = .notDownloaded
            return
        }
        result.stats = Self.stats(of: byLanguage, skippedBinary: skippedBinary, now: now)
        result.linesState = missing == 0 ? .complete : files.isEmpty ? .notDownloaded : .partial
        result.linesKey = missing == 0 ? key : nil
    }

    private struct LanguageTotal {
        var files = 0, code = 0, comment = 0, blank = 0

        mutating func add(_ lines: LineCounts) {
            files += 1
            code += Int(lines.code)
            comment += Int(lines.comment)
            blank += Int(lines.blank)
        }
    }

    private static func key(_ parts: [String]) -> String {
        SHA256.hash(data: Data(parts.joined(separator: "\0").utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    // MARK: Repo discovery

    /// The project's repositories. A worktree is not one of them: `discoverRepos` answers
    /// folders whose `.git` is a folder, and a worktree's is a file.
    public func repositories(projectPath: String, scanDepth: Int, excluded: Set<String>) async -> [RepoInfo] {
        Self.dropUmbrellaAncestors(await git.discoverRepos(projectPath: projectPath, scanDepth: scanDepth, excluded: excluded))
    }

    /// Drops any discovered repo whose path is a strict ANCESTOR (parent directory) of
    /// another discovered repo's path. An "umbrella" repo (e.g. a `acme.shop`
    /// monorepo that has its OWN `.git` but merely CONTAINS the three real product repos)
    /// would otherwise be scanned as a fourth repo, double-counting the nested trees and
    /// mixing unrelated histories. Paths are symlink-standardized first so the prefix
    /// test compares apples to apples. A repo nested at the same path as another is never
    /// considered its own ancestor (strict prefix with a trailing "/").
    static func dropUmbrellaAncestors(_ repos: [RepoInfo]) -> [RepoInfo] {
        let standardized = repos.map { ($0, standardize($0.path)) }
        return standardized.filter { repo, path in
            !standardized.contains { other, otherPath in
                otherPath != path && otherPath.hasPrefix(path + "/")
            }
        }.map(\.0)
    }

    /// git emits symlink-resolved paths (/private/var/… on macOS); standardize both
    /// sides so the worktree filter compares apples to apples.
    static func standardize(_ path: String) -> String {
        URL(fileURLWithPath: path).resolvingSymlinksInPath().path
    }

    /// The PROJECT-root-relative directory prefix for a repo: `repoPath` made relative
    /// to `projectPath` (both symlink-resolved so git's `/private/var/…` paths compare
    /// cleanly). Returns "" when the repo IS the project root, or when `repoPath` is not
    /// under `projectPath` (a defensive fallback — the discovery walk only yields repos
    /// inside the project). Pure string math on standardized components, mirroring the
    /// `standardize` convention used elsewhere in this service.
    static func projectRelativePrefix(repoPath: String, projectPath: String) -> String {
        let repoComps = URL(fileURLWithPath: standardize(repoPath)).pathComponents
        let projComps = URL(fileURLWithPath: standardize(projectPath)).pathComponents
        guard repoComps.count >= projComps.count else { return "" }
        for i in 0..<projComps.count where repoComps[i] != projComps[i] { return "" }
        return repoComps[projComps.count...].joined(separator: "/")
    }

    // MARK: - Adding up

    /// GMT calendar so day bucketing is deterministic regardless of the host tz.
    /// Public so the GroveAppKit presentation layer (`stackedRepoSeries`) can fill calendar
    /// days against the SAME tz the history was bucketed in.
    public static let gmtCalendar: Calendar = {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "GMT")!
        return cal
    }()

    /// One cumulative point per calendar day that has a commit, oldest first. By the day of
    /// each commit and not by the order git lists them: a rebase or a wrong clock dates a
    /// commit before its parent.
    static func bucketHistory(commits: [(seconds: Int, lines: CommitLines)]) -> [RepoHistoryPoint] {
        struct Day {
            var codeAdded = 0, codeRemoved = 0, dataAdded = 0, dataRemoved = 0

            mutating func add(_ lines: CommitLines) {
                codeAdded += Int(lines.codeAdded)
                codeRemoved += Int(lines.codeRemoved)
                dataAdded += Int(lines.dataAdded)
                dataRemoved += Int(lines.dataRemoved)
            }
        }
        var days: [Int: Day] = [:]
        for commit in commits { days[commit.seconds / 86400, default: Day()].add(commit.lines) }
        var net = 0
        return days.sorted { $0.key < $1.key }.map { number, day in
            let added = day.codeAdded + day.dataAdded, removed = day.codeRemoved + day.dataRemoved
            net += added - removed
            return RepoHistoryPoint(date: Date(timeIntervalSince1970: Double(number) * 86400), netLines: net,
                                    dayAdded: added, dayRemoved: removed,
                                    codeAdded: day.codeAdded, codeRemoved: day.codeRemoved,
                                    dataAdded: day.dataAdded, dataRemoved: day.dataRemoved)
        }
    }

    /// The repositories together: the lines summed by language, the histories by day.
    public static func aggregate(_ repos: [RepoStats], now: Date) -> ProjectGitStats {
        let byName = Dictionary(grouping: repos.flatMap(\.stats.byLanguage), by: \.language)
        let byLanguage = byName.map { name, parts in
            LanguageStats(language: name, files: parts.reduce(0) { $0 + $1.files }, code: parts.reduce(0) { $0 + $1.code },
                          comment: parts.reduce(0) { $0 + $1.comment }, blank: parts.reduce(0) { $0 + $1.blank },
                          total: parts.reduce(0) { $0 + $1.total })
        }
        let stats = stats(of: byLanguage, skippedBinary: repos.reduce(0) { $0 + $1.stats.skippedBinary }, now: now)
        return ProjectGitStats(repos: repos, aggregate: stats, aggregateHistory: aggregateHistory(repos: repos))
    }

    private static func stats(of byLanguage: [LanguageStats], skippedBinary: Int, now: Date) -> CodeStats {
        let code = byLanguage.reduce(0) { $0 + $1.code }
        let comment = byLanguage.reduce(0) { $0 + $1.comment }
        let blank = byLanguage.reduce(0) { $0 + $1.blank }
        // Two languages with as many lines keep one order: another would look like a change.
        return CodeStats(totalFiles: byLanguage.reduce(0) { $0 + $1.files }, totalLines: code + comment + blank,
                         code: code, comment: comment, blank: blank,
                         byLanguage: byLanguage.sorted { ($1.code, $0.language) < ($0.code, $1.language) },
                         scannedAt: now, skippedBinary: skippedBinary)
    }

    /// Carry-forward-summed per-day history across repos. For each distinct day in the
    /// union of all repos' histories, the project total is the sum over repos of that
    /// repo's most recent cumulative net AT OR BEFORE that day (0 before its first
    /// commit), while the lines added and removed are of that day alone. Maps to
    /// `CodeStatsPoint` with `totalLines == code == summedNet` so the growth chart (which
    /// plots `totalLines`) reads correctly; comment/blank/files are not derivable from
    /// numstat and are 0.
    static func aggregateHistory(repos: [RepoStats]) -> [CodeStatsPoint] {
        let histories = repos.map(\.history)
        // How many of each repo's points are behind us; one walk through all of them.
        var passed = [Int](repeating: 0, count: histories.count)
        return Set(histories.joined().map(\.date)).sorted().map { day in
            var total = 0
            var codeAdded = 0, codeRemoved = 0, dataAdded = 0, dataRemoved = 0
            for (repo, history) in histories.enumerated() {
                while passed[repo] < history.count, history[passed[repo]].date <= day {
                    let point = history[passed[repo]]
                    passed[repo] += 1
                    guard point.date == day else { continue }
                    codeAdded += point.codeAdded
                    codeRemoved += point.codeRemoved
                    dataAdded += point.dataAdded
                    dataRemoved += point.dataRemoved
                }
                if passed[repo] > 0 { total += history[passed[repo] - 1].netLines }
            }
            return CodeStatsPoint(date: day, totalLines: total, code: total,
                                  comment: 0, blank: 0, totalFiles: 0,
                                  dayAdded: codeAdded + dataAdded, dayRemoved: codeRemoved + dataRemoved,
                                  codeAdded: codeAdded, codeRemoved: codeRemoved,
                                  dataAdded: dataAdded, dataRemoved: dataRemoved)
        }
    }

    /// An all-zero `CodeStats` for a repo nothing is known of.
    static func emptyStats(now: Date) -> CodeStats { stats(of: [], skippedBinary: 0, now: now) }
}

private extension StatsFailure {
    var state: StatsState {
        switch self {
        case .notDownloaded: return .notDownloaded
        case .refused(let reason), .failed(let reason): return .failed(reason)
        }
    }
}
