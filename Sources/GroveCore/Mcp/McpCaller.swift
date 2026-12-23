// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Darwin
import Foundation

/// What a tool works with: where things are, what time it is, and who is calling. Every
/// part can be put in by hand, so that a test has a home of its own.
public struct McpContext {
    public var home: String
    /// `~/Library/Application Support/Brow`, or what `BROW_STATE_DIR` names.
    public var browFolder: String
    public var environment: [String: String]
    /// The process that started the server, asked anew each time: 1 once it is gone.
    public var parent: () -> pid_t
    public var isLive: (RegisteredSession) -> Bool
    public var now: () -> Date
    public var timeZone: TimeZone
    public var captures: StatuslineCaptures
    /// The call comes from an agent the session has started, as the plugin's hook says.
    var isAgent = false
    /// The config folder of the account the calling session goes to next; nil when it has
    /// no queue, or nowhere to go.
    public var nextInQueue: (McpCaller) -> String?

    public init(home: String = NSHomeDirectory(), browFolder: String = HarnessFolder.live().root.path,
                environment: [String: String] = ProcessInfo.processInfo.environment,
                parent: @escaping () -> pid_t = getppid,
                isLive: @escaping (RegisteredSession) -> Bool = SessionRegistry.isLive,
                now: @escaping () -> Date = Date.init, timeZone: TimeZone = .current,
                captures: StatuslineCaptures? = nil,
                nextInQueue: @escaping (McpCaller) -> String? = { _ in nil }) {
        self.home = home
        self.browFolder = browFolder
        self.environment = environment
        self.parent = parent
        self.isLive = isLive
        self.now = now
        self.timeZone = timeZone
        self.captures = captures ?? FileStatuslineCaptures(home: home)
        self.nextInQueue = nextInQueue
    }

    /// The account folder this process was started for, by its environment alone.
    var configDir: String { namedConfigDir ?? home + "/.claude" }

    /// The folder as Claude Code was given it; nil for the default account.
    var namedConfigDir: String? {
        environment["CLAUDE_CONFIG_DIR"].flatMap { $0.hasPrefix("/") ? $0 : nil }.map { $0.count > 1 && $0.hasSuffix("/") ? String($0.dropLast()) : $0 }
    }

    /// By what the session was started in, which is all that is known at its start. `wait` is
    /// followed by Claude Code itself and wakes an open session too.
    public var afterTurn: AfterTurn {
        switch environment["CLAUDE_CODE_ENTRYPOINT"] ?? caller()?.session?.entrypoint {
        case nil, "cli"?: return .woken
        case "claude-vscode"?, "claude-desktop"?: return .open
        default: return .over
        }
    }

    /// The session that is calling. Looked up on every call: `/clear` and `/resume` change
    /// the session inside one process, `/login` the account inside one folder.
    public func caller() -> McpCaller? { McpCaller.find(self) }
}

/// What becomes of a session when its turn is over and something comes that it waits for. It is
/// told no more than what is true for it: one that ends its turn to be woken, and never is, has
/// left its work lying.
public enum AfterTurn: Sendable {
    /// Brow wakes it: a waiter sits there (`BusWaiter`).
    case woken
    /// It stays open, and nobody wakes it: in an editor and in the desktop app.
    case open
    /// `claude -p`, and a program that uses Claude Code: such a run ends with its turn, and one
    /// that waits stands still.
    case over
}

extension HarnessStore {
    /// The same at this moment, for a session that began as `started`. In a terminal the waiter can
    /// be missing: the session's hooks are off, or the plugin came while it was open.
    func afterTurn(of asker: Asker, _ started: AfterTurn) throws -> AfterTurn {
        guard started == .woken else { return started }
        return try asker.process.map(hearing().contains) == true ? .woken : .open
    }
}

/// The session on the other end of the pipe. Never taken from what the model says: a tool
/// has no argument for it, and should not get one.
public struct McpCaller: Sendable, Equatable {
    /// The account folder the session runs in.
    public let configDir: String
    /// Claude Code's own record of the process that started this server. nil when there is
    /// none, and `configDir` is only what the environment says. That is enough to read
    /// numbers; a tool that acts FOR the session has to refuse.
    public let session: RegisteredSession?

    public init(configDir: String, session: RegisteredSession?) {
        self.configDir = configDir
        self.session = session
    }

    static func find(_ context: McpContext) -> McpCaller? {
        let parent = context.parent()
        guard parent > 1 else { return nil }
        let named = context.namedConfigDir
        // Claude Code can be told to start servers with a bare environment
        // (CLAUDE_CODE_MCP_ALLOWLIST_ENV), so the other folders are looked through too.
        let known = AccountDirectory.candidateDirs(home: context.home, extraDirs: McpAccounts(context).extraDirs)
        if let session = SessionRegistry.session(of: parent, in: [named].compactMap { $0 } + known, isLive: context.isLive) {
            return McpCaller(configDir: session.configDir, session: session)
        }
        if let named { return McpCaller(configDir: named, session: nil) }
        // No folder named, and the environment is Claude Code's full one: the default account.
        guard context.environment["CLAUDE_CODE_SESSION_ID"] != nil else { return nil }
        return McpCaller(configDir: context.home + "/.claude", session: nil)
    }
}

/// What Brow's own files say about the accounts.
struct McpAccounts {
    private let config: [String: Any]
    private let limits: LimitsFile

    init(_ context: McpContext, limits: LimitsFile = LimitsFile()) {
        config = McpFiles.object(context.browFolder + "/config.json")
        self.limits = limits
    }

    var extraDirs: [String] { config["extraDirs"] as? [String] ?? [] }

    /// The name the user gave the account in Settings, else its number in the panel. Never
    /// the email, nor a folder that may be named after it: this goes into a conversation,
    /// and the next account of a queue is not the one the conversation belongs to.
    func name(of org: String) -> String {
        let entry = (config["accounts"] as? [String: Any])?[org] as? [String: Any]
        if let name = (entry?["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty { return name }
        guard let order = limits.accounts.first(where: { $0.organizationUuid == org })?.order else { return "unnamed" }
        return "Account \(order + 1)"
    }
}
