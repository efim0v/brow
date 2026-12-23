// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Darwin
import Foundation
import GroveCore

/// One running Claude Code process, as far as Brow needs to know it: the account it
/// runs as. Nothing else is kept from its environment.
public struct ClaudeCodeProcess: Sendable, Equatable {
    public let pid: Int32
    /// `CLAUDE_CONFIG_DIR` exactly as the process has it; nil when it is unset, which
    /// makes the CLI use `~/.claude`.
    public let configDir: String?
    /// The process's working directory, looked up only when `configDir` is relative.
    public let cwd: String?

    public init(pid: Int32, configDir: String?, cwd: String? = nil) {
        self.pid = pid
        self.configDir = configDir
        self.cwd = cwd
    }
}

/// Which processes are Claude Code. Two steps, so the arguments and environment of
/// unrelated processes are never read at all: a cheap filter on the executable's path
/// as the kernel has it (a process cannot rewrite it), then a decision on the
/// arguments of what passed.
enum ClaudeCodeMatcher {
    /// JavaScript runtimes an npm install of Claude Code runs under.
    static let runtimes: Set<String> = ["node", "bun", "deno"]
    /// npm packages whose script, run under a runtime, is a Claude Code session: the CLI
    /// itself, and older Agent SDK releases, which start their bundled `cli.js` with
    /// `node` and sign in the same way. Newer SDK releases ship a binary called `claude`.
    static let packages = ["/@anthropic-ai/claude-code/", "/@anthropic-ai/claude-agent-sdk/"]
    /// The names the native binary runs ITSELF under to be another tool, read out of
    /// 2.1.290–2.1.302: `rg` (its bundled ripgrep), `ugrep` and `bfs` (the `grep` and
    /// `find` of its Bash tool's shell, `ARGV0=ugrep "$_cc_bin" …` in zsh and `exec -a` in
    /// bash) and `apply-seccomp` (the Linux sandbox's helper). Such a process is a grep,
    /// not a session: it holds no token and never refreshes one. It does inherit the
    /// session's `CLAUDE_CONFIG_DIR`, though, and one left behind in a `tail -F | grep`
    /// pipeline runs for days after its session has gone, holding the account as far as
    /// Brow could tell.
    static let helpers: Set<String> = ["rg", "ugrep", "bfs", "apply-seccomp"]

    /// Claude Code's background service (`claude daemon run`) and the terminal host it keeps
    /// for each background session (titled `claude bg-pty-host`). Neither is a session, and both
    /// run for days with one account's `CLAUDE_CONFIG_DIR`.
    static let serviceCommands: Set<String> = ["daemon", "--bg-pty-host"]

    /// A process the service keeps ready for the next background session. Once it runs one
    /// it writes a record as every session does, so without a record it is a spare.
    static func isSpare(_ arguments: ProcessArguments) -> Bool {
        arguments.argv.dropFirst().first == "--bg-spare"
    }

    /// The native installer names its binary after its version
    /// (`~/.local/share/claude/versions/2.1.299`, started through `~/.local/bin/claude`),
    /// so the name alone is not enough; Homebrew and the editor extensions ship a file
    /// called `claude`; an npm install runs under a runtime.
    ///
    /// `path` can also be the kernel's short name alone, with no slash: that is all
    /// there is once the file has been deleted under a running process (an update or
    /// `brew upgrade` removing the old version while a session still runs it). The
    /// native installer's binary then shows up as its bare version number.
    static func mayBeClaudeCode(executable path: String) -> Bool {
        let name = basename(path)
        if name == "claude" || runtimes.contains(name)
            || path.contains("/claude/") || path.contains("claude-code") { return true }
        return !path.contains("/") && isVersionNumber(name)
    }

    static func isClaudeCode(executable path: String, arguments: ProcessArguments) -> Bool {
        // The bridge Claude in Chrome starts from the browser. It runs no session and
        // lives as long as Chrome does, so counting it would hold `~/.claude` forever.
        if arguments.argv.contains("--chrome-native-host") { return false }
        // Before anything that looks at paths: a helper is started from the binary
        // itself, or through `~/.local/bin/claude`, and only its argv[0] tells it apart.
        if let first = arguments.argv.first, helpers.contains(basename(first)) { return false }
        if let command = arguments.argv.dropFirst().first, serviceCommands.contains(command),
           !runtimes.contains(basename(path)) { return false }
        if basename(path) == "claude" || basename(arguments.executablePath) == "claude" { return true }
        if let first = arguments.argv.first, basename(first) == "claude" { return true }
        if path.contains("/claude/versions/") || arguments.executablePath.contains("/claude/versions/") { return true }
        // `node /opt/homebrew/bin/claude …` or `node …/@anthropic-ai/claude-code/cli.js …`,
        // with the runtime's own flags possibly in between.
        guard runtimes.contains(basename(path)) else { return false }
        guard let script = arguments.argv.dropFirst().first(where: { !$0.hasPrefix("-") }) else { return false }
        return basename(script) == "claude" || packages.contains { script.contains($0) }
    }

    /// `2.1.299`: digits in at least two dot-separated groups.
    static func isVersionNumber(_ name: String) -> Bool {
        let groups = name.split(separator: ".", omittingEmptySubsequences: false)
        return groups.count >= 2 && groups.allSatisfy { !$0.isEmpty && $0.allSatisfy { ("0"..."9").contains($0) } }
    }

    static func basename(_ path: String) -> String {
        path.split(separator: "/", omittingEmptySubsequences: true).last.map(String.init) ?? path
    }
}

extension ProcessTable {
    /// Live Claude Code processes. `parent`'s children are left out: those are the
    /// `claude doctor` and `claude -p` runs Brow started itself.
    ///
    /// A process whose executable file is gone has no path any more (`proc_pidpath`
    /// fails), but it is still running and still holds its account's tokens; it is
    /// judged by the kernel's short name for it instead of being skipped.
    static func claudeCodeProcesses(excludingChildrenOf parent: pid_t = getpid(),
                                    candidate: (String) -> Bool = ClaudeCodeMatcher.mayBeClaudeCode,
                                    pathOf: (pid_t) -> String? = { ProcessTable.executablePath(of: $0) })
        -> [ClaudeCodeProcess] {
        let me = getpid()
        return userProcesses().compactMap { process in
            guard process.pid != me, process.ppid != parent else { return nil }
            let path = pathOf(process.pid) ?? process.name
            guard !path.isEmpty, candidate(path),
                  let arguments = arguments(of: process.pid),
                  ClaudeCodeMatcher.isClaudeCode(executable: path, arguments: arguments) else { return nil }
            let dir = arguments.claudeConfigDir
            let relative = dir.map { !$0.isEmpty && !$0.hasPrefix("/") && !$0.hasPrefix("~") } ?? false
            return ClaudeCodeProcess(pid: process.pid, configDir: dir,
                                     cwd: relative ? workingDirectory(of: process.pid) : nil)
        }
    }
}
