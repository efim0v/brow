// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Darwin
import Foundation

/// A process's `KERN_PROCARGS2` area, parsed: the path it was started with, its
/// arguments, and the variables of its environment the caller asked for by name.
public struct ProcessArguments: Sendable, Equatable {
    public let executablePath: String
    public let argv: [String]
    /// The variables asked for, and no other. The rest of the environment is skipped over,
    /// never kept: it can hold anything, API keys included.
    public let environment: [String: String]
    /// `CLAUDE_CONFIG_DIR`; nil when unset.
    public var claudeConfigDir: String? { environment[Self.configDirName] }

    public static let configDirName = "CLAUDE_CONFIG_DIR"

    public init(executablePath: String, argv: [String], environment: [String: String] = [:]) {
        self.executablePath = executablePath
        self.argv = argv
        self.environment = environment
    }

    public init(executablePath: String, argv: [String], claudeConfigDir: String?) {
        self.init(executablePath: executablePath, argv: argv,
                  environment: claudeConfigDir.map { [Self.configDirName: $0] } ?? [:])
    }

    /// Layout: `argc` (Int32), the path the process was started with, NUL padding,
    /// `argc` NUL-terminated arguments, then the environment as NUL-terminated
    /// `KEY=value` strings up to an empty one.
    ///
    /// NUL runs before the environment are skipped rather than taken as its end. A node
    /// process that sets `process.title` has libuv write the title over the argument
    /// area and zero the rest of it: counting `argc` strings then stops in the middle of
    /// the zeroes, and stopping at the first empty string there would read the process
    /// as "variable unset", that is as `~/.claude`.
    ///
    /// `keeping` sees each variable's NAME and says whether its value is kept; only
    /// `CLAUDE_CONFIG_DIR` is when nothing is said.
    public static func parse(_ bytes: UnsafeRawBufferPointer,
                             keeping: (String) -> Bool = { $0 == configDirName }) -> ProcessArguments? {
        guard bytes.count >= MemoryLayout<Int32>.size else { return nil }
        let argc = Int(bytes.loadUnaligned(as: Int32.self))
        guard argc >= 0 else { return nil }
        var index = MemoryLayout<Int32>.size

        func nextString() -> (start: Int, end: Int)? {
            guard index < bytes.count else { return nil }
            let start = index
            while index < bytes.count, bytes[index] != 0 { index += 1 }
            let end = index
            index += 1                                  // the NUL
            return (start, end)
        }
        func text(_ range: (start: Int, end: Int)) -> String {
            String(decoding: UnsafeRawBufferPointer(rebasing: bytes[range.start..<range.end]), as: UTF8.self)
        }
        func skipNULs() { while index < bytes.count, bytes[index] == 0 { index += 1 } }

        guard let exec = nextString() else { return nil }
        skipNULs()
        var argv: [String] = []
        while argv.count < argc, let arg = nextString() { argv.append(text(arg)) }
        skipNULs()
        var environment: [String: String] = [:]
        while let entry = nextString(), entry.end > entry.start {
            guard let equals = bytes[entry.start..<entry.end].firstIndex(of: UInt8(ascii: "=")) else { continue }
            let name = text((entry.start, equals))
            // The first one wins, as it does for getenv.
            guard environment[name] == nil, keeping(name) else { continue }
            environment[name] = text((equals + 1, entry.end))
        }
        return ProcessArguments(executablePath: text(exec), argv: argv, environment: environment)
    }
}

