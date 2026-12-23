// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Foundation

// MARK: - Result value types

/// Per-language line tally. `total` = code + comment + blank for the language.
public struct LanguageStats: Sendable, Equatable, Codable {
    public let language: String
    public let files: Int
    public let code: Int
    public let comment: Int
    public let blank: Int
    public let total: Int
    public init(language: String, files: Int, code: Int, comment: Int, blank: Int, total: Int) {
        self.language = language
        self.files = files
        self.code = code
        self.comment = comment
        self.blank = blank
        self.total = total
    }
}

/// Whole-scan tally. `byLanguage` is sorted DESC by `code` (most code first).
/// `skippedBinary` counts files with a NUL byte, which are not text.
public struct CodeStats: Sendable, Equatable, Codable {
    public let totalFiles: Int
    public let totalLines: Int
    public let code: Int
    public let comment: Int
    public let blank: Int
    public let byLanguage: [LanguageStats]
    public let scannedAt: Date
    public let skippedBinary: Int
    public init(totalFiles: Int, totalLines: Int, code: Int, comment: Int, blank: Int,
                byLanguage: [LanguageStats], scannedAt: Date, skippedBinary: Int) {
        self.totalFiles = totalFiles
        self.totalLines = totalLines
        self.code = code
        self.comment = comment
        self.blank = blank
        self.byLanguage = byLanguage
        self.scannedAt = scannedAt
        self.skippedBinary = skippedBinary
    }
}

/// One file's classified line counts (code / comment / blank). Sums to line count.
public struct FileClassification: Sendable, Equatable {
    public let code: Int
    public let comment: Int
    public let blank: Int
    public init(code: Int, comment: Int, blank: Int) {
        self.code = code
        self.comment = comment
        self.blank = blank
    }
}

// MARK: - Language model

/// Comment delimiters for a language. `lineComment` tokens start a comment that
/// runs to end of line; `blockComment` pairs open/close a (possibly multi-line)
/// block. Empty arrays mean "this language has no comments of that kind".
public struct CommentSyntax: Sendable, Equatable {
    public let lineComment: [String]
    public let blockComment: [(open: String, close: String)]
    /// When true, a block open/close delimiter only counts at COLUMN 0 (no leading
    /// whitespace) — Ruby's `=begin`/`=end` rule. C-style `/* */` blocks float
    /// anywhere on the line, so this is false for every language but Ruby. Without
    /// it an indented `=begin` (not valid Ruby comment syntax) is miscounted as a
    /// comment instead of code.
    public let blockRequiresLineStart: Bool
    public init(lineComment: [String], blockComment: [(open: String, close: String)],
                blockRequiresLineStart: Bool = false) {
        self.lineComment = lineComment
        self.blockComment = blockComment
        self.blockRequiresLineStart = blockRequiresLineStart
    }

    // Tuples aren't auto-Equatable, so compare blocks element-wise.
    public static func == (lhs: CommentSyntax, rhs: CommentSyntax) -> Bool {
        lhs.lineComment == rhs.lineComment
            && lhs.blockRequiresLineStart == rhs.blockRequiresLineStart
            && lhs.blockComment.count == rhs.blockComment.count
            && zip(lhs.blockComment, rhs.blockComment).allSatisfy { $0.open == $1.open && $0.close == $1.close }
    }
}

/// A language: display `name`, the file `extensions` (lowercased, no dot) that
/// map to it, and its `comment` syntax.
public struct LanguageDefinition: Sendable, Equatable {
    public let name: String
    public let extensions: [String]
    public let comment: CommentSyntax
    public init(name: String, extensions: [String], comment: CommentSyntax) {
        self.name = name
        self.extensions = extensions
        self.comment = comment
    }
}

// MARK: - Stats engine

/// The languages that count, and (in LineClassifier.swift) how their lines are told
/// apart. Pure: no file is read here. Mirrors the namespacing style of ModelPricing /
/// RateLimitModel: one `public enum`, one maintainable table. Named `CodeStatsEngine` so
/// it never collides with the `CodeStats` result struct above.
public enum CodeStatsEngine {

    // MARK: Language table

    /// The ONE place to add/maintain languages. Convenience builder keeps each row
    /// terse: line tokens + block (open,close) pairs. Markdown/json carry no
    /// comment tokens (json is treated as all-code; markdown too).
    private static func lang(_ name: String, _ exts: [String],
                             line: [String] = [], block: [(String, String)] = [],
                             blockAtLineStart: Bool = false) -> LanguageDefinition {
        LanguageDefinition(name: name, extensions: exts,
                           comment: CommentSyntax(lineComment: line,
                                                  blockComment: block.map { (open: $0.0, close: $0.1) },
                                                  blockRequiresLineStart: blockAtLineStart))
    }

