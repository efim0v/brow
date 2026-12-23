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
            func has(_ text: StaticString) -> Bool { Self.has(line, text) }
            // Many transcripts have no record of the mode, but each prompt a person typed says
            // which one it was typed in. One Claude Code wrote itself says "default" whatever it is.
            let isMode = mode == nil && (has(#""type":"permission-mode""#) || Self.isOfAPerson(line))
            let isRoute = credential == nil && has(#""type":"api-request-route""#)
            let isReply = effort == nil && has(#""type":"assistant""#)
            guard isMode || isRoute || isReply,
                  let object = (try? JSONSerialization.jsonObject(with: Data(buffer: line))) as? [String: Any] else { return true }
            switch object["type"] as? String {
            case "permission-mode": mode = object["permissionMode"] as? String
            case "user" where Self.isPrompt(object):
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

    /// The last prompt a person typed: the mode it was typed in, and when.
    static func lastPrompt(path: String) -> HarnessContext.Prompted? {
        var size = TranscriptTail.window, found: HarnessContext.Prompted?
        while found == nil, let tail = TranscriptTail.read(path: path, bytes: size) {
            TranscriptTail.forEachLineFromTheEnd(of: tail.data, startsMidFile: tail.offset > 0) { line in
                guard isOfAPerson(line), let object = (try? JSONSerialization.jsonObject(with: Data(buffer: line))) as? [String: Any], isPrompt(object),
                      let mode = object["permissionMode"] as? String, let at = (object["timestamp"] as? String).flatMap(parseISODate) else { return true }
                found = .init(mode: mode, at: at)
                return false
            }
            if tail.offset == 0 || size >= TranscriptTail.maxWindow { break }
            size *= 4
        }
        return found
    }

    /// Quickly, before a line is read: most are not.
    private static func isOfAPerson(_ line: UnsafeBufferPointer<UInt8>) -> Bool { has(line, #""type":"user""#) && has(line, #""kind":"human""#) }

    private static func isPrompt(_ object: [String: Any]) -> Bool {
        object["type"] as? String == "user" && object["isSidechain"] as? Bool != true && (object["origin"] as? [String: Any])?["kind"] as? String == "human"
    }

    private static func has(_ line: UnsafeBufferPointer<UInt8>, _ text: StaticString) -> Bool {
        memmem(line.baseAddress, line.count, text.utf8Start, text.utf8CodeUnitCount) != nil
    }

    /// The commands among `running` that the session itself has put in the background, and its
    /// monitors, in the words it started them with. `running`: the command lines of the shells
    /// under a session that still runs. A command a subagent started, or one the session waits
    /// for, is not among them.
    static func backgroundCommands(transcript path: String, running: [String]) -> [String] {
        running.isEmpty ? [] : CutOff.commands(transcript: path, running: running)
    }
}
