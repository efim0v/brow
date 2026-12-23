// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Darwin
import Foundation

/// Walks one line of JSON in place: names and values as they come, nothing built, nothing
/// copied. Transcripts run to hundreds of megabytes, nearly all of it text no count needs,
/// so a string is stepped over at `memchr`'s speed.
///
/// Reads by structure, not by searching for `"usage"`: a tool's input is JSON too and may
/// hold any name a record does.
struct JSONWalker {
    typealias Bytes = UnsafeBufferPointer<UInt8>

    private(set) var at: UnsafePointer<UInt8>
    private let end: UnsafePointer<UInt8>

    init?(_ bytes: Bytes) {
        guard let base = bytes.baseAddress else { return nil }
        at = base
        end = base + bytes.count
    }

    /// Nothing but white space is left.
    mutating func isAtEnd() -> Bool { next() == nil }

    /// The next byte that is not white space, not taken.
    @inline(__always)
    mutating func next() -> UInt8? {
        while at < end {
            let byte = at.pointee
            if byte != 0x20, byte != 0x09, byte != 0x0D, byte != 0x0A { return byte }
            at += 1
        }
        return nil
    }

    @inline(__always)
    private mutating func take(_ byte: UInt8) -> Bool {
        guard next() == byte else { return false }
        at += 1
        return true
    }

    /// A string's bytes as written, escapes and all. nil when there is none, or it does not end.
    mutating func string() -> Bytes? {
        guard take(0x22) else { return nil }
        let start = at
        while let quote = memchr(at, 0x22, end - at)?.assumingMemoryBound(to: UInt8.self) {
            var before = quote
            while before > start, before[-1] == 0x5C { before -= 1 }
            at = UnsafePointer(quote) + 1
            if (UnsafePointer(quote) - UnsafePointer(before)) & 1 == 0 {
                return Bytes(start: start, count: UnsafePointer(quote) - start)
            }
        }
        return nil
    }

    /// Steps over a value of any kind.
    mutating func skip() -> Bool {
        guard let first = next() else { return false }
        if first == 0x22 { return string() != nil }
        guard first == 0x7B || first == 0x5B else {
            let start = at
            while at < end, at.pointee != 0x2C, at.pointee != 0x7D, at.pointee != 0x5D, at.pointee != 0x20 { at += 1 }
            return at > start
        }
        var depth = 0
        while at < end {
            switch at.pointee {
            case 0x22:
                guard string() != nil else { return false }
                continue
            case 0x7B, 0x5B: depth += 1
            case 0x7D, 0x5D: depth -= 1
            default: break
            }
            at += 1
            if depth == 0 { return true }
        }
        return false
    }

    /// Goes through an object: `body` gets each name with the walker at its value, and takes or
    /// skips that value. False when the object is damaged or `body` said so.
    @inline(__always)
    mutating func object(_ body: (inout JSONWalker, Bytes) -> Bool) -> Bool {
        guard take(0x7B) else { return false }
        if take(0x7D) { return true }
        repeat {
            guard let name = string(), take(0x3A), body(&self, name) else { return false }
        } while take(0x2C)
        return take(0x7D)
    }

    /// A whole number, or 0 for a value of another kind, which is stepped over.
    mutating func number(_ value: inout Int) -> Bool {
        guard let first = next(), first >= 0x30, first <= 0x39 else { value = 0; return skip() }
        var result = 0
        while at < end, at.pointee >= 0x30, at.pointee <= 0x39 {
            let (times, over) = result.multipliedReportingOverflow(by: 10)
            result = over ? Int(UInt32.max) : times + Int(at.pointee - 0x30)
            at += 1
        }
        value = result
        // The rest of a number that is not whole.
        while at < end, at.pointee != 0x2C, at.pointee != 0x7D, at.pointee != 0x5D, at.pointee != 0x20 { at += 1 }
        return true
    }

    /// A string value, or nil for a value of another kind, which is stepped over.
    mutating func text(_ value: inout Bytes?) -> Bool {
        guard next() == 0x22 else { value = nil; return skip() }
        value = string()
        return value != nil
    }

    mutating func flag(_ value: inout Bool) -> Bool {
        value = next() == 0x74                              // true
        return skip()
    }
}

/// A line of a transcript, as far as counting goes. Slices point into the line.
struct UsageLine {
    enum Kind {
        /// A record of a message Claude wrote. One message has as many records as it has
        /// blocks, each with the message's whole usage.
        case reply
        /// The conversation was compacted.
        case compaction
        /// The conversations this one was copied from.
        case lineage
        case other
    }

    private(set) var kind = Kind.other
    /// What tells one message from another, hashed: its id, else its request's, else the record's.
    private(set) var message: UInt64 = 0
    private(set) var tokens = TokenCount()
    private(set) var hasUsage = false
    private(set) var model: JSONWalker.Bytes?
    private(set) var isSidechain = false
    /// The message ended the turn: no tool call waits for its result.
    private(set) var endsTurn = false
    private(set) var timestamp: JSONWalker.Bytes?

