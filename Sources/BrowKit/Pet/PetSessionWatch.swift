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

/// The sessions' records as the last look found them. A look is a `stat` of each file in the accounts'
/// `sessions` folders, a couple of dozen of them, and only one written since is opened: with many live
/// sessions some record changes at nearly every look. Claude Code rewrites a record in place, so the
/// folder's own date does not tell. An actor, so none of it is the main thread's.
actor PetSessionRecords {
    private var seen: [String: (written: timespec, record: RegisteredSession?)] = [:]
    /// Records opened so far, for the tests.
    private(set) var opened = 0

    /// What runs, checked against the kernel as everywhere else; nil when no record was written, added
    /// or removed since the last look.
    func look(in configDirs: [String]) -> [LiveProcess]? {
        var now: [String: (written: timespec, record: RegisteredSession?)] = [:]
        var changed = false
        for dir in configDirs {
            for path in SessionRegistry.recordPaths(configDir: dir) {
                var info = stat()
                guard stat(path, &info) == 0 else { continue }
                let written = info.st_mtimespec
                if let known = seen[path], known.written.tv_sec == written.tv_sec, known.written.tv_nsec == written.tv_nsec {
                    now[path] = known
                } else {
                    now[path] = (written, SessionRegistry.record(atPath: path, configDir: dir))
                    opened += 1
                    changed = true
                }
            }
        }
        changed = changed || now.count != seen.count
        seen = now
        guard changed else { return nil }
        return now.values.compactMap(\.record).filter { SessionRegistry.isLive($0) }.sorted { $0.pid < $1.pid }
            .map { LiveProcess(record: $0, accountName: "") }
    }
}