/// The current user's processes, read with `sysctl` and `libproc`: no subprocess, no
/// extra permission. Only processes of the same user are visible this way, which is
/// exactly the set that can share a Claude Code login with Brow.
public enum ProcessTable {
    /// Every live (not zombie) process of this user, with the kernel's short name for
    /// its executable (`p_comm`: the file name it was started from, at most 16 bytes,
    /// which the process cannot change).
    public static func userProcesses() -> [(pid: pid_t, ppid: pid_t, name: String)] {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_UID, Int32(bitPattern: getuid())]
        for _ in 0..<3 {
            var size = 0
            guard sysctl(&mib, u_int(mib.count), nil, &size, nil, 0) == 0 else { return [] }
            // Room for processes started between the two calls.
            let capacity = size / MemoryLayout<kinfo_proc>.stride + 32
            var table = [kinfo_proc](repeating: kinfo_proc(), count: capacity)
            size = capacity * MemoryLayout<kinfo_proc>.stride
            if sysctl(&mib, u_int(mib.count), &table, &size, nil, 0) == 0 {
                return table.prefix(size / MemoryLayout<kinfo_proc>.stride)
                    .filter { $0.kp_proc.p_pid > 0 && Int32($0.kp_proc.p_stat) != SZOMB }
                    .map { entry in
                        let name = withUnsafeBytes(of: entry.kp_proc.p_comm) {
                            String(decoding: $0.prefix(while: { $0 != 0 }), as: UTF8.self)
                        }
                        return (entry.kp_proc.p_pid, entry.kp_eproc.e_ppid, name)
                    }
            }
            guard errno == ENOMEM else { return [] }
        }
        return []
    }

    /// A process's place among the others, as the kernel has it. Readable for any process,
    /// `login` included, which runs as root between a terminal and its shell.
    public struct Kin: Sendable, Equatable {
        public let pid: pid_t
        public let parent: pid_t
        public let group: pid_t
        /// The kernel's short name, as `userProcesses` has it.
        public let name: String
        /// Stopped by a signal (Ctrl-Z, SIGSTOP), not exiting.
        public let isStopped: Bool
    }

    /// nil when `pid` is gone.
    public static func kin(of pid: pid_t) -> Kin? {
        var info = proc_bsdshortinfo()
        let size = Int32(MemoryLayout<proc_bsdshortinfo>.stride)
        guard proc_pidinfo(pid, PROC_PIDT_SHORTBSDINFO, 0, &info, size) == size else { return nil }
        let name = withUnsafeBytes(of: &info.pbsi_comm) {
            String(decoding: $0.prefix(while: { $0 != 0 }), as: UTF8.self)
        }
        return Kin(pid: pid, parent: pid_t(bitPattern: info.pbsi_ppid), group: pid_t(bitPattern: info.pbsi_pgid),
                   name: name, isStopped: info.pbsi_status == UInt32(SSTOP))
    }

    /// `pid`'s parent, that one's parent and so on, nearest first, `launchd` left out.
    public static func ancestors(of pid: pid_t) -> [Kin] {
        var chain: [Kin] = []
        var next = kin(of: pid)?.parent ?? 0
        while next > 1, chain.count < 32, let kin = kin(of: next) {
            chain.append(kin)
            next = kin.parent
        }
        return chain
    }

    /// The process group in the foreground of `pid`'s terminal; nil for another user's
    /// process, one without a terminal, and one that is gone.
    public static func foregroundGroup(of pid: pid_t) -> pid_t? {
        guard let info = info(of: pid), info.e_tdev != UInt32.max, info.e_tpgid > 0 else { return nil }
        return pid_t(bitPattern: info.e_tpgid)
    }

    /// The kernel's own record of a process of this user; nil for anybody else's, and for one
    /// that is gone.
    static func info(of pid: pid_t) -> proc_bsdinfo? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.stride)
        return proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size ? info : nil
    }

    /// The executable's path as the kernel resolved it.
    public static func executablePath(of pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard length > 0 else { return nil }
        return String(decoding: buffer.prefix(Int(length)).map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    /// The process's arguments and the variables `keeping` names (its `CLAUDE_CONFIG_DIR`
    /// when nothing is said). The kernel hands over the whole environment with them; the
    /// buffer is zeroed before it is let go.
    public static func arguments(of pid: pid_t,
                                 keeping: (String) -> Bool = { $0 == ProcessArguments.configDirName }) -> ProcessArguments? {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, u_int(mib.count), nil, &size, nil, 0) == 0, size > 0 else { return nil }
        size += 4096                                    // the area can grow between the calls
        var buffer = [UInt8](repeating: 0, count: size)
        defer { buffer.withUnsafeMutableBytes { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) } }
        guard sysctl(&mib, u_int(mib.count), &buffer, &size, nil, 0) == 0 else { return nil }
        return buffer.withUnsafeBytes {
            ProcessArguments.parse(UnsafeRawBufferPointer(rebasing: $0.prefix(size)), keeping: keeping)
        }
    }

    /// For a relative `CLAUDE_CONFIG_DIR`, which the CLI resolves against its own cwd.
    public static func workingDirectory(of pid: pid_t) -> String? {
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.stride)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
        let path = withUnsafeBytes(of: &info.pvi_cdir.vip_path) {
            String(decoding: $0.prefix(while: { $0 != 0 }), as: UTF8.self)
        }
        return path.isEmpty ? nil : path
    }
}

/// One process, told from a later one that got the same pid by when it started.
public struct ProcessIdentity: Codable, Sendable, Equatable, Hashable {
    public let pid: pid_t
    /// Seconds since 1970, as the kernel recorded it.
    public let startedAt: Double

    public init(pid: pid_t, startedAt: Double) {
        self.pid = pid
        self.startedAt = startedAt
    }

    /// The process that has `pid` now; nil when none does.
    public init?(pid: pid_t) {
        guard let started = SessionRegistry.startDate(of: pid) else { return nil }
        self.init(pid: pid, startedAt: started.timeIntervalSince1970)
    }

    public var startDate: Date { Date(timeIntervalSince1970: startedAt) }

    public static var current: ProcessIdentity {
        ProcessIdentity(pid: getpid()) ?? ProcessIdentity(pid: getpid(), startedAt: 0)
    }

    /// No process at all: what stands for a session that is not running. It never runs.
    static let nobody = ProcessIdentity(pid: 0, startedAt: 0)

    /// Still there. One that has exited and was not collected by its parent yet is not.
    public var isRunning: Bool {
        guard let now = SessionRegistry.startDate(of: pid) else { return false }
        return abs(now.timeIntervalSince1970 - startedAt) < 0.001
    }
}