    // MARK: Data/Prose classification

    /// Languages classified as "Data/Prose" rather than "Code": structured-data and
    /// markup formats whose line counts shouldn't inflate a headline "Code" number.
    /// The names match `LanguageDefinition.name` strings in `languageTable` exactly.
    public static let dataProseLanguages: Set<String> = ["Markdown", "JSON", "YAML", "TOML"]

    /// True when `languageName` is a Data/Prose language (Markdown/JSON/YAML/TOML).
    /// Robust to unknown/empty names (returns false).
    public static func isDataProse(_ languageName: String) -> Bool {
        dataProseLanguages.contains(languageName)
    }

    /// Shipped languages (spec): extension → line/block comment syntax.
    public static let languageTable: [LanguageDefinition] = [
        lang("Swift",      ["swift"],                                   line: ["//"], block: [("/*", "*/")]),
        lang("TypeScript/JavaScript", ["ts", "tsx", "js", "jsx", "mjs", "cjs"],
                                                                        line: ["//"], block: [("/*", "*/")]),
        // Python: triple-quoted strings are treated as block comments. See the
        // heuristic-limitation note in LineClassifier.swift — this miscounts triple-quoted
        // STRING LITERALS used as values, which is the accepted trade-off.
        lang("Python",     ["py", "pyi"],                               line: ["#"],  block: [("\"\"\"", "\"\"\""), ("'''", "'''")]),
        lang("Go",         ["go"],                                      line: ["//"], block: [("/*", "*/")]),
        lang("Rust",       ["rs"],                                      line: ["//"], block: [("/*", "*/")]),
        lang("C/C++",      ["c", "h", "cc", "cpp", "cxx", "hpp", "hh"], line: ["//"], block: [("/*", "*/")]),
        lang("Java",       ["java"],                                    line: ["//"], block: [("/*", "*/")]),
        lang("Kotlin",     ["kt", "kts"],                               line: ["//"], block: [("/*", "*/")]),
        // Dart (Flutter): // and /// line comments, /* */ blocks. Was MISSING, so
        // every .dart file — often the bulk of a mobile app — went uncounted.
        lang("Dart",       ["dart"],                                    line: ["//"], block: [("/*", "*/")]),
        // Ruby's =begin/=end MUST sit at column 0 (blockAtLineStart) — an indented
        // one is a syntax error, not a comment, so it counts as code.
        lang("Ruby",       ["rb"],                                      line: ["#"],  block: [("=begin", "=end")], blockAtLineStart: true),
        lang("PHP",        ["php"],                                     line: ["//", "#"], block: [("/*", "*/")]),
        lang("Scala",      ["scala", "sbt"],                            line: ["//"], block: [("/*", "*/")]),
        lang("Groovy",     ["gradle", "groovy"],                       line: ["//"], block: [("/*", "*/")]),
        lang("Lua",        ["lua"],                                     line: ["--"], block: [("--[[", "]]")]),
        lang("SQL",        ["sql"],                                     line: ["--"], block: [("/*", "*/")]),
        lang("Shell",      ["sh", "bash", "zsh"],                       line: ["#"]),
        lang("Objective-C", ["m", "mm"],                               line: ["//"], block: [("/*", "*/")]),
        lang("C#",         ["cs"],                                      line: ["//"], block: [("/*", "*/")]),
        lang("HTML/XML",   ["html", "htm", "xhtml", "xml", "vue"],      block: [("<!--", "-->")]),
        lang("CSS",        ["css"],                                     block: [("/*", "*/")]),
        lang("Sass/Less",  ["scss", "sass", "less"],                    line: ["//"], block: [("/*", "*/")]),
        lang("YAML",       ["yml", "yaml"],                             line: ["#"]),
        lang("TOML",       ["toml"],                                    line: ["#"]),
        lang("JSON",       ["json"]),                  // no comments -> all non-blank lines are code
        lang("Markdown",   ["md"]),                    // no comments -> all non-blank lines are code
    ]

    /// Derived ext → definition map, MEMOIZED (computed once). Lowercased keys.
    /// First definition wins if two share an extension (none currently do).
    public static let byExtension: [String: LanguageDefinition] = {
        var map: [String: LanguageDefinition] = [:]
        for def in languageTable {
            for ext in def.extensions where map[ext] == nil {
                map[ext.lowercased()] = def
            }
        }
        return map
    }()
}
