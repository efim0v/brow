// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Foundation
@testable import GroveCore

/// The line classifier Brow had before 0.6, which reads `String` characters: slow, and easy
/// to follow. The one that replaced it, on bytes, must answer the same.
enum ReferenceClassifier {
    /// Look up the language for a filename/path by its extension (case-insensitive).
    /// Returns nil for unknown/extensionless files (caller decides to skip).
    static func language(forPath path: String) -> LanguageDefinition? {
        let ext = (path as NSString).pathExtension.lowercased()
        return ext.isEmpty ? nil : CodeStatsEngine.byExtension[ext]
    }

    // MARK: Binary guard

    /// Heuristic binary check: a NUL byte anywhere is the classic "this isn't text"
    /// signal (matches how git/grep decide). Callers skip such files and bump
    /// `CodeStats.skippedBinary` rather than feeding garbage to `classify`.
    static func isLikelyBinary(_ data: Data) -> Bool {
        data.contains(0)
    }

    // MARK: Classifier

    /// Classify one file's `contents` against a `language`, returning per-line
    /// code/comment/blank counts. Single pass; carries `inBlockComment` state
    /// across lines.
    ///
    /// Rules:
    ///  - blank  = line is empty/whitespace AND we are not inside a block comment.
    ///  - comment = the line is consumed by an open block, OR (outside a block) its
    ///    first non-whitespace token is a line-comment or a block-comment opener and
    ///    no real code follows on that line.
    ///  - CODE WINS: if any non-comment, non-whitespace character appears on the line
    ///    — including code AFTER a block close on the same line (`*/ x()`) or a single
    ///    line `/* … */ code` — the line counts as code.
    ///  - A line that both opens and closes a block inline (`/* … */`) with nothing
    ///    else is a comment; with trailing code it is code.
    ///
    /// HEURISTIC LIMITATION: block delimiters are matched as plain substrings with no
    /// awareness of string/char literals. So `let s = "/*"` can wrongly open a block,
    /// and for Python every triple-quoted STRING LITERAL (docstring or value) is
    /// counted as a comment. This is the standard cloc-style trade-off: cheap, pure,
    /// and good enough for aggregate stats. Documented so callers don't expect a
    /// real lexer.
    static func classify(contents: String, language: LanguageDefinition) -> FileClassification {
        var code = 0, comment = 0, blank = 0
        var inBlock = false
        var openClose: (open: String, close: String)? = nil   // which block we're inside

        let lineComments = language.comment.lineComment
        let blocks = language.comment.blockComment
        let requireLineStart = language.comment.blockRequiresLineStart

        // splitWholeContent keeps trailing empty line semantics consistent: a file
        // ending in "\n" yields no spurious extra blank line.
        for rawLine in splitLines(contents) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)

            if inBlock {
                // Inside a block: look for this block's close token on the line.
                let close = openClose!.close
                // Column-0-anchored closes (Ruby =end) only count at line start; the
                // whole closing line is then a comment. Others close wherever found.
                let afterClose: Substring? = requireLineStart
                    ? (rawLine.hasPrefix(close) ? "" : nil)
                    : remainderAfterFirst(close, in: rawLine)
                if let afterClose {
                    inBlock = false
                    openClose = nil
                    // Code after the close token on the same line -> the line is CODE.
                    if hasCodeRemaining(afterClose, lineComments: lineComments, blocks: blocks,
                                        requireLineStart: requireLineStart) {
                        code += 1
                    } else {
                        comment += 1
                    }
                } else {
                    // Whole line is still inside the block -> comment (even if blank).
                    comment += 1
                }
                continue
            }

            // Not in a block.
            if trimmed.isEmpty { blank += 1; continue }

