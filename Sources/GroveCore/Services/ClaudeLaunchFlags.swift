// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Foundation

/// The flags a session was started with, read back from its process, so that the same
/// conversation can be started again the same way. The conversation's own words are left
/// out: which session it resumed, its name, and its opening prompt.
///
/// Claude Code's flags take no value, one, an optional one, or a list that goes on to the
/// next flag, and it reads them in any order. The tables are `claude --help` of 2.1.356, and
/// the few flags its documentation has besides.
public struct ClaudeLaunchFlags: Codable, Sendable, Equatable {
    /// Taken along as they were, in their order.
    public internal(set) var kept: [String] = []
    public private(set) var model: String?
    public private(set) var effort: String?
    public private(set) var permissionMode: String?
    /// `--dangerously-skip-permissions`: nothing the conversation holds brings it back.
    public private(set) var skipsPermissions = false
    /// Not a session in a terminal at all: `-p`, `--bg`.
    public private(set) var isHeadless = false

    /// Flags without a value that go along.
    static let switches: Set<String> = [
        "--allow-dangerously-skip-permissions", "--ax-screen-reader", "--bare", "--brief", "--chrome", "--no-chrome",
        "--disable-slash-commands", "--exclude-dynamic-system-prompt-sections", "--ide", "--restricted", "--safe-mode",
        "--strict-mcp-config", "--verbose",
    ]
    /// Flags with one value that go along.
    static let single: Set<String> = [
        "--advisor", "--agent", "--agents", "--append-system-prompt", "--append-system-prompt-file", "--autocompact", "--debug-file",
        "--fallback-model", "--permission-prompts", "--permission-prompt-tool", "--plugin-dir", "--plugin-url",
        "--remote-control-session-name-prefix", "--setting-sources", "--settings", "--system-prompt",
        "--system-prompt-file", "--system-prompt-snapshot",
    ]
    /// Flags with a value or none that go along.
    static let optional: Set<String> = ["--debug", "-d", "--prompt-suggestions", "--remote-control", "--rc"]
    /// Flags with a list of values that go along.
    static let lists: Set<String> = [
        "--add-dir", "--allowedTools", "--allowed-tools", "--disallowedTools", "--disallowed-tools", "--betas",
        "--channels", "--dangerously-load-development-channels", "--mcp-config", "--tools",
    ]
    /// What named the conversation or the place it was first opened from, and what was done
    /// once at its start: a worktree made again would be a second one.
    static let droppedSwitches: Set<String> = ["--allow-account-switch", "--continue", "-c", "--fork-session", "--desktop",
                                               "--tmux"]
    static let droppedSingle: Set<String> = ["--name", "-n", "--session-id", "--environment"]
    static let droppedOptional: Set<String> = ["--cloud", "--from-pr", "--resume", "-r", "--teleport", "--worktree", "-w"]
    static let droppedLists: Set<String> = ["--file"]
    static let headless: Set<String> = ["--print", "-p", "--bg", "--background"]

    public init() {}

    /// `arguments`: the process's, without its own name.
    public init(arguments: [String]) {
        var index = 0
        func value() -> String? {
            guard index < arguments.count else { return nil }
            defer { index += 1 }
            return arguments[index]
        }
        func optionalValue() -> String? {
            guard index < arguments.count, !arguments[index].hasPrefix("-") else { return nil }
            return value()
        }
        func list() -> [String] {
            var values: [String] = []
            while let next = optionalValue() { values.append(next) }
            return values
        }

        while let argument = value() {
            if argument == "--" { return }                      // words of a prompt from here on
            guard argument.hasPrefix("-"), argument.count > 1 else { continue }   // the opening prompt
            let equals = argument.hasPrefix("--") ? argument.firstIndex(of: "=") : nil
            let name = equals.map { String(argument[..<$0]) } ?? argument
            let inline = equals.map { String(argument[argument.index(after: $0)...]) }

            switch name {
            case "--model": model = inline ?? value()
            case "--effort": effort = inline ?? value()
            case "--permission-mode": permissionMode = inline ?? value()
            case "--dangerously-skip-permissions": skipsPermissions = true
            case _ where Self.headless.contains(name): isHeadless = true
            case _ where Self.droppedSwitches.contains(name): break
            case _ where Self.droppedSingle.contains(name): if inline == nil { _ = value() }
            case _ where Self.droppedOptional.contains(name): if inline == nil { _ = optionalValue() }
            case _ where Self.droppedLists.contains(name): if inline == nil { _ = list() }
            case _ where inline != nil || Self.switches.contains(name): kept.append(argument)
            case _ where Self.single.contains(name): kept += [argument] + [value()].compactMap { $0 }
            case _ where Self.optional.contains(name): kept += [argument] + [optionalValue()].compactMap { $0 }
            case _ where Self.lists.contains(name): kept += [argument] + list()
            default:
                // A flag this list does not know. What follows is taken for its value only
                // when it reads like one: a prompt has spaces.
                kept.append(argument)
                if index < arguments.count, !arguments[index].hasPrefix("-"),
                   arguments[index].rangeOfCharacter(from: .whitespacesAndNewlines) == nil, let next = value() {
                    kept.append(next)
                }
            }
        }
    }

