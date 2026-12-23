// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Foundation
import os

public struct ProcessResult: Sendable {
    public let exitCode: Int32
    public let stdout: String
    public let stderr: String

    public init(exitCode: Int32, stdout: String, stderr: String) {
        self.exitCode = exitCode
        self.stdout = stdout
        self.stderr = stderr
    }
}

/// A command's exit code and output as the bytes it wrote: a list of paths need not be
/// UTF-8, and a file's content is not text at all.
public struct ProcessOutput: Sendable {
    public let exitCode: Int32
    public let stdout: Data
    public let stderr: String

    public init(exitCode: Int32, stdout: Data, stderr: String) {
        self.exitCode = exitCode
        self.stdout = stdout
        self.stderr = stderr
    }
}

public protocol CommandRunning: Sendable {
    func run(
        _ executable: String, _ args: [String],
        cwd: String?, env: [String: String]?, timeout: TimeInterval
    ) async throws -> ProcessResult

    /// `run`, giving the command `killGrace` between SIGTERM and SIGKILL once `timeout`
    /// has passed: for a command that still has work to do on its way out.
    func run(
        _ executable: String, _ args: [String],
        cwd: String?, env: [String: String]?, timeout: TimeInterval, killGrace: TimeInterval
    ) async throws -> ProcessResult

    /// `run` for a command that reads `stdin` or answers in bytes.
    func runData(
        _ executable: String, _ args: [String], stdin: Data?,
        cwd: String?, env: [String: String]?, timeout: TimeInterval
    ) async throws -> ProcessOutput
}

public extension CommandRunning {
    /// A runner that sends no signals of its own, as every test double, has no grace to give.
    func run(
        _ executable: String, _ args: [String],
        cwd: String?, env: [String: String]?, timeout: TimeInterval, killGrace: TimeInterval
    ) async throws -> ProcessResult {
        try await run(executable, args, cwd: cwd, env: env, timeout: timeout)
    }

    /// For a runner that only answers in text. It cannot pass input on, and says so rather
    /// than run the command without it.
    func runData(
        _ executable: String, _ args: [String], stdin: Data?,
        cwd: String?, env: [String: String]?, timeout: TimeInterval
    ) async throws -> ProcessOutput {
        guard stdin == nil else { throw GroveError.io("'\(executable)' was given input that its runner cannot pass on") }
        let result = try await run(executable, args, cwd: cwd, env: env, timeout: timeout)
        return ProcessOutput(exitCode: result.exitCode, stdout: Data(result.stdout.utf8), stderr: result.stderr)
    }

    /// Like run, but throws GroveError.processFailed when the exit code is non-zero.
    @discardableResult
    func runOK(
        _ executable: String, _ args: [String],
        cwd: String? = nil, env: [String: String]? = nil, timeout: TimeInterval = 10
    ) async throws -> ProcessResult {
        let result = try await run(executable, args, cwd: cwd, env: env, timeout: timeout)
        guard result.exitCode == 0 else {
            throw GroveError.processFailed(
                command: ([executable] + args).joined(separator: " "),
                exitCode: result.exitCode,
                stderr: result.stderr
            )
        }
        return result
    }
}

/// Thread-safe one-way boolean set by the timeout watchdog.
private final class TimeoutFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    func set() { lock.lock(); value = true; lock.unlock() }
    func isSet() -> Bool { lock.lock(); defer { lock.unlock() }; return value }
}

/// Thread-safe one-way boolean that tells the pipe readers to stop and return
/// what they have. Same pattern as `TimeoutFlag`, set from a different place.
/// Internal, not private, so `drainPipe` can be exercised directly.
final class AbandonFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    func set() { lock.lock(); value = true; lock.unlock() }
    func isSet() -> Bool { lock.lock(); defer { lock.unlock() }; return value }
}

/// Every failure below truncates the output silently — the caller still sees a
/// clean exit code — so each one says so here.
private let processRunnerLog = Logger(subsystem: "dev.artemefimov.brow", category: "ProcessRunner")

