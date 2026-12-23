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
///
/// It says where a copy came from, not that the two are one conversation: a branch made by
/// hand has it too. Which sessions are one is `Conversations`' to say.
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

    /// How far from the end of a transcript the record is looked for.
    static let reach = 1 << 20

    /// Reads the lineage of the session at `path`, whose id is the file's name: the end of the
    /// file first, then its beginning. nil when there is no such file.
    public static func read(transcript path: String) -> SessionLineage? {
        let id = String((path as NSString).lastPathComponent.dropLast(".jsonl".count))
        guard let tail = TranscriptTail.read(path: path, bytes: TranscriptTail.window) else { return nil }
        // An entry's own word on where it was copied from names only the last step, so it counts
        // when no record is anywhere.
        var parent: String?
        func find(_ data: Data?, startsMidFile: Bool) -> SessionLineage? {
            guard let data else { return nil }
            let found = Self.find(in: data, startsMidFile: startsMidFile, of: id)
            parent = parent ?? found.parent
            return found.record
        }
        if let found = find(tail.data, startsMidFile: tail.offset > 0) { return found }
        if tail.offset > 0 {
            if let found = find(head(of: path), startsMidFile: false) { return found }
            let more = TranscriptTail.read(path: path, bytes: reach)
            if let found = find(more?.data, startsMidFile: more?.offset ?? 0 > 0) { return found }
        }
        return SessionLineage(sessionId: id, ancestors: parent.map { [Ancestor(id: $0, via: "fork")] } ?? [])
    }

    private static func head(of path: String) -> Data? {
        guard let file = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? file.close() }
        return try? file.read(upToCount: TranscriptTail.window)
    }

    private static let mark = Array(#""type":"derived-from""#.utf8)
    private static let forked = Array(#""forkedFrom":{"#.utf8)

    /// The newest record, and, for a copy that holds none yet, the session its entries say they
    /// were copied from.
    static func find(in data: Data, startsMidFile: Bool, of id: String) -> (record: SessionLineage?, parent: String?) {
        var result: SessionLineage?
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
        return (result, parent)
    }
}
