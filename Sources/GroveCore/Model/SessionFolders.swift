// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Foundation

/// Where Brow keeps what it needs to move sessions between accounts: the queues, the
/// journal of moves, and the files a supervisor and a mover talk through. Everything here
/// is the user's own (folders 700, files 600), and none of it holds conversation text once
/// a move is over.
public struct SessionFolders: Sendable, Equatable {
    public let root: URL

    public init(root: URL) { self.root = root }

    /// `~/Library/Application Support/Brow/sessions`, or the folder `BROW_STATE_DIR` names:
    /// for a test, or a script that must not touch the app's own queues.
    public static func live(home: String = NSHomeDirectory(),
                            environment: [String: String] = ProcessInfo.processInfo.environment) -> SessionFolders {
        if let override = environment["BROW_STATE_DIR"], override.hasPrefix("/") {
            return SessionFolders(root: URL(fileURLWithPath: override, isDirectory: true))
        }
        return SessionFolders(root: URL(fileURLWithPath: home)
            .appendingPathComponent("Library/Application Support/Brow/sessions", isDirectory: true))
    }

    /// One file per move, by its id.
    public var moves: URL { root.appendingPathComponent("moves", isDirectory: true) }
    /// What running supervisors say about themselves and are told.
    public var runs: URL { root.appendingPathComponent("runs", isDirectory: true) }
    /// Copies of the `brow` tool that sessions run under.
    public var bin: URL { root.appendingPathComponent("bin", isDirectory: true) }
    public var queues: URL { root.appendingPathComponent("queues.json") }
    /// What came of trying each Claude Code (`CopyRehearsal`), and the folder it is tried in.
    public var rehearsals: URL { root.appendingPathComponent("rehearsals.json") }
    public var rehearsal: URL { root.appendingPathComponent("rehearsal", isDirectory: true) }
}
