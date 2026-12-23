// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Darwin
import Foundation

/// The files a session keeps: its transcript, and beside it the folder with its subagents'.
///
///     projects/<folder>/<session>.jsonl
///     projects/<folder>/<session>/subagents/agent-<id>.jsonl, .meta.json
///     projects/<folder>/<session>/subagents/workflows/<run>/agent-<id>.jsonl, .meta.json, journal.jsonl
///
/// A session can have them in several places. Claude Code links the transcript into another
/// project folder when the session goes to work there and leaves the subagents' where they
/// are; a move under the same id copies everything to another account.
struct SessionTranscripts {
    struct Stat: Equatable {
        let size: Int
        /// Nanoseconds since 1970.
        let modified: Int
        let born: Date

        init(_ info: stat) {
            size = Int(info.st_size)
            modified = Int(info.st_mtimespec.tv_sec) * 1_000_000_000 + Int(info.st_mtimespec.tv_nsec)
            born = Date(timeIntervalSince1970: Double(info.st_birthtimespec.tv_sec)
                        + Double(info.st_birthtimespec.tv_nsec) / 1_000_000_000)
        }

        init?(path: String) {
            var info = stat()
            guard stat(path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { return nil }
            self.init(info)
        }

        var modifiedAt: Date { Date(timeIntervalSince1970: Double(modified) / 1_000_000_000) }
    }

    /// A file in one of the places.
    struct Copy {
        let path: String
        let stat: Stat
    }

    struct Session {
        /// Its transcript, the copy written last first, and the others that hold something of
        /// their own.
        let transcripts: [Copy]
        /// The `<session>` folder of every place.
        let folders: [String]
        /// When its first copy was made.
        let born: Date
    }

    struct Subagent {
        let id: String
        /// Its files, without `.jsonl` and `.meta.json`.
        let stem: String
        /// As `Session.transcripts`. Empty for one that has a sidecar and no transcript yet.
        let transcripts: [Copy]
        /// The folder of the workflow run that started it.
        let workflow: String?

        var transcript: Stat? { transcripts.first?.stat }
        var sidecar: String { stem + ".meta.json" }
    }

    /// The accounts' folders: a session moved to another account may have begun in any of them.
    let configDirs: [String]

    /// Everything `id` has under any account; nil when no transcript of it is left.
    func session(_ id: String) -> Session? {
        guard Self.isSessionId(id) else { return nil }
        var found: [Copy] = []
        var folders: Set<String> = []
        for dir in configDirs {
            let projects = expandTilde(dir) + "/projects"
            for project in (try? FileManager.default.contentsOfDirectory(atPath: projects)) ?? [] {
                let stem = projects + "/" + project + "/" + id
                if let stat = Stat(path: stem + ".jsonl") { found.append(Copy(path: stem + ".jsonl", stat: stat)) }
                // Project folders and whole accounts can be links to one another.
                if let folder = realpath(stem, nil) {
                    folders.insert(String(cString: folder))
                    free(folder)
                }
            }
        }
        guard let born = found.map(\.stat.born).min() else { return nil }
        return Session(transcripts: Self.withoutRepeats(found), folders: folders.sorted(), born: born)
    }

    /// The copies of one file, the one written last first (of two written at once the longer),
    /// without those another one holds from their first byte to their last: a second name of
    /// the same file, or what a move left behind.
    private static func withoutRepeats(_ copies: [Copy]) -> [Copy] {
        guard copies.count > 1 else { return copies }
        var kept: [Copy] = []
        for copy in copies.sorted(by: {
            ($0.stat.modified, $0.stat.size, $1.path) > ($1.stat.modified, $1.stat.size, $0.path)
        }) where !kept.contains(where: {
            $0.stat.size >= copy.stat.size
                && TranscriptPieces.mark($0.path, before: copy.stat.size) == TranscriptPieces.mark(copy.path, before: copy.stat.size)
        }) { kept.append(copy) }
        return kept
    }

    /// An id becomes a file's name here: only what Claude Code's ids are made of.
    static func isSessionId(_ id: String) -> Bool { UUID(uuidString: id) != nil }

