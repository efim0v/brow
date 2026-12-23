// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Foundation

/// Settings Brow gives a session it starts, for that session alone: through `--settings`, which
/// takes JSON or the path of a file and which the session may carry already.
public enum LaunchSettings {
    /// For a session with an account queue: a question of Claude's that nobody answers for ten
    /// minutes closes, and Claude goes on by its own judgement. Without it one question keeps a
    /// session with room in every account waiting until the morning. (Claude Code takes "60s",
    /// "5m", "10m" and "never", and waits for ever by itself.)
    public static let whenQueued = ["askUserQuestionTimeout": "10m"]

    /// `arguments` with `settings` in them, on top of what their `--settings` holds; what that
    /// already says stays as the user put it. `folder`: the one the session is started in.
    /// `file`: where a session that names a file gets its own copy of it with the rest added,
    /// for the user alone.
    ///
    /// The arguments come back as they were when their settings cannot be read: Claude Code has
    /// its own word on that.
    public static func adding(_ settings: [String: String], to arguments: [String], in folder: String, file: URL) throws -> [String] {
        // The last one counts when it is given twice.
        guard let index = arguments.lastIndex(where: { $0 == flag || $0.hasPrefix(flag + "=") }) else {
            return arguments + [flag, try json(settings)]
        }
        let isInline = arguments[index] != flag
        guard isInline || index + 1 < arguments.count else { return arguments }
        let value = isInline ? String(arguments[index].dropFirst(flag.count + 1)) : arguments[index + 1]
        let isJSON = value.drop(while: \.isWhitespace).first == "{"
        let path = expandTilde(value)
        let data = isJSON ? Data(value.utf8)
            : FileManager.default.contents(atPath: path.hasPrefix("/") ? path : folder + "/" + path) ?? Data()
        guard let own = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return arguments }
        let merged = own.merging(settings) { mine, _ in mine }
        var result = arguments
        var text = try json(merged)
        if !isJSON {
            // Not on the command line: a settings file may hold keys, and every process can
            // read that line.
            try PrivateFile.write(Data(text.utf8), to: file)
            text = file.path
        }
        result.replaceSubrange(index...(isInline ? index : index + 1), with: [flag, text])
        return result
    }

    private static let flag = "--settings"

    private static func json(_ object: [String: Any]) throws -> String {
        String(decoding: try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes]), as: UTF8.self)
    }
}
