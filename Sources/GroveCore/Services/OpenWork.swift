// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Foundation

/// What a session has under way besides its turn, read from what it leaves on disk. All of it
/// ends with the session's process and nothing of it starts again by itself, so a session that
/// only waits for one of these would stay silent for good after a move.
///
/// Scheduled jobs are not here: Claude Code takes them into the copy itself
/// (`SessionMover.lend`).
struct OpenWork: Sendable, Equatable {
    struct Agent: Sendable, Equatable {
        let id: String
        let what: String
        /// The agent that started it; nil: the session.
        let parent: String?
    }

    /// Subagents that had not come to an end.
    var agents: [Agent] = []
    /// A workflow was running.
    var hasWorkflows = false
    /// A `/loop` that paces itself waits for its next wakeup.
    var hasWakeup = false
    /// The `wait` tool of Brow's server was waiting.
    var hasWait = false
    /// What `/goal` has set and is not met yet. The copy has it too, but only takes it up again
    /// once it is told to go on.
    var goal: String?

    /// Whether something would have brought the session back to work by itself.
    var isWaitedFor: Bool { !agents.isEmpty || hasWorkflows || hasWakeup || hasWait }

    /// What the session of a move had under way when it was asked to end.
    static func left(by journal: MoveJournal) -> OpenWork {
        read(transcript: journal.transcript, since: journal.old.startDate,
             until: journal.ending ?? .distantFuture)
    }

    /// `start`: when the session's process started. What stopped before that was not stopped by
    /// the end of this one. `end`: when it was asked to end. What was reported stopped since
    /// then was.
    static func read(transcript path: String, since start: Date, until end: Date = .distantFuture) -> OpenWork {
        var work = OpenWork()
        let folder = String(path.dropLast(".jsonl".count))
        let ended = work.readTranscript(path, since: start, until: end)
        work.agents = agents(in: folder + "/subagents", since: start, until: end).filter { agent in
            ended[agent.agent.id].map { $0 < agent.lastWord } ?? true
        }.map(\.agent)
        return work
    }

    // MARK: - The transcript

    /// How far from the end the calls that wait are looked for: what is waited for is near it.
    private static let reach = 8 << 20

