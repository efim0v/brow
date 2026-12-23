// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Foundation

/// The running count of one conversation: what every message used, added up, and how far
/// each of its files was read. Kept on disk between runs (`encoded`), so that a transcript
/// of hundreds of megabytes is read once and later only what it gained.
///
/// Holds numbers and model ids; no text, no path, no description.
///
/// Every message is known by a hash of its id, with the written tokens counted for it. That
/// is what makes repeats harmless, wherever they are: the several records of one message,
/// a fork's copy of its parent, a subagent forked with the whole conversation, a file read
/// from its start again. A repeat only ever adds what it has more of: a record written while
/// Claude was still writing says fewer tokens than the message came to.
struct UsageLedger {
    /// Tokens are added up per quarter of an hour, model and side: every time zone's
    /// midnight falls between two of them, so "today" is right wherever the Mac wakes up.
    struct Cell: Hashable {
        var quarter: Int32
        var model: UInt8
        var bySubagent: Bool
    }

    /// One file, as far as it was read.
    struct File: Equatable {
        /// The end of the last whole line read.
        var offset = 0
        /// Its size and modification time then: the same again, there is nothing to read.
        var size = 0
        var modified = 0
        /// The bytes before `offset`, hashed: they tell a file that grew from one that was
        /// written anew, and a copy of a file read before from another file.
        var mark: UInt64 = 0
        /// The first and the newest time in it, in seconds since 1970; 0 when it has none. A
        /// forked subagent's can begin with its parent's messages and their times.
        var first = 0
        var newest = 0
        /// Its own messages.
        var tokens = TokenCount()
        /// 1 + the index of its newest reply's model; 0 before the first.
        var model: UInt8 = 0
        /// Its newest reply ended the turn.
        var ended = false
    }

    /// `Cell.quarter` of what is older than the week, or says no time.
    static let long = Int32.min
    static let quarterLength = 900

    private(set) var models: [String] = []
    private(set) var cells: [Cell: TokenCount] = [:]
    /// Message (hashed id) → its written tokens as counted.
    private(set) var messages: [UInt64: UInt32] = [:]
    /// By a hash of the session's or subagent's id.
    var files: [UInt64: File] = [:]
    /// The sessions this one was copied from, the first one first.
    var ancestors: [UUID] = []
    /// What the newest message was given to read; 0: not known.
    var context = 0
    /// `context` is from the session itself, not from the one it was copied from.
    var contextIsOwn = false
    /// Quarters before this one are gone into `long`.
    private(set) var foldedBefore = Int32.min
    /// Replies seen, and those of them that could not be read: without a time, or without
    /// their usage in the shape this version knows.
    private(set) var replies = 0
    private(set) var unread = 0
    private(set) var newest = Newest()

    /// The newest replies by their time, in whatever order the files were read: a format that
    /// has changed shows in them long before it does in the sum of a long conversation.
    struct Newest: Equatable {
        static let length = 50
        private(set) var times: [Int] = []
        private(set) var isRead: [Bool] = []

        var unread: Int { isRead.count { !$0 } }

        mutating func add(at time: Int, isRead read: Bool) {
            if times.count == Self.length {
                guard time >= times[0] else { return }
                times.removeFirst()
                isRead.removeFirst()
            }
            let place = (times.lastIndex { $0 <= time } ?? -1) + 1
            times.insert(time, at: place)
            isRead.insert(read, at: place)
        }

        mutating func add(_ other: Newest) {
            for (time, read) in zip(other.times, other.isRead) { add(at: time, isRead: read) }
        }
    }

    static func quarter(of seconds: Int) -> Int32 {
        Int32(clamping: Int((Double(seconds) / Double(quarterLength)).rounded(.down)))
    }

    /// The index of a model, new or known. A 256th model would share the last one's place.
    mutating func model(_ id: String) -> UInt8 {
        if let index = models.firstIndex(of: id) { return UInt8(index) }
        guard models.count < 255 else { return 254 }
        models.append(id)
        return UInt8(models.count - 1)
    }

    /// Counts a message, or what this record of it has more than the ones before. Returns what
    /// was added.
    mutating func add(message: UInt64, tokens: TokenCount, seconds: Int?, model: UInt8, bySubagent: Bool) -> TokenCount {
        let written = UInt32(clamping: tokens.written)
        var added = tokens
        if let counted = messages[message] {
            guard written > counted else { return TokenCount() }
            added = TokenCount(written: Int(written - counted))
        }
        messages[message] = written
        let quarter = seconds.map(Self.quarter) ?? Self.long
        cells[Cell(quarter: quarter < foldedBefore ? Self.long : quarter, model: model, bySubagent: bySubagent),
              default: TokenCount()] += added
        return added
    }

    /// Notes the replies of one file.
    mutating func note(replies: Int, unread: Int, newest: Newest) {
        self.replies += replies
        self.unread += unread
        self.newest.add(newest)
    }

