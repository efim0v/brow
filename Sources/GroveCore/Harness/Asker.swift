// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Darwin
import Foundation

/// The session that calls: whoever runs `brow` below a Claude Code process.
public struct Asker: Sendable, Equatable {
    public let id: String
    public let configDir: String?
    public let cwd: String?
    /// The Claude Code process that has it open; nil when there is no record of one.
    public let process: ProcessIdentity?
    /// The name the user gave it.
    public let name: String?

    public init(id: String, configDir: String? = nil, cwd: String? = nil, process: ProcessIdentity? = nil, name: String? = nil) {
        self.id = id
        self.configDir = configDir
        self.cwd = cwd
        self.process = process
        self.name = name
    }

    /// The session of one of Claude Code's own records.
    public init(_ record: RegisteredSession) {
        self.init(id: record.sessionId, configDir: record.configDir, cwd: record.cwd, process: ProcessIdentity(pid: record.pid),
                  name: record.isNamedByUser ? record.name : nil)
    }

    /// The Claude Code session this process works for: the nearest of its parents that is Claude
    /// Code, by its record in an account's `sessions` folder. Look again on every call:
    /// `/clear` and `/resume` change the id inside one process, and the record follows.
    ///
    /// Without a record (`claude -p` writes none) the id Claude Code put into the environment
    /// counts, which was right when this process started. Nobody further up does: one session
    /// can start another in its shell, and the two are not one.
    public static func current(of pid: Int32 = getpid(), configDirs: [String] = [],
                               environment: [String: String] = ProcessInfo.processInfo.environment,
                               home: String = NSHomeDirectory(),
                               isLive: (RegisteredSession) -> Bool = SessionRegistry.isLive,
                               isClaudeCode: (Int32) -> Bool = Asker.isClaudeCode,
                               parent: (Int32) -> Int32? = Asker.parent(of:)) -> Asker? {
        let own = environment["CLAUDE_CONFIG_DIR"].flatMap { $0.isEmpty ? nil : $0 }
        let dirs = Self.configDirs(also: configDirs, environment: environment, home: home)
        var next = parent(pid)
        for _ in 0..<16 {
            guard let candidate = next, candidate > 1 else { break }
            if let record = SessionRegistry.session(of: candidate, in: dirs, isLive: isLive) { return Asker(record)
            }
            if isClaudeCode(candidate) { break }
            next = parent(candidate)
        }
        guard let id = environment["CLAUDE_CODE_SESSION_ID"], !id.isEmpty else { return nil }
        return Asker(id: id, configDir: own, cwd: FileManager.default.currentDirectoryPath)
    }

    /// The accounts' folders: the one this process was given, the default one, `configDirs`, and
    /// those under `~/.claude-accounts`.
    public static func configDirs(also configDirs: [String] = [], environment: [String: String] = ProcessInfo.processInfo.environment,
                                  home: String = NSHomeDirectory()) -> [String] {
        let own = environment["CLAUDE_CONFIG_DIR"].flatMap { $0.isEmpty ? nil : $0 }
        let accounts = (try? FileManager.default.contentsOfDirectory(atPath: home + "/.claude-accounts")) ?? []
        var dirs: [String] = []
        for dir in [own].compactMap({ $0 }) + [home + "/.claude"] + configDirs + accounts.sorted().map({ home + "/.claude-accounts/" + $0 })
        where !dirs.contains(dir) { dirs.append(dir) }
        return dirs
    }

    public static func isClaudeCode(_ pid: Int32) -> Bool {
        guard let path = ProcessTable.executablePath(of: pid) ?? ProcessTable.kin(of: pid)?.name, ClaudeCodeMatcher.mayBeClaudeCode(executable: path),
              let arguments = ProcessTable.arguments(of: pid) else { return false }
        return ClaudeCodeMatcher.isClaudeCode(executable: path, arguments: arguments)
    }

    public static func parent(of pid: Int32) -> Int32? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.stride)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return Int32(bitPattern: info.pbi_ppid)
    }
}

extension SessionRegistry {
    /// The session `pid` has open now, by its record in one of the accounts' folders `dirs`: the
    /// one way from a process to its session.
    static func session(of pid: Int32, in dirs: [String], isLive: (RegisteredSession) -> Bool = SessionRegistry.isLive) -> RegisteredSession? {
        for dir in dirs {
            guard let data = FileManager.default.contents(atPath: expandTilde(dir) + "/sessions/\(pid).json"),
                  let record = parse(data, configDir: dir), record.pid == pid, isLive(record) else { continue }
            return record
        }
        return nil
    }
}

/// Who goes on from a session that is gone, when Brow did not move it itself: Claude Code
/// writes into every copy of a conversation which ones it was made from (`derived-from`).
public enum Heir: Sendable, Equatable {
    /// It lives, or Brow knows where it went: nothing to ask.
    case known(String)
    /// It is closed, and one living session was made from it: the card offers `Send to…`.
    case suggested(String)
    /// Several were made from it. Which one the question belongs to is the user's to say.
    case several([String])
    case none

    /// `live`: the sessions that run, each with the ids it was made from, the first one first.
    public static func of(_ session: String, current: String, live: [String: [String]]) -> Heir {
        if live[current] != nil || current != session { return .known(current) }
        let copies = live.filter { $0.value.contains(session) }.keys.sorted()
        switch copies.count {
        case 0: return .none
        case 1: return .suggested(copies[0])
        default: return .several(copies)
        }
    }
}
