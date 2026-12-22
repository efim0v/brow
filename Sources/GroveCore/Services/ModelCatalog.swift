// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Foundation

/// What the model pickers offer (launch sheet, project defaults, account cards).
///
/// Claude Code's aliases come first: `claude --model opus` is always the current Opus,
/// so a picker built from them never goes stale. The versions under them are for keeping a
/// session on one, and any other id can be typed in as well (grove#10).
///
/// Claude Code keeps the list it was last sent in each account's folder, so a new model is
/// in the pickers the day it is in Claude Code's own. That file is not a documented format:
/// whatever is missing or unreadable in it, the list this build came with stands in.
public struct ModelCatalog: Sendable, Equatable {
    public struct Model: Sendable, Equatable {
        public let id: String
        /// "Opus 5.6".
        public let name: String
        /// Lowest first; empty for a model that takes no effort.
        public let efforts: [String]
        public let defaultEffort: String?

        public init(id: String, name: String, efforts: [String] = ClaudeService.effortLevels,
                    defaultEffort: String? = "medium") {
            self.id = id
            self.name = name
            self.efforts = efforts
            self.defaultEffort = defaultEffort
        }
    }

    /// `claude --model <name>`: the latest model of a family.
    public struct Alias: Sendable, Equatable {
        public let name: String
        /// The id it stands for now.
        public let target: String

        public init(name: String, target: String) {
            self.name = name
            self.target = target
        }
    }

    public let aliases: [Alias]
    /// The versions, in the catalog's order: current ones first.
    public let models: [Model]

    /// The list as of Claude Code 2.1.355.
    public static let builtIn = ModelCatalog(
        aliases: [
            Alias(name: "opus", target: "claude-opus-5-6"),
            Alias(name: "fable", target: "claude-fable-5-2"),
            Alias(name: "sonnet", target: "claude-sonnet-5-6"),
            Alias(name: "haiku", target: "claude-haiku-5-5"),
        ],
        models: [
            Model(id: "claude-opus-5-6", name: "Opus 5.6"),
            Model(id: "claude-fable-5-2", name: "Fable 5.2"),
            Model(id: "claude-sonnet-5-6", name: "Sonnet 5.6"),
            Model(id: "claude-haiku-5-5", name: "Haiku 5.5"),
            Model(id: "claude-opus-5-5", name: "Opus 5.5"),
            Model(id: "claude-sonnet-5-5", name: "Sonnet 5.5"),
            Model(id: "claude-fable-5-1", name: "Fable 5.1", defaultEffort: "high"),
            Model(id: "claude-haiku-4-5", name: "Haiku 4.5", efforts: [], defaultEffort: nil),
            Model(id: "claude-sonnet-5", name: "Sonnet 5", defaultEffort: "high"),
            Model(id: "claude-opus-5", name: "Opus 5", defaultEffort: "high"),
            Model(id: "claude-fable-5", name: "Fable 5", defaultEffort: "high"),
            Model(id: "claude-opus-4-8", name: "Opus 4.8", defaultEffort: "high"),
            Model(id: "claude-opus-4-7", name: "Opus 4.7", defaultEffort: "xhigh"),
            Model(id: "claude-opus-4-6", name: "Opus 4.6", efforts: ["low", "medium", "high", "max"], defaultEffort: "high"),
        ])

    // MARK: - What a value means

    /// The model a picker's value launches: an alias's target, a listed id, or a listed id
    /// written another way (without its date, or with a `[1m]` after it).
    public func model(_ value: String) -> Model? {
        let base = value.replacingOccurrences(of: "[1m]", with: "")
        let id = aliases.first { $0.name == base }?.target ?? base
        return models.first { $0.id == id } ?? models.first { Self.undated($0.id) == Self.undated(id) }
    }

    /// Whether `value` is one the picker does not list — typed in, or written by an
    /// older or newer build. Such a value is shown as it is, never dropped.
    public func isCustom(_ value: String) -> Bool {
        !aliases.contains { $0.name == value } && !models.contains { $0.id == value }
    }

    /// "Opus, now 5.6" for an alias, the model's name for a version, a typed id as it is.
    public func label(_ value: String) -> String {
        guard let alias = aliases.first(where: { $0.name == value }) else {
            return models.first { Self.undated($0.id) == Self.undated(value) }?.name ?? value
        }
        let family = alias.name.prefix(1).uppercased() + alias.name.dropFirst()
        guard let target = model(alias.target) else { return family }
        let version = target.name.hasPrefix(family + " ") ? String(target.name.dropFirst(family.count + 1)) : target.name
        return "\(family), now \(version)"
    }

