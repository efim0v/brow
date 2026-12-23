// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Darwin
import Foundation
import XCTest
@testable import GroveCore

/// A program on a terminal of its own, for what only a terminal shows: which process gets a
/// key, who stops with Ctrl-Z, how wide the window is.
final class PtySession: @unchecked Sendable {
    let pid: pid_t
    let tty: String
    private let master: Int32
    private let lock = NSLock()
    private var bytes = Data()
    private(set) var status: Int32?

    init(_ executable: String, _ arguments: [String], environment: [String: String], cwd: String? = nil,
         columns: UInt16 = 100, rows: UInt16 = 30) throws {
        master = posix_openpt(O_RDWR | O_NOCTTY)
        guard master >= 0, grantpt(master) == 0, unlockpt(master) == 0, let name = ptsname(master) else {
            throw GroveError.io("no pseudo-terminal")
        }
        _ = fcntl(master, F_SETFD, FD_CLOEXEC)
        tty = String(cString: name)
        // The size can be set once the terminal's other end is open.
        let slave = open(tty, O_RDWR | O_NOCTTY | O_CLOEXEC)
        defer { close(slave) }
        var size = winsize(ws_row: rows, ws_col: columns, ws_xpixel: 0, ws_ypixel: 0)
        _ = ioctl(master, TIOCSWINSZ, &size)

        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        var mask = sigset_t()
        sigemptyset(&mask)
        var defaults = sigset_t()
        sigfillset(&defaults)
        posix_spawnattr_setsigmask(&attributes, &mask)
        posix_spawnattr_setsigdefault(&attributes, &defaults)
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSID | POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_SETSIGDEF
                                                    | POSIX_SPAWN_CLOEXEC_DEFAULT))
        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        for descriptor in 0..<Int32(3) { posix_spawn_file_actions_addopen(&actions, descriptor, tty, O_RDWR, 0) }
        if let cwd { posix_spawn_file_actions_addchdir(&actions, cwd) }
        // A terminal becomes a session's own when its leader opens it, which `posix_spawn`,
        // opening it for the leader, does not count as. Without that no key makes a signal.
        let leader = ["/bin/sh", "-c", #"exec 3<>"$0"; exec 3>&-; exec "$@""#, tty, executable]
        let argv = (leader + arguments).map { strdup($0) } + [nil]
        let envp = environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { (argv + envp).forEach { free($0) } }
        var pid: pid_t = 0
        let error = posix_spawn(&pid, leader[0], &actions, &attributes, argv, envp)
        guard error == 0 else { throw GroveError.io("\(executable): \(String(cString: strerror(error)))") }
        self.pid = pid
        let master = master
        Thread.detachNewThread { [weak self] in
            var buffer = [UInt8](repeating: 0, count: 4096)
            // Never parked in `read`: closing a descriptor waits for whoever is.
            while true {
                var ready = pollfd(fd: master, events: Int16(POLLIN), revents: 0)
                let got = poll(&ready, 1, 50)
                guard let self else { break }
                guard got > 0 else { continue }
                let count = read(master, &buffer, buffer.count)
                if count <= 0 { break }
                self.lock.withLock { self.bytes.append(contentsOf: buffer[0..<count]) }
            }
            close(master)
        }
    }

    // The reading thread closes the terminal, once this is gone.
    deinit {
        if status == nil { kill(pid, SIGKILL); waitpid(pid, nil, 0) }
    }

    var output: String { lock.withLock { String(decoding: bytes, as: UTF8.self) } }
    func forget() { lock.withLock { bytes.removeAll() } }

    func send(_ text: String) {
        let data = Array(text.utf8)
        _ = write(master, data, data.count)
    }

    func resize(columns: UInt16, rows: UInt16) {
        var size = winsize(ws_row: rows, ws_col: columns, ws_xpixel: 0, ws_ypixel: 0)
        _ = ioctl(master, TIOCSWINSZ, &size)
    }

    /// Waits for the program itself to end, and says how.
    func waitForEnd(_ limit: TimeInterval = 30, file: StaticString = #filePath, line: UInt = #line) -> Int32? {
        eventually(limit, "the program did not end; it wrote: \(output.suffix(600))", file: file, line: line) {
            var status: Int32 = 0
            guard waitpid(pid, &status, WNOHANG) == pid else { return false }
            self.status = status
            return true
        }
        return status
    }

    func wait(for text: String, _ limit: TimeInterval = 30, file: StaticString = #filePath, line: UInt = #line) {
        eventually(limit, "no \(text) in: \(output.suffix(600))", file: file, line: line) { output.contains(text) }
    }
}

/// Polls `condition`; fails with `message` when it does not come true in time.
@discardableResult
func eventually(_ limit: TimeInterval = 30, _ message: @autoclosure () -> String = "it did not happen",
                file: StaticString = #filePath, line: UInt = #line, _ condition: () -> Bool) -> Bool {
    let deadline = Date().addingTimeInterval(limit)
    while !condition() {
        guard Date() < deadline else {
            XCTFail(message(), file: file, line: line)
            return false
        }
        usleep(10_000)
    }
    return true
}

/// The `brow` tool this build made: next to the test bundle.
func browTool(file: StaticString = #filePath, line: UInt = #line) throws -> URL {
    final class Here {}
    let tool = Bundle(for: Here.self).bundleURL.deletingLastPathComponent().appendingPathComponent("brow")
    return try XCTUnwrap(FileManager.default.isExecutableFile(atPath: tool.path) ? tool : nil,
                         "no \(tool.path): build the tests with `swift build --build-tests`", file: file, line: line)
}
