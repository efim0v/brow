// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Darwin
import Foundation
import GroveCore

/// `brow mcp` alone is the server Claude Code starts. The rest puts it into accounts.
func cmdMcp(_ rest: [String]) async -> Int32 {
    guard let action = rest.first else {
        if isatty(STDIN_FILENO) != 0 { eprint("This is a server for Claude Code: it reads JSON from standard input. Ctrl-D ends it.") }
        // Standard output belongs to the protocol. Anything else in this process that prints
        // goes to standard error.
        let output = dup(STDOUT_FILENO)
        dup2(STDERR_FILENO, STDOUT_FILENO)
        var context = McpContext()
        let (queues, limits) = (AccountQueueStore(folders: .live()), context)
        context.nextInQueue = { queues.next(for: $0, context: limits) }
        McpStdio.serve(McpServer(context: context), output: output)
        return 0
    }
    guard ["install", "remove", "status"].contains(action),
          let parsed = parseArgs(Array(rest.dropFirst()), flagNames: ["--json"], optionNames: ["--claude", "--command"]),
          !parsed.positionals.isEmpty, action == "status" || !parsed.flags.contains("--json") else {
        eprint("usage: \(toolName) mcp [install|remove|status <account folder>...] [--command <path>] [--claude <path>] [--json]")
        return 2
    }
    let command = parsed.options["--command"].map(absolutePath) ?? ownPath()
    let installer = McpInstaller(command: command, claude: parsed.options["--claude"] ?? "claude")
    var failed = false
    var states: [String: String] = [:]
    for folder in parsed.positionals.map(absolutePath) {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: folder, isDirectory: &isDirectory), isDirectory.boolValue else {
            eprint("\(folder): no such folder")
            failed = true
            continue
        }
        do {
            switch action {
            case "install": try await installer.install(configDir: folder)
            case "remove": try await installer.uninstall(configDir: folder)
            default: break
            }
        } catch {
            eprint("\(folder): \((error as? LocalizedError)?.errorDescription ?? String(describing: error))")
            failed = true
        }
        let state = installer.state(configDir: folder)
        if state == .unreadable { failed = true }
        states[folder] = switch state {
        case .installed: "installed"
        case .missing: "missing"
        case .otherVersion(let command): "other version: \(command)"
        case .someoneElses: "another server has this name"
        case .unreadable: "unknown: .claude.json cannot be read"
        }
        if !parsed.flags.contains("--json") { print("\(folder)  \(states[folder]!)") }
    }
    if parsed.flags.contains("--json") { printJSON(states) }
    return failed ? 1 : 0
}

/// Where this tool was started from, links not followed: Homebrew's link stays through an
/// update, the folder it leads to does not.
private func ownPath() -> String {
    var size: UInt32 = 0
    _NSGetExecutablePath(nil, &size)
    var buffer = [CChar](repeating: 0, count: Int(size))
    guard _NSGetExecutablePath(&buffer, &size) == 0 else { return absolutePath(CommandLine.arguments[0]) }
    return absolutePath(String(cString: buffer))
}