            // Classify a non-blank, non-block line: does real code appear before any
            // comment opener? `hasCodeRemaining` answers that and updates block state.
            var localInBlock = false
            if lineIsCode(rawLine, lineComments: lineComments, blocks: blocks,
                          endsInsideBlock: &localInBlock, openedBlock: &openClose,
                          requireLineStart: requireLineStart) {
                code += 1
            } else {
                comment += 1
            }
            inBlock = localInBlock
        }

        return FileClassification(code: code, comment: comment, blank: blank)
    }

    // MARK: - Line scanning helpers

    /// Split into lines on \n / \r\n, dropping a single trailing newline so a file
    /// ending in "\n" doesn't report a phantom final blank line. We normalize CRLF
    /// to LF up front because Swift's `split(separator:)` treats "\r\n" as ONE
    /// grapheme (so it won't break on the embedded "\n").
    private static func splitLines(_ s: String) -> [Substring] {
        let normalized = s.replacingOccurrences(of: "\r\n", with: "\n")
        var body = Substring(normalized)
        if body.hasSuffix("\n") { body = body.dropLast() }
        if body.isEmpty { return [] }
        return body.split(separator: "\n", omittingEmptySubsequences: false)
    }

    /// Scan a non-blank line that begins OUTSIDE any block. Walks left→right; the
    /// FIRST thing it meets decides:
    ///  - real (non-whitespace) char that isn't a comment opener -> CODE for the
    ///    whole line (we still must track a block that opens later, e.g. `x() /* …`).
    ///  - line-comment token first -> comment (rest of line ignored).
    ///  - block-open token first -> consume the block; if it closes on this line with
    ///    trailing code -> CODE, else comment, and set `endsInsideBlock` if unclosed.
    /// Returns true when the line should count as CODE. Sets `openedBlock` to the
    /// open/close pair when the line ends inside an unterminated block.
    private static func lineIsCode(_ line: Substring,
                                   lineComments: [String],
                                   blocks: [(open: String, close: String)],
                                   endsInsideBlock: inout Bool,
                                   openedBlock: inout (open: String, close: String)?,
                                   requireLineStart: Bool = false) -> Bool {
        var idx = line.startIndex
        let end = line.endIndex
        var sawCode = false

        while idx < end {
            let ch = line[idx]
            if ch == " " || ch == "\t" { idx = line.index(after: idx); continue }

            // Line comment opener at this position (only matters if no code yet).
            if !sawCode, let tok = matchToken(lineComments, in: line, at: idx) {
                _ = tok
                return false   // comment line
            }

            // Block opener at this position. A column-0-anchored opener (Ruby =begin)
            // only counts when nothing was skipped before it — an indented =begin is
            // code, not a comment.
            if (!requireLineStart || idx == line.startIndex),
               let blk = matchBlock(blocks, in: line, at: idx) {
                let afterOpen = line.index(idx, offsetBy: blk.open.count)
                // Does the matching close appear later on THIS line?
                if let rangeAfterClose = remainderAfterFirstIndexed(blk.close, in: line, from: afterOpen) {
                    // Block closed inline; keep scanning what follows the close.
                    if hasCodeRemaining(line[rangeAfterClose...], lineComments: lineComments, blocks: blocks) {
                        return true
                    }
                    // Nothing meaningful after the close: if no prior code, it's a
                    // comment line; otherwise code already decided it.
                    if sawCode { return true }
                    return false
                } else {
                    // Block opens here and runs to EOL -> remainder is inside a block.
                    endsInsideBlock = true
                    openedBlock = blk
                    return sawCode    // code before the opener -> code line; else comment
                }
            }

            // A real code character.
            sawCode = true
            idx = line.index(after: idx)
        }
        return sawCode
    }

    /// True if `slice` (the tail after a block close) contains any real code —
    /// ignoring leading whitespace, line comments, and further inline block comments.
    /// Used both for "code after */ on the same line" and the in-block close case.
    private static func hasCodeRemaining(_ slice: Substring,
                                         lineComments: [String],
                                         blocks: [(open: String, close: String)],
                                         requireLineStart: Bool = false) -> Bool {
        var dummyBlock = false
        var dummyOpen: (open: String, close: String)? = nil
        if slice.trimmingCharacters(in: .whitespaces).isEmpty { return false }
        return lineIsCode(slice, lineComments: lineComments, blocks: blocks,
                          endsInsideBlock: &dummyBlock, openedBlock: &dummyOpen,
                          requireLineStart: requireLineStart)
    }

    // MARK: Token matching

    /// If any token in `tokens` is a prefix of `line` at `idx`, return it (longest
    /// match wins so `///` style longer tokens beat `/`). nil otherwise.
    private static func matchToken(_ tokens: [String], in line: Substring,
                                   at idx: Substring.Index) -> String? {
        var best: String? = nil
        for tok in tokens where line[idx...].hasPrefix(tok) {
            if best == nil || tok.count > best!.count { best = tok }
        }
        return best
    }

    /// Like `matchToken` but for block pairs; returns the matched (open, close).
    private static func matchBlock(_ blocks: [(open: String, close: String)], in line: Substring,
                                   at idx: Substring.Index) -> (open: String, close: String)? {
        var best: (open: String, close: String)? = nil
        for blk in blocks where line[idx...].hasPrefix(blk.open) {
            if best == nil || blk.open.count > best!.open.count { best = blk }
        }
        return best
    }

    /// Find the first occurrence of `token` in `line` and return the substring AFTER
    /// it. Used for the "inside a block, where does it close" case. nil if absent.
    private static func remainderAfterFirst(_ token: String, in line: Substring) -> Substring? {
        guard let r = line.range(of: token) else { return nil }
        return line[r.upperBound...]
    }

    /// Like `remainderAfterFirst` but searching only from `from`; returns the range
    /// (upperBound...) so the caller can slice the original line. nil if absent.
    private static func remainderAfterFirstIndexed(_ token: String, in line: Substring,
                                                   from: Substring.Index) -> Substring.Index? {
        guard let r = line.range(of: token, range: from..<line.endIndex) else { return nil }
        return r.upperBound
    }
}

extension CodeStatsEngine {
    /// The classifier in use, for a test that has text.
    static func classify(contents: String, language: LanguageDefinition) -> FileClassification {
        classify(Data(contents.utf8), language: language)
    }

    static func classify(_ contents: Data, language: LanguageDefinition) -> FileClassification {
        contents.withUnsafeBytes {
            classify($0.bindMemory(to: UInt8.self), language: languageTable.firstIndex(of: language)!)
        }
    }

    /// The language in use for a path; nil for one that does not count.
    static func countedLanguage(of path: String) -> LanguageDefinition? {
        Array(path.utf8).withUnsafeBufferPointer(countedLanguage(ofPath:)).map { languageTable[$0] }
    }
}
