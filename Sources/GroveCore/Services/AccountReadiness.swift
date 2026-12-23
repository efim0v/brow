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
        /// "New MCP server found in this project": servers of its `.mcp.json` that have neither
        /// been let in nor turned away.
        case unansweredServers([String])
        /// The account's folder for the project's sessions is a link to nothing: Claude Code
        /// finds none there and keeps none, without a word.
        case brokenLink

        /// Claude Code puts this to whoever sits at the terminal, and goes on once it has its answer.
        public var isAsked: Bool {
            switch self {
            case .untrusted, .bypassNotAccepted, .unansweredServers: return true
            case .neverOpened, .brokenLink: return false
            }
        }
    }

    public let obstacles: [Obstacle]
    /// Claude Code asks once whether to turn on Claude in Chrome; the account has not answered.
    public let asksAboutChrome: Bool

    /// `addedFolders`: those of `--add-dir`, which Claude Code asks about as well.
    /// `readsServers`: false for a session told to pass over the project's own MCP servers.
    public static func of(configDir: String, folder: String, skipsPermissions: Bool, addedFolders: [String] = [],
                          readsServers: Bool = true, home: String = NSHomeDirectory()) -> AccountReadiness {
        let dir = AccountQueue.key(configDir)
        let own = object(isDefaultClaudeDir(dir, home: home) ? home + "/.claude.json" : dir + "/.claude.json")
        let settings = object(dir + "/settings.json")
        guard own["hasCompletedOnboarding"] as? Bool == true else {
            return AccountReadiness(obstacles: [.neverOpened], asksAboutChrome: true)
        }
        var obstacles: [Obstacle] = []
        if SharedSessionStore.isBroken("\(dir)/projects/\(ClaudeService.mangle(folder))") { obstacles.append(.brokenLink) }
        let projects = own["projects"] as? [String: Any] ?? [:]
        for folder in [folder] + addedFolders.map({ $0.hasPrefix("/") ? $0 : folder + "/" + $0 }) {
            let asked = trustFolder(for: folder)
            if !isTrusted(asked, projects: projects) { obstacles.append(.untrusted(folder: asked.path)) }
        }
        // Without permission prompts this one is not put either.
        if readsServers, !skipsPermissions {
            let servers = unansweredServers(in: folder, own: projects, settings: settings)
            if !servers.isEmpty { obstacles.append(.unansweredServers(servers)) }
        }
        if skipsPermissions, settings["skipDangerousModePermissionPrompt"] as? Bool != true,
           own["bypassPermissionsModeAccepted"] as? Bool != true { obstacles.append(.bypassNotAccepted) }
        return AccountReadiness(obstacles: obstacles, asksAboutChrome: own["claudeInChromeDefaultEnabled"] as? Bool == nil)
    }

    /// Claude Code keeps the answer in the project (`.claude/settings.local.json`), where it
    /// counts for every account; older versions kept it with the account.
    private static func unansweredServers(in folder: String, own projects: [String: Any], settings: [String: Any]) -> [String] {
        let servers = object(folder + "/.mcp.json")["mcpServers"] as? [String: Any] ?? [:]
        guard !servers.isEmpty else { return [] }
        var answered: Set<String> = []
        for answers in [settings, object(folder + "/.claude/settings.json"), object(folder + "/.claude/settings.local.json"),
                        projects[realPath(folder)] as? [String: Any], projects[trustFolder(for: folder).path] as? [String: Any]] {
            if answers?["enableAllProjectMcpServers"] as? Bool == true { return [] }
            for key in ["enabledMcpjsonServers", "disabledMcpjsonServers"] { answered.formUnion(answers?[key] as? [String] ?? []) }
        }
        return servers.keys.filter { !answered.contains($0) }.sorted()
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
