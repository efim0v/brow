// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Foundation

/// What a session is told when it goes on somewhere else, if it was in the middle of
/// something. A session that was waiting for its user is told nothing.
///
/// It speaks only of what there was. Told to resume its background agents, a session that had
/// none goes looking for them, and finds the user's other sessions.
struct ContinuePrompt: Sendable, Equatable {
    /// Under another account now; false: started again under its own.
    var moved: Bool
    var work = OpenWork()
    /// The commands it had running in the background, and what they started that runs still.
    var stoppedCommands: [String] = []
    var leftRunning: [LeftProcess] = []
    /// Commands of the user's own, started with "!".
    var usersCommands: [String] = []
    /// What the user had typed ahead, whole.
    var messages: [String] = []
    /// The user's pictures for `messages`, by their number: `[Image #1]` is all the text says.
    var images: [Int: String] = [:]
    /// Its scheduled jobs are there again. Claude took them for lost, and made them a second time.
    var hasJobs = false
    /// Where the files beside the conversation are now (long outputs, a workflow's script). The
    /// paths it knows lead to the old account, and are refused.
    var filesFolder: String?
    /// It was in the middle of something. false: it is only told what its user has to know.
    var isWorking = true

    /// A process that has outlived the session: started with `nohup`, or as a daemon.
    struct LeftProcess: Sendable, Equatable {
        let pid: Int32
        let command: String
    }

    var text: String {
        var parts = [Self.opening(moved: moved) + " Everything that was running was stopped."]
        if !work.agents.isEmpty {
            let named = work.agents.prefix(Self.most).map { agent in
                "\"\(Self.line(agent.what, 80))\" (\(agent.id)" + (agent.parent.map { ", started by agent \($0)" } ?? "") + ")"
            }
            parts.append("Agents that were stopped in the middle: " + Self.list(named, of: work.agents.count) + ".")
            parts.append("Resume each of yours with SendMessage to its id, from where it stopped; do not start new ones.")
            let ids = Set(work.agents.map(\.id))
            if work.agents.contains(where: { $0.parent.map(ids.contains) ?? false }) {
                parts.append("An agent does not know that the agents it started were stopped: tell it in your message which of its own"
                             + " were, with their ids, and that it has to resume them with SendMessage and wait for them.")
            }
        }
        if work.hasWorkflows { parts.append("Relaunch a workflow that was running with resumeFromRunId.") }
        if !stoppedCommands.isEmpty {
            // Asked for "the ones that are still needed", sessions started none and did not say so.
            parts.append("Background commands and monitors that were stopped: "
                         + Self.list(stoppedCommands.suffix(Self.most).map { "`\(Self.line($0))`" }, of: stoppedCommands.count)
                         + ". Nothing starts them again by itself: start each of them again now, as you had started it,"
                         + " unless what it was for is done.")
        }
        if !leftRunning.isEmpty {
            parts.append("Processes you had started that run still: "
                         + Self.list(leftRunning.prefix(Self.most).map { "`\(Self.line($0.command))` (pid \($0.pid))" }, of: leftRunning.count)
                         + ". Do not start them a second time.")
        }
        if !usersCommands.isEmpty {
            // Whether to run it is the user's own business, and maybe it was half through.
            let named = Self.list(usersCommands.prefix(Self.most).map { "`\(Self.line($0))`" }, of: usersCommands.count)
            parts.append(usersCommands.count == 1
                         ? "A command the user had started with \"!\" was stopped before it ended: \(named). Do not run it; tell the user in one line that it was stopped and has to be started again."
                         : "Commands the user had started with \"!\" were stopped before they ended: \(named). Do not run them; tell the user in one line that they were stopped and have to be started again.")
        }
        if work.hasWakeup {
            parts.append("Your /loop was waiting for its next wakeup, which is gone: call ScheduleWakeup again as you did last.")
        }
        if work.hasWait {
            parts.append("Your wait for a limit or a time is gone too, and this may be another account: call `limits` first,"
                         + " and `wait` again if you still have to.")
        }
        if hasJobs { parts.append("Your scheduled jobs are still set: do not create them again.") }
        if let goal = work.goal { parts.append("The goal set for this session still stands: \"\(Self.line(goal, 1000))\".") }
        if let filesFolder {
            parts.append("The files kept beside this conversation are now under \(filesFolder); paths under the old folder are refused.")
        }
        guard isWorking || !messages.isEmpty else { return parts.joined(separator: " ") }
        // This turn begins with the session, and its servers connect behind it. Told only that their
        // tools were gone, a session gave up the wait it was to begin again. (Claude Code has a
        // variable to wait for them, MCP_CONNECTION_NONBLOCKING=0; a session in a terminal does not.)
        parts.append("MCP servers are still connecting as you read this: when one of their tools is missing, look for it again"
                     + " with ToolSearch, for up to a minute, before you do without it.")
        if isWorking { parts.append("Then go on with the task you were on.") }
        guard !messages.isEmpty else { return parts.joined(separator: " ") }
        parts.append("The user had typed this and you have not seen it yet. Do it as well:")
        let whole = messages.map { message in
            let numbers = images.keys.sorted().filter { message.contains("[Image #\($0)]") }
            // The command line of a process holds a megabyte, with everything in its environment.
            let cut = message.count > Self.longest ? message.prefix(Self.longest) + "… (the rest was too long to be passed on)" : message
            return cut + numbers.map { "\n([Image #\($0)] is the file \(images[$0] ?? ""))" }.joined()
        }
        return parts.joined(separator: " ") + "\n\n" + whole.joined(separator: "\n\n")
    }

    /// How many of a kind are named.
    private static let most = 12
    /// How long a message may be, in characters.
    private static let longest = 100_000

    private static func list(_ named: [String], of count: Int) -> String {
        named.joined(separator: ", ") + (count > named.count ? " and \(count - named.count) more" : "")
    }

    /// A command on one line, short enough to recognise it by.
    static func line(_ text: String, _ length: Int = 200) -> String {
        let flat = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return flat.count <= length ? flat : flat.prefix(length - 1) + "…"
    }

    private static func opening(moved: Bool) -> String {
        moved ? "The session was moved to another account by Brow." : "The session was restarted by Brow."
    }

    /// Brow's words, not the user's: a card that shows the newest prompt passes over them.
    static func isOne(_ text: some StringProtocol) -> Bool {
        text.hasPrefix("The session was ") && [true, false].contains { text.hasPrefix(opening(moved: $0)) }
    }
}
