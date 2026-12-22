// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Darwin
import Foundation
import GroveCore

/// What the pet takes from the sessions Workspaces already lists: how many wait for the user, and that
/// a long task has finished. It looks at nothing itself.
struct PetSessionWatch: Sendable, Equatable {
    /// Since when each session has worked without a stop for the user's next prompt. A permission in
    /// the middle is part of the same task.
    private var since: [String: TimeInterval] = [:]

    /// - Returns: the sessions that need the user now, and whether one just finished a task of
    ///   `PetTuning.Feelings.longTask` or more.
    mutating func update(_ live: [LiveProcess], at t: TimeInterval) -> (waiting: Int, finished: Bool) {
        var waiting = 0, finished = false
        var still: [String: TimeInterval] = [:]
        for process in live where !process.isAutomated {
            let key = process.sessionId.isEmpty ? "pid \(process.pid)" : process.sessionId
            let state = SessionState.of(process)
            if state.needsYou { waiting += 1 }
            switch state {
            case .working: still[key] = since[key] ?? t
            case .needsPermission, .asksYou: still[key] = since[key]
            case .yourTurn:
                if let start = since[key], t - start >= PetTuning.Feelings.longTask { finished = true }
            case .closed: break
            }
        }
        since = still
        return (waiting, finished)
    }
}

/// Whether any session has written its record since the last look: a `stat` of each file in the
/// accounts' `sessions` folders, a couple of dozen of them, and nothing opened. Claude Code rewrites a
/// record in place, so the folder's own date does not tell.
struct PetSessionRecords: Sendable {
    private var seen: [String: timespec] = [:]

    mutating func changed(in configDirs: [String]) -> Bool {
        var now: [String: timespec] = [:]
        for dir in configDirs {
            let folder = dir + "/sessions"
            for name in (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? [] where name.hasSuffix(".json") {
                var info = stat()
                if stat(folder + "/" + name, &info) == 0 { now[folder + "/" + name] = info.st_mtimespec }
            }
        }
        defer { seen = now }
        return now.count != seen.count || now.contains { path, time in
            seen[path].map { $0.tv_sec != time.tv_sec || $0.tv_nsec != time.tv_nsec } ?? true
        }
    }

    /// What runs, from the records alone, checked against the kernel as everywhere else.
    static func live(in configDirs: [String]) -> [LiveProcess] {
        configDirs.flatMap { SessionRegistry.sessions(configDir: $0) }.map { LiveProcess(record: $0, accountName: "") }
    }
}
