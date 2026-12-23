// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Foundation

/// Which processes are Claude Code. Two steps, so the arguments and environment of
/// unrelated processes are never read at all: a cheap filter on the executable's path
/// as the kernel has it (a process cannot rewrite it), then a decision on the
/// arguments of what passed.
public enum ClaudeCodeMatcher {
    /// JavaScript runtimes an npm install of Claude Code runs under.
    public static let runtimes: Set<String> = ["node", "bun", "deno"]
    /// npm packages whose script, run under a runtime, is a Claude Code session: the CLI
    /// itself, and older Agent SDK releases, which start their bundled `cli.js` with
    /// `node` and sign in the same way. Newer SDK releases ship a binary called `claude`.
    public static let packages = ["/@anthropic-ai/claude-code/", "/@anthropic-ai/claude-agent-sdk/"]
    /// The names the native binary runs ITSELF under to be another tool, read out of
    /// 2.1.290–2.1.302: `rg` (its bundled ripgrep), `ugrep` and `bfs` (the `grep` and
    /// `find` of its Bash tool's shell, `ARGV0=ugrep "$_cc_bin" …` in zsh and `exec -a` in
    /// bash) and `apply-seccomp` (the Linux sandbox's helper). Such a process is a grep,
    /// not a session: it holds no token and never refreshes one. It does inherit the
    /// session's `CLAUDE_CONFIG_DIR`, though, and one left behind in a `tail -F | grep`
    /// pipeline runs for days after its session has gone, holding the account as far as
    /// Brow could tell.
    public static let helpers: Set<String> = ["rg", "ugrep", "bfs", "apply-seccomp"]

    /// Claude Code's background service (`claude daemon run`) and the terminal host it keeps
    /// for each background session (titled `claude bg-pty-host`). Neither is a session, and both
    /// run for days with one account's `CLAUDE_CONFIG_DIR`.
    public static let serviceCommands: Set<String> = ["daemon", "--bg-pty-host"]

    /// A process the service keeps ready for the next background session. Once it runs one
    /// it writes a record as every session does, so without a record it is a spare.
    public static func isSpare(_ arguments: ProcessArguments) -> Bool {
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
    public static func mayBeClaudeCode(executable path: String) -> Bool {
        let name = basename(path)
        if name == "claude" || runtimes.contains(name)
            || path.contains("/claude/") || path.contains("claude-code") { return true }
        return !path.contains("/") && isVersionNumber(name)
    }

    public static func isClaudeCode(executable path: String, arguments: ProcessArguments) -> Bool {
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
    public static func isVersionNumber(_ name: String) -> Bool {
        let groups = name.split(separator: ".", omittingEmptySubsequences: false)
        return groups.count >= 2 && groups.allSatisfy { !$0.isEmpty && $0.allSatisfy { ("0"..."9").contains($0) } }
    }

    public static func basename(_ path: String) -> String {
        path.split(separator: "/", omittingEmptySubsequences: true).last.map(String.init) ?? path
    }
}
