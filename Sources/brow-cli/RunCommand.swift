// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Foundation
import GroveCore

/// `brow run`: a session, or whatever a mover has for this run, under a supervisor.
///
/// Never returns to the dispatcher with anything still running: the exit code is the
/// session's.
func cmdRun(_ rest: [String]) -> Int32 {
    let mine = SupervisorTool.folders(ofCopyAt: ProcessTable.executablePath(of: getpid()))
    let runs = SupervisorRuns(folders: mine ?? .live())
    if rest.first == "--", rest.count > 1 {
        let command = SupervisedCommand(executable: rest[1], arguments: Array(rest.dropFirst(2)))
        return SessionSupervisor(runs: runs, id: SupervisorRuns.newID()).run(command)
    }
    guard rest.count == 1, SupervisorRuns.isID(rest[0]) else {
        eprint("usage: \(toolName) run -- <command> [arguments]")
        return 2
    }
    return SessionSupervisor(runs: runs, id: rest[0]).run(nil)
}
