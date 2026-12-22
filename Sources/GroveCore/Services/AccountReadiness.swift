// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Darwin
import Foundation

/// Whether a session can be started in a folder under an account without Claude Code
/// stopping at a question first. Read from the account's own files and never written there:
/// what the user has not agreed to as this account is theirs to agree to.
public struct AccountReadiness: Sendable, Equatable {
    public enum Obstacle: Sendable, Equatable {
        /// The account's folder has never been through Claude Code's first run.
        case neverOpened
        /// "Do you trust the files in this folder?" has no yes for this folder yet. `folder`:
        /// the one Claude Code asks about, which for a git repository is its root.
        case untrusted(folder: String)
        /// The warning about running without permission prompts has not been accepted.
        case bypassNotAccepted
    }

    public let obstacles: [Obstacle]
    /// Claude Code asks once whether to turn on Claude in Chrome; the account has not answered.
    public let asksAboutChrome: Bool

    public static func of(configDir: String, folder: String, skipsPermissions: Bool,
                          home: String = NSHomeDirectory()) -> AccountReadiness {
        let dir = AccountQueue.key(configDir)
        let own = object(isDefaultClaudeDir(dir, home: home) ? home + "/.claude.json" : dir + "/.claude.json")
        let settings = object(dir + "/settings.json")
        guard own["hasCompletedOnboarding"] as? Bool == true else {
            return AccountReadiness(obstacles: [.neverOpened], asksAboutChrome: true)
        }
        var obstacles: [Obstacle] = []
        let projects = own["projects"] as? [String: Any] ?? [:]
        let asked = trustFolder(for: folder)
        if !isTrusted(asked, projects: projects) { obstacles.append(.untrusted(folder: asked.path)) }
        if skipsPermissions, settings["skipDangerousModePermissionPrompt"] as? Bool != true,
           own["bypassPermissionsModeAccepted"] as? Bool != true { obstacles.append(.bypassNotAccepted) }
        return AccountReadiness(obstacles: obstacles, asksAboutChrome: own["claudeInChromeDefaultEnabled"] as? Bool == nil)
    }

    private static func object(_ path: String) -> [String: Any] {
        guard let data = FileManager.default.contents(atPath: path) else { return [:] }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
    }

    /// The folder whose answer counts for `folder`: the root of its git repository, the main
    /// checkout's for a linked worktree; outside a repository the folder itself, or any
    /// folder above it.
    static func trustFolder(for folder: String) -> (path: String, isRepository: Bool) {
        let real = realPath(folder)
        var directory = real
        while true {
            let mark = directory + "/.git"
            var isDirectory: ObjCBool = false
            if FileManager.default.fileExists(atPath: mark, isDirectory: &isDirectory) {
                return (isDirectory.boolValue ? directory : mainCheckout(ofLink: mark) ?? directory, true)
            }
            guard directory != "/", !directory.isEmpty else { return (real, false) }
            directory = (directory as NSString).deletingLastPathComponent
        }
    }

    /// A linked worktree's `.git` is a file that names its place in the main repository's
    /// `.git/worktrees`; a submodule's names `.git/modules`, and is a repository of its own.
    private static func mainCheckout(ofLink file: String) -> String? {
        guard let text = try? String(contentsOfFile: file, encoding: .utf8), text.hasPrefix("gitdir:") else { return nil }
        let base = (file as NSString).deletingLastPathComponent
        func absolute(_ path: String, from: String) -> String {
            (path.hasPrefix("/") ? path : (from as NSString).appendingPathComponent(path) as String)
        }
        let gitdir = absolute(text.dropFirst("gitdir:".count).trimmingCharacters(in: .whitespacesAndNewlines), from: base)
        guard let common = try? String(contentsOfFile: gitdir + "/commondir", encoding: .utf8) else { return nil }
        let shared = realPath(absolute(common.trimmingCharacters(in: .whitespacesAndNewlines), from: gitdir))
        guard (shared as NSString).lastPathComponent == ".git" else { return nil }
        return (shared as NSString).deletingLastPathComponent
    }

    private static func isTrusted(_ asked: (path: String, isRepository: Bool), projects: [String: Any]) -> Bool {
        func accepted(_ path: String) -> Bool {
            (projects[path] as? [String: Any])?["hasTrustDialogAccepted"] as? Bool == true
        }
        if accepted(asked.path) { return true }
        guard !asked.isRepository else { return false }
        var directory = asked.path
        while directory != "/", !directory.isEmpty {
            directory = (directory as NSString).deletingLastPathComponent
            if accepted(directory) { return true }
        }
        return false
    }

    /// `/tmp/x` → `/private/tmp/x`: the spelling Claude Code keeps folders under.
    static func realPath(_ path: String) -> String {
        guard let resolved = realpath(path, nil) else { return path }
        defer { free(resolved) }
        return String(cString: resolved)
    }
}
