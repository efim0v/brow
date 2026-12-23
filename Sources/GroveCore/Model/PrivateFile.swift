// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Darwin
import Foundation

/// Small files only the user can read, written whole: a reader sees the old one or the new
/// one, never a half.
public enum PrivateFile {
    public static func write(_ data: Data, to url: URL, mode: Int = 0o600) throws {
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
final class FileLock: Sendable {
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
