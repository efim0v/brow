// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Foundation
@testable import GroveCore

/// A made-up Mac for the bus: its two clocks, the processes that run, and the sessions they
/// have open.
final class BusFixture: @unchecked Sendable {
    let harness: HarnessFixture
    private let lock = NSLock()
    private var time = AwakeTime(boot: "first", seconds: 5000)
    private var wall: Date
    private var running: Set<ProcessIdentity> = []
    private var open: [ProcessIdentity: String] = [:]
    private var children: [ProcessIdentity: ProcessIdentity] = [:]
    private var lastPid: pid_t = 100
    private var full: [String: Date] = [:]
    private var prompts: [ProcessIdentity: HarnessContext.Prompted] = [:]

    init() throws {
        harness = try HarnessFixture()
        wall = harness.start
    }

    var now: AwakeTime { lock.withLock { time } }
    var date: Date { lock.withLock { wall } }

    var context: HarnessContext {
        var context = HarnessContext(clock: { [self] in lock.withLock { time } }, date: { [self] in lock.withLock { wall } },
                                     isRunning: { [self] process in lock.withLock { running.contains(process) } },
                                     process: { [self] session in
                                         lock.withLock { open.filter { $0.value == session && running.contains($0.key) }.keys.min { $0.pid < $1.pid } }
                                     },
                                     isInside: { [self] process, other in
                                         lock.withLock {
                                             var next: ProcessIdentity? = process
                                             while let one = next { if one == other { return true }; next = children[one] }
                                             return false
                                         }
                                     })
        context.hasOpen = { [self] process, session in lock.withLock { open[process] == session && running.contains(process) } }
        context.fullUntil = { [self] account in lock.withLock { full[account].flatMap { $0 > wall ? $0 : nil } } }
        context.prompted = { [self] process, _ in lock.withLock { prompts[process] } }
        return context
    }

    func bus() throws -> Bus { try .open(folder: harness.folder, context: context) }

    // MARK: - What happens on the Mac

    /// Time passes while it is awake.
    func pass(minutes: Double) { lock.withLock { time = time.adding(minutes * 60); wall += minutes * 60 } }
    func sleep(hours: Double) { lock.withLock { wall += hours * 3600 } }
    func setClock(by hours: Double) { lock.withLock { wall += hours * 3600 } }

    /// Every process is gone and the seconds begin again.
    func restart() {
        lock.withLock {
            time = AwakeTime(boot: time.boot + "+", seconds: 20)
            wall += 90
            running = []
            open = [:]
        }
    }

    func process(under parent: ProcessIdentity? = nil) -> ProcessIdentity {
        lock.withLock {
            lastPid += 1
            let process = ProcessIdentity(pid: lastPid, startedAt: wall.timeIntervalSince1970)
            running.insert(process)
            children[process] = parent
            return process
        }
    }

    func end(_ process: ProcessIdentity?) { lock.withLock { process.map { _ = running.remove($0) } } }

    /// An account has nothing left for so long.
    func fill(_ account: String = "/accounts/work", hours: Double) { lock.withLock { full[account] = wall + hours * 3600 } }

    /// The user types something into the session, in this mode.
    func prompt(_ session: Asker, in mode: String) { lock.withLock { prompts[session.process!] = .init(mode: mode, at: wall) } }

    /// Opens a session in a process of its own, or in `process`: `/clear`, `/resume`. One that is
    /// open already is open twice then.
    func session(_ id: String, folder: String? = nil, named: String? = nil, in process: ProcessIdentity? = nil, account: String = "/accounts/work") -> Asker {
        let process = process ?? self.process()
        lock.withLock { open[process] = id }
        return Asker(id: id, configDir: account, cwd: "/work/" + (folder ?? id), process: process, name: named)
    }

    func close(_ session: Asker) { end(session.process) }
}
