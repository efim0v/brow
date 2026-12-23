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
    private var open: [String: ProcessIdentity] = [:]
    private var children: [ProcessIdentity: ProcessIdentity] = [:]
    private var lastPid: pid_t = 100

    init() throws {
        harness = try HarnessFixture()
        wall = harness.start
    }

    var now: AwakeTime { lock.withLock { time } }
    var date: Date { lock.withLock { wall } }

    var context: HarnessContext {
        HarnessContext(clock: { [self] in lock.withLock { time } }, date: { [self] in lock.withLock { wall } },
                       isRunning: { [self] process in lock.withLock { running.contains(process) } },
                       process: { [self] session in lock.withLock { open[session].flatMap { running.contains($0) ? $0 : nil } } },
                       isInside: { [self] process, other in
                           lock.withLock {
                               var next: ProcessIdentity? = process
                               while let one = next { if one == other { return true }; next = children[one] }
                               return false
                           }
                       })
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

    /// Opens a session in a process of its own, or in `process`: `/clear`, `/resume`.
    func session(_ id: String, folder: String? = nil, named: String? = nil, in process: ProcessIdentity? = nil) -> Asker {
        let process = process ?? self.process()
        lock.withLock {
            for (other, its) in open where its == process { open[other] = nil }
            open[id] = process
        }
        return Asker(id: id, configDir: "/accounts/work", cwd: "/work/" + (folder ?? id), process: process, name: named)
    }

    func close(_ session: Asker) { end(session.process) }
}
