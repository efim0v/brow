// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Foundation

extension ClaudeLaunchFlags {
    /// Flags that take a file or a folder, and without it keep Claude Code from starting. Three of
    /// them take the text itself instead: JSON.
    private static let files: Set<String> = [
        "--settings", "--mcp-config", "--plugin-dir", "--system-prompt-file", "--append-system-prompt-file", "--agents",
    ]

    /// Writes out the paths among the flags: the session is started again from another folder than
    /// the shell its user typed them in, and its folder may have changed since (`/cd`).
    /// `folders`: where a relative path may start, the likeliest first.
    ///
    /// Returns the files that are gone, as they were given. Without one of them the session would
    /// start under neither account, and it is running now: nobody misses the file until it ends.
    mutating func resolveFiles(in folders: [String]) -> [String] {
        var gone: [String] = []
        func resolved(_ value: String) -> String {
            // An agent's own name is one word; everything else that is no JSON is a path.
            guard let first = value.drop(while: \.isWhitespace).first, first != "{", first != "[" else { return value }
            let path = expandTilde(value)
            let inFolder = path.hasPrefix("./") ? String(path.dropFirst(2)) : path
            let places = path.hasPrefix("/") ? [path] : folders.map { ($0 as NSString).appendingPathComponent(inFolder) }
            if let found = places.first(where: { access($0, F_OK) == 0 }) { return found }
            gone.append(value)
            return value
        }
        var flag = ""
        kept = kept.map { argument in
            guard argument.hasPrefix("-") else { return Self.files.contains(flag) ? resolved(argument) : argument }
            flag = argument
            guard let equals = argument.firstIndex(of: "="), Self.files.contains(String(argument[..<equals])) else { return argument }
            return argument[...equals] + resolved(String(argument[argument.index(after: equals)...]))
        }
        return gone
    }
}