    /// Seconds since 1970, when the line says when it was written.
    var time: Double? {
        guard let timestamp else { return nil }
        if let date = fastISO8601(bytes: timestamp) { return date.timeIntervalSince1970 }
        return parseISODate(String(decoding: timestamp, as: UTF8.self))?.timeIntervalSince1970
    }

    /// nil for a line that is not a whole JSON object: damaged, or still being written.
    /// `needsTime` looks for the time in every kind of line; else one that cannot matter is
    /// left at its `type`, unread.
    init?(_ line: JSONWalker.Bytes, needsTime: Bool = false) {
        guard var walker = JSONWalker(line), walker.next() == 0x7B else { return nil }
        var isReply = false, leftEarly = false
        var type: JSONWalker.Bytes?, subtype: JSONWalker.Bytes?
        var id: JSONWalker.Bytes?, request: JSONWalker.Bytes?, record: JSONWalker.Bytes?, stop: JSONWalker.Bytes?
        let whole = walker.object { walker, name in
            switch name.count {
            case 4 where name.reads("type"):
                guard walker.text(&type) else { return false }
                isReply = type?.reads("assistant") == true
                if !isReply, !needsTime, type?.reads("system") != true {
                    leftEarly = true
                    return false
                }
                return true
            case 4 where name.reads("uuid"): return walker.text(&record)
            case 7 where name.reads("subtype"): return walker.text(&subtype)
            case 7 where name.reads("message"):
                guard walker.next() == 0x7B else { return walker.skip() }
                return walker.object { walker, name in
                    switch name.count {
                    case 2 where name.reads("id"): return walker.text(&id)
                    case 5 where name.reads("model"): return walker.text(&model)
                    case 11 where name.reads("stop_reason"): return walker.text(&stop)
                    case 5 where name.reads("usage"):
                        guard walker.next() == 0x7B else { return walker.skip() }
                        return readUsage(&walker)
                    default: return walker.skip()
                    }
                }
            case 9 where name.reads("timestamp"): return walker.text(&timestamp)
            case 9 where name.reads("requestId"): return walker.text(&request)
            case 11 where name.reads("isSidechain"): return walker.flag(&isSidechain)
            default: return walker.skip()
            }
        }
        if leftEarly {
            if type?.reads("derived-from") == true { kind = .lineage }
            return
        }
        guard whole, walker.isAtEnd() else { return nil }
        if isReply {
            kind = .reply
            message = (id.nonEmpty ?? request.nonEmpty ?? record.nonEmpty)?.hashed ?? 0
            endsTurn = stop?.reads("end_turn") == true || stop?.reads("stop_sequence") == true
        } else if type?.reads("derived-from") == true {
            kind = .lineage
        } else if subtype?.reads("compact_boundary") == true {
            kind = .compaction
        }
    }

    /// Claude Code writes all four numbers, 0 for what there was none of. One that is missing
    /// goes by another name now, and the others would be a wrong sum.
    private mutating func readUsage(_ walker: inout JSONWalker) -> Bool {
        var input = 0, created = 0, found = 0
        let whole = walker.object { walker, name in
            func number(_ value: inout Int, orNull: Bool = false) -> Bool {
                if let first = walker.next(), (0x30...0x39).contains(first) || (orNull && first == 0x6E) { found += 1 }
                return walker.number(&value)
            }
            switch name.count {
            case 12 where name.reads("input_tokens"): return number(&input)
            case 13 where name.reads("output_tokens"): return number(&tokens.written)
            case 23 where name.reads("cache_read_input_tokens"): return number(&tokens.cacheRead, orNull: true)
            case 27 where name.reads("cache_creation_input_tokens"): return number(&created, orNull: true)
            default: return walker.skip()
            }
        }
        tokens.newInput = input + created
        hasUsage = found == 4
        return whole
    }
}

extension UnsafeBufferPointer where Element == UInt8 {
    @inline(__always)
    func reads(_ text: StaticString) -> Bool {
        count == text.utf8CodeUnitCount && memcmp(baseAddress!, text.utf8Start, count) == 0
    }

    /// FNV-1a, 64 bits, stirred at the end: the same number for the same bytes in every run,
    /// which Swift's own hashing is not.
    var hashed: UInt64 {
        var hash: UInt64 = 0xCBF2_9CE4_8422_2325
        for byte in self { hash = (hash ^ UInt64(byte)) &* 0x100_0000_01B3 }
        hash ^= hash >> 32
        hash = hash &* 0xD6E8_FEB8_6659_FD93
        hash ^= hash >> 32
        return hash
    }
}

private extension Optional where Wrapped == UnsafeBufferPointer<UInt8> {
    var nonEmpty: Wrapped? { self.flatMap { $0.isEmpty ? nil : $0 } }
}