    /// Fills in everything but the agents. Returns when each background task was last reported to
    /// have ended.
    private mutating func readTranscript(_ path: String, since start: Date, until end: Date) -> [String: Date] {
        guard let tail = TranscriptTail.read(path: path, bytes: Self.reach) else { return [:] }
        var ended: [String: Date] = [:]
        var endedCalls: Set<String> = []
        var asTasks: [String: String] = [:]     // calls answered with a task that goes on: its id
        var (sawWakeup, sawWait, sawGoal) = (false, false, false)
        TranscriptTail.forEachLineFromTheEnd(of: tail.data, startsMidFile: tail.offset > 0) { line in
            func has(_ text: StaticString) -> Bool {
                memmem(line.baseAddress, line.count, text.utf8Start, text.utf8CodeUnitCount) != nil
            }
            let isNotice = has("<task-notification>")
            let isFire = !sawWakeup && has(#""subtype":"scheduled_task_fire""#)
            let isCall = (!sawWakeup && has(#""name":"ScheduleWakeup""#)) || (!sawWait && has(#"__wait""#))
                || has(#""name":"Workflow""#) || has(#""name":"TaskStop""#)
            let isAnswer = has(#""type":"tool_result""#) && ((!sawWait && has("task")) || has("Task ID: "))
            let isGoal = !sawGoal && has(#""type":"goal_status""#)
            guard isNotice || isFire || isCall || isAnswer || isGoal,
                  let object = (try? JSONSerialization.jsonObject(with: Data(buffer: line))) as? [String: Any],
                  object["isSidechain"] as? Bool != true else { return true }
            let at = (object["timestamp"] as? String).flatMap(parseISODate) ?? .distantPast
            guard at >= start || object["timestamp"] == nil else { return false }
            if at > end { return true }
            let message = object["message"] as? [String: Any]
            let blocks = message?["content"] as? [[String: Any]] ?? []
            if isNotice {
                for text in TranscriptTail.Message.texts(message?["content"]) + [object["content"] as? String].compactMap({ $0 }) {
                    for notice in TranscriptTail.withoutBlocks("task-notification", in: text).blocks {
                        if let id = TranscriptTail.tag("task-id", in: notice), ended[id] == nil { ended[id] = at }
                        if let id = TranscriptTail.tag("tool-use-id", in: notice) { endedCalls.insert(id) }
                    }
                }
            }
            if isFire { sawWakeup = true }
            if isGoal, let status = object["attachment"] as? [String: Any], status["type"] as? String == "goal_status" {
                sawGoal = true
                goal = status["met"] as? Bool == false ? status["condition"] as? String : nil
            }
            for block in blocks.reversed() {
                if block["type"] as? String == "tool_result", let id = block["tool_use_id"] as? String,
                   block["is_error"] as? Bool != true, let task = Self.task(in: block["content"]) { asTasks[id] = task }
                guard block["type"] as? String == "tool_use", let name = block["name"] as? String,
                      let id = block["id"] as? String else { continue }
                if name == "ScheduleWakeup", !sawWakeup {
                    // Its last call may be the one that ends the loop.
                    (sawWakeup, hasWakeup) = (true, (block["input"] as? [String: Any])?["stop"] as? Bool != true)
                }
                if name == "TaskStop", let task = (block["input"] as? [String: Any])?["task_id"] as? String, ended[task] == nil { ended[task] = at }
                if name == "Workflow", let task = asTasks[id], !endedCalls.contains(id), ended[task] == nil { hasWorkflows = true }
                if name.hasPrefix("mcp__"), name.hasSuffix("__wait"), !sawWait {
                    (sawWait, hasWait) = (true, asTasks[id] != nil && !endedCalls.contains(id))
                }
            }
            return true
        }
        return ended
    }

    /// The task a call goes on as, when its result only says that it does; "" when it does not say
    /// which. nil: the result is the call's answer.
    private static func task(in content: Any?) -> String? {
        for text in TranscriptTail.Message.texts(content) where !text.contains("\"done\"") {
            if let mark = text.range(of: "Task ID: ") { return String(text[mark.upperBound...].prefix { $0.isLetter || $0.isNumber }) }
            if text.contains("task") { return "" }
        }
        return nil
    }

    // MARK: - The folder beside it

    /// `agent-<id>.meta.json` says what the agent is, `agent-<id>.jsonl` how far it got.
    private static func agents(in folder: String, since start: Date, until end: Date) -> [(agent: Agent, lastWord: Date)] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []
        return names.sorted().compactMap { name in
            guard name.hasPrefix("agent-"), name.hasSuffix(".meta.json") else { return nil }
            let file = folder + "/" + name.dropLast(".meta.json".count)
            guard let modified = FileStat(file + ".jsonl")?.mtime, modified >= start,
                  let data = FileManager.default.contents(atPath: folder + "/" + name),
                  let meta = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  meta["finished"] as? Bool != true, let last = lastWord(file + ".jsonl", until: end) else { return nil }
            let id = String(name.dropFirst("agent-".count).dropLast(".meta.json".count))
            let what = (meta["description"] as? String) ?? (meta["name"] as? String) ?? (meta["agentType"] as? String) ?? "agent"
            return (Agent(id: id, what: what, parent: meta["parentAgentId"] as? String), last)
        }
    }

    /// When the agent last said or got something before `end`; nil when it had come to its end.
    private static func lastWord(_ path: String, until end: Date) -> Date? {
        var size = TranscriptTail.window
        while let tail = TranscriptTail.read(path: path, bytes: size) {
            var (isFound, at) = (false, nil as Date?)
            TranscriptTail.forEachLineFromTheEnd(of: tail.data, startsMidFile: tail.offset > 0) { line in
                guard TranscriptTail.mayMatter(line),
                      let object = (try? JSONSerialization.jsonObject(with: Data(buffer: line))) as? [String: Any],
                      let type = object["type"] as? String, type == "user" || type == "assistant" else { return true }
                let said = (object["timestamp"] as? String).flatMap(parseISODate)
                // Its last word may only be that it was stopped with the session.
                if let said, said > end { return true }
                isFound = true
                let message = object["message"] as? [String: Any]
                let isOver = message?["stop_reason"] as? String == "end_turn"
                    || TranscriptTail.Message.texts(message?["content"]).contains { $0.hasPrefix("[Request interrupted by user") }
                if !isOver { at = said ?? .distantFuture }
                return false
            }
            if isFound || tail.offset == 0 || size >= TranscriptTail.maxWindow { return at }
            size *= 4
        }
        return nil
    }
}