    /// Where the conversation stands now, which its first flags may not say any more: the
    /// user changes the model, the effort and the permission mode as it goes.
    public struct Now: Sendable, Equatable {
        public var model: String?
        public var effort: String?
        public var permissionMode: String?

        public init(model: String? = nil, effort: String? = nil, permissionMode: String? = nil) {
            self.model = model
            self.effort = effort
            self.permissionMode = permissionMode
        }
    }

    /// The arguments that open `sessionId` with these flags. `prompt` comes right after the
    /// session: a flag that takes a list would swallow it at the end.
    ///
    /// Measured with 2.1.355: a resumed conversation keeps its own model without a flag, and
    /// neither its effort nor its permission mode.
    public func arguments(resuming sessionId: String, prompt: String? = nil, now: Now = Now()) -> [String] {
        var arguments = ["--resume", sessionId]
        if let prompt, !prompt.isEmpty { arguments.append(prompt) }
        if let model { arguments += ["--model", now.model.map { Self.isSame($0, as: model) ? model : $0 } ?? model] }
        if let effort = now.effort ?? effort { arguments += ["--effort", effort] }
        let mode = now.permissionMode ?? permissionMode
        if skipsPermissions {
            // Left for another mode, with Shift-Tab still leading back to it.
            if let mode, mode != Self.bypass {
                arguments += ["--allow-dangerously-skip-permissions", "--permission-mode", mode]
            } else {
                arguments.append("--dangerously-skip-permissions")
            }
        } else if let mode {
            arguments += ["--permission-mode", mode]
        }
        return arguments + kept
    }

    static let bypass = "bypassPermissions"

    /// For a claude Brow starts for itself. It is nobody's session: a hook and a tool server, those
    /// of Brow's own plugin too, have nothing to tell it, their words would be paid for, and a hook
    /// that waits (`BusWaiter`) would keep it from ending.
    static let onItsOwn = ["--strict-mcp-config", "--settings", #"{"disableAllHooks":true}"#]

    /// Whether the session starts with permissions skipped, or can go there: by its flag, or by
    /// the mode it is in now. Claude Code asks an account once before it lets a session do that.
    func needsBypass(now: Now) -> Bool {
        skipsPermissions || (now.permissionMode ?? permissionMode) == Self.bypass
    }

    /// The values of a flag that takes a list, wherever it was given.
    func values(of flag: String) -> [String] {
        var values: [String] = []
        for (index, argument) in kept.enumerated() {
            if argument.hasPrefix(flag + "=") { values.append(String(argument.dropFirst(flag.count + 1))) }
            guard argument == flag else { continue }
            values += kept[(index + 1)...].prefix { !$0.hasPrefix("-") }
        }
        return values
    }

    /// Whether `model`, as a transcript names it, is what the flag `asked` for. An alias
    /// ("opus", "opus[1m]") is any model of its family; a full name is that one.
    static func isSame(_ model: String, as asked: String) -> Bool {
        let name = asked.lowercased().replacingOccurrences(of: "[1m]", with: "")
        if name == model.lowercased() { return true }
        guard !name.contains(where: \.isNumber), let one = ModelFamily(model), let other = ModelFamily(name) else { return false }
        return one == other
    }
}

/// The family a model belongs to, whatever it is written as: the alias a flag takes
/// ("fable"), the id a transcript holds ("claude-fable-5-2"), or the name a weekly limit
/// carries ("Fable").
public struct ModelFamily: Sendable, Equatable, Hashable {
    public let name: String

    /// nil when `text` holds no name at all.
    public init?(_ text: String) {
        let words = text.lowercased().split { !$0.isLetter && !$0.isNumber }
            .filter { $0 != "claude" && $0 != "anthropic" && $0.contains(where: \.isLetter) && !($0.first?.isNumber ?? true) }
        guard let word = words.first else { return nil }
        name = String(word)
    }
}
