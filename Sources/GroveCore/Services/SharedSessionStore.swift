// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Foundation

/// Symlink-based shared session store (spec §5, decisions D1/D2). The canonical
/// store is the default `~/.claude` account; additional accounts link INTO it so
/// a conversation is one physical artifact reachable from every account. This
/// type takes explicit STRING paths for both the canonical dir and an account
/// dir — it NEVER hardcodes `~/.claude` — so tests inject temp dirs and the real
/// store is never touched. A `struct` over `FileManager`: no stored state.
///
/// Two store shapes (spec §2):
/// - wholesale, UUID-keyed: `file-history`, `tasks`, `session-env` — the WHOLE
///   dir is symlinked (UUID entries → collision-free).
/// - cwd-keyed: `projects/<mangle(cwd)>` — symlinked PER WORKSPACE.
///
/// Every mutation is non-destructive: it migrates by MOVING entries into canonical
/// only when canonical lacks them, backs up the account's real dir before replacing
/// it with a symlink, and is idempotent + reversible (`unlink`).
public struct SharedSessionStore: Sendable {
    public init() {}

    /// UUID-keyed stores shared wholesale. The single source of truth — adding a
    /// future Claude store is a one-line change here (and `verify` flags unknown ones).
    public static let wholesaleDirs: [String] = ["file-history", "tasks", "session-env"]

    /// Top-level dirs that are NOT shared session stores: the cwd-keyed `projects`,
    /// Claude Code's own per-install folders (its documented `~/.claude` contents —
    /// settings, extensions, caches, logs, backups) and the engine's own `grove` and
    /// `grove-backup`. `verify` never flags these, whatever is in them.
    ///
    /// Not the only filter: an unknown folder is flagged only when it is keyed by
    /// session id (`isSessionKeyed`), which is what a new store that should be shared
    /// would look like. A 6-name list alone flagged 11 of the 14 folders a current
    /// Claude Code writes, and every linked account opened with a red banner (grove#7).
    public static let knownNonSharedDirs: Set<String> = [
        // Claude Code: sessions and their side files, kept per account.
        "projects", "sessions", "shell-snapshots", "todos", "statsig", "debug", "paste-cache",
        "plans", "usage-data", "cache", "backups", "logs", "telemetry", "downloads",
        // Claude Code: what the user installs or writes.
        "plugins", "commands", "agents", "skills", "output-styles", "hooks", "ide", "local", "rules",
        // The engine's own: status-line captures and link backups.
        "grove", "grove-backup",
    ]

    /// Whether a folder's entries are named by session id (`<uuid>`, `<uuid>.json`,
    /// `<uuid>-agent-…`): the shape of a store Claude Code keys by session, which
    /// `wholesaleDirs` must list to share.
    public static func isSessionKeyed(_ entries: [String]) -> Bool {
        entries.contains { name in
            name.count >= 36 && UUID(uuidString: String(name.prefix(36))) != nil
        }
    }

    /// Links every wholesale dir of `accountDir` into `canonicalDir` (migrate-merge
    /// existing entries with a backup, then replace with a symlink). Idempotent.
    /// Returns human-readable log lines (one per dir). Throws only on unexpected
    /// FileManager errors.
    /// `onKept`: told what both sides had, each in its own way, and where the account's now is.
    @discardableResult
    public func ensureLinked(accountDir: String, canonicalDir: String, onKept: ([String], String) -> Void = { _, _ in }) throws -> [String] {
        let fm = FileManager.default
        let backupLabel = "link-" + Self.timestamp()
        var log: [String] = []
        for name in Self.wholesaleDirs {
            log.append(try linkOneWholesale(name: name,
                                            accountDir: accountDir,
                                            canonicalDir: canonicalDir,
                                            backupLabel: backupLabel,
                                            onKept: onKept, fm: fm))
        }
        return log
    }

