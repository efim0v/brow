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

    /// `arguments` with `settings` in them, on top of what their `--settings` holds: Claude Code
    /// takes the last `--settings` alone. What that already says stays as the user put it; an
    /// object gets the keys it has not, a list the entries. `folder`: the one the session is
    /// started in. `file`: where a session that names a file gets its own copy of it with the rest added,
    /// for the user alone.
    ///
    /// The arguments come back as they were when their settings cannot be read: Claude Code has
    /// its own word on that.
    public static func adding(_ settings: [String: Any], to arguments: [String], in folder: String, file: URL) throws -> [String] {
        guard let index = arguments.lastIndex(where: isFlag) else { return try arguments + self.arguments(settings) }
        let isInline = arguments[index] != flag
        guard let own = given(in: arguments, folder: folder) else { return arguments }
        var result = arguments
        var text = try json(merging(own.settings, with: settings))
        if own.isFile {
            // Not on the command line: a settings file may hold keys, and every process can
            // read that line.
            try PrivateFile.write(Data(text.utf8), to: file)
            text = file.path
        }
        result.replaceSubrange(index...(isInline ? index : index + 1), with: [flag, text])
        return result
    }

    /// `settings` for a start that has no others.
    static func arguments(_ settings: [String: Any]) throws -> [String] { [flag, try json(settings)] }

    /// What the last `--settings` among `arguments` holds. nil when there is none, or none that
    /// can be read.
    static func given(in arguments: [String], folder: String) -> (settings: [String: Any], isFile: Bool)? {
        // The last one counts when it is given twice.
        guard let index = arguments.lastIndex(where: isFlag) else { return nil }
        let isInline = arguments[index] != flag
        guard isInline || index + 1 < arguments.count else { return nil }
        let value = isInline ? String(arguments[index].dropFirst(flag.count + 1)) : arguments[index + 1]
        let isJSON = value.drop(while: \.isWhitespace).first == "{"
        let path = expandTilde(value)
        let data = isJSON ? Data(value.utf8)
            : FileManager.default.contents(atPath: path.hasPrefix("/") ? path : folder + "/" + path) ?? Data()
        return ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any]).map { ($0, !isJSON) }
    }

    /// The user's `own` and what is `added` to it.
    private static func merging(_ own: [String: Any], with added: [String: Any]) -> [String: Any] {
        own.merging(added) { mine, more in
            if let mine = mine as? [String: Any], let more = more as? [String: Any] { return merging(mine, with: more) }
            if let mine = mine as? [String], let more = more as? [String] { return mine + more.filter { !mine.contains($0) } }
            return mine
        }
    }

    private static let flag = "--settings"
    private static func isFlag(_ argument: String) -> Bool { argument == flag || argument.hasPrefix(flag + "=") }

    private static func json(_ object: [String: Any]) throws -> String {
        String(decoding: try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes]), as: UTF8.self)
    }
}

/// What a session works with that no flag of its start says: it comes from the settings of the
/// account it runs under, or was chosen in the session. A conversation that goes on under another
/// account gets what would be different there, through flags, for that one session. Nothing is
/// written into an account's settings.
struct SessionSettings {
    /// What the session's process was started with, by the user or by an earlier move. The file a
    /// `--settings` names may be gone later, so this is read once.
    struct Given: Sendable {
        /// JSON.
        var settings = Data("{}".utf8)
        var autoCompactWindow: String?
        /// Those of `--add-dir`.
        var folders: [String] = []

        init(arguments: [String], folder: String) {
            if let own = LaunchSettings.given(in: arguments, folder: folder)?.settings,
               let data = try? JSONSerialization.data(withJSONObject: own) { settings = data }
            let flags = ClaudeLaunchFlags(arguments: arguments)
            autoCompactWindow = flags.values(of: "--autocompact").last
            folders = flags.values(of: "--add-dir")
        }
    }

    private let given: Given
    /// The strongest first, as Claude Code reads them: the start's own, the project's, the
    /// account's. An administrator's stand above all these, in every account.
    private let files: [[String: Any]]
    private let configDir: String
    private let folder: String
    /// The main checkout of a repository, whichever worktree the session is in.
    private let project: String

    /// The settings of a session started in `folder` with `given` under the account at `configDir`.
    init(configDir: String, folder: String, given: Given) {
        func object(_ data: Data?) -> [String: Any] {
            data.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any] ?? [:]
        }
        (self.given, self.configDir, self.folder) = (given, configDir, folder)
        project = AccountReadiness.trustFolder(for: folder).path
        files = [object(given.settings)] + [
            folder + "/.claude/settings.local.json", project + "/.claude/settings.local.json",
            folder + "/.claude/settings.json", project + "/.claude/settings.json", configDir + "/settings.json",
        ].map { object(FileManager.default.contents(atPath: $0)) }
    }

    /// Where Claude keeps the notes on this project.
    var memory: String {
        guard let own = files.lazy.compactMap({ $0["autoMemoryDirectory"] as? String }).first(where: { !$0.isEmpty }) else {
            return "\(configDir)/projects/\(ClaudeService.mangle(project))/memory"
        }
        return expandTilde(own)
    }

    /// Those of every file, and of `--add-dir`.
    var folders: [String] {
        given.folders + files.flatMap { ($0["permissions"] as? [String: Any])?["additionalDirectories"] as? [String] ?? [] }
    }

    var ultracode: Bool { files.lazy.compactMap { $0["ultracode"] as? Bool }.first ?? false }

    /// How many tokens `model` may use before Claude Code compacts the conversation, or "auto".
    func autoCompactWindow(for model: String) -> String {
        if let window = given.autoCompactWindow { return window }
        // Settings know a model by its name without a date or a window: "claude-opus-5-5".
        let name = ModelCatalog.undated(model.replacingOccurrences(of: "[1m]", with: ""))
        for file in files {
            let own = (file["modelSettings"] as? [String: Any])?[name] as? [String: Any]
            if let window = own?["autoCompactWindow"] ?? file["autoCompactWindow"] { return "\(window)" }
        }
        return "auto"
    }

    /// What a session has to be given to go on as this one is, when it would start as `other`.
    /// `folders`: those open in it besides its own.
    func added(to other: SessionSettings, now: ClaudeLaunchFlags.Now, folders: [String]) -> (settings: [String: Any], flags: [String]) {
        var settings: [String: Any] = [:]
        // One set of notes for the conversation, wherever it runs: it knows them by their path,
        // and would be asked about the first note it reads from a folder that is not its own.
        if access(memory, F_OK) == 0, AccountReadiness.realPath(memory) != AccountReadiness.realPath(other.memory) {
            settings["autoMemoryDirectory"] = memory
        }
        if !folders.isEmpty { settings["permissions"] = ["additionalDirectories": folders] }
        let isUltracode = now.ultracode ?? ultracode
        if isUltracode != other.ultracode { settings["ultracode"] = isUltracode }
        guard let model = now.model, autoCompactWindow(for: model) != other.autoCompactWindow(for: model) else { return (settings, []) }
        // Not a setting: a window an account has for one model beats a general one.
        return (settings, ["--autocompact", autoCompactWindow(for: model)])
    }

    /// The folders open in this session that it would not have when started as `other`.
    func folders(missingFrom other: SessionSettings, now: ClaudeLaunchFlags.Now) -> [String] {
        var seen = Set(other.folders.map { AccountReadiness.realPath($0, in: folder) })
        return ((now.folders ?? folders) + now.newFolders).map { AccountReadiness.realPath($0, in: folder) }.filter { seen.insert($0).inserted }
    }
}
