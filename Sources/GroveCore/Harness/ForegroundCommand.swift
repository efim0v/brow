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

    /// Starts `words[0]`, a path or a name in `PATH`, and holds it before its first instruction
    /// until `go`. So whatever has to be written down about it is written before it can do
    /// anything. One process runs one of these at a time.
    public init(_ words: [String]) throws {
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
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_START_SUSPENDED))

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
        let argv = words.map { strdup($0) } + [nil]
        defer { argv.forEach { free($0) } }
        var pid: pid_t = 0
        let code = posix_spawnp(&pid, words[0], nil, &attributes, argv, environ)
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

    public func go() { kill(pid, SIGCONT) }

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