    /// Ensures `accountDir/projects/<mangledCwd>` is a symlink into the same path
    /// under `canonicalDir` (migrate-merge if it is a real dir). Returns true when
    /// it created or changed the link, false when it was already correct.
    @discardableResult
    public func ensureWorkspaceLinked(accountDir: String, canonicalDir: String,
                                      mangledCwd: String, onKept: ([String], String) -> Void = { _, _ in }) throws -> Bool {
        let fm = FileManager.default
        let name = "projects/" + mangledCwd
        let accountPath = accountDir + "/" + name
        let canonicalPath = canonicalDir + "/" + name

        // Ensure the parent projects dirs exist on both sides so the per-cwd leaf
        // can be symlinked beside any other already-real per-cwd dirs.
        try fm.createDirectory(atPath: canonicalDir + "/projects",
                               withIntermediateDirectories: true)
        try fm.createDirectory(atPath: accountDir + "/projects",
                               withIntermediateDirectories: true)
        // Canonical leaf must exist as a real dir so the symlink resolves.
        try fm.createDirectory(atPath: canonicalPath, withIntermediateDirectories: true)

        // Already a correct symlink → no change.
        if let dest = try? fm.destinationOfSymbolicLink(atPath: accountPath), dest == canonicalPath {
            return false
        }

        var isDir: ObjCBool = false
        let exists = fm.fileExists(atPath: accountPath, isDirectory: &isDir)
        let isSymlink = (try? fm.attributesOfItem(atPath: accountPath)[.type] as? FileAttributeType)
            == FileAttributeType.typeSymbolicLink

        if isSymlink {
            // A symlink pointing somewhere else → repoint.
            try fm.removeItem(atPath: accountPath)
            try fm.createSymbolicLink(atPath: accountPath, withDestinationPath: canonicalPath)
            return true
        } else if exists && isDir.boolValue {
            // A real dir → migrate-merge then back up then symlink.
            let backupLabel = "workspace-" + Self.timestamp()
            let backupDir = accountDir + "/grove-backup/" + backupLabel
            try migrateMergeAndLink(accountPath: accountPath,
                                    canonicalPath: canonicalPath,
                                    backupDir: backupDir,
                                    backupName: mangledCwd,
                                    onKept: onKept, fm: fm)
            return true
        } else {
            // Absent → create the symlink.
            try fm.createSymbolicLink(atPath: accountPath, withDestinationPath: canonicalPath)
            return true
        }
    }

    /// Self-check across linked accounts: a wholesale dir that is a broken symlink, the
    /// folders of `projects/` that are (`brokenProjectLinks`: their sessions cannot be
    /// seen, nor new ones kept), a wholesale dir that is still a real dir (never linked),
    /// and any UNKNOWN
    /// folder keyed by session id that isn't in `wholesaleDirs` (so a future Claude
    /// store surfaces as a banner instead of silently diverging). Returns issue
    /// strings (empty = healthy). Never throws — a verify failure must not crash
    /// startup.
    public func verify(accountDirs: [String], canonicalDir: String) -> [String] {
        let fm = FileManager.default
        var issues: [String] = []
        for accountDir in accountDirs {
            for name in Self.wholesaleDirs {
                let path = accountDir + "/" + name
                if let dest = try? fm.destinationOfSymbolicLink(atPath: path) {
                    // It is a symlink — check the target exists on disk.
                    if !fm.fileExists(atPath: dest) {
                        issues.append("\(accountDir): \(name) symlink is broken")
                    }
                } else {
                    var isDir: ObjCBool = false
                    if fm.fileExists(atPath: path, isDirectory: &isDir) && isDir.boolValue {
                        issues.append("\(accountDir): \(name) is a real dir, not shared (run Link)")
                    }
                    // Absent → not an issue.
                }
            }
            issues += brokenProjectLinks(accountDir: accountDir).map { "\(accountDir): projects/\($0) symlink is broken" }
            let entries = (try? fm.contentsOfDirectory(atPath: accountDir)) ?? []
            for entry in entries {
                if entry.hasPrefix(".") { continue }
                if Self.wholesaleDirs.contains(entry) { continue }
                if Self.knownNonSharedDirs.contains(entry) { continue }
                var isDir: ObjCBool = false
                let path = accountDir + "/" + entry
                guard fm.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue,
                      Self.isSessionKeyed((try? fm.contentsOfDirectory(atPath: path)) ?? [])
                else { continue }
                issues.append("\(accountDir): unknown session store '\(entry)' (keyed by session id, not in wholesaleDirs)")
            }
        }
        return issues
    }

