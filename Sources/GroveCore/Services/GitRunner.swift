// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Foundation

/// At most so many children at a time, whoever starts them. Those that wait go by the
/// priority their task was made with, then in the order they came: a project the user
/// looks at is read before the numbers of one they do not.
public final class ProcessLimiter: @unchecked Sendable {
    /// Every git child of this process. Git waits on the disk far more than on a core, so
    /// more of them at once ends no sooner and leaves nothing for the rest of the Mac.
    public static let git = ProcessLimiter(limit: 8)

    private struct Waiter {
        let id: Int
        let priority: UInt8
        /// Answers whether the slot is this waiter's: false when its task was cancelled.
        let resume: CheckedContinuation<Bool, Never>
    }

    private let lock = NSLock()
    private var free: Int
    private var waiters: [Waiter] = []
    private var lastID = 0

    public init(limit: Int) { free = max(1, limit) }

    /// How many wait for a slot now.
    var waiting: Int { lock.withLock { waiters.count } }

    /// Runs `work` once a slot is free. Throws `CancellationError`, having taken none, when
    /// the task is cancelled while it waits.
    public func withSlot<T: Sendable>(_ work: () async throws -> T) async throws -> T {
        guard await acquire() else { throw CancellationError() }
        defer { release() }
        return try await work()
    }

    private func acquire() async -> Bool {
        let id = lock.withLock { () -> Int in lastID += 1; return lastID }
        let priority = Task.basePriority?.rawValue ?? TaskPriority.medium.rawValue
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let answer = lock.withLock { () -> Bool? in
                    // Checked under the lock `onCancel` takes: a cancel is seen here, or it
                    // finds the waiter in the list.
                    if Task.isCancelled { return false }
                    if free > 0 { free -= 1; return true }
                    waiters.append(Waiter(id: id, priority: priority, resume: continuation))
                    return nil
                }
                if let answer { continuation.resume(returning: answer) }
            }
        } onCancel: {
            let waiter = lock.withLock { () -> Waiter? in
                guard let index = waiters.firstIndex(where: { $0.id == id }) else { return nil }
                return waiters.remove(at: index)
            }
            waiter?.resume.resume(returning: false)
        }
    }

    private func release() {
        let next = lock.withLock { () -> Waiter? in
            // The first of the highest priority: `max` alone would answer the last of them.
            guard let top = waiters.map(\.priority).max(),
                  let index = waiters.firstIndex(where: { $0.priority == top }) else {
                free += 1
                return nil
            }
            return waiters.remove(at: index)
        }
        next?.resume.resume(returning: true)
    }
}

/// Runs git the way every caller in Brow wants it run: the real binary, no more than
/// `ProcessLimiter.git` allows at a time, and no lock taken for a read. Any other command
/// goes to `base` untouched.
public struct GitRunner: CommandRunning {
    private let base: any CommandRunning
    private let limiter: ProcessLimiter

    public init(base: any CommandRunning = ProcessRunner(), limiter: ProcessLimiter = .git) {
        self.base = base
        self.limiter = limiter
    }

    public func run(
        _ executable: String, _ args: [String],
        cwd: String?, env: [String: String]?, timeout: TimeInterval
    ) async throws -> ProcessResult {
        guard executable == "git" else {
            return try await base.run(executable, args, cwd: cwd, env: env, timeout: timeout)
        }
        return try await asGit(env) { git, environment in
            try await base.run(git, args, cwd: cwd, env: environment, timeout: timeout)
        }
    }

    public func runData(
        _ executable: String, _ args: [String], stdin: Data?,
        cwd: String?, env: [String: String]?, timeout: TimeInterval
    ) async throws -> ProcessOutput {
        guard executable == "git" else {
            return try await base.runData(executable, args, stdin: stdin, cwd: cwd, env: env, timeout: timeout)
        }
        return try await asGit(env) { git, environment in
            try await base.runData(git, args, stdin: stdin, cwd: cwd, env: environment, timeout: timeout)
        }
    }

    private func asGit<T: Sendable>(_ env: [String: String]?,
                                    _ command: (String, [String: String]) async throws -> T) async throws -> T {
        // `git status` writes the index back when it can, and a lock it holds for that makes
        // the user's own git fail. A caller that is there to write says so in `env`.
        let environment = ["GIT_OPTIONAL_LOCKS": "0"].merging(env ?? [:]) { $1 }
        let git = await GitBinary.shared.path()
        return try await limiter.withSlot { try await command(git, environment) }
    }
}

/// Where git is. `/usr/bin/git` is not git: it asks `xcrun` which developer tools are
/// selected and starts theirs, which costs more than most of what Brow asks git. The
/// answer is looked up once, and again only when that file is gone (Xcode moved).
actor GitBinary {
    static let shared = GitBinary()

    private var lookup: Task<String, Never>?

    /// The git the user's PATH names, past Apple's stand-in; the bare name, looked up in
    /// PATH at each call, when nothing better is known.
    func path() async -> String {
        if let known = await lookup?.value, known == "git" || FileManager.default.isExecutableFile(atPath: known) {
            return known
        }
        let task = Task.detached { await Self.resolve() }
        lookup = task
        return await task.value
    }

    static func resolve(searchPath: String = ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin",
                        runner: any CommandRunning = ProcessRunner()) async -> String {
        let found = searchPath.split(separator: ":").map { $0 + "/git" }
            .first { FileManager.default.isExecutableFile(atPath: $0) }
        guard let found else { return "git" }
        guard found == "/usr/bin/git" else { return found }
        let answer = try? await runner.runOK("/usr/bin/xcrun", ["-f", "git"])
        let real = answer?.stdout.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return real.hasPrefix("/") && FileManager.default.isExecutableFile(atPath: real) ? real : "git"
    }
}
