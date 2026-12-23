// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Darwin
import Foundation

/// A command run in the place of this process: the same terminal, input, output and process
/// group. Nothing it reads or prints passes through here. Signals sent to this process go on
/// to it, a stop stops both, and this process ends the way the command did.
public final class ForegroundCommand {
    public let pid: pid_t

    /// The child, for the signal handler, which can reach nothing else.
    nonisolated(unsafe) private static var child: pid_t = 0
    /// The terminal, for the handler too; -1 without one.
    nonisolated(unsafe) private static var terminal: Int32 = -1
    /// Meant for the command when they are sent to this process.
    private static let passedOn = [SIGHUP, SIGINT, SIGQUIT, SIGTERM, SIGUSR1, SIGUSR2]
    private static let stops = [SIGTSTP, SIGTTIN, SIGTTOU]

    public struct NotStarted: Error { public let code: Int32 }

    /// Its other end is the child's: it becomes the command when a byte comes through, and ends
    /// when this process has gone without one.
    private let gate: Int32
    /// Where the child says why it could not become the command; closed when it has.
    private let failure: Int32

    /// Starts the process that will be `words[0]`, a path or a name in `PATH`, and holds it until
    /// `go`. So whatever has to be written down about it is written before it can do anything.
    /// One process runs one of these at a time.
    ///
    /// The process is this program first (`become`), and not the command itself, suspended: that
    /// would stay behind for ever when this process is killed before `go`.
    public init(_ words: [String]) throws {
        guard let program = ProcessTable.executablePath(of: getpid()) else { throw NotStarted(code: ENOENT) }
        var (go, no): ([Int32], [Int32]) = ([-1, -1], [-1, -1])
        guard pipe(&go) == 0, pipe(&no) == 0 else { throw NotStarted(code: errno) }
        for end in go + no { _ = fcntl(end, F_SETFD, FD_CLOEXEC) }
        // The child may have been killed: that is told by `wait`, not by a signal here.
        _ = fcntl(go[1], F_SETNOSIGPIPE, 1)
        (gate, failure) = (go[1], no[0])
        defer { close(go[0]); close(no[1]) }

        var signals = sigset_t(), before = sigset_t()
        sigemptyset(&signals)
        for number in Self.passedOn { sigaddset(&signals, number) }
        // One that comes in between waits until there is a child to hand it to.
        sigprocmask(SIG_BLOCK, &signals, &before)
        defer { sigprocmask(SIG_SETMASK, &before, nil) }

        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        var defaults = sigset_t()
        sigemptyset(&defaults)
        for number in Self.passedOn + Self.stops where Self.isDefault(number) { sigaddset(&defaults, number) }
        posix_spawnattr_setsigdefault(&attributes, &defaults)
        posix_spawnattr_setsigmask(&attributes, &before)
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK))
        var files: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&files)
        defer { posix_spawn_file_actions_destroy(&files) }
        for end in [go[0], no[1]] { posix_spawn_file_actions_addinherit_np(&files, end) }

        Self.terminal = open("/dev/tty", O_RDONLY | O_NOCTTY | O_CLOEXEC)
        for number in Self.passedOn where Self.isDefault(number) {
            signal(number) { number in
                // Ctrl-C and Ctrl-\ reach the whole group in front, the child included, and a
                // second one means something else to many a tool. The kernel does not say where
                // a signal came from, so in front of a terminal it is taken for a typed one.
                if number == SIGINT || number == SIGQUIT, ForegroundCommand.terminal >= 0,
                   tcgetpgrp(ForegroundCommand.terminal) == getpgrp() { return }
                if ForegroundCommand.child > 0 { kill(ForegroundCommand.child, number) }
            }
        }
        let argv = ([program] + Self.become + ["\(go[0])", "\(no[1])"] + words).map { strdup($0) } + [nil]
        defer { argv.forEach { free($0) } }
        var pid: pid_t = 0
        let code = posix_spawn(&pid, program, &files, &attributes, argv, environ)
        guard code == 0 else { throw NotStarted(code: code) }
        self.pid = pid
        Self.child = pid
        // The shell watches this process: it stops when the child has stopped, and not before.
        for number in Self.stops where Self.isDefault(number) { signal(number, SIG_IGN) }
    }

    /// Ignored by whoever started this process (`nohup`): then by the command as well.
    private static func isDefault(_ number: Int32) -> Bool {
        var action = sigaction()
        sigaction(number, nil, &action)
        return unsafeBitCast(action.__sigaction_u.__sa_handler, to: Int.self) != unsafeBitCast(SIG_IGN, to: Int.self)
    }

    /// How `brow` is called to be the child, before its two pipe ends and the command.
    public static let become = ["bus", "become"]

    /// The child: waits for `go`, and is the command from then on, the same process.
    public static func become(_ arguments: [String]) -> Never {
        guard arguments.count > 2, let gate = Int32(arguments[0]), let failure = Int32(arguments[1]) else { exit(2) }
        var byte: UInt8 = 0, got = read(gate, &byte, 1)
        while got < 0 && errno == EINTR { got = read(gate, &byte, 1) }
        guard got == 1 else { exit(BusCommand.notRun) }
        close(gate)
        _ = fcntl(failure, F_SETFD, FD_CLOEXEC)
        execvp(arguments[2], arguments.dropFirst(2).map { strdup($0) } + [nil])
        var code = errno
        _ = write(failure, &code, MemoryLayout<Int32>.size)
        exit(127)
    }

    /// Lets it run.
    public func go() throws {
        var byte: UInt8 = 1, code: Int32 = 0
        _ = write(gate, &byte, 1)
        close(gate)
        defer { close(failure) }
        var got = read(failure, &code, MemoryLayout<Int32>.size)
        while got < 0 && errno == EINTR { got = read(failure, &code, MemoryLayout<Int32>.size) }
        guard got > 0 else { return }
        _ = wait()
        throw NotStarted(code: code)
    }

    /// Never lets it run, for one that is still held.
    public func discard() {
        kill(pid, SIGKILL)
        _ = wait()
    }

    /// The command's end, as `waitpid` tells it.
    public func wait() -> Int32 {
        defer { Self.child = 0 }
        while true {
            var status: Int32 = 0
            if waitpid(pid, &status, WUNTRACED) < 0 {
                if errno == EINTR { continue }
                return 0
            }
            guard status & 0x7F == 0x7F else { return status }      // WIFSTOPPED
            let number = (status >> 8) & 0xFF
            let before = signal(number, SIG_DFL)
            kill(getpid(), number)
            // Here again after `fg`, which wakes the whole group.
            signal(number, before)
            kill(pid, SIGCONT)
        }
    }

    /// Ends this process the way the command ended, so that whoever started it sees no difference.
    public static func end(like status: Int32) -> Never {
        let number = status & 0x7F
        guard number != 0 else { exit((status >> 8) & 0xFF) }
        // The others would write a crash report about this process.
        if [SIGHUP, SIGINT, SIGTERM, SIGKILL, SIGPIPE].contains(number) {
            signal(number, SIG_DFL)
            kill(getpid(), number)
            usleep(100_000)
        }
        exit(128 + number)
    }
}
