// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import XCTest
import GroveCore

final class ProcessRunnerTests: XCTestCase {
    private let runner = ProcessRunner()

    func testEchoResolvedViaEnv() async throws {
        let result = try await runner.run("echo", ["hello"])
        XCTAssertEqual(result.exitCode, 0)
        XCTAssertEqual(result.stdout, "hello\n")
        XCTAssertEqual(result.stderr, "")
    }

    func testNonzeroExitCaptured() async throws {
        let result = try await runner.run("zsh", ["-c", "exit 7"])
        XCTAssertEqual(result.exitCode, 7)
    }

    func testStderrCaptured() async throws {
        let result = try await runner.run("zsh", ["-c", "echo oops 1>&2"])
        XCTAssertEqual(result.exitCode, 0)
        XCTAssertEqual(result.stderr, "oops\n")
        XCTAssertEqual(result.stdout, "")
    }

    func testCwdHonored() async throws {
        let dir = try Fixture.tempDir("runner-cwd")
        let result = try await runner.run("pwd", [], cwd: dir.path)
        let printed = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        // /var and /tmp are symlinks on macOS; compare physical paths.
        XCTAssertEqual(
            URL(fileURLWithPath: printed).resolvingSymlinksInPath().path,
            dir.resolvingSymlinksInPath().path
        )
    }

    func testEnvMergedOverParentEnvironment() async throws {
        let result = try await runner.run(
            "zsh", ["-c", "printf '%s' \"$GROVE_TEST_VAR\""],
            env: ["GROVE_TEST_VAR": "42"]
        )
        XCTAssertEqual(result.stdout, "42")
    }

    func testTimeoutThrowsGroveErrorTimeout() async throws {
        let start = Date()
        do {
            _ = try await runner.run("zsh", ["-c", "sleep 40"], timeout: 0.5)
            XCTFail("expected GroveError.timeout")
        } catch let error as GroveError {
            guard case .timeout(let command) = error else {
                return XCTFail("expected .timeout, got \(error)")
            }
            XCTAssertTrue(command.contains("sleep 40"))
        }
        XCTAssertLessThan(
            Date().timeIntervalSince(start), 20,
            "watchdog must fire well before sleep 40 finishes"
        )
    }

    /// `sleep 40 &` is a grandchild: it inherits the shell's fd 1 and fd 2, which are
    /// the pipes' write ends, and keeps them open for all of its time even
    /// though the child shell exits immediately. `readDataToEndOfFile` returns only
    /// when the LAST writer closes, so the old drain held the caller for as long.
    /// The drain must be bounded: return what the child wrote, and stop reading.
    func testReturnsPromptlyWhenAGrandchildKeepsStdoutOpen() async throws {
        let start = Date()
        let result = try await runner.run(
            "/bin/sh", ["-c", "(sleep 40 &) ; echo out; echo err 1>&2; exit 0"],
            timeout: 60
        )
        let elapsed = Date().timeIntervalSince(start)
        XCTAssertLessThan(
            elapsed, 20,
            "a grandchild holding the write end must not hold the caller (took \(elapsed) s)"
        )
        XCTAssertEqual(result.exitCode, 0)
        XCTAssertTrue(result.stdout.contains("out"), "stdout was \(result.stdout.debugDescription)")
        XCTAssertTrue(result.stderr.contains("err"), "stderr was \(result.stderr.debugDescription)")
    }

    /// Claude Code has work to do on SIGTERM: it waits up to two seconds for a token
    /// refresh in flight to land and be saved. The default half second before SIGKILL
    /// cut that short; a caller's longer grace has to be honoured. The stand-in needs a
    /// second after SIGTERM and leaves a mark only if it gets it. On a busy Mac it needs another
    /// to say so before the signal comes.
    func testAKillGraceLetsTheChildFinishWhatItDoesOnSIGTERM() async throws {
        let dir = try Fixture.tempDir("runner-grace")
        let script = #"trap 'sleep 1; : > "$0"; exit 0' TERM; while :; do sleep 0.1; done"#
        func stoppedAtTimeout(grace: TimeInterval?, mark: String) async throws -> Bool {
            let start = Date()
            do {
                if let grace {
                    _ = try await runner.run("/bin/sh", ["-c", script, mark], timeout: 2, killGrace: grace)
                } else {
                    _ = try await runner.run("/bin/sh", ["-c", script, mark], timeout: 2)
                }
                XCTFail("expected GroveError.timeout")
            } catch let error as GroveError {
                guard case .timeout = error else { XCTFail("expected .timeout, got \(error)"); return false }
            }
            XCTAssertLessThan(Date().timeIntervalSince(start), 20, "the grace bounds the call too")
            try await Task.sleep(nanoseconds: 300_000_000)     // a survivor would have left its mark by now
            return FileManager.default.fileExists(atPath: mark)
        }
        let graced = try await stoppedAtTimeout(grace: 5, mark: dir.appendingPathComponent("graced").path)
        XCTAssertTrue(graced, "SIGTERM, then the child's own exit work, and no SIGKILL in the middle of it")
        let killed = try await stoppedAtTimeout(grace: nil, mark: dir.appendingPathComponent("default").path)
        XCTAssertFalse(killed, "the default grace is still half a second for everything else")
    }

