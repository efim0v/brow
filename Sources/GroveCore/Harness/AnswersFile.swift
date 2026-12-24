// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Darwin
import Foundation

/// One JSON object that another program replaces whole from its own memory and without a
/// lock: the answers of a connected tree, which its page saves through a small server.
///
/// `HotJSONFile` is for files whose other writer takes a lock. This writer takes none, and
/// between "nobody has changed it" and the rename there is a moment in which its save would
/// vanish. So the two files change places in one step (`RENAME_SWAP`), and what comes out is
/// looked at: when it is not the version that was read, the other writer was there in that
/// moment, and its version is taken as the new start.
enum AnswersFile {
    static func read(_ path: String, contents: (String) -> Data? = FileManager.default.contents(atPath:)) throws -> [String: Any] {
        for _ in 0..<3 {
            if let data = contents(path) {
                guard !data.isEmpty else { return [:] }
                guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { throw HarnessError.damaged(path) }
                return object
            }
            // There now and not a moment ago: the other writer has just made it.
            guard FileManager.default.fileExists(atPath: path) else { return [:] }
        }
        throw HarnessError.failed("cannot read \(path)")
    }

    /// Applies `change` to the newest content and puts it in place. `change` returns false when
    /// there is nothing to write; it runs again each time another writer was quicker.
    static func update(_ path: String, _ change: (inout [String: Any]) throws -> Bool) throws {
        let folder = (path as NSString).deletingLastPathComponent
        let draft = folder + "/.answers.brow-\(getpid())-\(UUID().uuidString.prefix(8))"
        defer { unlink(draft) }
        // Where the newest content is: at `path`, or in the draft when the swap brought it out.
        var newest = path
        // What is at `path` as far as this writer knows. Anything else that comes out of the
        // swap is a save of the other one.
        var placed: Identity?
        for _ in 0..<50 {
            let read = identity(newest)
            var object = try Self.read(newest)
            // What the other writer had saved is in the draft now, and `path` holds a version
            // without it: this has to be written even if `change` has nothing to add.
            let mustWrite = newest == draft
            guard try change(&object) || mustWrite else { return }
            let data = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
            let next = draft + ".new"
            defer { unlink(next) }
            try write(data, to: next, mode: read?.mode ?? 0o600)
            let expected = newest == path ? read : placed
            if let expected {
                // Written meanwhile, and nothing of ours is at stake yet: start over from it.
                if newest == path, identity(path) != expected { continue }
                placed = identity(next)
                guard renamex_np(next, path, UInt32(RENAME_SWAP)) == 0 else {
                    throw HarnessError.failed("cannot write \(path): \(String(cString: strerror(errno)))")
                }
                if identity(next) == expected { return }
                guard rename(next, draft) == 0 else { throw HarnessError.failed("cannot write \(path)") }
                newest = draft
            } else {
                // No file yet. EXCL: when one has appeared, it is not replaced.
                try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
                if renamex_np(next, path, UInt32(RENAME_EXCL)) == 0 { return }
                guard errno == EEXIST else { throw HarnessError.failed("cannot write \(path): \(String(cString: strerror(errno)))") }
                newest = path
            }
        }
        throw HarnessError.busy
    }

    private struct Identity: Equatable {
        let inode: UInt64
        let size: Int64
        /// Seconds and nanoseconds of the last change.
        let time: [Int]
        let mode: mode_t
    }

    private static func identity(_ path: String) -> Identity? {
        var info = stat()
        guard stat(path, &info) == 0 else { return nil }
        return Identity(inode: UInt64(info.st_ino), size: Int64(info.st_size),
                        time: [info.st_mtimespec.tv_sec, info.st_mtimespec.tv_nsec], mode: info.st_mode & 0o7777)
    }

    private static func write(_ data: Data, to path: String, mode: mode_t) throws {
        try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        let fd = open(path, O_CREAT | O_TRUNC | O_WRONLY | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw HarnessError.failed("cannot write \(path): \(String(cString: strerror(errno)))") }
        defer { close(fd) }
        fchmod(fd, mode)
        let done = data.withUnsafeBytes { bytes -> Bool in
            var offset = 0
            while offset < bytes.count {
                let wrote = Darwin.write(fd, bytes.baseAddress! + offset, bytes.count - offset)
                guard wrote > 0 else { return false }
                offset += wrote
            }
            return fsync(fd) == 0
        }
        guard done else { throw HarnessError.failed("cannot write \(path)") }
    }
}
