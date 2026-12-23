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
    /// future Claude store is a one-line change here.
    public static let wholesaleDirs: [String] = ["file-history", "tasks", "session-env"]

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

    /// The folders of `projects/` that are links to nothing.
    public func brokenProjectLinks(accountDir: String) -> [String] {
        let projects = accountDir + "/projects"
        return ((try? FileManager.default.contentsOfDirectory(atPath: projects)) ?? []).filter { name in
            Self.isBroken(projects + "/" + name)
        }.sorted()
    }

    /// A link to nothing.
    static func isBroken(_ link: String) -> Bool {
        (try? FileManager.default.destinationOfSymbolicLink(atPath: link)) != nil && !FileManager.default.fileExists(atPath: link)
    }

    /// Gives every link of an account that leads nowhere its folder again.
    public func repairLinks(accountDir: String, canonicalDir: String) throws {
        let fm = FileManager.default
        for name in Self.wholesaleDirs where Self.isBroken(accountDir + "/" + name) {
            _ = try linkOneWholesale(name: name, accountDir: accountDir, canonicalDir: canonicalDir, backupLabel: "", onKept: { _, _ in }, fm: fm)
        }
        for name in brokenProjectLinks(accountDir: accountDir) {
            let folder = canonicalDir + "/projects/" + name, link = accountDir + "/projects/" + name
            try fm.createDirectory(atPath: folder, withIntermediateDirectories: true)
            if (try? fm.destinationOfSymbolicLink(atPath: link)) == folder { continue }
            try fm.removeItem(atPath: link)
            try fm.createSymbolicLink(atPath: link, withDestinationPath: folder)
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

    /// Moves what `target` lacks out of `source`, folder by folder. What both have, each in its
    /// own way, stays in `source`, and its path is added to `kept`.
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
                kept.append(path)
            }
        }
        return moved
    }

    private static func timestamp() -> String {
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.timeZone = TimeZone(identifier: "UTC")
        fmt.dateFormat = "yyyyMMdd-HHmmss"
        return fmt.string(from: Date())
    }
}
