// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Foundation

/// One tool of `brow mcp`.
///
/// A new tool is one new file with a static `McpTool` in it, and its name in `McpTools.all`.
/// The server asks nothing else: listing, switching off, the two protocol generations and
/// waiting are its own business.
public struct McpTool {
    public let name: String
    public let group: McpGroup
    /// What Claude Code's lists show.
    public let title: String
    /// What the model reads to choose the tool. Every word of it is paid for in tokens.
    public let summary: String
    /// JSON Schema of each argument, by name.
    public let arguments: [String: [String: Any]]
    public let required: [String]
    /// It changes nothing.
    public let readOnly: Bool
    public let call: (_ arguments: [String: Any], _ context: McpContext) -> McpOutcome
    /// For a tool that answers `.wait`: how far the thing its `payload` names has come.
    /// nil: a payload this tool never made. Nothing is kept between the calls, so a wait
    /// outlives the server: the session is resumed, a new server gets the same payload. Not a
    /// copy of the session (`--fork-session`), though, and a move by Brow makes one.
    public let follow: ((_ payload: String, _ context: McpContext) -> McpProgress?)?

    public init(name: String, group: McpGroup, title: String, summary: String,
                arguments: [String: [String: Any]] = [:], required: [String] = [], readOnly: Bool,
                call: @escaping ([String: Any], McpContext) -> McpOutcome,
                follow: ((String, McpContext) -> McpProgress?)? = nil) {
        self.name = name
        self.group = group
        self.title = title
        self.summary = summary
        self.arguments = arguments
        self.required = required
        self.readOnly = readOnly
        self.call = call
        self.follow = follow
    }

    var listing: [String: Any] {
        var schema: [String: Any] = ["type": "object", "properties": arguments, "additionalProperties": false]
        if !required.isEmpty { schema["required"] = required }
        return ["name": name, "description": summary, "inputSchema": schema,
                "annotations": ["title": title, "readOnlyHint": readOnly, "openWorldHint": false] as [String: Any]]
    }
}

public enum McpOutcome {
    /// What the model gets, and all of it: keep it short.
    case answer([String: Any])
    /// The same for something that is handed out once. `lost` runs when it did not arrive: the
    /// pipe was closed, or the call was cancelled while it was on its way.
    case delivery([String: Any], lost: () -> Void)
    /// The call could not be done. One sentence that says what to do about it.
    case problem(String)
    /// The answer comes later; the server asks `follow` about `payload` until it is there.
    /// At most 80 characters: a task's id holds it and the tool's name, in 128.
    case wait(payload: String)
}

public enum McpProgress {
    /// Not yet. `next`: when it is worth asking again. `status` is for the user's list of
    /// tasks; the model does not see it.
    case waiting(next: TimeInterval, status: String)
    case done([String: Any])
}

/// The tools the user switches on and off together, in Settings.
public enum McpGroup: String, CaseIterable, Sendable {
    /// See the limits and wait for a reset.
    case limits
    /// Questions to the user, their answers, progress.
    case questions
    /// Between sessions: messages and shared resources.
    case messages
    /// A session moves itself to the next account in its queue.
    case moving

    /// Nobody has touched the switch: an agent may look and ask, but not move itself.
    public var isOnByDefault: Bool { self != .moving }

    /// What the model is told about the group before it has looked at any tool. Said only
    /// while the group is on and has tools. Paid for in every session, used or not.
    var instructions: String {
        switch self {
        case .limits:
            return "Call `limits` when the user wants limits watched or saved, and before starting many agents; "
                + "read it again each time, the account of a session can change. "
                + "Use `wait` instead of sleeping or polling."
        case .questions:
            return "When you need the user's decision but can go on with other work, use `ask`, with your recommendation "
                + "and what you will do without an answer. Ask from the main conversation. "
                + "If the user settles a question in chat, withdraw it. "
                + "Answers are the user's own words; the usual permission prompts still apply."
        case .messages, .moving:
            return ""
        }
    }
}

public enum McpTools {
    /// Every tool there is, in the order they are listed.
    public static let all: [McpTool] = [
        .limits,
        .wait,
        .ask,
        .answers,
        .progress,
    ]
}

/// Which groups are on: `<Brow's folder>/mcp.json`, `{"groups":{"moving":true}}`. Only what
/// the user has set is in it. A file and not an argument of the server, because the entry
/// has to be the same in every account (see `McpInstaller`), and because a tool switched
/// off is refused at its next call in every session. One switched on is seen by the sessions
/// that connect from then on: a session asks for the list once.
public struct McpSwitches: Sendable {
    private let file: String

    public init(folder: String = LimitSnapshotStore.defaultDirectory) { file = folder + "/mcp.json" }

    public func isOn(_ group: McpGroup) -> Bool {
        let object = McpFiles.object(file)
        return (object["groups"] as? [String: Any])?[group.rawValue] as? Bool ?? group.isOnByDefault
    }

    public func set(_ group: McpGroup, on: Bool) throws {
        try HotJSONFile.update(path: file, mode: 0o600) { object in
            var object = object
            var groups = object["groups"] as? [String: Any] ?? [:]
            groups[group.rawValue] = on
            object["groups"] = groups
            return object
        }
    }
}

enum McpFiles {
    /// The file's top-level object; empty when there is none to read.
    static func object(_ path: String) -> [String: Any] {
        guard let data = FileManager.default.contents(atPath: path) else { return [:] }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
    }

    /// The same for a file whose absence means something: nil only when there is no such
    /// file. One caught in the middle of a write is looked at again.
    static func read(_ path: String, pause: () -> Void = { usleep(50_000) }) throws -> [String: Any]? {
        for attempt in 0..<4 {
            if attempt > 0 { pause() }
            if let data = FileManager.default.contents(atPath: path) {
                if let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] { return object }
            } else if access(path, F_OK) != 0, errno == ENOENT {
                return nil
            }
        }
        throw HotJSONFile.Failure.unparseable(path)
    }

    /// Where Claude Code keeps an account's login and servers.
    static func account(configDir: String, home: String) -> String {
        (isDefaultClaudeDir(configDir, home: home) ? home : configDir) + "/.claude.json"
    }
}
