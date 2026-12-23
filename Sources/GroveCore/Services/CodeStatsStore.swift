// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Foundation

/// One sampled point on a project's code-stats timeline. `date` is the sample's
/// wall-clock instant; the line/file counts are the scan totals at that moment.
public struct CodeStatsPoint: Sendable, Equatable {
    public let date: Date
    public let totalLines: Int
    public let code: Int
    public let comment: Int
    public let blank: Int
    public let totalFiles: Int
    /// That day's additions, summed across repos (point-in-day, not carry-forward).
    /// Lets the UI sum any window's delta client-side with no re-scan.
    public let dayAdded: Int
    /// That day's removals, summed across repos (point-in-day, not carry-forward).
    public let dayRemoved: Int
    /// That day's additions/removals partitioned by language group: `code*` are non-data
    /// languages (plus unknown-extension paths), `data*` are Data/Prose
    /// (Markdown/JSON/YAML/TOML). `codeAdded + dataAdded == dayAdded` (likewise removed).
    /// Feeds the honest Code/Data delta triangles; the churn bars use the whole totals.
    public let codeAdded: Int
    public let codeRemoved: Int
    public let dataAdded: Int
    public let dataRemoved: Int
    public init(date: Date, totalLines: Int, code: Int, comment: Int, blank: Int,
                totalFiles: Int, dayAdded: Int = 0, dayRemoved: Int = 0,
                codeAdded: Int = 0, codeRemoved: Int = 0,
                dataAdded: Int = 0, dataRemoved: Int = 0) {
        self.date = date
        self.totalLines = totalLines
        self.code = code
        self.comment = comment
        self.blank = blank
        self.totalFiles = totalFiles
        self.dayAdded = dayAdded
        self.dayRemoved = dayRemoved
        self.codeAdded = codeAdded
        self.codeRemoved = codeRemoved
        self.dataAdded = dataAdded
        self.dataRemoved = dataRemoved
    }
}

/// What the Stats tab showed of a project, so that it can show it again before anything is
/// counted.
public struct SavedCodeStats: Codable, Sendable, Equatable {
    /// Each repository on the branch it was shown on.
    public var repos: [RepoStats]
    /// The branches the user picked, by repository path.
    public var branches: [String: String]

    public init(repos: [RepoStats] = [], branches: [String: String] = [:]) {
        self.repos = repos
        self.branches = branches
    }
}

/// Keeps one `SavedCodeStats` per project, and one `RepoStatsCache` file per repository,
/// whichever projects it is in.
public struct CodeStatsStore: Sendable {
    private let dir: URL

    /// `dir` holds the `<project>.json` files, and a folder of its own for the caches.
    public init(dir: URL) {
        self.dir = dir
    }

    private func url(for projectID: UUID) -> URL {
        dir.appendingPathComponent("\(projectID.uuidString).json")
    }

    /// nil when nothing was saved, and for a file that cannot be read: a damaged one, or one
    /// from before 0.6, which held only the sum of the histories and was never read back.
    public func load(projectID: UUID) -> SavedCodeStats? {
        (try? Data(contentsOf: url(for: projectID))).flatMap { try? JSONDecoder().decode(SavedCodeStats.self, from: $0) }
    }

    public func save(projectID: UUID, _ stats: SavedCodeStats) throws {
        var stats = stats
        stats.repos = stats.repos.compactMap(\.lastGood)
        try writePrivately(try JSONEncoder().encode(stats), to: url(for: projectID))
    }

    /// Forgets a project, and what was read of its repositories: another project that has
    /// one of them reads it again in seconds.
    public func delete(projectID: UUID, repoPaths: [String]) {
        for file in [url(for: projectID)] + repoPaths.map(cacheFile) {
            try? FileManager.default.removeItem(at: file)
        }
    }

    /// Opens what was read of the repository at `repoPath`.
    public func cache(repoPath: String) -> RepoStatsCache { RepoStatsCache(file: cacheFile(repoPath: repoPath)) }

    /// Named after the repository's git folder with every link resolved, which is one
    /// however a project's path reaches it.
    private func cacheFile(repoPath: String) -> URL {
        RepoStatsCache.file(forGitDirectory: GitStatsService.standardize(repoPath) + "/.git",
                            in: dir.appendingPathComponent("repositories", isDirectory: true))
    }
}