/// Reads one pipe's read end to EOF — or until `abandon` is set — and returns
/// what it collected.
///
/// `poll(2)` with a 100 ms timeout is what makes the read abandonable: the loop
/// is never parked in the kernel for longer than that, so the flag is honoured
/// within 100 ms no matter how long a writer keeps the pipe open. The handle is
/// closed here, on the same thread that reads it, so no one can pull the file
/// descriptor out from under an in-flight `read(2)` (a closed fd number is
/// reused immediately, and reading the wrong file is worse than reading late).
///
/// Every exit that is not EOF returns a SHORT read that the caller cannot tell
/// apart from complete output, so all of them are logged with the byte count
/// kept: without that, truncation is invisible.
func drainPipe(
    _ handle: FileHandle, stream: String, command: String, abandon: AbandonFlag
) -> Data {
    let fd = handle.fileDescriptor
    var collected = Data()
    var buffer = [UInt8](repeating: 0, count: 64 * 1024)

    loop: while true {
        if abandon.isSet() {
            processRunnerLog.error(
                """
                \(stream, privacy: .public) drain abandoned after \
                \(ProcessRunner.drainGrace, format: .fixed(precision: 0), privacy: .public)s \
                grace — a writer still holds the pipe; '\(command, privacy: .public)' \
                output truncated at \(collected.count, privacy: .public) bytes
                """
            )
            break loop
        }

        var descriptor = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        let ready = poll(&descriptor, 1, 100)
        if ready < 0 {
            let code = errno
            if code == EINTR { continue }
            processRunnerLog.error(
                """
                poll failed on the \(stream, privacy: .public) pipe of \
                '\(command, privacy: .public)': errno \(code, privacy: .public) \
                (\(String(cString: strerror(code)), privacy: .public)); output truncated at \
                \(collected.count, privacy: .public) bytes
                """
            )
            break loop                             // poll is broken; stop reading.
        }
        if ready == 0 { continue }                 // Idle: re-check the abandon flag.

        let count = buffer.withUnsafeMutableBytes { raw in
            read(fd, raw.baseAddress, raw.count)
        }
        switch count {
        case 1...:
            collected.append(contentsOf: buffer[0..<count])
        case 0:
            break loop                             // EOF: the last writer closed.
        default:
            let code = errno
            if code == EINTR || code == EAGAIN { continue }
            processRunnerLog.error(
                """
                read failed on the \(stream, privacy: .public) pipe of \
                '\(command, privacy: .public)': errno \(code, privacy: .public) \
                (\(String(cString: strerror(code)), privacy: .public)); output truncated at \
                \(collected.count, privacy: .public) bytes
                """
            )
            break loop                             // Read error; keep what we have.
        }
    }

    // One last NON-BLOCKING sweep before the descriptor goes. Every exit above can
    // leave bytes already sitting in the kernel pipe buffer, and the abandon check at
    // the top of the loop runs BEFORE the first poll: a reader that has not run at all by
    // the time the 2 s grace expires (a machine under heavy load) otherwise returns an EMPTY Data for a child whose output has been
    // waiting in the pipe since long before it exited, and the caller sees exit 0 with
    // no stdout: indistinguishable from a command that printed nothing. The old
    // `readDataToEndOfFile` was late in that situation; it was never empty.
    // Bounded, so a writer that keeps producing cannot turn the sweep into the loop we
    // just left: `poll` with a 0 ms timeout never waits, and 64 buffers is 4 MB.
    var recovered = 0
    sweep: for _ in 0..<64 {
        var descriptor = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        guard poll(&descriptor, 1, 0) > 0 else { break sweep }
        let count = buffer.withUnsafeMutableBytes { raw in
            read(fd, raw.baseAddress, raw.count)
        }
        if count > 0 {
            collected.append(contentsOf: buffer[0..<count])
            recovered += count
            continue sweep
        }
        if count < 0 && errno == EINTR { continue sweep }
        break sweep                                // EOF, EAGAIN, or a read error.
    }
    if recovered > 0 {
        processRunnerLog.error(
            """
            recovered \(recovered, privacy: .public) buffered bytes from the \
            \(stream, privacy: .public) pipe of '\(command, privacy: .public)' \
            after the drain stopped
            """
        )
    }

    do {
        try handle.close()
    } catch {
        // Not a truncation — the bytes are already collected — but a leaked file
        // descriptor, which is fatal in aggregate for a process that runs forever.
        processRunnerLog.error(
            """
            closing the \(stream, privacy: .public) read end of \
            '\(command, privacy: .public)' failed: \
            \(error.localizedDescription, privacy: .public)
            """
        )
    }
    return collected
}

