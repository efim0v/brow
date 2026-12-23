// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Foundation

/// The plugin `brow` in one account of Claude Code: whether it is there, putting it in and
/// taking it out. Always with Claude Code's own `claude plugin`, run as that account: its
/// `settings.json` and `.claude.json` are only read here, never written.
///
/// The account is told the plugin's folder (`ClaudePluginLinks.plugin`) and nothing else. The
/// files are read there at the start of each session, so there is nothing to update in it.
public struct ClaudePlugin: Sendable {
    public static let name = "brow"
    public static let marketplace = "brow-app"
    static let id = "\(name)@\(marketplace)"
    /// The first Claude Code whose `plugin install` takes a folder (`--marketplace`).
    static let oldestClaude = "2.1.292"

    public enum State: Equatable, Sendable {
        case inStep
        case missing
        /// The user switched it off in Claude Code, and only they switch it on again.
        case switchedOff
        /// It works, and it is not this Brow's: another copy of the app was opened last.
        case otherVersion(String)
        /// It is there and does not work, in Claude Code's words.
        case broken(String)
    }

    public enum Failure: Error, Equatable, LocalizedError {
        case noClaude(String)
        case noFolder(String)
        case tooOld(String)
        case unreadable(String)
        case refused(String)
        /// The app has never run here, or is gone: it puts the plugin's folder there.
        case notOpenedYet

        public var errorDescription: String? {
            switch self {
            case .noClaude(let path): return "Claude Code did not start (\(path))."
            case .noFolder(let path): return "\(path) is not there."
            case .tooOld(let version):
                return "Claude Code \(version) is too old for this. Run `claude update`: it needs \(ClaudePlugin.oldestClaude) or later."
            case .unreadable(let path): return "\(path) cannot be read, or is not valid JSON. Nothing was changed."
            case .refused(let text): return text
            case .notOpenedYet: return "Open Brow once first: the plugin comes with the app."
            }
        }
    }

    let folder: String
    private let version: String
    private let claude: String
    private let runner: CommandRunning
    private let home: String

    public init(folder: String = ClaudePluginLinks().plugin, version: String = BrowVersion.current, claude: String = "claude",
                runner: CommandRunning = ProcessRunner(), home: String = NSHomeDirectory()) {
        self.folder = folder
        self.version = version
        self.claude = claude
        self.runner = runner
        self.home = home
    }

    // MARK: - What Brow does

    /// Whether the account's next session has Brow's tools, by its `settings.json` alone: for
    /// whoever asks often. `state` starts Claude Code and knows more.
    public static func isOn(configDir: String) -> Bool {
        (McpFiles.object(configDir + "/settings.json")["enabledPlugins"] as? [String: Any])?[id] as? Bool ?? false
    }

    public func state(configDir: String) async throws -> State {
        // Asked about a folder that is gone, Claude Code would make a new account of it.
        guard FileManager.default.fileExists(atPath: configDir) else { throw Failure.noFolder(configDir) }
        // With settings it cannot read, Claude Code lists no plugin, and has not lost it.
        try check(configDir + "/settings.json")
        guard let entry = try await entry(configDir) else { return .missing }
        guard entry["enabled"] as? Bool ?? false else { return .switchedOff }
        if let error = (entry["errors"] as? [String])?.first { return .broken(error) }
        let read = entry["folderVersion"] as? String ?? entry["version"] as? String ?? ""
        return isOurs(entry) && read == version ? .inStep : .otherVersion(read)
    }

    /// Puts it in, if it is not there or does not work. One the user has switched off stays
    /// off: `plugin install` would switch it on without a word.
    @discardableResult
    public func install(configDir: String) async throws -> State {
        let before = try await state(configDir: configDir)
        guard before == .switchedOff || FileManager.default.fileExists(atPath: folder) else { throw Failure.notOpenedYet }
        try await checkVersion(configDir)
        try await removeOldServer(configDir)
        switch before {
        case .inStep, .switchedOff: return before
        case .missing: break
        case .otherVersion, .broken:
            // The folder is the right one, and what is wrong is in it: Brow's links.
            if let entry = try await entry(configDir), isOurs(entry) { return before }
            // Claude Code refuses a second folder under one name.
            try await uninstall(configDir: configDir)
        }
        let result = try await run(["install", Self.name, "--marketplace", folder, "--json"], configDir)
        let after = try await state(configDir: configDir)
        guard after != .missing else {
            // The marketplace may be there without the plugin.
            try? await uninstall(configDir: configDir)
            throw refusal(result)
        }
        return after
    }

