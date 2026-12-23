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

    /// `since`: when the session's process started. What was chosen before that for one process
    /// alone (the effort, ultracode, a folder of `/add-dir`) does not hold any more.
    static func read(path: String, since: Date? = nil) -> TranscriptState {
        var state = TranscriptState()
        if let preview = TranscriptTail.preview(path: path) {
            state.title = preview.title
            state.turn = preview.turn
        }
        // The same end of the file a preview reads. The newest of each is the one that holds.
        var size = TranscriptTail.window
        while let tail = TranscriptTail.read(path: path, bytes: size) {
            var scan = Scan(since: since)
            TranscriptTail.forEachLineFromTheEnd(of: tail.data, startsMidFile: tail.offset > 0) { scan.take($0) }
            if scan.isEnough || tail.offset == 0 || size >= TranscriptTail.maxWindow {
                scan.settleTurn()
                state.now = scan.now
                state.credential = scan.credential
                break
            }
            size *= 4
        }
        state.readMarks(path: path, since: since)
        return state
    }

    /// Goes through a transcript from its end, and keeps the newest word on each thing.
    private struct Scan {
        let since: Date?
        var now = ClaudeLaunchFlags.Now()
        var credential: String?
        /// Of the turn being read. An answer may run on the model and the effort of the command
        /// or skill it was given with: the record that says so stands before it, and is read
        /// after it. So an answer counts once its turn is read to the start.
        private var effort: (level: String, at: Date?)?
        private var model: String?

        init(since: Date?) { self.since = since }

        var isEnough: Bool { (now.effort ?? now.earlierEffort) != nil && now.permissionMode != nil }

        /// false: there is nothing more to look for.
        mutating func take(_ line: UnsafeBufferPointer<UInt8>) -> Bool {
            func has(_ text: StaticString) -> Bool {
                memmem(line.baseAddress, line.count, text.utf8Start, text.utf8CodeUnitCount) != nil
            }
            // Many transcripts have no record of the mode, but each prompt a person typed says
            // which one it was typed in. One Claude Code wrote itself says "default" whatever it is.
            let isWord = has(#""type":"permission-mode""#) || has(#""type":"api-request-route""#)
                || ((effort == nil || model == nil) && has(#""type":"assistant""#))
                || has(#""subtype":"turn_duration""#) || (has(#""type":"user""#) && !has(#""type":"tool_result""#))
                || (has(#""type":"attachment""#) && (has(#""type":"command_permissions""#) || has(#""type":"ultrathink_effort""#)))
            guard isWord, let object = (try? JSONSerialization.jsonObject(with: Data(buffer: line))) as? [String: Any],
                  object["isSidechain"] as? Bool != true else { return true }
            switch object["type"] as? String {
            case "permission-mode":
                if now.permissionMode == nil { now.permissionMode = object["permissionMode"] as? String }
            case "api-request-route":
                // One request in a few is written down as "unrecorded", which says nothing.
                if credential == nil { credential = (object["credential"] as? String).flatMap { $0 == "unrecorded" ? nil : $0 } }
            case "system": settleTurn()
            case "assistant":
                if effort == nil, let level = object["effort"] as? String { effort = (level, TranscriptState.date(of: object)) }
                if model == nil {
                    model = ((object["message"] as? [String: Any])?["model"] as? String).flatMap { $0 == "<synthetic>" ? nil : $0 }
                }
            case "attachment": read(attachment: object["attachment"] as? [String: Any] ?? [:])
            case "user": read(prompt: object)
            default: break
            }
            return !(isEnough && now.model != nil && credential != nil)
        }

        private mutating func read(attachment: [String: Any]) {
            switch attachment["type"] as? String {
            // Before the answer to every command and skill. It names the model of one that has its
            // own; one that has its own effort leaves no word of it, so what follows says nothing.
            case "command_permissions":
                effort = nil
                if attachment["model"] is String { model = nil }
            case "ultrathink_effort": effort = nil
            default: break
            }
        }

        private mutating func read(prompt object: [String: Any]) {
            guard object["isMeta"] as? Bool != true, object["isCompactSummary"] as? Bool != true else { return }
            let texts = TranscriptTail.Message.texts((object["message"] as? [String: Any])?["content"])
            if let said = CommandWords(record: object) {
                if let level = said.effort { settle(effort: level, at: TranscriptState.date(of: object)) }
                return
            }
            let isTyped = (object["origin"] as? [String: Any])?["kind"] as? String == "human"
            if isTyped, now.permissionMode == nil { now.permissionMode = object["permissionMode"] as? String }
            if isTyped || texts.first?.hasPrefix("<") == false { settleTurn() }
        }

        /// The start of the turn is reached, or of what there is to read.
        mutating func settleTurn() {
            if let effort { settle(effort: effort.level, at: effort.at) }
            if now.model == nil { now.model = model }
            (effort, model) = (nil, nil)
        }

        private mutating func settle(effort level: String, at date: Date?) {
            guard now.effort == nil, now.earlierEffort == nil else { return }
            if let since, let date, date < since { now.earlierEffort = level } else { now.effort = level }
        }
    }

    private static func date(of record: [String: Any]) -> Date? { (record["timestamp"] as? String).flatMap(parseISODate) }

    /// What `/effort` and `/model` answer, which is the only trace of a change that no prompt has
    /// followed yet. Read as 2.1.356 writes it; other words say nothing, and the last answer counts.
    struct CommandWords {
        let effort: String?
        let ultracode: Bool?
        let model: String?
        let addedFolder: String?

        /// nil when the record is not a command's answer.
        init?(record: [String: Any]) {
            let texts = TranscriptTail.Message.texts((record["message"] as? [String: Any])?["content"])
            guard let output = texts.first.flatMap({ TranscriptTail.tag("local-command-stdout", in: $0) }) else { return nil }
            self.init(output)
        }

        init(_ output: String) {
            // Emphasis: escape codes, or marks of Markdown in newer versions.
            let text = output.replacingOccurrences(of: "\u{1B}\\[[0-9;]*m", with: "", options: .regularExpression)
                .replacingOccurrences(of: "`", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
            func after(_ pattern: String) -> String? {
                text.range(of: "(?<=\(pattern))[a-z]+", options: .regularExpression).map { String(text[$0]) }
            }
            let isEffort = text.hasPrefix("Set effort level to ") || text.hasPrefix("Ultracode ")
            let level = isEffort ? after("Set effort level to ") ?? after("Effort stays ") : nil
            // "Set effort level to ultracode (this session only): xhigh + dynamic workflow orchestration"
            effort = level == "ultracode" ? "xhigh" : level
            ultracode = !isEffort ? nil : level == "ultracode" ? true : after("Ultracode ").flatMap { ["on": true, "off": false][$0] }
            model = text.hasPrefix("Set model to ") ? Self.modelID(String(text.dropFirst("Set model to ".count))) : nil
            let end = text.range(of: " as a working directory for this session")
            addedFolder = text.hasPrefix("Added /") ? end.map { String(text[text.index(text.startIndex, offsetBy: 6)..<$0.lowerBound]) } : nil
        }

        /// "Opus 4.8 (1M context) and saved as…" → claude-opus-4-8[1m]
        private static func modelID(_ words: String) -> String? {
            if let id = words.range(of: #"^claude-[a-z0-9.-]+(\[1m\])?"#, options: .regularExpression) { return String(words[id]) }
            guard let name = words.range(of: #"^[A-Z][a-z]+ [0-9]+(\.[0-9]+)?(?![0-9.])"#, options: .regularExpression) else { return nil }
            let id = "claude-" + words[name].lowercased().replacingOccurrences(of: "[ .]", with: "-", options: .regularExpression)
            return id + (words[name.upperBound...].hasPrefix(" (1M context)") ? "[1m]" : "")
        }
    }

    /// How far back a choice made once is looked for: a long session has made it hours ago.
    private static let marksWindow = 32 << 20

    /// What was chosen once in the session and holds since.
    private mutating func readMarks(path: String, since: Date?) {
        guard let tail = TranscriptTail.read(path: path, bytes: Self.marksWindow) else { return }
        var now = self.now
        var (isModelRead, isWorktreeRead) = (false, false)
        TranscriptTail.forEachLineFromTheEnd(of: tail.data, startsMidFile: tail.offset > 0) { line in
            func has(_ text: StaticString) -> Bool {
                memmem(line.baseAddress, line.count, text.utf8Start, text.utf8CodeUnitCount) != nil
            }
            // Hardly any line is one of these, and they are short: most of the file is in long ones.
            guard line.count < 16 << 10, has(#""type":"attachment""#) ? has(#""type":"environment""#) || has(#""type":"ultra_effort_e"#) || has(#""type":"model""#)
                : has("<local-command-stdout>") || has(#""type":"worktree-state""#),
                  let record = (try? JSONSerialization.jsonObject(with: Data(buffer: line))) as? [String: Any],
                  record["isSidechain"] as? Bool != true else { return true }
            let attachment = record["attachment"] as? [String: Any] ?? [:]
            let said = CommandWords(record: record)
            // The worktree and the model belong to the conversation, whatever process it runs in.
            if !isWorktreeRead, record["type"] as? String == "worktree-state" {
                isWorktreeRead = true
                now.worktree = (record["worktreeSession"] as? [String: Any]).flatMap(ClaudeLaunchFlags.Worktree.init)
            }
            // What the session itself runs on, in full ("claude-opus-5-5[1m]"): an answer leaves the
            // window out. Written at the first prompt, and at the first one after a change.
            let running = attachment["type"] as? String == "model" ? (attachment["identity"] as? [String: Any])?["modelId"] as? String : nil
            if !isModelRead, let model = said?.model ?? running {
                isModelRead = true
                (now.model, now.isModelExact, now.isModelChosen) = (model, true, said != nil)
            }
            if let since, let date = Self.date(of: record), date < since { return true }
            if let folder = said?.addedFolder, now.folders == nil { now.newFolders.insert(folder, at: 0) }
            var ultracode = said?.ultracode
            switch attachment["type"] as? String {
            case "ultra_effort_enter": ultracode = true
            case "ultra_effort_exit": ultracode = false
            case "environment" where now.folders == nil:
                now.folders = (attachment["snapshot"] as? [String: Any])?["additionalWorkingDirectories"] as? [String]
            default: break
            }
            now.ultracode = now.ultracode ?? ultracode
            return true
        }
        self.now = now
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
