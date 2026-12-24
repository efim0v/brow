// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Foundation

/// What a conversation has that its copy must have too, by the name it is kept under.
public enum ConversationPart: String, Codable, Sendable, CaseIterable {
    case conversation, goal, jobs, points, title, outputs, agents

    /// "Brow's test copy lost: …"
    var words: String {
        switch self {
        case .conversation: return "the conversation"
        case .goal: return "the goal"
        case .jobs: return "the scheduled jobs"
        case .points: return "the points /rewind goes back to"
        case .title: return "the title"
        case .outputs: return "the long tool results"
        case .agents: return "the subagents"
        }
    }
}

/// What Claude Code has taken into the copy of a conversation, read from both transcripts: it
/// leaves things out without an error, and an update may change what.
struct CopiedConversation: Equatable {
    /// Claude Code's own mark on a conversation it took from outside the account: such a copy has
    /// no scheduled jobs, no goal and no points to go back to. Its records of them are there
    /// all the same, so counting those proves nothing.
    var isFromOutside = false
    /// What the original has and the copy has too.
    var kept: Set<ConversationPart> = []
    /// What the original has and the copy has not, the most important first.
    var lost: [ConversationPart] = []

    static func compare(original: String, copy: String) -> CopiedConversation {
        let (old, new) = (Marks(original), Marks(copy))
        let isFromOutside = new.isRemote && !old.isRemote
        var (had, kept) = (old.parts, old.parts.intersection(new.parts).subtracting(isFromOutside ? [.goal, .jobs] : []))
        if new.messages < old.messages { kept.remove(.conversation) }
        func files(_ folder: String, of transcript: String) -> Set<String> {
            Set((try? FileManager.default.contentsOfDirectory(atPath: transcript.dropLast(".jsonl".count) + "/" + folder)) ?? [])
        }
        for (part, folder) in [(ConversationPart.outputs, "tool-results"), (.agents, "subagents")] {
            let mine = files(folder, of: original)
            guard !mine.isEmpty else { continue }
            had.insert(part)
            if mine.isSubset(of: files(folder, of: copy)) { kept.insert(part) }
        }
        // A point without the old versions of its files goes back to nothing.
        if hasOldFiles(original), !hasOldFiles(copy) { kept.remove(.points) }
        return CopiedConversation(isFromOutside: isFromOutside, kept: kept, lost: ConversationPart.allCases.filter(had.subtracting(kept).contains))
    }

    /// Claude Code keeps the old versions of the files a session has changed under its id, beside
    /// the account's `projects`.
    private static func hasOldFiles(_ transcript: String) -> Bool {
        let file = URL(fileURLWithPath: transcript)
        let account = file.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let folder = account.appendingPathComponent("file-history/" + file.deletingPathExtension().lastPathComponent)
        return (try? FileManager.default.contentsOfDirectory(atPath: folder.path))?.isEmpty == false
    }

    private struct Marks {
        var isRemote = false
        /// What was said, by either side.
        var messages = 0
        var parts: Set<ConversationPart> = []
        private static let scheduled = "Scheduled recurring job "

        init(_ path: String) {
            var deleted: Set<String> = []
            var hasGoal: Bool?
            // Before the last compaction nothing is copied but the points: what still holds of the
            // rest Claude Code has written down again behind it.
            var isCompacted = false
            guard let tail = TranscriptTail.read(path: path, bytes: 32 << 20) else { return }
            // The session stands still while this is read: what a record is it says at its start, and only
            // where a job could be is the whole of it searched.
            TranscriptTail.forEachLineFromTheEnd(of: tail.data, startsMidFile: tail.offset > 0) { line in
                func has(_ text: StaticString, in part: UnsafeBufferPointer<UInt8>.SubSequence? = nil) -> Bool {
                    let part = UnsafeBufferPointer(rebasing: part ?? line[...])
                    return memmem(part.baseAddress, part.count, text.utf8Start, text.utf8CodeUnitCount) != nil
                }
                if !isRemote { isRemote = has(#""remoteSourced":true"#, in: line.suffix(1_024)) || has(#""remoteSourced":true"#, in: line.prefix(1_024)) }
                let type = TranscriptTail.type(of: line)
                if type == "file-history-snapshot" { parts.insert(.points) }
                guard !isCompacted else { return true }
                var isGoal = false, isJob = false
                switch type {
                case "custom-title": parts.insert(.title)
                case "system": isCompacted = has(#""subtype":"compact_boundary""#, in: line.prefix(1_024))
                case "attachment":
                    isGoal = hasGoal == nil && has(#""type":"goal_status""#, in: line.prefix(1_024))
                    isJob = !parts.contains(.jobs) && has(#""type":"session_cron_carry""#, in: line.prefix(1_024))
                case "user", "assistant":
                    messages += 1
                    // One that runs once may have run by now, and nothing here says so.
                    isJob = !parts.contains(.jobs) && (type == "user" ? has("Scheduled recurring job ") : has(#""name":"CronDelete""#))
                default: break
                }
                guard isGoal || isJob, let object = (try? JSONSerialization.jsonObject(with: Data(buffer: line))) as? [String: Any],
                      object["isSidechain"] as? Bool != true else { return true }
                let attachment = object["attachment"] as? [String: Any]
                if isGoal, attachment?["type"] as? String == "goal_status" {
                    // The last word on it: met, it is over.
                    hasGoal = attachment?["met"] as? Bool == false
                    if hasGoal == true { parts.insert(.goal) }
                }
                guard isJob else { return true }
                // What a compaction has carried over: the records before it are out of reach.
                for job in attachment?["tasks"] as? [[String: Any]] ?? [] where job["recurring"] as? Bool == true {
                    if let id = job["id"] as? String, !deleted.contains(id) { parts.insert(.jobs) }
                }
                for block in ((object["message"] as? [String: Any])?["content"] as? [[String: Any]] ?? []).reversed() {
                    if block["name"] as? String == "CronDelete", let id = (block["input"] as? [String: Any])?["id"] as? String { deleted.insert(id) }
                    guard block["type"] as? String == "tool_result" else { continue }
                    for text in TranscriptTail.Message.texts(block["content"]) where text.hasPrefix(Self.scheduled) {
                        if !deleted.contains(String(text.dropFirst(Self.scheduled.count).prefix { $0 != " " })) { parts.insert(.jobs) }
                    }
                }
                return true
            }
            if messages > 0 { parts.insert(.conversation) }
        }
    }
}