    /// The folders of `projects/` that are links to nothing.
    public func brokenProjectLinks(accountDir: String) -> [String] {
        let projects = accountDir + "/projects"
        return ((try? FileManager.default.contentsOfDirectory(atPath: projects)) ?? []).filter { name in
            Self.isBroken(projects + "/" + name)
        }.sorted()
    }

    private static func isBroken(_ link: String) -> Bool {
        (try? FileManager.default.destinationOfSymbolicLink(atPath: link)) != nil && !FileManager.default.fileExists(atPath: link)
    }

    /// Gives every link of an account that leads nowhere its folder again.
    public func repairLinks(accountDir: String, canonicalDir: String) throws {
        let fm = FileManager.default
        for name in Self.wholesaleDirs where Self.isBroken(accountDir + "/" + name) {
            _ = try linkOneWholesale(name: name, accountDir: accountDir, canonicalDir: canonicalDir, backupLabel: "", onKept: { _, _ in }, fm: fm)
        }
        for name in brokenProjectLinks(accountDir: accountDir) {
            try ensureWorkspaceLinked(accountDir: accountDir, canonicalDir: canonicalDir, mangledCwd: name)
        }
    }

    /// How many links of an account lead nowhere.
    public func brokenLinks(accountDir: String) -> Int {
        brokenProjectLinks(accountDir: accountDir).count + Self.wholesaleDirs.filter { Self.isBroken(accountDir + "/" + $0) }.count
    }

    /// Reverses `ensureLinked` for one account: replaces each wholesale symlink with
    /// a real dir whose contents are copied back from canonical (the account keeps
    /// its history; canonical stays intact for other accounts). Idempotent. Per-
    /// workspace `projects` symlinks are left as-is (harmless dangling is impossible —
    /// they point at canonical which still exists).
    public func unlink(accountDir: String, canonicalDir: String) throws {
        let fm = FileManager.default
        for name in Self.wholesaleDirs {
            let accountPath = accountDir + "/" + name
            let canonicalPath = canonicalDir + "/" + name
            guard (try? fm.destinationOfSymbolicLink(atPath: accountPath)) != nil else {
                // Real dir or absent → leave it (idempotent).
                continue
            }
            try fm.removeItem(atPath: accountPath)
            if fm.fileExists(atPath: canonicalPath) {
                try fm.copyItem(atPath: canonicalPath, toPath: accountPath)
            } else {
                try fm.createDirectory(atPath: accountPath, withIntermediateDirectories: true)
            }
        }
    }

    // MARK: - private helpers

    private func linkOneWholesale(name: String, accountDir: String, canonicalDir: String,
                                  backupLabel: String, onKept: ([String], String) -> Void, fm: FileManager) throws -> String {
        let accountPath = accountDir + "/" + name
        let canonicalPath = canonicalDir + "/" + name

        // Ensure canonical exists as a real directory.
        var canonIsDir: ObjCBool = false
        if !(fm.fileExists(atPath: canonicalPath, isDirectory: &canonIsDir) && canonIsDir.boolValue) {
            try fm.createDirectory(atPath: canonicalPath, withIntermediateDirectories: true)
        }

        // Already a correct symlink?
        if let dest = try? fm.destinationOfSymbolicLink(atPath: accountPath) {
            if dest == canonicalPath {
                return "\(name): already linked"
            }
            // A symlink to somewhere else → repoint.
            try fm.removeItem(atPath: accountPath)
            try fm.createSymbolicLink(atPath: accountPath, withDestinationPath: canonicalPath)
            return "\(name): repointed → canonical"
        }

        var isDir: ObjCBool = false
        let exists = fm.fileExists(atPath: accountPath, isDirectory: &isDir)
        if exists && isDir.boolValue {
            // A real directory → migrate-merge, back up, symlink.
            let backupDir = accountDir + "/grove-backup/" + backupLabel
            let moved = try migrateMergeAndLink(accountPath: accountPath,
                                                canonicalPath: canonicalPath,
                                                backupDir: backupDir,
                                                backupName: name,
                                                onKept: onKept, fm: fm)
            return "\(name): migrated \(moved) entries, linked"
        } else {
            // Absent → create the symlink.
            try fm.createSymbolicLink(atPath: accountPath, withDestinationPath: canonicalPath)
            return "\(name): linked (was empty)"
        }
    }

