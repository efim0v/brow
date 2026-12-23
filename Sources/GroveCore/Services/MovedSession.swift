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
            // Many transcripts have no record of the mode, but each prompt a person typed says
            // which one it was typed in. One Claude Code wrote itself says "default" whatever it is.
            let isMode = mode == nil && (has(#""type":"permission-mode""#) || (has(#""type":"user""#) && has(#""kind":"human""#)))
            let isRoute = credential == nil && has(#""type":"api-request-route""#)
            let isReply = effort == nil && has(#""type":"assistant""#)
            guard isMode || isRoute || isReply,
                  let object = (try? JSONSerialization.jsonObject(with: Data(buffer: line))) as? [String: Any] else { return true }
            switch object["type"] as? String {
            case "permission-mode": mode = object["permissionMode"] as? String
            case "user" where object["isSidechain"] as? Bool != true && (object["origin"] as? [String: Any])?["kind"] as? String == "human":
                mode = object["permissionMode"] as? String
            // One request in a few is written down as "unrecorded", which says nothing.
            case "api-request-route": credential = (object["credential"] as? String).flatMap { $0 == "unrecorded" ? nil : $0 }
            case "assistant" where object["isSidechain"] as? Bool != true: effort = object["effort"] as? String
            default: break
            }
            return effort == nil || mode == nil || credential == nil
        }
        (now.effort, now.permissionMode, self.credential) = (effort, mode, credential)
    }

    /// The commands among `running` that the session itself had put in the background, and its
    /// monitors, in the words it started them with. `running`: the command lines of the shells under it. A
    /// command a subagent started, or one the session was waiting for, is not among them.
    static func backgroundCommands(transcript path: String, running: [String]) -> [String] {
        guard !running.isEmpty, let tail = TranscriptTail.read(path: path, bytes: 8 << 20) else { return [] }
        var left = running
        var found: [String] = []
        TranscriptTail.forEachLineFromTheEnd(of: tail.data, startsMidFile: tail.offset > 0) { line in
            func has(_ mark: StaticString) -> Bool {
                memmem(line.baseAddress, line.count, mark.utf8Start, mark.utf8CodeUnitCount) != nil
            }
            guard has(#""run_in_background":true"#) || has(#""name":"Monitor""#),
                  let object = (try? JSONSerialization.jsonObject(with: Data(buffer: line))) as? [String: Any],
                  object["type"] as? String == "assistant", object["isSidechain"] as? Bool != true,
                  let content = (object["message"] as? [String: Any])?["content"] as? [[String: Any]] else { return true }
            for block in content.reversed() where block["type"] as? String == "tool_use" {
                guard let input = block["input"] as? [String: Any],
                      input["run_in_background"] as? Bool == true || block["name"] as? String == "Monitor",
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
