// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Foundation

/// What the end of a session's process has cut off besides its agents and waits (`OpenWork`),
/// read from its transcript. What Claude has started it can start again, once it is told.
struct CutOff: Sendable, Equatable {
    /// Background commands and monitors of the session's own, in the words they were started with.
    var commands: [String] = []
    /// Commands the user had started with "!". Only their shells say so: Claude Code writes one
    /// down when it is over.
    var usersCommands: [String] = []
    /// What the user had typed while Claude worked, and Claude has not seen.
    var messages: [String] = []
    /// The names of commands ("/compact") that waited in the same way. Only Claude Code runs them.
    var waitingCommands: [String] = []

    var isEmpty: Bool { self == CutOff() }

    /// How far from the end the calls are looked for.
    private static let reach = 8 << 20

    /// `start`: when the session's process started. `ending`: when it was asked to end; nil for a
    /// session that still runs. `shells`: the command lines of the shells under it (`shells(under:)`).
    /// `hasOthers`: agents or workflows ran, whose commands are not in this transcript.
    static func read(transcript path: String, since start: Date, ending: Date?, shells: [String], hasOthers: Bool) -> CutOff {
        var cut = CutOff()
        for message in TranscriptMessages.undelivered(at: path, since: start) {
            let words = message.trimmingCharacters(in: .whitespacesAndNewlines)
            if words.hasPrefix("/"), let name = words.split(whereSeparator: \.isWhitespace).first, !name.dropFirst().contains("/") {
                cut.waitingCommands.append(String(name))
            } else {
                cut.messages.append(words)
            }
        }
        let calls = Calls(transcript: path, since: start, ending: ending, shells: shells)
        cut.commands = calls.commands
        // A shell no call of Claude's stands for. With agents about, it is likely one of theirs.
        if !hasOthers { cut.usersCommands = calls.unknown.compactMap(Self.command(ofShell:)) }
        return cut
    }

    /// The background commands of a session that still runs (`TranscriptState.backgroundCommands`).
    static func commands(transcript path: String, running: [String]) -> [String] {
        Calls(transcript: path, since: .distantPast, ending: nil, shells: running).commands
    }

    /// The command in a line Claude Code starts a shell with: `… && eval 'npm test' < /dev/null …`,
    /// quoted for the shell. nil for the shell of a hook or a server.
    static func command(ofShell line: String) -> String? {
        guard line.contains("/shell-snapshots/"), let open = line.range(of: "eval '"),
              let close = line.range(of: "' < /dev/null", options: .backwards), open.upperBound <= close.lowerBound else { return nil }
        let command = line[open.upperBound..<close.lowerBound].replacingOccurrences(of: "'\"'\"'", with: "'")
        return command.isEmpty ? nil : command
    }

    /// The session's calls that run a command, and which of them were running.
    private struct Calls {
        var commands: [String] = []
        /// The shells none of the calls has started.
        var unknown: [String]

        init(transcript path: String, since start: Date, ending: Date?, shells: [String]) {
            unknown = shells
            guard let tail = TranscriptTail.read(path: path, bytes: CutOff.reach) else { return }
            var stopped: Set<String> = []           // calls whose task the end has stopped, by Claude Code's own word
            var over: Set<String> = []              // … and those whose task was over before
            var overTasks: Set<String> = []         // the same, by the task's id
            var tasks: [String: String] = [:]       // calls answered with a task that goes on: its id
            TranscriptTail.forEachLineFromTheEnd(of: tail.data, startsMidFile: tail.offset > 0) { line in
                func has(_ text: StaticString) -> Bool {
                    memmem(line.baseAddress, line.count, text.utf8Start, text.utf8CodeUnitCount) != nil
                }
                let isNotice = has("<task-notification>")
                let isAnswer = has(#""backgroundTaskId":"#) || has(#""taskId":"#)
                let isCall = has(#""name":"Bash""#) || has(#""name":"Monitor""#) || has(#""name":"TaskStop""#)
                guard isNotice || isAnswer || isCall,
                      let object = (try? JSONSerialization.jsonObject(with: Data(buffer: line))) as? [String: Any],
                      object["isSidechain"] as? Bool != true else { return true }
                let at = (object["timestamp"] as? String).flatMap(parseISODate)
                if let at, at < start { return false }
                let content = (object["message"] as? [String: Any])?["content"]
                if isNotice {
                    for text in TranscriptTail.Message.texts(content) + [object["content"] as? String].compactMap({ $0 }) {
                        for notice in TranscriptTail.withoutBlocks("task-notification", in: text).blocks {
                            guard let call = TranscriptTail.tag("tool-use-id", in: notice) else { continue }
                            let isByTheEnd = ending.map { end in at.map { $0 >= end } ?? true } ?? false
                                && ["killed", "stopped"].contains(TranscriptTail.tag("status", in: notice))
                            // Newest first: the end's own word on a task is the first one met.
                            if isByTheEnd { if !over.contains(call) { stopped.insert(call) } } else { over.insert(call) }
                        }
                    }
                }
                for block in (content as? [[String: Any]] ?? []).reversed() {
                    if block["type"] as? String == "tool_result", let call = block["tool_use_id"] as? String,
                       let result = object["toolUseResult"] as? [String: Any],
                       let task = (result["backgroundTaskId"] ?? result["taskId"]) as? String { tasks[call] = task }
                    guard block["type"] as? String == "tool_use", let name = block["name"] as? String, let call = block["id"] as? String,
                          let input = block["input"] as? [String: Any] else { continue }
                    if name == "TaskStop", let task = input["task_id"] as? String { overTasks.insert(task) }
                    guard name == "Bash" || name == "Monitor",
                          let command = (input["command"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !command.isEmpty else { continue }
                    let isInBackground = name == "Monitor" || tasks[call] != nil || input["run_in_background"] as? Bool == true
                    let isOver = over.contains(call) || tasks[call].map(overTasks.contains) ?? false
                        || (!isInBackground && Self.hasAnswer(call, in: tail.data))
                    if stopped.contains(call) {
                        commands.insert(command, at: 0)
                        takeShell(of: command)
                    } else if !isOver, takeShell(of: command), isInBackground {
                        // Killed the hard way, a session leaves no word of what it had running.
                        commands.insert(command, at: 0)
                    }
                }
                return true
            }
        }

        private static func hasAnswer(_ call: String, in data: Data) -> Bool {
            data.range(of: Data(#""tool_use_id":"\#(call)""#.utf8), options: .backwards) != nil
        }

        /// The shell that runs `command`, if there is one still unaccounted for.
        @discardableResult
        private mutating func takeShell(of command: String) -> Bool {
            // The shell gets the command quoted: 'it'"'"'s'.
            let quoted = command.replacingOccurrences(of: "'", with: "'\"'\"'")
            guard let index = unknown.firstIndex(where: { CutOff.command(ofShell: $0) == command })
                ?? unknown.firstIndex(where: { $0.contains(quoted) || $0.contains(command) }) else { return false }
            unknown.remove(at: index)
            return true
        }
    }
}