    /// Migrate-merges a real `accountPath` directory into `canonicalPath`, folders both have
    /// included, backs up whatever remains under `backupDir/backupName`, then creates the
    /// symlink at `accountPath`. Returns the number of entries actually moved.
    @discardableResult
    private func migrateMergeAndLink(accountPath: String, canonicalPath: String,
                                     backupDir: String, backupName: String,
                                     onKept: ([String], String) -> Void, fm: FileManager) throws -> Int {
        var kept: [String] = []
        let moved = try join(accountPath, into: canonicalPath, at: "", &kept, fm)
        // Back up whatever remains of accountPath (conflicting entries or empty shell).
        try fm.createDirectory(atPath: backupDir, withIntermediateDirectories: true)
        let backup = backupDir + "/" + (backupName as NSString).lastPathComponent
        try fm.moveItem(atPath: accountPath, toPath: backup)
        // Create the symlink.
        try fm.createSymbolicLink(atPath: accountPath, withDestinationPath: canonicalPath)
        if !kept.isEmpty { onKept(kept.sorted(), backup) }
        return moved
    }

    /// Moves what `target` lacks out of `source`, folder by folder: a memory or an agents'
    /// folder both sides have loses nothing. What both have, each in its own way, stays in
    /// `source`, and its path is added to `kept`; only the index of a memory is joined, line
    /// by line.
    private func join(_ source: String, into target: String, at path: String, _ kept: inout [String], _ fm: FileManager) throws -> Int {
        var moved = 0
        for name in (try? fm.contentsOfDirectory(atPath: source)) ?? [] {
            let (mine, theirs, path) = (source + "/" + name, target + "/" + name, path.isEmpty ? name : path + "/" + name)
            var isFolder: ObjCBool = false, isTheirFolder: ObjCBool = false
            guard fm.fileExists(atPath: theirs, isDirectory: &isTheirFolder) || FileStat(theirs) != nil else {
                try fm.moveItem(atPath: mine, toPath: theirs)
                moved += 1
                continue
            }
            _ = fm.fileExists(atPath: mine, isDirectory: &isFolder)
            if isFolder.boolValue, isTheirFolder.boolValue {
                moved += try join(mine, into: theirs, at: path, &kept, fm)
            } else if isFolder.boolValue || isTheirFolder.boolValue || !fm.contentsEqual(atPath: mine, andPath: theirs) {
                if name == "MEMORY.md", !isFolder.boolValue, !isTheirFolder.boolValue, Self.addLines(of: mine, to: theirs) { continue }
                kept.append(path)
            }
        }
        return moved
    }

    /// Adds to a memory's index the lines it does not have. false: one of the two is not text.
    private static func addLines(of source: String, to target: String) -> Bool {
        guard let mine = try? String(contentsOfFile: source, encoding: .utf8), var theirs = try? String(contentsOfFile: target, encoding: .utf8) else { return false }
        let known = Set(theirs.components(separatedBy: "\n"))
        let new = mine.components(separatedBy: "\n").filter { !$0.isEmpty && !known.contains($0) }
        if !theirs.isEmpty, !theirs.hasSuffix("\n") { theirs += "\n" }
        return (try? (theirs + new.map { $0 + "\n" }.joined()).write(toFile: target, atomically: true, encoding: .utf8)) != nil
    }

    private static func timestamp() -> String {
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.timeZone = TimeZone(identifier: "UTC")
        fmt.dateFormat = "yyyyMMdd-HHmmss"
        return fmt.string(from: Date())
    }
}
