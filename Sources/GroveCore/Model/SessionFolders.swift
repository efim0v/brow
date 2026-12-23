// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Darwin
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

/// Small files only the user can read, written whole: a reader sees the old one or the new
/// one, never a half.
enum PrivateFile {
    static func write(_ data: Data, to url: URL, mode: Int = 0o600) throws {
        try makeFolder(url.deletingLastPathComponent())
        let draft = url.deletingLastPathComponent()
            .appendingPathComponent(".\(url.lastPathComponent).\(getpid())-\(UUID().uuidString.prefix(8))")
        guard FileManager.default.createFile(atPath: draft.path, contents: data, attributes: [.posixPermissions: mode]) else {
            throw GroveError.io("cannot write \(url.path)")
        }
        guard rename(draft.path, url.path) == 0 else {
            let reason = String(cString: strerror(errno))
            unlink(draft.path)
            throw GroveError.io("cannot write \(url.path): \(reason)")
        }
    }

    static func write<T: Encodable>(_ value: T, to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        try write(encoder.encode(value), to: url)
    }

    static func read<T: Decodable>(_ type: T.Type, from url: URL) -> T? {
        guard let data = FileManager.default.contents(atPath: url.path) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    /// The folder, and the ones above it that are missing, for the user alone.
    static func makeFolder(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
    }

    static func remove(_ url: URL) { unlink(url.path) }
}

/// A lock that goes with its process: held while the value lives, let go by the kernel when
/// the process ends in any way.
final class FileLock: @unchecked Sendable {
    private let descriptor: Int32

    /// nil when another process, or another part of this one, holds it.
    init?(_ url: URL) throws {
        try PrivateFile.makeFolder(url.deletingLastPathComponent())
        while true {
            let fd = open(url.path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
            guard fd >= 0 else { throw GroveError.io("cannot open \(url.path): \(String(cString: strerror(errno)))") }
            guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
                close(fd)
                return nil
            }
            // Deleted between the two calls, it is no lock: the next one to come makes a new file.
            var mine = stat()
            if fstat(fd, &mine) == 0, FileStat(url.path)?.inode == UInt64(mine.st_ino) {
                descriptor = fd
                return
            }
            close(fd)
        }
    }

    deinit { close(descriptor) }
}
