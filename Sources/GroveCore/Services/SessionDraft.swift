// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Foundation

/// What stands in a session's input box, typed and not sent. Claude Code writes it down nowhere,
/// and it goes with the session's process. So a move reads it off the terminal before it ends the
/// session, and has it typed into the one that goes on (`SupervisedCommand.draft`).
enum SessionDraft: Sendable, Equatable {
    case nothing
    case text(String)
    /// The box is not on the screen, or not all that is in it.
    case unknown

    var text: String? { if case .text(let text) = self { text } else { nil } }

    /// What the box on `screen`, the text of a terminal, holds. Claude Code (2.1.357) draws it the
    /// same in both of its renderers, across the whole width:
    ///
    ///     ─────────────────────────── the session's name ─
    ///     ❯ the first line, or behind a "!" a command for the shell
    ///       the ones after it
    ///     ────────────────────────────────────────────────
    ///
    /// Where a menu or a question of Claude's is in front there is no such box, and of one higher
    /// than the terminal only the end.
    init(screen: String) {
        let lines = screen.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map { line in
            line.lastIndex { !$0.isWhitespace }.map { line[...$0] } ?? ""
        }
        let borders = lines.indices.filter { lines[$0].hasPrefix("──") && lines[$0].hasSuffix("─") }
        // The lowest one is the session's: what it has printed above may look the same.
        guard let (top, bottom) = zip(borders, borders.dropFirst()).reversed().first(where: { top, _ in ["❯", "!"].contains(lines[top + 1].first) }),
              // "↑ 51 more": the box has a window of its own in the full-screen renderer.
              !lines[top].contains("↑"), !lines[bottom].contains("↓") else { self = .unknown; return }
        let rows = lines[(top + 1)..<bottom].map { String($0.dropFirst(2)) }
        let text = (lines[top + 1].first == "!" ? "!" : "") + Self.unwrapped(rows, from: lines[bottom].count - 4)

        // Into an empty box Claude Code writes words of its own, in grey, which a terminal's text
        // does not tell from typed ones: an example, what the next prompt might be. With these
        // keys on offer below nothing is typed: they only work in an empty box.
        let isEmpty = lines[(bottom + 1)...].contains { Self.has(#"\? for shortcuts|← for agents|← \d+ agent"#, $0) }
        if isEmpty || text.isEmpty || Self.has(#"^Try ".*"$|^Press up to edit queued messages"#, text) {
            self = .nothing
        } else if Self.has(#"\[[^\[\]]*#\d+[^\[\]]*\]"#, text) {
            // "[Pasted text #1 +20 lines]", "[Image #2]": only the session knows what that stands for.
            self = .unknown
        } else {
            self = .text(text)
        }
    }

    private static func has(_ pattern: String, _ text: some StringProtocol) -> Bool { text.range(of: pattern, options: .regularExpression) != nil }

    /// The text that was wrapped into `rows` of `room` columns. A row the next word would still
    /// have fitted into was ended by its user. At the others the space between two words is gone;
    /// only a word wider than the whole box was cut, at the row's very end.
    static func unwrapped(_ rows: [String], from room: Int) -> String {
        zip(rows, rows.dropFirst()).reduce(into: rows.first ?? "") { text, pair in
            let (row, next) = pair, first = next.prefix { $0 != " " }, last = row.suffix(from: row.lastIndex(of: " ") ?? row.startIndex)
            let isWrapped = !row.isEmpty && !first.isEmpty && columns(row) + 1 + columns(first) > room
            let isCut = columns(row) + columns(next.prefix(1)) > room && columns(last.drop { $0 == " " }) + columns(first) > room
            text += (!isWrapped ? "\n" : isCut ? "" : " ") + next
        }
    }

    /// How wide a terminal shows `text`: a character of Chinese, Japanese or Korean, or an emoji,
    /// takes two columns.
    private static func columns(_ text: some StringProtocol) -> Int {
        let wide: [ClosedRange<UInt32>] = [0x1100...0x115F, 0x2E80...0xA4CF, 0xAC00...0xD7A3, 0xF900...0xFAFF, 0xFE30...0xFE6F,
                                           0xFF00...0xFF60, 0xFFE0...0xFFE6, 0x20000...0x3FFFD]
        return text.reduce(0) { sum, character in
            guard let first = character.unicodeScalars.first else { return sum }
            return sum + (first.properties.isEmojiPresentation || wide.contains { $0.contains(first.value) } ? 2 : 1)
        }
    }

    /// The keys that write `text` into an input box and do not send it. As a terminal pastes, or a
    /// character could count as a key; line by line, with Ctrl-J for a new one, and a long line in
    /// pieces: of a paste with three lines or 800 characters the box shows "[Pasted text #1]".
    /// Nothing else in it is a key: whatever a terminal's text may have besides is a space.
    static func keys(for text: String) -> [UInt8] {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map { row in
            let line = String(String.UnicodeScalarView(row.unicodeScalars.map { $0.properties.generalCategory == .control ? " " : $0 }))
            return stride(from: 0, to: line.count, by: 400).map { "\u{1B}[200~\(line.dropFirst($0).prefix(400))\u{1B}[201~" }.joined()
        }
        return Array(lines.joined(separator: "\n").utf8)
    }
}