/// `drainPipe` on a thread made for it. The read blocks for the child's whole life, and
/// Swift's cooperative pool has one thread per core: a few children at once would leave
/// nothing for everything else that is `async`, the readers of other children included.
private func drainOnItsOwnThread(
    _ handle: FileHandle, stream: String, command: String, abandon: AbandonFlag
) async -> Data {
    await withCheckedContinuation { continuation in
        let thread = Thread {
            continuation.resume(returning: drainPipe(handle, stream: stream, command: command, abandon: abandon))
        }
        thread.name = "Brow pipe reader"
        thread.start()
    }
}

public struct ProcessRunner: CommandRunning, Sendable {
    /// How long the drain of stdout/stderr may outlive the child. A grandchild
    /// that inherited fd 1/2 can hold the pipes open long after the child exits;
    /// past this grace the readers are abandoned and `run` returns what it has.
    public static let drainGrace: TimeInterval = 2
    /// How long a child gets between SIGTERM and SIGKILL once the timeout fires, unless
    /// the caller asks for longer (`run(…, killGrace:)`). Named because it is part of
    /// every caller's real worst case, not just the timeout.
    public static let killGrace: TimeInterval = 0.5

    public init() {}

    /// Runs `executable` and returns its exit code and output, with the default `killGrace`.
    public func run(
        _ executable: String, _ args: [String],
        cwd: String? = nil, env: [String: String]? = nil, timeout: TimeInterval = 10
    ) async throws -> ProcessResult {
        try await run(executable, args, cwd: cwd, env: env, timeout: timeout, killGrace: Self.killGrace)
    }

    /// Runs `executable` and returns its exit code and output.
    ///
    /// Throws `CancellationError` when the calling task is cancelled, once the child has
    /// been ended as at a timeout: a cancelled call leaves nothing running behind it and
    /// never passes for an answer.
    ///
    /// `run` returns within `timeout + killGrace + drainGrace` plus scheduling slack in
    /// every case. The pipes are read by an abandonable `poll`/`read` loop rather than
    /// `readDataToEndOfFile`, which is unusable here on two counts: it waits for
    /// the *last* writer to close — any backgrounded grandchild of the child holds
    /// it open — and it cannot be interrupted, because closing the handle under a
    /// blocked `readDataToEndOfFile` raises an Objective-C exception rather than
    /// returning.
    public func run(
        _ executable: String, _ args: [String],
        cwd: String? = nil, env: [String: String]? = nil, timeout: TimeInterval,
        killGrace: TimeInterval
    ) async throws -> ProcessResult {
        let output = try await runData(executable, args, stdin: nil, cwd: cwd, env: env, timeout: timeout, killGrace: killGrace)
        // Lossy on purpose: an abandoned drain stops at an arbitrary byte offset and
        // can cut a multi-byte UTF-8 sequence in half, and `String(data:encoding:)`
        // answers nil for the whole stream when it does — a truncated tail must cost
        // one replacement character, never every byte the child wrote.
        return ProcessResult(exitCode: output.exitCode, stdout: String(decoding: output.stdout, as: UTF8.self),
                             stderr: output.stderr)
    }

    public func runData(
        _ executable: String, _ args: [String], stdin: Data?,
        cwd: String?, env: [String: String]?, timeout: TimeInterval
    ) async throws -> ProcessOutput {
        try await runData(executable, args, stdin: stdin, cwd: cwd, env: env, timeout: timeout, killGrace: Self.killGrace)
    }