    /// Claude Code's ids of subagents: `a`, for some a word, and sixteen hex digits
    /// (`a0123456789abcdef`, `areviewer-0123456789abcdef`).
    static func isAgentId(_ id: String) -> Bool {
        let bytes = Array(id.utf8)
        guard bytes.first == 0x61, bytes.count >= 17,
              bytes.suffix(16).allSatisfy({ (0x30...0x39).contains($0) || (0x61...0x66).contains($0) }) else { return false }
        let word = bytes.dropFirst().dropLast(16)
        return word.isEmpty || (word.last == 0x2D && (2...64).contains(word.count))
    }

    /// Every subagent of the session with these folders, each once, those of its workflows too.
    static func subagents(in folders: [String]) -> [Subagent] {
        var found: [String: [Place]] = [:]
        for folder in folders { look(through: folder + "/subagents", into: &found) }
        return found.map { id, places in
            let transcripts = withoutRepeats(places.compactMap { place in
                place.transcript.map { Copy(path: place.stem + ".jsonl", stat: $0) }
            })
            let stem = transcripts.first.map { String($0.path.dropLast(".jsonl".count)) } ?? places[0].stem
            return Subagent(id: id, stem: stem, transcripts: transcripts,
                            workflow: places.first { $0.stem == stem }?.workflow)
        }
    }

    /// What one folder has of a subagent.
    private struct Place {
        let stem: String
        let workflow: String?
        var transcript: Stat?
    }

    private static func look(through root: String, into found: inout [String: [Place]]) {
        guard let rootName = strdup(root) else { return }
        defer { free(rootName) }
        var roots: [UnsafeMutablePointer<CChar>?] = [rootName, nil]
        guard let walk = fts_open(&roots, FTS_PHYSICAL | FTS_COMFOLLOW | FTS_NOCHDIR, nil) else { return }
        defer { fts_close(walk) }
        var places: [String: Place] = [:]
        while let entry = fts_read(walk) {
            guard entry.pointee.fts_info == FTS_F, let info = entry.pointee.fts_statp else { continue }
            let path = String(cString: entry.pointee.fts_path)
            guard let slash = path.lastIndex(of: "/") else { continue }
            let name = path[path.index(after: slash)...]
            let isTranscript = name.hasSuffix(".jsonl")
            guard name.hasPrefix("agent-"), isTranscript || name.hasSuffix(".meta.json") else { continue }
            let stem = String(path.dropLast(isTranscript ? ".jsonl".count : ".meta.json".count))
            let folder = String(path[..<slash])
            var place = places[stem] ?? Place(stem: stem, workflow: folder.hasPrefix(root + "/workflows/") ? folder : nil)
            if isTranscript { place.transcript = Stat(info.pointee) }
            places[stem] = place
        }
        for (stem, place) in places {
            found[String((stem as NSString).lastPathComponent.dropFirst("agent-".count)), default: []].append(place)
        }
    }

    /// What Claude Code notes beside a subagent's transcript when it starts, and when it ends.
    struct Sidecar {
        let description: String?
        let model: String?
        let parent: String?
        /// It has finished, or was stopped.
        let isOver: Bool
        /// It started with all its parent knew.
        let isFork: Bool
        let writtenAt: Date

        init?(path: String) {
            guard let stat = Stat(path: path), let data = FileManager.default.contents(atPath: path),
                  let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
            description = (object["description"] as? String).flatMap(TranscriptTail.oneLine)
            model = object["model"] as? String
            parent = object["parentAgentId"] as? String
            isFork = object["isFork"] as? Bool == true
            isOver = object["finished"] as? Bool == true || object["stoppedByUser"] as? Bool == true
            writtenAt = stat.modifiedAt
        }
    }

