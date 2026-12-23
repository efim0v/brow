// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Darwin
import Foundation
import GroveCore

/// `brow mcp`: the server the plugin has Claude Code start.
func cmdMcp(_ rest: [String]) async -> Int32 {
    guard rest.isEmpty else {
        eprint("usage: \(toolName) mcp")
        return 2
    }
    if isatty(STDIN_FILENO) != 0 { eprint("This is a server for Claude Code: it reads JSON from standard input. Ctrl-D ends it.") }
    // Standard output belongs to the protocol. Anything else in this process that prints
    // goes to standard error.
    let output = dup(STDOUT_FILENO)
    dup2(STDERR_FILENO, STDOUT_FILENO)
    McpStdio.serve(McpServer(), output: output)
    return 0
}

/// `brow hook state`, run by the plugin's hooks. It reads the hook's input and says what the
/// session should know now, or nothing. Whatever goes wrong, a session starts without it and is
/// told nothing about that: no error, no exit code, and never longer than a second.
func cmdHook(_ rest: [String]) -> Int32 {
    guard rest == ["state"] else {
        eprint("usage: \(toolName) hook state")
        return 1
    }
    Thread.detachNewThread {
        Thread.sleep(forTimeInterval: 1)
        _exit(0)
    }
    if let output = HookState.output(for: FileHandle.standardInput.readDataToEndOfFile()) {
        FileHandle.standardOutput.write(output)
    }
    return 0
}

/// `brow plugin`: Settings' "Let Claude use Brow" for single accounts, by hand.
func cmdPlugin(_ rest: [String]) async -> Int32 {
    guard let action = rest.first, ["install", "remove", "status"].contains(action),
          let parsed = parseArgs(Array(rest.dropFirst()), flagNames: ["--json"], optionNames: ["--claude", "--folder"]),
          !parsed.positionals.isEmpty, action == "status" || !parsed.flags.contains("--json") else {
        eprint("usage: \(toolName) plugin install|remove|status <account folder>... [--folder <plugin folder>] [--claude <path>] [--json]")
        return 2
    }
    let plugin = ClaudePlugin(folder: parsed.options["--folder"].map(absolutePath) ?? ClaudePluginLinks().plugin,
                              claude: parsed.options["--claude"] ?? "claude")
    var failed = false
    var states: [String: String] = [:]
    for folder in parsed.positionals.map(absolutePath) {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: folder, isDirectory: &isDirectory), isDirectory.boolValue else {
            eprint("\(folder): no such folder")
            failed = true
            continue
        }
        // One account that cannot be changed does not keep the others from it.
        do {
            switch action {
            case "install": try await plugin.install(configDir: folder)
            case "remove": try await plugin.uninstall(configDir: folder)
            default: break
            }
            states[folder] = switch try await plugin.state(configDir: folder) {
            case .inStep: "installed"
            case .missing: "not installed"
            case .switchedOff: "switched off in Claude Code"
            case .otherVersion(let version): "from another Brow, \(version)"
            case .broken(let why): "does not work: \(why)"
            }
        } catch {
            failed = true
            states[folder] = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
        }
        if !parsed.flags.contains("--json") { print("\(folder)  \(states[folder]!)") }
    }
    if parsed.flags.contains("--json") { printJSON(states) }
    return failed ? 1 : 0
}
