// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import CryptoKit
import Foundation

/// The rules of `CodeStatsEngine.languageTable`, on bytes. A project is 30,000 files and
/// hundreds of megabytes, and reading them as `String` characters took longer than all of
/// git's work; every delimiter is ASCII, so the bytes answer the same.
///
/// Rules, for each line:
///  - blank: empty or whitespace, outside a block comment.
///  - comment: inside an open block, or its first token is a line comment or a block
///    opener and no code follows on the line.
///  - code wins: anything else on the line — before a comment, after a `*/` — makes it code.
///
/// HEURISTIC LIMITATION: delimiters are matched with no idea of string literals. `let s =
/// "/*"` opens a block, and every triple-quoted Python string counts as a comment. The
/// standard cloc trade-off: cheap, and good enough for totals.
extension CodeStatsEngine {

    /// Counts one file. `language` is an index in `languageTable`.
    static func classify(_ bytes: UnsafeBufferPointer<UInt8>, language: Int) -> FileClassification {
        var code = 0, comment = 0, blank = 0
        guard let base = bytes.baseAddress else { return FileClassification(code: 0, comment: 0, blank: 0) }
        let syntax = syntaxes[language]
        // A last newline ends the last line; it does not start another.
        var count = bytes.count
        if count > 0, base[count - 1] == newline {
            count -= 1
            if count > 0, base[count - 1] == carriageReturn { count -= 1 }
        }
        guard count > 0 else { return FileClassification(code: 0, comment: 0, blank: 0) }

        var start = 0
        var closing: [UInt8]?       // what ends the block we are in
        while start <= count {
            let found = start < count ? memchr(base + start, Int32(newline), count - start) : nil
            var end = found.map { base.distance(to: $0.assumingMemoryBound(to: UInt8.self)) } ?? count
            let next = end + 1
            if found != nil, end > start, base[end - 1] == carriageReturn { end -= 1 }
            let line = Line(base: base, start: start, end: end)
            start = next

            if let close = closing {
                // Ruby's =end counts only at the start of a line, and the whole line with it.
                let after: Int?
                if syntax.blockRequiresLineStart { after = line.has(close, at: line.start) ? line.end : nil }
                else { after = line.find(close, from: line.start).map { $0 + close.count } }
                guard let after else { comment += 1; continue }
                closing = nil
                if hasCode(line.tail(from: after), syntax, syntax.blockRequiresLineStart) { code += 1 } else { comment += 1 }
            } else if line.isBlank {
                blank += 1
            } else {
                if isCode(line, syntax, syntax.blockRequiresLineStart, opened: &closing) { code += 1 } else { comment += 1 }
            }
        }
        return FileClassification(code: code, comment: comment, blank: blank)
    }

    /// Whether the line counts as code. Reads left to right, and the first thing it meets
    /// decides; `opened` is set to what closes a block still open at the end of the line.
    private static func isCode(_ line: Line, _ syntax: Syntax, _ requiresLineStart: Bool, opened: inout [UInt8]?) -> Bool {
        var index = line.start
        var sawCode = false
        while index < line.end {
            let byte = line.base[index]
            if byte == space || byte == tab { index += 1; continue }
            if !sawCode, syntax.lineComments.contains(where: { line.has($0, at: index) }) { return false }
            if syntax.opensBlock[Int(byte)], !requiresLineStart || index == line.start,
               let block = syntax.blocks.first(where: { line.has($0.open, at: index) }) {
                guard let close = line.find(block.close, from: index + block.open.count) else {
                    opened = block.close
                    return sawCode
                }
                return sawCode || hasCode(line.tail(from: close + block.close.count), syntax, false)
            }
            sawCode = true
            index += 1
        }
        return sawCode
    }

    /// Whether what follows a closed block on its line is code.
    private static func hasCode(_ rest: Line, _ syntax: Syntax, _ requiresLineStart: Bool) -> Bool {
        guard !rest.isBlank else { return false }
        var opened: [UInt8]?
        return isCode(rest, syntax, requiresLineStart, opened: &opened)
    }

    // MARK: - Languages by path

    /// The language a path counts as (an index in `languageTable`): nil for an extension the
    /// table does not have, and for anything in a folder of generated or vendored files.
    /// Every path of every commit passes here, so it makes no `String`.
    static func countedLanguage(ofPath path: UnsafeBufferPointer<UInt8>) -> Int? {
        var packed: UInt64 = 0
        var length = 0
        var index = path.count - 1
        while index >= 0, path[index] != dot {
            guard path[index] != slash, length < 8 else { return nil }
            packed |= UInt64(lowercased(path[index])) << (8 * length)
            length += 1
            index -= 1
        }
        // A name that is only an extension (".swift") has none.
        guard index > 0, length > 0, path[index - 1] != slash, let language = languageByExtension[packed] else { return nil }
        var start = 0
        for position in 0...path.count where position == path.count || path[position] == slash {
            let name = path[start..<position]
            if skippedNames.contains(where: { $0.count == name.count && $0.elementsEqual(name) }) { return nil }
            start = position + 1
        }
        return language
    }

