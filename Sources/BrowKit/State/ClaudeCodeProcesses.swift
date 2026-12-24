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
