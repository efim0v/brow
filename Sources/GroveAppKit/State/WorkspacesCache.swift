// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Foundation
import GroveCore

/// What the Projects list and the projects showed last, kept in one small file so that the
/// next launch has them on the first frame, before a transcript or a repository is read.
///
/// For looking, never for acting: nothing that was running is in here — its types have no
/// place for it — and every action reads what it needs again when it is asked for.
struct WorkspacesCache: Codable, Equatable {
    /// Raised with any change to what is written: a file of another version is not read.
    static let version = 1

    var version = Self.version
    var projects: [SavedProject]

    struct SavedProject: Codable, Equatable {
        let id: UUID
        /// The folders its sessions were listed from: with others in the config by now, the
        /// rows are of some other project.
        let path: String
        let root: String
        let sessionCount: Int
        let rows: [SavedRow]
        let snapshot: SavedSnapshot?
    }

    struct SavedRow: Codable, Equatable {
        let sessionId: String
        let title: String
        let cwd: String
        let location: String
        let accountName: String
        let lastActivity: Date
        let preview: SessionPreview?
        let gitBranch: String?
        let transcriptPath: String?
    }

    struct SavedSnapshot: Codable, Equatable {
        let project: ProjectConfig
        let repos: [RepoInfo]
        let workspaces: [SavedWorkspace]
        let loose: [SavedWorktree]
    }

    struct SavedWorkspace: Codable, Equatable {
        let name: String
        let umbrellaPath: String
        let repos: [WorkspaceRepoState]
        let nestedWorktrees: [WorkspaceRepoState]
        let parentName: String?
        let sessions: [ClaudeSession]
    }

    struct SavedWorktree: Codable, Equatable {
        let repo: RepoInfo
        let entry: WorktreeEntry
        let meta: WorktreeMeta?
        let sessions: [ClaudeSession]
    }
}

// MARK: - The file

extension WorkspacesCache {
    /// nil without a file, or with one that is unreadable or of another version: the list
    /// then fills as it did before there was a cache.
    static func load(from file: URL) -> WorkspacesCache? {
        guard let data = try? Data(contentsOf: file),
              let cache = try? JSONDecoder().decode(WorkspacesCache.self, from: data), cache.version == version
        else { return nil }
        return cache
    }

    func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(self)
    }

    /// Replaces the file in one step, readable by its owner alone from the first byte: it
    /// holds the ends of conversations.
    static func write(_ data: Data, to file: URL) throws {
        let fm = FileManager.default
        let folder = file.deletingLastPathComponent()
        if !fm.fileExists(atPath: folder.path) {
            try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        }
        let temporary = folder.appendingPathComponent(".\(file.lastPathComponent).\(UUID().uuidString)")
        guard fm.createFile(atPath: temporary.path, contents: data, attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        guard rename(temporary.path, file.path) == 0 else {
            let failure = POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            try? fm.removeItem(at: temporary)
            throw failure
        }
    }
}

// MARK: - To and from what the screens show

extension WorkspacesCache.SavedRow {
    /// `withText`: with the prompt and Claude's lines; without them (Settings › Workspaces ›
    /// message previews off) the title is only ever one that is not a prompt either.
    init(_ row: ProjectSessionRow, withText: Bool) {
        self.init(sessionId: row.sessionId,
                  title: withText ? row.title : row.preview?.title ?? String(row.sessionId.prefix(8)),
                  cwd: row.cwd, location: row.location, accountName: row.accountName, lastActivity: row.lastActivity,
                  preview: row.preview?.saved(withText: withText), gitBranch: row.gitBranch, transcriptPath: row.transcriptPath)
    }

    /// The row as it is with nothing running: what runs is read at launch, a moment later.
    var row: ProjectSessionRow {
        ProjectSessionRow(sessionId: sessionId, title: title, cwd: cwd, location: location, accountName: accountName,
                          lastActivity: lastActivity, state: .closed, cmuxWorkspaceId: nil, preview: preview,
                          gitBranch: gitBranch, transcriptPath: transcriptPath)
    }
}

extension WorkspacesCache.SavedSnapshot {
    init(_ snapshot: ProjectSnapshot, withText: Bool) {
        func saved(_ sessions: [ClaudeSession]) -> [ClaudeSession] { sessions.map { $0.saved(withText: withText) } }
        self.init(project: snapshot.project, repos: snapshot.repos, workspaces: snapshot.workspaces.map {
            .init(name: $0.name, umbrellaPath: $0.umbrellaPath, repos: $0.repos, nestedWorktrees: $0.nestedWorktrees,
                  parentName: $0.parentName, sessions: saved($0.sessions))
        }, loose: snapshot.loose.map {
            .init(repo: $0.repo, entry: $0.entry, meta: $0.meta, sessions: saved($0.sessions))
        })
    }

