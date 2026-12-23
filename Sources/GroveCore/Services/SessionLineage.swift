// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Foundation

/// Which conversations a session was made from. Claude Code writes it into the transcript of
/// every copy it makes (`derived-from`): the ids it goes back to, the first one first.
///
///     {"type":"derived-from","v":1,"sessionId":"C","sessions":[
///       {"type":"claude_code_session","id":"A","via":"fork"},
///       {"type":"claude_code_session","id":"B","via":"fork"}]}
///
/// `/compact` leaves the session's own id in the list, `/branch` and `--fork-session` the
/// other's. The record is written near the top of a copy, and again with the rest of the
/// session's metadata as the file grows.
public struct SessionLineage: Sendable, Equatable {
    public struct Ancestor: Sendable, Equatable {
        public let id: String
        /// "fork", "branch", "compact": Claude Code's word for how the copy was made.
        public let via: String

        public init(id: String, via: String) {
            self.id = id
            self.via = via
        }
    }

    public let sessionId: String
    /// The first conversation first, the one this was copied from last. Empty for a session
    /// that is nobody's copy.
    public let ancestors: [Ancestor]

    public init(sessionId: String, ancestors: [Ancestor]) {
        self.sessionId = sessionId
        self.ancestors = ancestors
    }

    /// The conversation's name for good: the id of its first session, the same through every
    /// copy.
    public var root: String { ancestors.first?.id ?? sessionId }

    /// How far from the end of a transcript the record is looked for.
    static let reach = 1 << 20

    /// Reads the lineage of the session at `path`, whose id is the file's name: the end of the
    /// file first, then its beginning. nil when there is no such file.
    public static func read(transcript path: String) -> SessionLineage? {
        let id = String((path as NSString).lastPathComponent.dropLast(".jsonl".count))
        guard var tail = TranscriptTail.read(path: path, bytes: TranscriptTail.window) else { return nil }
        if let found = find(in: tail.data, startsMidFile: tail.offset > 0, of: id) { return found }
        if tail.offset > 0, let head = head(of: path), let found = find(in: head, startsMidFile: false, of: id) { return found }
        if tail.offset > 0, let more = TranscriptTail.read(path: path, bytes: reach) {
            tail = more
            if let found = find(in: tail.data, startsMidFile: tail.offset > 0, of: id) { return found }
        }
        return SessionLineage(sessionId: id, ancestors: [])
    }

    private static func head(of path: String) -> Data? {
        guard let file = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? file.close() }
        return try? file.read(upToCount: TranscriptTail.window)
    }

    private static let mark = Array(#""type":"derived-from""#.utf8)
    private static let forked = Array(#""forkedFrom":{"#.utf8)

    static func find(in data: Data, startsMidFile: Bool, of id: String) -> SessionLineage? {
        var result: SessionLineage?
        // A copy that is not ended yet may hold no record of its own: its first entries still
        // say where they were copied from.
        var parent: String?
        TranscriptTail.forEachLineFromTheEnd(of: data, startsMidFile: startsMidFile) { line in
            func has(_ pattern: [UInt8]) -> Bool {
                pattern.withUnsafeBytes { memmem(line.baseAddress, line.count, $0.baseAddress, $0.count) != nil }
            }
            let isRecord = has(mark)
            guard isRecord || (parent == nil && has(forked)),
                  let object = (try? JSONSerialization.jsonObject(with: Data(buffer: line))) as? [String: Any] else { return true }
            if isRecord, object["type"] as? String == "derived-from" {
                let entries = object["sessions"] as? [[String: Any]] ?? []
                var seen: Set<String> = [id]
                let ancestors = entries.compactMap { entry -> Ancestor? in
                    guard let id = entry["id"] as? String, !id.isEmpty, seen.insert(id).inserted else { return nil }
                    return Ancestor(id: id, via: entry["via"] as? String ?? "fork")
                }
                result = SessionLineage(sessionId: id, ancestors: ancestors)
                return false
            }
            if parent == nil, let from = object["forkedFrom"] as? [String: Any],
               let session = from["sessionId"] as? String, session != id { parent = session }
            return true
        }
        return result ?? parent.map { SessionLineage(sessionId: id, ancestors: [Ancestor(id: $0, via: "fork")]) }
    }
}

/// One conversation over several session ids: what a move to another account, `/compact` and
/// `--fork-session` leave behind.
public enum Conversations {
    /// A session as a list has it.
    public struct Member: Sendable, Equatable {
        public let id: String
        public let lineage: SessionLineage
        /// The newest message.
        public let lastActivity: Date
        /// When this copy was made (the transcript's birth), for one that is a copy.
        public let startedAt: Date?
        public let isLive: Bool

        public init(id: String, lineage: SessionLineage, lastActivity: Date, startedAt: Date? = nil, isLive: Bool) {
            self.id = id
            self.lineage = lineage
            self.lastActivity = lastActivity
            self.startedAt = startedAt
            self.isLive = isLive
        }
    }

    /// The sessions of one conversation together, under the id of its first: for statistics,
    /// where a conversation counts once.
    public static func grouped(_ members: [Member]) -> [String: [Member]] {
        Dictionary(grouping: members) { $0.lineage.root }
    }

    /// The ids a list leaves out: sessions another one in the list goes on from.
    ///
    /// A copy goes on from its parent when the parent has not moved since. So these stay:
    /// a session that runs; one that got a message after the copy was made, for then the two
    /// have gone different ways; and the parent of a `/branch`, which the user split off on
    /// purpose to have both.
    public static func superseded(_ members: [Member]) -> Set<String> {
        let byID = Dictionary(members.map { ($0.id, $0) }) { first, _ in first }
        var gone: Set<String> = []
        for member in members {
            for (index, ancestor) in member.lineage.ancestors.enumerated() {
                // The steps from this ancestor down to the session: one `/branch` among them
                // keeps the ancestor.
                guard !member.lineage.ancestors[index...].contains(where: { $0.via == "branch" }),
                      let parent = byID[ancestor.id], !parent.isLive else { continue }
                // Without a date for the copy, its own newest message says as much: a copy
                // holds all its parent held.
                if parent.lastActivity <= (member.startedAt ?? member.lastActivity) { gone.insert(parent.id) }
            }
        }
        return gone
    }
}