    /// Same grandchild, but the child itself outlives the timeout: the watchdog
    /// still wins, and the bounded drain that follows it does not swallow the throw
    /// or stretch the call out to the grandchild's lifetime.
    func testTimeoutStillThrowsAndDoesNotHangOnDrain() async throws {
        let start = Date()
        do {
            _ = try await runner.run("/bin/sh", ["-c", "(sleep 40 &); sleep 40"], timeout: 1)
            XCTFail("expected GroveError.timeout")
        } catch let error as GroveError {
            guard case .timeout(let command) = error else {
                return XCTFail("expected .timeout, got \(error)")
            }
            XCTAssertTrue(command.contains("sleep 40"))
        }
        let elapsed = Date().timeIntervalSince(start)
        XCTAssertLessThan(
            elapsed, 20,
            "the drain after a timeout must stay bounded (took \(elapsed) s)"
        )
    }

    /// A cancelled call ends its child and says it was cancelled. It used to return at once
    /// with exit code -1 and leave the child running, and a scan built from such answers
    /// passed for a project with nothing in it.
    func testCancellingACallEndsTheChildAndThrows() async throws {
        let mark = try Fixture.tempDir("runner-cancel").appendingPathComponent("pid")
        let runner = self.runner
        let call = Task {
            try await runner.run("/bin/sh", ["-c", #"echo $$ > "$0.tmp"; mv "$0.tmp" "$0"; exec sleep 30"#, mark.path],
                                 timeout: 60)
        }
        let deadline = Date().addingTimeInterval(30)
        while !FileManager.default.fileExists(atPath: mark.path), Date() < deadline {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        let written = try String(contentsOf: mark, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        let pid = try XCTUnwrap(Int32(written))
        XCTAssertEqual(kill(pid, 0), 0, "fixture check: the child runs")

        let start = Date()
        call.cancel()
        switch await call.result {
        case .success(let result): XCTFail("a cancelled call answered \(result)")
        case .failure(let error): XCTAssertTrue(error is CancellationError, "got \(error)")
        }
        XCTAssertLessThan(Date().timeIntervalSince(start), 20)
        XCTAssertEqual(kill(pid, 0), -1, "the child is gone by the time the call returns")
    }

    /// A child that ignores SIGTERM gets SIGKILL after the grace, on a cancel as at a timeout.
    func testACancelledChildThatIgnoresSIGTERMIsKilled() async throws {
        let mark = try Fixture.tempDir("runner-cancel-kill").appendingPathComponent("up")
        let runner = self.runner
        let call = Task {
            try await runner.run("/bin/sh", ["-c", #"trap '' TERM; : > "$0"; while :; do sleep 0.1; done"#, mark.path],
                                 timeout: 60)
        }
        let deadline = Date().addingTimeInterval(30)
        while !FileManager.default.fileExists(atPath: mark.path), Date() < deadline {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        let start = Date()
        call.cancel()
        _ = await call.result
        XCTAssertLessThan(Date().timeIntervalSince(start), 20)
    }

    /// Nothing is started for a task that is cancelled already.
    func testACancelledTaskStartsNothing() async throws {
        let mark = try Fixture.tempDir("runner-cancelled").appendingPathComponent("ran")
        let runner = self.runner
        let call = Task {
            while !Task.isCancelled { await Task.yield() }
            _ = try await runner.run("/usr/bin/touch", [mark.path])
        }
        call.cancel()
        _ = await call.result
        XCTAssertFalse(FileManager.default.fileExists(atPath: mark.path))
    }

    /// An abandoned drain stops at an arbitrary byte offset, which can cut a
    /// multi-byte UTF-8 sequence in half. `String(data:encoding:.utf8)` answers nil
    /// for a stream like that, and the `?? ""` behind it would throw the WHOLE
    /// stream away — silent total data loss reported as a clean exit 0. The lossy
    /// decoder costs one replacement character instead. 0xC3 followed by `a` is
    /// exactly such a half sequence.
    func testInvalidUTF8KeepsTheRestOfTheStream() async throws {
        let result = try await runner.run(
            "/bin/sh", ["-c", "printf 'before'; printf '\\303'; printf 'after'; printf 'bad' 1>&2; printf '\\303' 1>&2"]
        )
        XCTAssertEqual(result.exitCode, 0)
        XCTAssertTrue(result.stdout.hasPrefix("before"), "stdout was \(result.stdout.debugDescription)")
        XCTAssertTrue(result.stdout.hasSuffix("after"), "stdout was \(result.stdout.debugDescription)")
        XCTAssertTrue(result.stderr.hasPrefix("bad"), "stderr was \(result.stderr.debugDescription)")
    }

    func testLargeOutputDoesNotDeadlock() async throws {
        // 200KB >> 64KB pipe buffer; hangs forever if pipes are not drained concurrently.
        let result = try await runner.run("zsh", ["-c", "yes | head -c 200000"])
        XCTAssertEqual(result.exitCode, 0)
        XCTAssertEqual(result.stdout.utf8.count, 200_000)
    }

    /// More than a pipe holds, both ways at once: a child that answers as it reads must not
    /// wait for a parent that is still writing.
    func testLargeInputComesBackAsItWas() async throws {
        let bytes = Data((0..<1_000_000).map { UInt8(truncatingIfNeeded: $0 &* 31) })
        let output = try await runner.runData("cat", [], stdin: bytes, cwd: nil, env: nil, timeout: 30)
        XCTAssertEqual(output.exitCode, 0)
        XCTAssertEqual(output.stdout, bytes, "every byte, though they are no text")
    }

    /// A child that ends with its input unread closes the pipe under the writer.
    func testChildThatDoesNotReadItsInput() async throws {
        let output = try await runner.runData("zsh", ["-c", "echo done; exit 3"], stdin: Data(count: 1_000_000),
                                              cwd: nil, env: nil, timeout: 30)
        XCTAssertEqual(output.exitCode, 3)
        XCTAssertEqual(output.stdout, Data("done\n".utf8))
    }

    func testEmptyInputEnds() async throws {
        let output = try await runner.runData("cat", [], stdin: Data(), cwd: nil, env: nil, timeout: 5)
        XCTAssertEqual(output.exitCode, 0)
        XCTAssertEqual(output.stdout, Data())
    }

    func testRunOKThrowsProcessFailed() async throws {
        do {
            _ = try await runner.runOK("zsh", ["-c", "echo boom 1>&2; exit 3"])
            XCTFail("expected GroveError.processFailed")
        } catch let error as GroveError {
            guard case .processFailed(_, let exitCode, let stderr) = error else {
                return XCTFail("expected .processFailed, got \(error)")
            }
            XCTAssertEqual(exitCode, 3)
            XCTAssertTrue(stderr.contains("boom"))
        }
    }

    func testRunOKPassesThroughOnSuccess() async throws {
        let result = try await runner.runOK("echo", ["ok"])
        XCTAssertEqual(result.stdout, "ok\n")
    }

    /// Stress: many concurrent runs in a TaskGroup, as scan() does. Guards the
    /// pipe-drain/termination plumbing under release-mode concurrency. (The
    /// 2026-06 release-only scan bug turned out NOT to be ProcessRunner — see
    /// ScanWorktreeCollectionTests — but this coverage is worth keeping.)
    func testManyConcurrentRunsReturnFullOutput() async throws {
        let runner = self.runner
        try await withThrowingTaskGroup(of: (Int, ProcessResult).self) { group in
            for i in 0..<64 {
                group.addTask {
                    (i, try await runner.run("echo", ["hello-\(i)"]))
                }
            }
            for try await (i, result) in group {
                XCTAssertEqual(result.exitCode, 0)
                XCTAssertEqual(result.stdout, "hello-\(i)\n", "lost stdout for run \(i)")
            }
        }
    }
}
