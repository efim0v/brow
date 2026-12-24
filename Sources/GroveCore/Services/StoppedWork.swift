// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Foundation

/// What a session has under way besides its turn, as the user is told of it before the session
/// is ended: all of it stops with the session's process (`OpenWork`).
public struct StoppedWork: Sendable, Equatable {
    public var agents = 0
    public var hasWorkflow = false
    /// A `/loop` that waits for its next wakeup.
    public var hasLoop = false
    /// Brow's own `wait` tool.
    public var hasWait = false
    /// The commands that run in the background, by their own words.
    public var commands: [String] = []

    public init(agents: Int = 0, hasWorkflow: Bool = false, hasLoop: Bool = false, hasWait: Bool = false, commands: [String] = []) {
        self.agents = agents
        self.hasWorkflow = hasWorkflow
        self.hasLoop = hasLoop
        self.hasWait = hasWait
        self.commands = commands
    }

    public var isEmpty: Bool { self == StoppedWork() }

    /// Reads the end of the transcript and asks the kernel: not for the main thread.
    /// `configDirs`: where its transcript may lie, the likeliest first.
    @Sendable public static func read(of session: String, cwd: String, configDirs: [String], pid: Int32) -> StoppedWork {
        let file = "/projects/" + ClaudeService.mangle(cwd) + "/" + session + ".jsonl"
        guard let process = ProcessIdentity(pid: pid),
              let transcript = configDirs.lazy.map({ AccountQueue.key($0) + file }).first(where: { access($0, R_OK) == 0 }) else { return StoppedWork() }
        let work = OpenWork.read(transcript: transcript, since: process.startDate)
        let shells = SessionMover.shells(under: pid)
        return StoppedWork(agents: work.agents.count, hasWorkflow: work.hasWorkflows, hasLoop: work.hasWakeup, hasWait: work.hasWait,
                           commands: shells.isEmpty ? [] : TranscriptState.backgroundCommands(transcript: transcript, running: shells)
                               .map { ContinuePrompt.line($0, 60) })
    }

    /// "2 agents and “npm test”", behind what the caller has to name `first`; nil when there is
    /// nothing at all.
    public func words(first: [String] = []) -> String? {
        var parts = first
        if agents > 0 { parts.append("\(agents) agent\(agents == 1 ? "" : "s")") }
        if hasWorkflow { parts.append("a workflow") }
        if let first = commands.first {
            parts.append("“\(first)”")
            if commands.count > 1 { parts.append("\(commands.count - 1) more command\(commands.count == 2 ? "" : "s")") }
        }
        if hasLoop { parts.append("its loop") }
        if hasWait { parts.append("its wait for a limit") }
        guard let last = parts.last else { return nil }
        return parts.count == 1 ? last : parts.dropLast().joined(separator: ", ") + " and " + last
    }
}
