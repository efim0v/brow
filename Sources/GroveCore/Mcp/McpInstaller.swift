// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Foundation

/// Puts `brow mcp` into an account and takes it out again, with Claude Code's own command:
/// `claude mcp add --scope user`, run as that account. The account's `.claude.json` is only
/// read here, never written.
///
/// The entry is the same in every account, to the byte, and stays so: `/login` changes the
/// account of a folder, and Claude Code follows a task after a resume only while the server's
/// settings are unchanged. So nothing about the account is in it, and the server finds that
/// out by itself (`McpCaller`).
public struct McpInstaller: Sendable {
    public static let name = "brow"

    public enum State: Equatable, Sendable {
        case installed
        case missing
        /// Brow's server, but not the one this Brow would put in. The command it runs.
        case otherVersion(String)
        /// A server the user has under this name that is not Brow's. Left alone.
        case someoneElses
        /// The account's file is there and cannot be read, so nothing is known.
        case unreadable
    }

    public enum Failure: Error, Equatable, LocalizedError {
        case someoneElses
        case noClaude(String)
        case refused(String)
        case unreadable(String)

        public var errorDescription: String? {
            switch self {
            case .someoneElses: return "this account has another server named \"\(McpInstaller.name)\"; Brow leaves it as it is"
            case .noClaude(let path): return "could not run Claude Code (\(path))"
            case .refused(let text): return text
            case .unreadable(let path): return "\(path) cannot be read, or is not valid JSON; nothing was changed"
            }
        }
    }

    /// The `brow` tool sessions will start. It has to stay where it is through updates.
    public let command: String
    private let claude: String
    private let runner: CommandRunning
    private let home: String

    public init(command: String, claude: String = "claude", runner: CommandRunning = ProcessRunner(),
                home: String = NSHomeDirectory()) {
        self.command = command
        self.claude = claude
        self.runner = runner
        self.home = home
    }

    public func state(configDir: String) -> State {
        guard let file = try? file(configDir) else { return .unreadable }
        guard let value = Self.entry(in: file) else { return .missing }
        guard let entry = value as? [String: Any], let command = entry["command"] as? String,
              let arguments = entry["args"] as? [String], arguments.first == "mcp",
              [ToolName.primary, ToolName.legacy].contains((command as NSString).lastPathComponent) else { return .someoneElses }
        let isSame = command == self.command && arguments == ["mcp"] && (entry["env"] as? [String: Any] ?? [:]).isEmpty
        return isSame ? .installed : .otherVersion(command)
    }

    /// The account's file; empty when there is none yet.
    private func file(_ configDir: String) throws -> [String: Any] {
        let path = McpFiles.account(configDir: configDir, home: home)
        do { return try McpFiles.read(path) ?? [:] } catch { throw Failure.unreadable(path) }
    }

    private static func entry(in file: [String: Any]) -> Any? { (file["mcpServers"] as? [String: Any])?[name] }

    /// Does nothing when it is there already; puts this Brow's in the place of another's. When
    /// that does not work, the other is put back.
    public func install(configDir: String) async throws {
        let before = Self.entry(in: try file(configDir))
        switch state(configDir: configDir) {
        case .installed: return
        case .someoneElses: throw Failure.someoneElses
        case .unreadable: throw unreadable(configDir)
        case .otherVersion: try await uninstall(configDir: configDir)
        case .missing:
            try await add(configDir: configDir)
            return
        }
        do { try await add(configDir: configDir) } catch {
            // Claude Code has no command that replaces a server, so for a moment there was none.
            guard await putBack(before, configDir: configDir) else {
                throw Failure.refused(Self.words(of: error) + "; the earlier version could not be put back, install again")
            }
            throw Failure.refused(Self.words(of: error) + "; the earlier version is back in its place")
        }
    }

    private func add(configDir: String) async throws {
        do {
            let result = try await run(["mcp", "add", "--scope", "user", Self.name, "--", command, "mcp"], configDir: configDir)
            guard state(configDir: configDir) == .installed else { throw refusal(result, "add") }
        } catch {
            // It may have been slow to end, and done all the same.
            guard state(configDir: configDir) == .installed else { throw error }
        }
    }

    /// The entry as it was, whatever was in it.
    private func putBack(_ entry: Any?, configDir: String) async -> Bool {
        guard state(configDir: configDir) == .missing, let entry = entry as? NSDictionary,
              let json = try? JSONSerialization.data(withJSONObject: entry, options: [.sortedKeys, .withoutEscapingSlashes]) else { return false }
        _ = try? await run(["mcp", "add-json", Self.name, String(decoding: json, as: UTF8.self), "--scope", "user"], configDir: configDir)
        return (try? file(configDir)).flatMap(Self.entry) as? NSDictionary == entry
    }

    /// Does nothing when there is none, and takes out no one else's.
    public func uninstall(configDir: String) async throws {
        switch state(configDir: configDir) {
        case .missing: return
        case .someoneElses: throw Failure.someoneElses
        case .unreadable: throw unreadable(configDir)
        case .installed, .otherVersion: break
        }
        let result = try await run(["mcp", "remove", Self.name, "--scope", "user"], configDir: configDir)
        guard state(configDir: configDir) == .missing else { throw refusal(result, "remove") }
    }

    private func run(_ arguments: [String], configDir: String) async throws -> ProcessResult {
        // The default account is the one with no folder named, whatever home this is.
        let dir = isDefaultClaudeDir(configDir, home: home) ? "~/.claude" : configDir
        let call = TokenKeeper.invocation(claude: claude, args: arguments, configDir: dir)
        let result: ProcessResult
        do {
            // From the home folder: Claude Code reads the project settings of where it starts.
            result = try await runner.run(call.executable, call.args, cwd: home, env: call.env, timeout: 30)
        } catch GroveError.timeout {
            throw Failure.refused("Claude Code did not answer in 30 seconds")
        } catch {
            throw Failure.noClaude(claude)
        }
        if result.exitCode == 127 { throw Failure.noClaude(claude) }
        return result
    }

    private func unreadable(_ configDir: String) -> Failure {
        .unreadable(McpFiles.account(configDir: configDir, home: home))
    }

    private static func words(of error: Error) -> String {
        (error as? Failure)?.errorDescription ?? String(describing: error)
    }

    /// The account's file is what counts, not the exit code.
    private func refusal(_ result: ProcessResult, _ verb: String) -> Failure {
        let said = (result.stderr + "\n" + result.stdout).split(separator: "\n").first { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        return .refused("claude mcp \(verb) did not work (exit \(result.exitCode))" + (said.map { ": \($0.prefix(200))" } ?? ""))
    }
}
