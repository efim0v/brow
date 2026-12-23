// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Foundation

/// What the store asks this Mac: its clocks, its processes, and which process has a session
/// open. A test puts its own answers in.
public struct HarnessContext: Sendable {
    /// Decides: how long somebody has something, or waits.
    public var clock: @Sendable () throws -> AwakeTime
    /// For people to read.
    public var date: @Sendable () -> Date
    public var isRunning: @Sendable (ProcessIdentity) -> Bool
    /// The Claude Code process that has this session open now, by Claude Code's own records. One
    /// of them: the same conversation can be open in two terminals.
    public var process: @Sendable (_ session: String) -> ProcessIdentity?
    /// Whether that very process has this session open now.
    public var hasOpen: @Sendable (ProcessIdentity, _ session: String) -> Bool
    /// Whether the first process was started by the second, over however many others.
    public var isInside: @Sendable (ProcessIdentity, ProcessIdentity) -> Bool
    /// What a session's settings say about messages from others, by its account and its folder.
    var inbound: @Sendable (_ configDir: String?, _ cwd: String?) -> Inbound = { Inbound.of(configDir: $0, cwd: $1) }
    /// How the session of a Claude Code process asked for permission when the user last typed something.
    var prompted: @Sendable (_ process: ProcessIdentity, _ configDir: String) -> Prompted? = HarnessContext.prompted
    /// Until when a limit of an account stands at `used` percent or more; nil: none does.
    var reset: @Sendable (_ configDir: String, _ used: Double) -> Date? = HarnessContext.reset(McpContext())
    /// It counts as full: what is left is not for what other sessions want.
    func fullUntil(_ configDir: String) -> Date? { reset(configDir, McpReading.full) }
    /// Nothing is left, and a turn would fail.
    func emptyUntil(_ configDir: String) -> Date? { reset(configDir, AccountQueue.empty) }

    /// A mode in Claude Code's words, and when it was so.
    struct Prompted: Sendable, Equatable {
        var mode: String
        var at: Date
    }

    public init(clock: @escaping @Sendable () throws -> AwakeTime = AwakeTime.now, date: @escaping @Sendable () -> Date = { Date() },
                isRunning: @escaping @Sendable (ProcessIdentity) -> Bool = { $0.isRunning },
                process: @escaping @Sendable (String) -> ProcessIdentity?,
                isInside: @escaping @Sendable (ProcessIdentity, ProcessIdentity) -> Bool = HarnessContext.isInside) {
        self.clock = clock
        self.date = date
        self.isRunning = isRunning
        self.process = process
        self.isInside = isInside
        hasOpen = { one, session in process(session) == one }
    }

    /// `configDirs`: account folders besides those `Asker.configDirs` finds by itself.
    public static func live(configDirs: [String] = [], home: String = NSHomeDirectory()) -> HarnessContext {
        var context = HarnessContext(process: { session in
            for dir in Asker.configDirs(also: configDirs, home: home) {
                if let record = SessionRegistry.sessions(configDir: dir).first(where: { $0.sessionId == session }) {
                    return ProcessIdentity(pid: record.pid)
                }
            }
            return nil
        })
        context.hasOpen = { process, session in
            SessionRegistry.session(of: process.pid, in: Asker.configDirs(also: configDirs, home: home))?.sessionId == session && process.isRunning
        }
        return context
    }

    /// What `context` knows of the limits: in a test it has a home and a clock of its own.
    mutating func useLimits(of context: McpContext) { reset = Self.reset(context) }

    private static func reset(_ context: McpContext) -> @Sendable (String, Double) -> Date? {
        // Nobody writes it from here on.
        nonisolated(unsafe) let context = context
        return { McpReading.of(configDir: $0, context: context)?.reset(at: $1, context.now()) }
    }

    /// The hooks say how a session asks for permission when a turn ends and when it calls one of
    /// Brow's tools. The user can change it before a turn, and a turn can take hours: each prompt
    /// they typed says it in the transcript. Not one from before this process: that says nothing
    /// about the flags of this one.
    @Sendable static func prompted(_ process: ProcessIdentity, _ configDir: String) -> Prompted? {
        guard let path = SessionRegistry.session(of: process.pid, in: [configDir])?.transcript,
              let prompt = TranscriptState.lastPrompt(path: path), prompt.at >= process.startDate else { return nil }
        return prompt
    }

    @Sendable public static func isInside(_ process: ProcessIdentity, _ other: ProcessIdentity) -> Bool {
        var next: pid_t? = process.pid
        for _ in 0..<32 {
            guard let pid = next, pid > 1 else { return false }
            if pid == other.pid { return other.isRunning }
            next = Asker.parent(of: pid)
        }
        return false
    }
}
