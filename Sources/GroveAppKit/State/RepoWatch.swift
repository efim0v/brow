// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Foundation
import GroveCore

/// Scans a project again when git itself wrote to one of its repositories — a commit, a
/// branch, a worktree added or removed — instead of looking every few seconds whether it did.
///
/// The system's file events are listened to only while the panel is open. What happened while
/// it was closed is asked of the system's journal when it opens again, so a closed panel
/// costs nothing, however busy the repositories are.
@MainActor
final class RepoWatch {
    private weak var state: AppState?
    private var watch: FolderWatch?
    private var isRunning = false
    /// The `.git` folders watched, with their project.
    private var gitFolders: [String: UUID] = [:]
    /// Where in the journal to listen from the next time; nil before the first scan.
    private var since: UInt64?
    /// A scan a change asked for that waits its turn, and when the last one was asked for.
    private var waiting: [UUID: Task<Void, Never>] = [:]
    private var lastAsked: [UUID: Date] = [:]

    /// How long a burst of events is gathered: one commit writes a dozen files.
    static let latency: TimeInterval = 0.5
    /// A repository a dozen agents commit to is not scanned at each commit.
    static let spacing: TimeInterval = 5

    init(state: AppState) {
        self.state = state
    }

    /// Every project is about to be read: what happened before this moment does not matter —
    /// unless one was being read already, and will not be again.
    func scanningEverything() {
        guard watch == nil, since == nil || state?.scans.isBusy == false else { return }
        since = FolderWatch.now
    }

    func start() {
        guard !isRunning else { return }
        isRunning = true
        reposChanged()
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        // A change still waiting for its scan is asked of the journal again.
        if let watch, waiting.isEmpty { since = watch.heard }
        watch = nil
        gitFolders = [:]
        waiting.values.forEach { $0.cancel() }
        waiting = [:]
    }

    /// The projects' repositories may be others than the ones watched.
    func reposChanged() {
        guard isRunning, let state else { return }
        var folders: [String: UUID] = [:]
        for (id, snapshot) in state.snapshots {
            // As events name them, symlinks resolved.
            for repo in snapshot.repos { folders[Self.real(repo.path) + "/.git"] = id }
        }
        guard folders != gitFolders else { return }
        gitFolders = folders
        let from = watch?.heard ?? since ?? FolderWatch.now
        since = from
        watch = FolderWatch(folders: folders.keys.sorted(), since: from, latency: Self.latency) { [weak self] changes in
            Task { @MainActor in self?.changed(changes) }
        }
    }

    private func changed(_ changes: FolderWatch.Changes) {
        guard isRunning else { return }
        var projects = Set<UUID>()
        for (folder, id) in gitFolders where !projects.contains(id) {
            let inside = changes.paths.filter { $0 == folder || $0.hasPrefix(folder + "/") }
            if changes.missedSome ? !inside.isEmpty : inside.contains(where: { Self.matters($0.dropFirst(folder.count + 1)) }) {
                projects.insert(id)
            }
        }
        // An event about a folder above them all: which repository it was is not known.
        if changes.missedSome, projects.isEmpty { projects = Set(gitFolders.values) }
        projects.forEach(scanSoon)
    }

    private func scanSoon(_ id: UUID) {
        guard waiting[id] == nil else { return }
        let wait = lastAsked[id].map { Self.spacing - Date().timeIntervalSince($0) } ?? 0
        waiting[id] = Task { [weak self] in
            if wait > 0 { try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000)) }
            guard !Task.isCancelled, let self else { return }
            self.waiting[id] = nil
            self.lastAsked[id] = Date()
            self.state?.scan(id, fresh: true)
        }
    }

    /// Whether a scan could read something else after a change of this file, named from the
    /// repository's `.git`: where HEAD and the branches point, and which worktrees there are.
    /// Not the objects, the logs or an index, which git writes far more often.
    nonisolated static func matters(_ path: Substring) -> Bool {
        guard !path.hasSuffix(".lock") else { return false }
        if path == "HEAD" || path == "packed-refs" { return true }
        let parts = path.split(separator: "/")
        switch parts.first {
        case "refs", "reftable": return true
        case "worktrees": return parts.count <= 2 || (parts.count == 3 && ["HEAD", "gitdir"].contains(parts[2]))
        default: return false
        }
    }

    private static func real(_ path: String) -> String {
        guard let resolved = realpath(path, nil) else { return path }
        defer { free(resolved) }
        return String(cString: resolved)
    }
}