    // MARK: - reading it

    /// Whether the numbers can be shown. All but 27 of 330,000 real replies say their usage alike, so
    /// a tenth without it, among the newest or in all, is another format. So is a megabyte of
    /// transcript with no reply at all: a conversation gets its first one long before that.
    var isTrustworthy: Bool {
        guard replies > 0 else { return files.values.reduce(0) { $0 + $1.offset } < 1 << 20 }
        return newest.unread * 10 <= newest.times.count && unread * 10 <= replies
    }

    /// The tokens since `quarter` (nil: all of them).
    func span(since quarter: Int32?) -> SessionUsage.Span {
        var span = SessionUsage.Span()
        var byModel: [UInt8: TokenCount] = [:]
        for (cell, tokens) in cells where quarter == nil || cell.quarter >= quarter! {
            span.total += tokens
            if cell.bySubagent { span.bySubagents += tokens }
            byModel[cell.model, default: TokenCount()] += tokens
        }
        span.models = byModel.map { index, tokens in
            SessionUsage.Span.Model(id: models[Int(index)], tokens: tokens,
                                    share: span.total.written > 0 ? Double(tokens.written) / Double(span.total.written) : 0)
        }.sorted { ($0.tokens.written, $1.id) > ($1.tokens.written, $0.id) }
        return span
    }

    /// Whether the tokens since `quarter` are still kept apart: not when the clock was set back
    /// by days since they were folded.
    func keeps(since quarter: Int32) -> Bool { quarter >= foldedBefore }

    /// Puts what is older than `quarter` together: no question asks for it by day.
    mutating func fold(before quarter: Int32) {
        guard quarter > foldedBefore else { return }
        foldedBefore = quarter
        for (cell, tokens) in cells where cell.quarter < quarter && cell.quarter != Self.long {
            cells[cell] = nil
            cells[Cell(quarter: Self.long, model: cell.model, bySubagent: cell.bySubagent), default: TokenCount()] += tokens
        }
    }

    // MARK: - on disk

    /// "BRUSAG", then the format's version. A version that learns to read what this one could
    /// not needs a new number too: what was stepped over is read again only then.
    private static let magic: UInt64 = 0x4252_5553_4147_0002

    func encoded() -> Data {
        var out = UsageBytes()
        out.reserve(64 + files.count * 48 + messages.count * 12)
        out.fixed(Self.magic)
        out.number(ancestors.count)
        for id in ancestors { withUnsafeBytes(of: id.uuid) { out.raw($0) } }
        out.number(models.count)
        for model in models { out.number(model.utf8.count); Array(model.utf8).withUnsafeBytes { out.raw($0) } }
        for value in [context, contextIsOwn ? 1 : 0, Int(foldedBefore), replies, unread] { out.number(value) }
        out.number(newest.times.count)
        for (time, isRead) in zip(newest.times, newest.isRead) { out.number(time * 2 + (isRead ? 1 : 0)) }
        out.number(cells.count)
        for (cell, tokens) in cells {
            out.number(Int(cell.quarter)); out.number(Int(cell.model) * 2 + (cell.bySubagent ? 1 : 0)); out.tokens(tokens)
        }
        out.number(files.count)
        for (key, file) in files {
            out.fixed(key); out.fixed(file.mark)
            for value in [file.offset, file.size, file.modified, file.first, file.newest,
                          Int(file.model) * 2 + (file.ended ? 1 : 0)] { out.number(value) }
            out.tokens(file.tokens)
        }
        out.number(messages.count)
        for (key, written) in messages { out.fixed(key); out.fixed(written) }
        out.seal()
        return out.data
    }

