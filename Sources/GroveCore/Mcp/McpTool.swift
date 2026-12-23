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

    /// What the model is told about the group before it has looked at any tool: when to use
    /// what. Said only while the group is on and has tools. Paid for in every session, used or
    /// not; how to use a tool well stands in the plugin's skill, which is read when needed.
    func instructions(_ afterTurn: AfterTurn) -> String {
        switch self {
        case .messages:
            let turn = switch afterTurn {
            case .woken: ": you are woken when it is your turn"
            case .open: ", then call `reserve` again. Still taken at the end: tell the user what was not run"
            case .over: ", and say in your report what was not run"
            }
            return """
                - BEFORE you run a script or command that works on something shared (end-to-end tests, a deploy, a migration, a test server \
                or database, a port, a phone, a simulator, a branch others push to): call `reserve`, also when the user asked for that very run. \
                Call `release` right after it. If the thing is taken, do other work\(turn).
                - Another session may be working on the same files, or the user asks who does what: `around`. Looking is enough for that. \
                `send` interrupts the other session: only for what it has to know because you changed it, or what the user wants passed on.
                """
        case .limits:
            return """
                - BEFORE you start two or more agents, and at the start of work that goes on without the user (a long list, "by the morning", \
                "while I am away"): call `limits`, also when the user asked for the agents, and again about every half hour. \
                An account that runs dry in the middle stops everything. Plan so that the work fits. A limit near its end is no reason \
                to leave undone what you were asked for: do it with fewer agents.\
                \(afterTurn == .over ? "" : " `wait` for a reset or a time instead of sleeping or polling.")
                """
        case .questions:
            let answer = switch afterTurn {
            case .woken: "The answer comes back by itself. If they are here and nothing else is left to do, ask in the chat."
            case .open:
                "Look with `answers` when the rest is done; without an answer say at the end that the question waits in Brow. "
                    + "If they are here and nothing else is left to do, ask in the chat."
            case .over: "This run ends with its turn: go on with your recommendation where it can be taken back, and name the question in your report."
            }
            return """
                - The user has to decide something, and there is other work to do or they are away: `ask`, with your recommendation \
                and what you will do without an answer. Do not decide it silently, and do not stop everything for it. \
                \(answer)
                - Work in several parts, or for more than about ten minutes: `progress` at the start and after each part.
                """
        case .moving:
            return ""
        }
    }
}

extension McpTool {
    /// The server in a session: Claude Code puts the plugin's name before its own.
    static let serverName = "plugin:\(ClaudePlugin.name):brow"

    /// Its name in a session.
    public var fullName: String { "mcp__plugin_\(ClaudePlugin.name)_brow__\(name)" }

    /// The plugin's hook lets it run without a permission question: it stays between the
    /// session, its user and Brow. Going on under another account is the user's to allow.
    public var isApproved: Bool { group != .moving }
}

public enum McpTools {
    /// Every tool there is, in the order they are listed.
    public static let all: [McpTool] = [
        .limits,
        .wait,
        .ask,
        .answers,
        .progress,
        .around,
        .send,
        .reserve,
        .release,
    ]
}

/// What the user lets Claude do, and in which accounts: `<Brow's folder>/mcp.json`,
/// `{"on":true,"accounts":{"<folder>":"out"},"groups":{"moving":true}}`. Only what the user has set is
/// in it. A file and not an argument of the server, because the plugin is the same in every
/// account (see `ClaudePlugin`), and because a tool switched off is refused at its next call
/// in every session. One switched on is seen by the sessions that connect from then on: a
/// session asks for the list once.
public struct McpSwitches: Sendable {
    public let folder: HarnessFolder
    private var file: String { folder.root.path + "/mcp.json" }

    public init(folder: String = HarnessFolder.live().root.path) { self.folder = HarnessFolder(root: URL(fileURLWithPath: folder, isDirectory: true)) }

    /// One that is there and cannot be read switches everything off: what the user had switched
    /// off in it does not come back on by an accident.
    private func value<T>(_ key: String, _ type: T.Type) -> T? {
        guard let object = try? McpFiles.read(file) ?? [:] else { return key == "on" ? false as? T : nil }
        return object[key] as? T
    }

    /// "Let Claude use Brow". Nobody has touched it: no account gets the plugin.
    public var letsClaudeIn: Bool { value("on", Bool.self) ?? false }

    /// The user has switched it off, or the file cannot be read. A session that is open keeps its
    /// tools until it ends, and is refused.
    public var isOff: Bool { value("on", Bool.self) == false }

    public func isOn(_ group: McpGroup) -> Bool {
        !isOff && value("groups", [String: Any].self)?[group.rawValue] as? Bool ?? group.isOnByDefault
    }

    /// Messages between a session that asks for permission and one that skips the questions
    /// reach the other without a click of the user's.
    public var crossesModes: Bool { value("crosses_modes", Bool.self) ?? false }

    public enum Account: String, Sendable {
        /// Brow has put the plugin into it.
        case joined = "in"
        /// The user wants it out, and it may still be there.
        case leaving
        /// It is out: Brow has taken it out for the user, or they have done so in Claude Code.
        case out
    }

    /// nil: a new account, or one that Brow has not finished with.
    public func account(_ configDir: String) -> Account? { accounts[configDir] }

    /// Brow belongs in this account. The user decides otherwise by its tick, and that counts from
    /// the click on, not from when the plugin is out.
    public func letsIn(_ configDir: String) -> Bool { account(configDir).map { $0 == .joined } ?? true }

    /// Every account folder Brow remembers, also of one that is signed out now.
    public var accounts: [String: Account] {
        (value("accounts", [String: Any].self) ?? [:]).compactMapValues { ($0 as? String).flatMap(Account.init(rawValue:)) }
    }

    public func letClaudeIn(_ on: Bool) throws { try update { $0["on"] = on } }
    public func set(_ group: McpGroup, on: Bool) throws { try update("groups", group.rawValue, on) }
    public func setCrossesModes(_ on: Bool) throws { try update { $0["crosses_modes"] = on } }
    /// nil: as if Brow had never seen the account.
    public func set(account configDir: String, _ state: Account?) throws { try update("accounts", configDir, state?.rawValue) }

    private func update(_ part: String, _ key: String, _ value: Any?) throws {
        try update { object in
            var values = object[part] as? [String: Any] ?? [:]
            values[key] = value
            object[part] = values
        }
    }

    private func update(_ change: (inout [String: Any]) -> Void) throws {
        try HotJSONFile.update(path: file, mode: 0o600) { object in
            var object = object
            change(&object)
            return object
        }
        // Whoever sits by a session (`BusWaiter`) goes when it is switched off.
        utimes(folder.signal.path, nil)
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