    /// Every `run` above. `stdin` is written on a thread of its own while the output is
    /// read: a child may answer before it has read everything.
    private func runData(
        _ executable: String, _ args: [String], stdin: Data?,
        cwd: String?, env: [String: String]?, timeout: TimeInterval, killGrace: TimeInterval
    ) async throws -> ProcessOutput {
        let commandDescription = ([executable] + args).joined(separator: " ")

        let process = Process()
        if executable.contains("/") {
            process.executableURL = URL(fileURLWithPath: expandTilde(executable))
            process.arguments = args
        } else {
            // Bare name: resolve through PATH via /usr/bin/env.
            process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            process.arguments = [executable] + args
        }
        if let cwd {
            process.currentDirectoryURL = URL(fileURLWithPath: expandTilde(cwd), isDirectory: true)
        }
        var environment = ProcessInfo.processInfo.environment
        environment["LC_ALL"] = "C"
        environment["GIT_TERMINAL_PROMPT"] = "0"
        if let env {
            environment.merge(env) { _, override in override }
        }
        process.environment = environment

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe
        let stdinPipe = stdin.map { _ in Pipe() }
        process.standardInput = stdinPipe ?? FileHandle.nullDevice

        // Termination is observed via terminationHandler wrapped in an AsyncStream.
        // The handler is installed BEFORE run(), and AsyncStream buffers the yield,
        // so an exit can never be missed even if it happens before we iterate.
        let exitStream = AsyncStream<Int32> { continuation in
            process.terminationHandler = { finished in
                continuation.yield(finished.terminationStatus)
                continuation.finish()
            }
        }

        // Asked for nothing any more: nothing to start.
        try Task.checkCancellation()
        do {
            try process.run()
        } catch {
            throw GroveError.io("failed to launch '\(commandDescription)': \(error.localizedDescription)")
        }

        if let stdin, let writer = stdinPipe?.fileHandleForWriting {
            // A child that ends without reading it all must cost an error here, not SIGPIPE.
            _ = fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1)
            Thread.detachNewThread {
                try? writer.write(contentsOf: stdin)
                try? writer.close()
            }
        }

        // Drain both pipes concurrently with the running child. Reading only after
        // exit would deadlock once a pipe's 64KB kernel buffer fills up.
        let stdoutHandle = stdoutPipe.fileHandleForReading
        let stderrHandle = stderrPipe.fileHandleForReading
        let abandon = AbandonFlag()
        let stdoutTask = Task.detached {
            await drainOnItsOwnThread(stdoutHandle, stream: "stdout", command: commandDescription, abandon: abandon)
        }
        let stderrTask = Task.detached {
            await drainOnItsOwnThread(stderrHandle, stream: "stderr", command: commandDescription, abandon: abandon)
        }

        // SIGTERM, then SIGKILL `killGrace` later for a child that is still there.
        let stop: @Sendable () -> Void = {
            guard process.isRunning else { return }
            process.terminate()
            Task.detached {
                try? await Task.sleep(nanoseconds: UInt64(max(0, killGrace) * 1_000_000_000))
                if process.isRunning {
                    kill(process.processIdentifier, SIGKILL)
                }
            }
        }

        let flag = TimeoutFlag()
        let watchdog = Task.detached {
            try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
            guard !Task.isCancelled, process.isRunning else { return }
            flag.set()
            stop()
        }

        // Read in a detached task, which the caller's cancellation does not reach: an
        // `AsyncStream` ends the moment the task iterating it is cancelled, and the child
        // would be left running behind a made-up exit code. A cancelled caller has the
        // child ended instead, and waits for it to go.
        let exit = Task.detached { () -> Int32 in
            var exitCode: Int32 = -1
            for await code in exitStream { exitCode = code }
            return exitCode
        }
        let exitCode = await withTaskCancellationHandler { await exit.value } onCancel: { stop() }
        watchdog.cancel()

        // The child is gone, but the write ends may not be: a grandchild that
        // inherited fd 1/2 outlives it. Give the readers `drainGrace` to reach EOF
        // on their own, then abandon them — they notice within one poll interval,
        // close their handles and return what they collected.
        let graceTimer = Task.detached {
            try? await Task.sleep(nanoseconds: UInt64(Self.drainGrace * 1_000_000_000))
            guard !Task.isCancelled else { return }
            abandon.set()
        }
        let stdoutData = await stdoutTask.value
        let stderrData = await stderrTask.value
        graceTimer.cancel()

        // What a killed child wrote is no answer, whatever its exit code says.
        try Task.checkCancellation()
        if flag.isSet() {
            throw GroveError.timeout(command: commandDescription)
        }

        return ProcessOutput(exitCode: exitCode, stdout: stdoutData, stderr: String(decoding: stderrData, as: UTF8.self))
    }
}