    var snapshot: ProjectSnapshot {
        ProjectSnapshot(project: project, repos: repos, workspaces: workspaces.map {
            FeatureWorkspace(name: $0.name, umbrellaPath: $0.umbrellaPath, repos: $0.repos,
                             nestedWorktrees: $0.nestedWorktrees, parentName: $0.parentName, sessions: $0.sessions,
                             liveProcesses: [], cmuxWorkspaces: [])
        }, loose: loose.map {
            LooseWorktree(repo: $0.repo, entry: $0.entry, meta: $0.meta, sessions: $0.sessions, liveProcesses: [],
                          cmuxWorkspaces: [])
        }, errors: [])
    }
}

private extension ClaudeSession {
    func saved(withText: Bool) -> ClaudeSession {
        ClaudeSession(id: id, cwd: cwd, title: title, lastActivity: lastActivity, accountName: accountName,
                      gitBranch: gitBranch, createdAt: createdAt, turnCount: turnCount, model: model,
                      preview: preview?.saved(withText: withText), transcriptPath: transcriptPath)
    }
}

private extension SessionPreview {
    /// What of a preview goes to the disk: no login ever, and no word of the conversation
    /// unless previews are shown.
    func saved(withText: Bool) -> SessionPreview {
        SessionPreview(prompt: withText ? prompt : nil, reply: withText ? reply : nil, tool: tool, title: title,
                       turn: turn, at: at, pendingInput: withText ? pendingInput : nil,
                       question: withText ? question : nil, sender: sender, gitBranch: gitBranch, model: model,
                       replyIsCurrent: replyIsCurrent, peer: peer, isSettled: isSettled)
    }
}

// MARK: - AppState

extension AppState {
    /// One file, written in the order it was asked for, off the main actor.
    private static let cacheQueue = DispatchQueue(label: "dev.artemefimov.brow.workspaces-cache", qos: .utility)

    /// Fills the list from the last launch's file, before anything is read: called once, as
    /// the state is made. Only projects still in the config at the same folders.
    func restoreCache() {
        guard let cache = WorkspacesCache.load(from: folders.cacheFile) else { return }
        for saved in cache.projects {
            guard let project = config.projects.first(where: { $0.id == saved.id }),
                  expandTilde(project.path) == saved.path, workspacesRoot(of: project) == saved.root else { continue }
            recentSessionsByProject[project.id] = saved.rows.map(\.row)
            sessionCountByProject[project.id] = saved.sessionCount
            if let snapshot = saved.snapshot, snapshot.project == project { snapshots[project.id] = snapshot.snapshot }
        }
        savedCache = cache
        noteFirstRows(from: "the cache")
    }

    /// Writes the file a little after the last change: a launch changes the list several
    /// times in its first second.
    func saveCacheSoon() {
        cacheSave?.cancel()
        cacheSave = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard !Task.isCancelled else { return }
            self?.saveCache()
        }
    }

    /// Writes the file now, if it would say anything new. Without `mayWrite`: that guards
    /// Grove's files, and this one is Brow's own.
    func saveCache() {
        cacheSave?.cancel()
        cacheSave = nil
        // Before anything was read there is nothing the file does not know better. An empty
        // list later is one whose last project was removed.
        guard hasIndex || savedCache != nil || !recentSessionsByProject.isEmpty || !snapshots.isEmpty else { return }
        let cache = currentCache()
        guard cache != savedCache else { return }
        savedCache = cache
        let file = folders.cacheFile
        Self.cacheQueue.async {
            do {
                try WorkspacesCache.write(try cache.encoded(), to: file)
            } catch {
                GroveLog.workspaces.error("workspaces-cache.json not written: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    /// Writes the file and waits for it: Brow is quitting, or Workspaces stops.
    func flushCache() {
        saveCache()
        Self.cacheQueue.sync {}
    }

    private func currentCache() -> WorkspacesCache {
        let withText = showsMessagePreviews
        return WorkspacesCache(projects: config.projects.map { project in
            .init(id: project.id, path: expandTilde(project.path), root: workspacesRoot(of: project),
                  sessionCount: sessionCountByProject[project.id] ?? 0,
                  rows: (recentSessionsByProject[project.id] ?? []).map { .init($0, withText: withText) },
                  snapshot: snapshots[project.id].map { .init($0, withText: withText) })
        })
    }
}