    /// Takes it out, whether it works or not. Also when Brow's folder is gone.
    public func uninstall(configDir: String) async throws {
        guard FileManager.default.fileExists(atPath: configDir) else { return }
        try check(configDir + "/settings.json")
        try await removeOldServer(configDir)
        guard hasMarketplace(configDir) else { return }
        // The plugin goes with its marketplace; the other way round the marketplace stays.
        let result = try await run(["marketplace", "remove", Self.marketplace, "--json"], configDir)
        guard !hasMarketplace(configDir) else { throw refusal(result) }
    }

    /// Whether the account knows Brow's folder, with the plugin or without it: the user may have
    /// taken only that out, or an installation may have ended half way.
    private func hasMarketplace(_ configDir: String) -> Bool {
        let settings = McpFiles.object(configDir + "/settings.json")
        return (settings["extraKnownMarketplaces"] as? [String: Any])?[Self.marketplace] != nil
            || (settings["enabledPlugins"] as? [String: Any])?[Self.id] != nil
            || McpFiles.object(configDir + "/plugins/known_marketplaces.json")[Self.marketplace] != nil
    }

    // MARK: - Claude Code

    private func isOurs(_ entry: [String: Any]) -> Bool { entry["readFromFolder"] as? String == folder }

    private func entry(_ configDir: String) async throws -> [String: Any]? {
        let result = try await run(["list", "--json"], configDir)
        guard let list = (try? JSONSerialization.jsonObject(with: Data(result.stdout.utf8))) as? [[String: Any]] else {
            // A really old one has no such list.
            try await checkVersion(configDir)
            throw refusal(result)
        }
        return list.first { $0["id"] as? String == Self.id }
    }

    private func checkVersion(_ configDir: String) async throws {
        let result = try await claude(["--version"], configDir)
        guard let version = result.stdout.split(separator: " ").first.map(String.init), version.first?.isNumber ?? false else { throw refusal(result) }
        guard version.compare(Self.oldestClaude, options: .numeric) != .orderedAscending else { throw Failure.tooOld(version) }
    }

    /// `claude mcp add` was how a Brow before this one reached a session. With both, Claude Code
    /// drops the plugin's server, and the tools have names its hook does not know.
    private func removeOldServer(_ configDir: String) async throws {
        let path = McpFiles.account(configDir: configDir, home: home)
        try check(path)
        func isThere() -> Bool {
            let entry = (McpFiles.object(path)["mcpServers"] as? [String: Any])?[Self.name] as? [String: Any]
            guard let command = entry?["command"] as? String, (entry?["args"] as? [String])?.first == "mcp" else { return false }
            return [ToolName.primary, ToolName.legacy].contains((command as NSString).lastPathComponent)
        }
        guard isThere() else { return }
        let result = try await claude(["mcp", "remove", Self.name, "--scope", "user"], configDir)
        guard !isThere() else { throw refusal(result) }
    }

    private func check(_ path: String) throws {
        do { _ = try McpFiles.read(path) } catch { throw Failure.unreadable(path) }
    }

    private func run(_ arguments: [String], _ configDir: String) async throws -> ProcessResult {
        try await claude(["plugin"] + arguments, configDir)
    }

    private func claude(_ arguments: [String], _ configDir: String) async throws -> ProcessResult {
        // The default account is the one with no folder named, whatever home this is.
        let dir = isDefaultClaudeDir(configDir, home: home) ? "~/.claude" : configDir
        let call = TokenKeeper.invocation(claude: claude, args: arguments, configDir: dir)
        let result: ProcessResult
        do {
            // Claude Code reads the project settings of where it starts, and what is switched on or
            // off there counts for more than the account's own. In the home folder those are the
            // default account's; `/` has none.
            result = try await runner.run(call.executable, call.args, cwd: "/", env: call.env, timeout: 30)
        } catch GroveError.timeout {
            throw Failure.refused("Claude Code did not answer in 30 seconds.")
        } catch {
            throw Failure.noClaude(claude)
        }
        if result.exitCode == 127 { throw Failure.noClaude(claude) }
        return result
    }

    /// What Claude Code says went wrong: with `--json` in the first line, else in the first words.
    private func refusal(_ result: ProcessResult) -> Failure {
        let lines = (result.stdout + "\n" + result.stderr).split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let said = lines.lazy.compactMap { (try? JSONSerialization.jsonObject(with: Data($0.utf8))) as? [String: Any] }
            .compactMap { $0["message"] as? String }.first ?? lines.first
        return .refused("Claude Code said: " + (said.map { String($0.prefix(300)) } ?? "nothing (exit \(result.exitCode))"))
    }
}
