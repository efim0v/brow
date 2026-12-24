// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Darwin
import Foundation

/// The pipes of `brow mcp`: one thread that sleeps in the kernel until the client writes,
/// goes away, or an open call is due.
public enum McpStdio {
    /// Returns when the client is gone: it closed its end, it no longer reads, or its
    /// process ended while someone else still held the pipe open.
    public static func serve(_ server: McpServer, input: Int32 = STDIN_FILENO, output: Int32 = STDOUT_FILENO,
                             client: pid_t = getppid()) {
        // A write to a pipe nobody reads has to come back as an error, not end the process
        // in the middle of something.
        signal(SIGPIPE, SIG_IGN)
        guard client > 1 else { return }
        let watch = kqueue()
        defer { if watch >= 0 { close(watch) } }
        var event = kevent(ident: UInt(client), filter: Int16(EVFILT_PROC), flags: UInt16(EV_ADD | EV_ONESHOT),
                           fflags: UInt32(NOTE_EXIT), data: 0, udata: nil)
        // ESRCH: gone before we could look.
        if kevent(watch, &event, 1, nil, 0, nil) < 0, errno == ESRCH { return }

        var unread = Data()
        var chunk = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            var files = [pollfd(fd: input, events: Int16(POLLIN), revents: 0), pollfd(fd: watch, events: Int16(POLLIN), revents: 0)]
            // In steps of a minute at most: the kernel's clock stands still while the Mac
            // sleeps, the wall clock a wait is measured by does not.
            let timeout = server.nextTick.map { Int32(min(max($0.timeIntervalSinceNow, 0), 60) * 1000) + 1 } ?? -1
            guard poll(&files, 2, timeout) >= 0 || errno == EINTR else { return }

            let goesOn = autoreleasepool { () -> Bool in
                if files[0].revents != 0 {
                    let count = read(input, &chunk, chunk.count)
                    if count == 0 || (count < 0 && errno != EINTR && errno != EAGAIN) { return false }
                    if count > 0 { unread.append(contentsOf: chunk[..<count]) }
                    while let end = unread.firstIndex(of: 0x0A) {
                        let line = Data(unread[..<end])
                        unread.removeSubrange(...end)
                        guard write(server.receive(line), to: output) else {
                            server.notDelivered()
                            return false
                        }
                    }
                } else if files[1].revents != 0 {
                    return false
                }
                guard let due = server.nextTick, due.timeIntervalSinceNow <= 0 else { return true }
                return write(server.tick(), to: output)
            }
            guard goesOn else { return }
        }
    }

    private static func write(_ lines: [Data], to output: Int32) -> Bool {
        lines.allSatisfy { line in
            (line + [0x0A]).withUnsafeBytes { bytes in
                var done = 0
                while done < bytes.count {
                    let count = Darwin.write(output, bytes.baseAddress! + done, bytes.count - done)
                    if count < 0, errno == EINTR { continue }
                    guard count > 0 else { return false }
                    done += count
                }
                return true
            }
        }
    }
}