    /// nil for a file of another version, or a damaged one: then everything is read anew.
    init?(_ data: Data) {
        guard var from = UsageBytes.Reader(data), from.fixed(UInt64.self) == Self.magic else { return nil }
        guard let ancestorCount = from.count(of: 16) else { return nil }
        for _ in 0..<ancestorCount {
            guard let id = from.fixed(uuid_t.self) else { return nil }
            ancestors.append(UUID(uuid: id))
        }
        guard let modelCount = from.count(of: 1), modelCount <= 255 else { return nil }
        for _ in 0..<modelCount {
            guard let length = from.count(of: 1), let text = from.text(length) else { return nil }
            models.append(text)
        }
        guard let context = from.number(), let own = from.number(), let folded = from.number(),
              let replies = from.number(), let unread = from.number(), let newestCount = from.count(of: 1),
              newestCount <= Newest.length else { return nil }
        self.context = context
        contextIsOwn = own == 1
        foldedBefore = Int32(clamping: folded)
        self.replies = replies
        self.unread = unread
        for _ in 0..<newestCount {
            guard let entry = from.number() else { return nil }
            newest.add(at: entry >> 1, isRead: entry & 1 == 1)
        }
        guard let cellCount = from.count(of: 5) else { return nil }
        for _ in 0..<cellCount {
            guard let quarter = from.number(), let side = from.number(), let tokens = from.tokens(),
                  side >= 0, side >> 1 < models.count else { return nil }
            cells[Cell(quarter: Int32(clamping: quarter), model: UInt8(side >> 1), bySubagent: side & 1 == 1)] = tokens
        }
        guard let fileCount = from.count(of: 25) else { return nil }
        files.reserveCapacity(fileCount)
        for _ in 0..<fileCount {
            guard let key = from.fixed(UInt64.self), let mark = from.fixed(UInt64.self), let offset = from.number(),
                  let size = from.number(), let modified = from.number(), let first = from.number(),
                  let newest = from.number(), let last = from.number(), let tokens = from.tokens(),
                  last >= 0, last >> 1 <= models.count else { return nil }
            files[key] = File(offset: offset, size: size, modified: modified, mark: mark, first: first, newest: newest,
                              tokens: tokens, model: UInt8(last >> 1), ended: last & 1 == 1)
        }
        guard let messageCount = from.count(of: 12) else { return nil }
        messages.reserveCapacity(messageCount)
        for _ in 0..<messageCount {
            guard let key = from.fixed(UInt64.self), let written = from.fixed(UInt32.self) else { return nil }
            messages[key] = written
        }
    }

    init() {}
}

/// A plain file of numbers: whole ones as varints, hashes as they are, and a check sum at the
/// end that tells a file cut short or damaged.
struct UsageBytes {
    private(set) var data = Data()

    mutating func reserve(_ bytes: Int) { data.reserveCapacity(bytes) }

    mutating func raw(_ bytes: UnsafeRawBufferPointer) { data.append(contentsOf: bytes) }

    mutating func fixed<T>(_ value: T) { withUnsafeBytes(of: value) { raw($0) } }

    mutating func number(_ value: Int) {
        // The sign goes into the lowest bit, so that small negative numbers are short too.
        var rest = UInt64(bitPattern: Int64(value << 1) ^ Int64(value >> 63))
        while rest >= 0x80 { data.append(UInt8(rest & 0x7F) | 0x80); rest >>= 7 }
        data.append(UInt8(rest))
    }

    mutating func tokens(_ tokens: TokenCount) {
        number(tokens.written); number(tokens.newInput); number(tokens.cacheRead)
    }

    mutating func seal() { fixed(Self.sum(data)) }

    /// FNV-1a over eight bytes at a time.
    static func sum(_ data: Data) -> UInt64 {
        data.withUnsafeBytes { bytes in
            var hash: UInt64 = 0xCBF2_9CE4_8422_2325
            let words = bytes.count / 8
            for index in 0..<words {
                hash = (hash ^ bytes.loadUnaligned(fromByteOffset: index * 8, as: UInt64.self)) &* 0x100_0000_01B3
                hash ^= hash >> 29
            }
            for index in (words * 8)..<bytes.count { hash = (hash ^ UInt64(bytes[index])) &* 0x100_0000_01B3 }
            return hash
        }
    }

    struct Reader {
        private let data: Data
        private var at = 0

        init?(_ sealed: Data) {
            guard sealed.count >= 16 else { return nil }
            let body = Data(sealed.prefix(sealed.count - 8))
            let sum = sealed.suffix(8).withUnsafeBytes { $0.loadUnaligned(as: UInt64.self) }
            guard UsageBytes.sum(body) == sum else { return nil }
            data = body
        }

        private var left: Int { data.count - at }

        mutating func fixed<T>(_ type: T.Type) -> T? {
            let size = MemoryLayout<T>.size
            guard left >= size else { return nil }
            defer { at += size }
            return data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: at, as: T.self) }
        }

        mutating func number() -> Int? {
            var result: UInt64 = 0, shift: UInt64 = 0
            while at < data.count, shift < 64 {
                let byte = data[at]
                at += 1
                result |= UInt64(byte & 0x7F) << shift
                if byte < 0x80 { return Int(Int64(bitPattern: result >> 1) ^ -Int64(bitPattern: result & 1)) }
                shift += 7
            }
            return nil
        }

        mutating func tokens() -> TokenCount? {
            guard let written = number(), let input = number(), let cached = number() else { return nil }
            return TokenCount(written: written, newInput: input, cacheRead: cached)
        }

        /// How many entries follow, when that many of `size` bytes or more can be there.
        mutating func count(of size: Int) -> Int? {
            guard let count = number(), count >= 0, count <= left / size else { return nil }
            return count
        }

        mutating func text(_ length: Int) -> String? {
            guard length <= left else { return nil }
            defer { at += length }
            return String(data: data[at..<(at + length)], encoding: .utf8)
        }
    }
}
