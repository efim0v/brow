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
    /// The Claude Code process that has this session open now, by Claude Code's own records.
    public var process: @Sendable (_ session: String) -> ProcessIdentity?
    /// Whether the first process was started by the second, over however many others.
    public var isInside: @Sendable (ProcessIdentity, ProcessIdentity) -> Bool
    /// What a session's settings say about messages from others, by its account and its folder.
    var inbound: @Sendable (_ configDir: String?, _ cwd: String?) -> Inbound = { Inbound.of(configDir: $0, cwd: $1) }
    /// How the session of a Claude Code process asks for permission while its first turn goes on.
    var firstMode: @Sendable (_ process: ProcessIdentity, _ configDir: String) -> String? = HarnessContext.firstMode

    public init(clock: @escaping @Sendable () throws -> AwakeTime = AwakeTime.now, date: @escaping @Sendable () -> Date = { Date() },
                isRunning: @escaping @Sendable (ProcessIdentity) -> Bool = { $0.isRunning },
                process: @escaping @Sendable (String) -> ProcessIdentity?,
                isInside: @escaping @Sendable (ProcessIdentity, ProcessIdentity) -> Bool = HarnessContext.isInside) {
        self.clock = clock
        self.date = date
        self.isRunning = isRunning
        self.process = process
        self.isInside = isInside
    }

    /// `configDirs`: account folders besides those `Asker.configDirs` finds by itself.
    public static func live(configDirs: [String] = [], home: String = NSHomeDirectory()) -> HarnessContext {
        HarnessContext(process: { session in
            for dir in Asker.configDirs(also: configDirs, home: home) {
                if let record = SessionRegistry.sessions(configDir: dir).first(where: { $0.sessionId == session }) {
                    return ProcessIdentity(pid: record.pid)
                }
            }
            return nil
        })
    }

    /// The hook that ends a turn says how a session asks for permission. Before that, each prompt a
    /// person typed says it in the transcript. Only in one this process has begun: what an
    /// earlier process wrote there says nothing about the flags of this one.
    static func firstMode(_ process: ProcessIdentity, _ configDir: String) -> String? {
        guard let path = SessionRegistry.session(of: process.pid, in: [configDir])?.transcript,
              let made = (try? FileManager.default.attributesOfItem(atPath: path))?[.creationDate] as? Date, made >= process.startDate else { return nil }
        return TranscriptState.read(path: path).now.permissionMode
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