    /// The subagents a workflow run has a result of, or saw fail, by its journal.
    static func finished(inWorkflow folder: String) -> Set<String> {
        guard let journal = FileManager.default.contents(atPath: folder + "/journal.jsonl") else { return [] }
        var over: Set<String> = []
        journal.withUnsafeBytes { raw in
            for line in raw.bindMemory(to: UInt8.self).split(separator: 0x0A) {
                var type: JSONWalker.Bytes?, agent: JSONWalker.Bytes?
                guard var walker = JSONWalker(UnsafeBufferPointer(rebasing: line)) else { continue }
                _ = walker.object { walker, name in
                    if name.reads("type") { return walker.text(&type) }
                    if name.reads("agentId") { return walker.text(&agent) }
                    return walker.skip()
                }
                if let agent, type?.reads("result") == true || type?.reads("failed") == true {
                    over.insert(String(decoding: agent, as: UTF8.self))
                }
            }
        }
        return over
    }
}

/// Reads a transcript from where it was left, line by line, in pieces: never the file at
/// once, and never through a mapping, which a file cut short meanwhile would crash. One
/// reader serves one thread.
final class TranscriptPieces {
    static let piece = 1 << 20
    /// A line longer than this is stepped over: no message Claude writes comes near it.
    static let longestLine = 64 << 20

    private var buffer = UnsafeMutableRawPointer.allocate(byteCount: TranscriptPieces.piece, alignment: 16)
    private var capacity = TranscriptPieces.piece

    deinit { buffer.deallocate() }

    /// Hands `line` each line of the file between `offset` and `end`, and returns where the
    /// last whole one ended. `piece` is called with the bytes of each piece read; false stops.
    /// What stands after the last newline comes last, marked as such: a line still being
    /// written, or the last one of a program that is gone.
    func read(_ descriptor: Int32, from offset: Int, to end: Int, piece: (Int) -> Bool,
              line: (_ line: JSONWalker.Bytes, _ at: Int, _ isWhole: Bool) -> Void) -> Int {
        var lineStart = offset      // in the file
        var have = 0                // bytes in the buffer; the first is `lineStart`'s, unless stepping over
        var position = offset       // in the file, of the next byte to read
        var stepsOver = false       // in a line that is too long
        var stopped = false
        while position < end {
            if have == capacity {
                if capacity >= Self.longestLine { stepsOver = true; have = 0 } else { grow() }
            }
            let got = pread(descriptor, buffer + have, min(capacity - have, end - position), off_t(position))
            if got < 0, errno == EINTR { continue }
            guard got > 0 else { break }
            position += got
            let bytes = buffer.assumingMemoryBound(to: UInt8.self)
            var start = 0, searched = have
            have += got
            while let newline = memchr(bytes + searched, 0x0A, have - searched)?.assumingMemoryBound(to: UInt8.self) {
                let at = UnsafePointer(newline) - UnsafePointer(bytes)
                if stepsOver {
                    stepsOver = false
                } else {
                    line(JSONWalker.Bytes(start: bytes + start, count: at - start), lineStart, true)
                }
                start = at + 1
                searched = start
                lineStart = position - (have - start)
            }
            if stepsOver {
                have = 0
            } else if start > 0 {
                memmove(buffer, buffer + start, have - start)
                have -= start
            }
            if !piece(got) { stopped = true; break }
        }
        if have > 0, !stepsOver, !stopped {
            line(JSONWalker.Bytes(start: buffer.assumingMemoryBound(to: UInt8.self), count: have), lineStart, false)
        }
        return lineStart
    }

    private func grow() {
        let larger = UnsafeMutableRawPointer.allocate(byteCount: capacity * 4, alignment: 16)
        memcpy(larger, buffer, capacity)
        buffer.deallocate()
        buffer = larger
        capacity *= 4
    }

    static func mark(_ path: String, before offset: Int) -> UInt64? {
        let descriptor = open(path, O_RDONLY | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        defer { close(descriptor) }
        return mark(descriptor, before: offset)
    }

    /// The bytes before `offset`, hashed.
    static func mark(_ descriptor: Int32, before offset: Int) -> UInt64 {
        let length = min(256, offset)
        return withUnsafeTemporaryAllocation(byteCount: 256, alignment: 8) { bytes in
            guard length > 0, pread(descriptor, bytes.baseAddress!, length, off_t(offset - length)) == length else { return 0 }
            return JSONWalker.Bytes(start: bytes.baseAddress!.assumingMemoryBound(to: UInt8.self), count: length).hashed
        }
    }
}