    /// Changes whenever a number kept for a file or a commit could: the languages and their
    /// comments, which of them are data, the folders left out, the rules above.
    static let rulesFingerprint: UInt64 = {
        // Raise the number when `classify` answers differently for the same table.
        var text = "rules 1\n"
        for language in languageTable {
            let blocks = language.comment.blockComment.map { $0.open + " " + $0.close }
            text += ([language.name, isDataProse(language.name) ? "data" : "code"] + language.extensions
                + language.comment.lineComment + blocks + ["\(language.comment.blockRequiresLineStart)"])
                .joined(separator: "\t") + "\n"
        }
        text += GitService.alwaysSkippedDirNames.sorted().joined(separator: "\t")
        return SHA256.hash(data: Data(text.utf8)).prefix(8).reduce(0) { $0 << 8 | UInt64($1) }
    }()

    /// `:(icase)*.swift` for every extension there is: git reads only the files that count.
    static let pathspecs: [String] = byExtension.keys.sorted().map { ":(icase)*." + $0 }

    // MARK: - Tables, as bytes

    private struct Syntax {
        let lineComments: [[UInt8]]
        /// Longest opener first: the longest that matches wins.
        let blocks: [(open: [UInt8], close: [UInt8])]
        let blockRequiresLineStart: Bool
        /// Whether a block can open with this byte.
        let opensBlock: [Bool]

        init(_ comment: CommentSyntax) {
            lineComments = comment.lineComment.map { Array($0.utf8) }
            blocks = comment.blockComment.map { (open: Array($0.open.utf8), close: Array($0.close.utf8)) }
                .sorted { $0.open.count > $1.open.count }
            blockRequiresLineStart = comment.blockRequiresLineStart
            var first = [Bool](repeating: false, count: 256)
            for block in blocks { first[Int(block.open[0])] = true }
            opensBlock = first
        }
    }

    private struct Line {
        let base: UnsafePointer<UInt8>
        let start: Int
        let end: Int

        func tail(from index: Int) -> Line { Line(base: base, start: index, end: end) }

        func has(_ token: [UInt8], at index: Int) -> Bool {
            guard index + token.count <= end else { return false }
            for offset in token.indices where base[index + offset] != token[offset] { return false }
            return true
        }

        func find(_ token: [UInt8], from index: Int) -> Int? {
            guard index < end, let found = memmem(base + index, end - index, token, token.count) else { return nil }
            return base.distance(to: UnsafePointer(found.assumingMemoryBound(to: UInt8.self)))
        }

        /// Spaces, tabs and the wider blanks of `CharacterSet.whitespaces` only.
        var isBlank: Bool {
            var index = start
            while index < end {
                let byte = base[index]
                if byte == space || byte == tab { index += 1; continue }
                guard byte >= 0x80 else { return false }
                let left = end - index
                if byte == 0xC2, left >= 2, wideBlanks.contains(UInt32(base[index + 1])) {
                    index += 2
                } else if byte & 0xF0 == 0xE0, left >= 3,
                          wideBlanks.contains(UInt32(byte & 0x0F) << 12 | UInt32(base[index + 1] & 0x3F) << 6
                                              | UInt32(base[index + 2] & 0x3F)) {
                    index += 3
                } else {
                    return false
                }
            }
            return true
        }
    }

    private static let newline = UInt8(ascii: "\n"), carriageReturn = UInt8(ascii: "\r")
    private static let space = UInt8(ascii: " "), tab = UInt8(ascii: "\t")
    private static let dot = UInt8(ascii: "."), slash = UInt8(ascii: "/")

    private static func lowercased(_ byte: UInt8) -> UInt8 {
        byte >= UInt8(ascii: "A") && byte <= UInt8(ascii: "Z") ? byte | 0x20 : byte
    }

    private static let syntaxes: [Syntax] = languageTable.map { Syntax($0.comment) }

    private static let skippedNames: [[UInt8]] = GitService.alwaysSkippedDirNames.map { Array($0.utf8) }

    /// The extension's bytes in one number, so that looking one up makes no `String`.
    private static let languageByExtension: [UInt64: Int] = {
        var table: [UInt64: Int] = [:]
        for (index, language) in languageTable.enumerated() {
            for name in language.extensions {
                let packed = name.utf8.reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
                if table[packed] == nil { table[packed] = index }
            }
        }
        return table
    }()

    /// The blanks past ASCII, all of which UTF-8 writes in two or three bytes.
    private static let wideBlanks: Set<UInt32> = Set((UInt32(0x80)...0xFFFF).filter {
        Unicode.Scalar($0).map(CharacterSet.whitespaces.contains) ?? false
    })
}