    /// The newest listed model of `value`'s family, when it is newer than `value`; nil for an
    /// alias, which is the newest already, and for an id that says no version.
    public func newer(than value: String) -> Model? {
        guard !aliases.contains(where: { $0.name == value }), let mine = Self.version(value) else { return nil }
        let family = models.compactMap { model in Self.version(model.id).map { (model, $0) } }
            .filter { $0.1.family == mine.family }
        guard let newest = family.max(by: { $0.1.number.lexicographicallyPrecedes($1.1.number) }),
              mine.number.lexicographicallyPrecedes(newest.1.number) else { return nil }
        return newest.0
    }

    /// `claude-opus-5-6` → opus, [5, 6]. `claude-sonnet-5` is [5], older than [5, 5].
    private static func version(_ id: String) -> (family: String, number: [Int])? {
        let parts = undated(id.replacingOccurrences(of: "[1m]", with: "")).split(separator: "-")
        guard parts.count > 2, parts[0] == "claude", Int(parts[1]) == nil else { return nil }
        let number = parts.dropFirst(2).compactMap { Int($0) }
        return number.count == parts.count - 2 ? (String(parts[1]), number) : nil
    }

    /// Without the date some ids end in: `claude-haiku-4-5-20251001`.
    private static func undated(_ id: String) -> String {
        guard let dash = id.lastIndex(of: "-") else { return id }
        let tail = id[id.index(after: dash)...]
        return tail.count == 8 && tail.allSatisfy(\.isNumber) ? String(id[..<dash]) : id
    }

    /// A typed-in id as the launch will use it: trimmed; nil when empty or when it
    /// could not be a model id at all (whitespace inside, a leading dash that would
    /// read as a flag).
    public static func customID(_ typed: String) -> String? {
        let id = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty, !id.hasPrefix("-"),
              id.rangeOfCharacter(from: .whitespacesAndNewlines) == nil else { return nil }
        return id
    }

    // MARK: - Claude Code's own list

    /// The newest list Claude Code left in any of the accounts' folders. The newest of all,
    /// because an account nobody has used this week still holds last week's. One past its
    /// `staleAt` is used all the same: it says an hour, and it is newer than this build.
    /// - Parameter installed: the installed Claude Code; a model that asks for a newer one is
    ///   left out. nil when unknown: nothing is.
    public static func load(configDirs: [String], installed: String?) -> ModelCatalog {
        let fm = FileManager.default
        var newest: (fetchedAt: Double, catalog: ModelCatalog)?
        for dir in configDirs {
            let folder = dir + "/cache/model-catalog"
            // The other files there are the list's badges and version floor.
            for name in (try? fm.contentsOfDirectory(atPath: folder)) ?? [] where name.hasSuffix("-cc.json") {
                guard let data = fm.contents(atPath: folder + "/" + name),
                      let file = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                      let fetchedAt = (file["fetchedAt"] as? NSNumber)?.doubleValue,
                      fetchedAt > newest?.fetchedAt ?? 0,
                      let catalog = read(file, installed: installed) else { continue }
                newest = (fetchedAt, catalog)
            }
        }
        return newest?.catalog ?? builtIn
    }

    private static func read(_ file: [String: Any], installed: String?) -> ModelCatalog? {
        guard let config = (file["catalog"] as? [String: Any])?["config"] as? [String: Any],
              let entries = config["models"] as? [[String: Any]] else { return nil }
        // Only the levels `claude --effort` lists, in its order. `ultracode` is taken there
        // too, but it is a way of working that starts many agents, not a level.
        func levels(_ entry: [String: Any]) -> [String] {
            let offered = Set((entry["runtime"] as? [String: Any])?["effort_levels"] as? [String] ?? [])
            return ClaudeService.effortLevels.filter(offered.contains)
        }
        // One model without levels takes no effort; no model with any is a list that says it
        // some other way now.
        let saysEfforts = entries.contains { !levels($0).isEmpty }
        let models = entries.compactMap { entry -> Model? in
            guard let id = entry["id"] as? String, customID(id) == id, entry["disabled"] as? Bool != true,
                  entry["section"] as? String != "deprecated" else { return nil }
            if let installed, let minimum = entry["min_claude_code_version"] as? String,
               installed.compare(minimum, options: .numeric) == .orderedAscending { return nil }
            let name = entry["name"] as? String ?? id
            guard saysEfforts, let runtime = entry["runtime"] as? [String: Any] else {
                let known = builtIn.model(id)
                return Model(id: id, name: name, efforts: known?.efforts ?? ClaudeService.effortLevels,
                             defaultEffort: known?.defaultEffort)
            }
            let efforts = levels(entry)
            return Model(id: id, name: name, efforts: efforts,
                         defaultEffort: (runtime["default_effort"] as? String).flatMap { efforts.contains($0) ? $0 : nil })
        }
        guard !models.isEmpty else { return nil }
        let targets = config["provider_alias_targets"] as? [String: Any] ?? [:]
        let aliases = builtIn.aliases.map { alias in
            Alias(name: alias.name, target: (targets[alias.name] as? [String: Any])?["default"] as? String ?? alias.target)
        }
        return ModelCatalog(aliases: aliases, models: models)
    }
}
