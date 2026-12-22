// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Foundation

/// Puts `brow mcp` into an account and takes it out again, with Claude Code's own command:
/// `claude mcp add --scope user`, run as that account. The account's `.claude.json` is only
/// read here, never written.
///
/// The entry is the same in every account, to the byte. Claude Code follows a task after a
/// resume only while the server's settings are unchanged, and a session may be resumed as
/// another account; so nothing about the account is in it, and the server finds that out by
/// itself (`McpCaller`).
public struct McpInstaller: Sendable {
    public static let name = "brow"

    public enum State: Equatable, Sendable {
        case installed
        case missing
        /// Brow's server, but not the one this Brow would put in. The command it runs.
        case otherVersion(String)
        /// A server the user has under this name that is not Brow's. Left alone.
        case someoneElses
    }

    public enum Failure: Error, Equatable, LocalizedError {
        case someoneElses
        case noClaude(String)
        case refused(String)

        public var errorDescription: String? {
            switch self {
            case .someoneElses: return "this account has another server named \"\(McpInstaller.name)\"; Brow leaves it as it is"
            case .noClaude(let path): return "could not run Claude Code (\(path))"
            case .refused(let text): return text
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
        let file = isDefaultClaudeDir(configDir, home: home) ? home + "/.claude.json" : configDir + "/.claude.json"
        guard let servers = McpFiles.object(file)["mcpServers"] as? [String: Any], let value = servers[Self.name] else { return .missing }
        guard let entry = value as? [String: Any], let command = entry["command"] as? String,
              let arguments = entry["args"] as? [String], arguments.first == "mcp",
              [ToolName.primary, ToolName.legacy].contains((command as NSString).lastPathComponent) else { return .someoneElses }
        let isSame = command == self.command && arguments == ["mcp"] && (entry["env"] as? [String: Any] ?? [:]).isEmpty
        return isSame ? .installed : .otherVersion(command)
    }

    /// Does nothing when it is there already; puts this Brow's in the place of another's.
    public func install(configDir: String) async throws {
        switch state(configDir: configDir) {
        case .installed: return
        case .someoneElses: throw Failure.someoneElses
        case .otherVersion: try await uninstall(configDir: configDir)
        case .missing: break
        }
        let result = try await run(["mcp", "add", "--scope", "user", Self.name, "--", command, "mcp"], configDir: configDir)
        guard state(configDir: configDir) == .installed else { throw refusal(result, "add") }
    }

    /// Does nothing when there is none, and takes out no one else's.
    public func uninstall(configDir: String) async throws {
        switch state(configDir: configDir) {
        case .missing: return
        case .someoneElses: throw Failure.someoneElses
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

    /// The account's file is what counts, not the exit code.
    private func refusal(_ result: ProcessResult, _ verb: String) -> Failure {
        let said = (result.stderr + "\n" + result.stdout).split(separator: "\n").first { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        return .refused("claude mcp \(verb) did not work (exit \(result.exitCode))" + (said.map { ": \($0.prefix(200))" } ?? ""))
    }
}
