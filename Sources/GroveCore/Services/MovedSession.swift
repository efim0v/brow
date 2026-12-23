// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Foundation

/// What a transcript says about the session it belongs to, as far as starting that session
/// again needs it.
struct TranscriptState: Equatable {
    var title: String?
    var turn: SessionPreview.Turn = .unknown
    var now = ClaudeLaunchFlags.Now()
    /// "login" for a session on a claude.ai account; an API key or a cloud provider otherwise.
    /// nil in transcripts of versions that do not say.
    var credential: String?

    static func read(path: String) -> TranscriptState {
        var state = TranscriptState()
        if let preview = TranscriptTail.preview(path: path) {
            state.title = preview.title
            state.turn = preview.turn
            state.now.model = preview.model
        }
        // The same end of the file a preview reads. The newest of each is the one that holds.
        var size = TranscriptTail.window
        while let tail = TranscriptTail.read(path: path, bytes: size) {
            state.fill(from: tail.data, startsMidFile: tail.offset > 0)
            if (state.now.effort != nil && state.now.permissionMode != nil) || tail.offset == 0 || size >= TranscriptTail.maxWindow { break }
            size *= 4
        }
        return state
    }

    private mutating func fill(from data: Data, startsMidFile: Bool) {
        var (effort, mode, credential) = (now.effort, now.permissionMode, self.credential)
        TranscriptTail.forEachLineFromTheEnd(of: data, startsMidFile: startsMidFile) { line in
            func has(_ text: StaticString) -> Bool {
                memmem(line.baseAddress, line.count, text.utf8Start, text.utf8CodeUnitCount) != nil
            }
            let isMode = mode == nil && has(#""type":"permission-mode""#)
            let isRoute = credential == nil && has(#""type":"api-request-route""#)
            let isReply = effort == nil && has(#""type":"assistant""#)
            guard isMode || isRoute || isReply,
                  let object = (try? JSONSerialization.jsonObject(with: Data(buffer: line))) as? [String: Any] else { return true }
            switch object["type"] as? String {
            case "permission-mode": mode = object["permissionMode"] as? String
            case "api-request-route": credential = object["credential"] as? String
            case "assistant" where object["isSidechain"] as? Bool != true: effort = object["effort"] as? String
            default: break
            }
            return effort == nil || mode == nil || credential == nil
        }
        (now.effort, now.permissionMode, self.credential) = (effort, mode, credential)
    }

    /// The commands among `running` that the session itself had put in the background, in the
    /// words it started them with. `running`: the command lines of the shells under it. A
    /// command a subagent started, or one the session was waiting for, is not among them.
    static func backgroundCommands(transcript path: String, running: [String]) -> [String] {
        guard !running.isEmpty, let tail = TranscriptTail.read(path: path, bytes: 8 << 20) else { return [] }
        var left = running
        var found: [String] = []
        TranscriptTail.forEachLineFromTheEnd(of: tail.data, startsMidFile: tail.offset > 0) { line in
            let mark: StaticString = "\"run_in_background\":true"
            guard memmem(line.baseAddress, line.count, mark.utf8Start, mark.utf8CodeUnitCount) != nil,
                  let object = (try? JSONSerialization.jsonObject(with: Data(buffer: line))) as? [String: Any],
                  object["type"] as? String == "assistant", object["isSidechain"] as? Bool != true,
                  let content = (object["message"] as? [String: Any])?["content"] as? [[String: Any]] else { return true }
            for block in content.reversed() where block["type"] as? String == "tool_use" {
                guard let input = block["input"] as? [String: Any], input["run_in_background"] as? Bool == true,
                      let command = (input["command"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !command.isEmpty else { continue }
                // The shell gets the command quoted: 'it'"'"'s'.
                let quoted = command.replacingOccurrences(of: "'", with: "'\"'\"'")
                if let index = left.firstIndex(where: { $0.contains(quoted) || $0.contains(command) }) {
                    left.remove(at: index)
                    found.insert(command, at: 0)
                }
            }
            return !left.isEmpty
        }
        return found
    }
}

/// What a session is told when it goes on somewhere else, if it was in the middle of
/// something. A session that was waiting for its user is told nothing.
///
/// It speaks only of what there was. Told to resume its background agents, a session that had
/// none goes looking for them, and finds the user's other sessions.
public struct ContinuePrompt: Sendable, Equatable {
    /// Under another account now; false: started again under its own.
    public var moved: Bool
    /// The session has had subagents, or run workflows.
    public var hasAgents: Bool
    public var hasWorkflows: Bool
    /// The commands it had running in the background.
    public var stoppedCommands: [String]

    public init(moved: Bool, hasAgents: Bool = false, hasWorkflows: Bool = false, stoppedCommands: [String] = []) {
        self.moved = moved
        self.hasAgents = hasAgents
        self.hasWorkflows = hasWorkflows
        self.stoppedCommands = stoppedCommands
    }

    /// What the session at `transcript` leaves behind: Claude Code keeps its subagents and its
    /// workflows beside it.
    init(moved: Bool, transcript path: String, stoppedCommands: [String] = []) {
        let folder = String(path.dropLast(".jsonl".count))
        self.init(moved: moved, hasAgents: access(folder + "/subagents", F_OK) == 0,
                  hasWorkflows: access(folder + "/workflows", F_OK) == 0, stoppedCommands: stoppedCommands)
    }

    public var text: String {
        var steps: [String] = []
        if hasAgents {
            steps.append("resume each background agent of this session that was stopped with SendMessage from where it stopped"
                         + " (do not start new ones)")
        }
        if hasWorkflows { steps.append("relaunch stopped workflows with resumeFromRunId") }
        if !stoppedCommands.isEmpty { steps.append("restart background commands that are still needed") }
        steps.append("go on with the task you were on")

        var text = moved ? "The session was moved to another account by Brow." : "The session was restarted by Brow."
        text += " Everything that was running was stopped. Continue the work: "
        text += steps.count == 1 ? steps[0] : steps.dropLast().joined(separator: ", ") + ", then " + steps[steps.count - 1]
        text += "."
        if !stoppedCommands.isEmpty {
            let shown = stoppedCommands.suffix(5).map(Self.line)
            text += " Background commands that were stopped: " + shown.map { "`\($0)`" }.joined(separator: ", ")
            text += stoppedCommands.count > shown.count ? " and \(stoppedCommands.count - shown.count) more." : "."
        }
        return text
    }

    /// A command on one line, short enough to recognise it by.
    static func line(_ command: String) -> String {
        let flat = command.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return flat.count <= 200 ? flat : flat.prefix(199) + "…"
    }
}
