// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Foundation

/// What Claude Code has taken into the copy of a conversation, read from both transcripts: it
/// leaves things out without an error, and an update may change what.
struct CopiedConversation: Equatable {
    /// Claude Code's own mark on a conversation it took from outside the account: such a copy has
    /// no scheduled jobs, no goal and no points to go back to. Its records of them are there
    /// all the same, so counting those proves nothing.
    var isFromOutside = false
    /// The conversation has made jobs that repeat (`CronCreate`), and not deleted them all.
    var hasJobs = false
    /// The points `/rewind` offers were all left out.
    var lostPoints = false

    static func compare(original: String, copy: String) -> CopiedConversation {
        let (old, new) = (Marks(original), Marks(copy))
        return CopiedConversation(isFromOutside: new.isRemote && !old.isRemote, hasJobs: new.hasJobs,
                                  lostPoints: old.points > 0 && new.points == 0)
    }

    private struct Marks {
        var isRemote = false
        var hasJobs = false
        var points = 0
        private static let scheduled = "Scheduled recurring job "

        init(_ path: String) {
            var deleted: Set<String> = []
            guard let tail = TranscriptTail.read(path: path, bytes: 32 << 20) else { return }
            TranscriptTail.forEachLineFromTheEnd(of: tail.data, startsMidFile: tail.offset > 0) { line in
                func has(_ text: StaticString) -> Bool {
                    memmem(line.baseAddress, line.count, text.utf8Start, text.utf8CodeUnitCount) != nil
                }
                if !isRemote, has(#""remoteSourced":true"#) { isRemote = true }
                if has(#""type":"file-history-snapshot""#) { points += 1 }
                // One that runs once may have run by now, and nothing here says so.
                guard !hasJobs, has(#""name":"CronDelete""#) || has("Scheduled recurring job ") || has(#""type":"session_cron_carry""#),
                      let object = (try? JSONSerialization.jsonObject(with: Data(buffer: line))) as? [String: Any],
                      object["isSidechain"] as? Bool != true else { return true }
                // What a compaction has carried over: the records before it are out of reach.
                for job in (object["attachment"] as? [String: Any])?["tasks"] as? [[String: Any]] ?? [] where job["recurring"] as? Bool == true {
                    if let id = job["id"] as? String, !deleted.contains(id) { hasJobs = true }
                }
                for block in ((object["message"] as? [String: Any])?["content"] as? [[String: Any]] ?? []).reversed() {
                    if block["name"] as? String == "CronDelete", let id = (block["input"] as? [String: Any])?["id"] as? String { deleted.insert(id) }
                    guard block["type"] as? String == "tool_result" else { continue }
                    for text in TranscriptTail.Message.texts(block["content"]) where text.hasPrefix(Self.scheduled) {
                        if !deleted.contains(String(text.dropFirst(Self.scheduled.count).prefix { $0 != " " })) { hasJobs = true }
                    }
                }
                return true
            }
        }
    }
}
