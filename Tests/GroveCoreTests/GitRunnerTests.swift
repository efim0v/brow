// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import XCTest
@testable import GroveCore

/// How Brow runs git: which binary, how many at once and in what order, and without taking
/// a lock the user's own git would trip over.
final class GitRunnerTests: XCTestCase {
    /// Counts how many are in at once.
    private final class Gauge: @unchecked Sendable {
        private let lock = NSLock()
        private var inside = 0
        private(set) var most = 0
        private(set) var order: [String] = []
        func enter(_ name: String = "") { lock.withLock { inside += 1; most = max(most, inside); order.append(name) } }
        func leave() { lock.withLock { inside -= 1 } }
    }

    private func until(_ condition: () -> Bool) async {
        let deadline = Date().addingTimeInterval(30)
        while !condition(), Date() < deadline { try? await Task.sleep(nanoseconds: 5_000_000) }
        XCTAssertTrue(condition())
    }

    func testNoMoreThanTheLimitRunAtOnce() async throws {
        let limiter = ProcessLimiter(limit: 3)
        let gauge = Gauge()
        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<20 {
                group.addTask {
                    try await limiter.withSlot {
                        gauge.enter()
                        try await Task.sleep(nanoseconds: 5_000_000)
                        gauge.leave()
                    }
                }
            }
            try await group.waitForAll()
        }
        XCTAssertEqual(gauge.order.count, 20)
        XCTAssertEqual(gauge.most, 3)
    }

    /// Those that wait: the more urgent first, then in the order they came.
    func testTheWaitingGoByPriorityThenInOrder() async throws {
        let limiter = ProcessLimiter(limit: 1)
        let gauge = Gauge()
        let held = Task { try await limiter.withSlot { gauge.enter("held"); try await Task.sleep(nanoseconds: 60_000_000_000) } }
        await until { gauge.order == ["held"] }
        var tasks: [Task<Void, any Error>] = []
        for (name, priority) in [("low-1", TaskPriority.utility), ("low-2", .utility), ("high", .userInitiated)] {
            tasks.append(Task.detached(priority: priority) { try await limiter.withSlot { gauge.enter(name) } })
            await until { limiter.waiting == tasks.count }
        }
        held.cancel()
        for task in tasks { try await task.value }
        XCTAssertEqual(gauge.order, ["held", "high", "low-1", "low-2"])
    }

    /// One cancelled while it waits takes no slot, and the next still gets one.
    func testACancelledWaiterTakesNoSlot() async throws {
        let limiter = ProcessLimiter(limit: 1)
        let gauge = Gauge()
        let held = Task { try await limiter.withSlot { gauge.enter("held"); try await Task.sleep(nanoseconds: 60_000_000_000) } }
        await until { gauge.order == ["held"] }
        let waiting = Task { try await limiter.withSlot { gauge.enter("cancelled") } }
        await until { limiter.waiting == 1 }
        waiting.cancel()
        switch await waiting.result {
        case .success: XCTFail("it ran")
        case .failure(let error): XCTAssertTrue(error is CancellationError)
        }
        held.cancel()
        try await limiter.withSlot { gauge.enter("next") }
        XCTAssertEqual(gauge.order, ["held", "next"])
    }

    /// Reads leave the index alone; what writes takes its locks; other commands pass as they are.
    func testReadsTakeNoLocks() async throws {
        let mock = MockRunner(results: [])
        let git = GitService(runner: GitRunner(base: mock))
        _ = await git.dirtyCount(worktreePath: "/made-up")
        try await git.removeWorktree(repoPath: "/made-up", at: "/made-up/wt", force: false)
        _ = try await GitRunner(base: mock).run("cmux", ["ping"], cwd: nil, env: nil, timeout: 1)
        let calls = mock.invocations
        XCTAssertEqual(calls.map { $0.env?["GIT_OPTIONAL_LOCKS"] }, ["0", "1", nil])
        XCTAssertEqual(calls[2].executable, "cmux")
        XCTAssertNotEqual(calls[0].executable, "/usr/bin/git", "Apple's stand-in starts xcrun each time")
    }

    /// A command that takes input and answers in bytes is git like any other: counted by the
    /// limiter, and with its input passed on.
    func testInputAndBytesGoTheSameWay() async throws {
        let runner = GitRunner(limiter: ProcessLimiter(limit: 1))
        let content = Data([0x61, 0xFF, 0x0A])
        let named = try await runner.runData("git", ["hash-object", "--stdin"], stdin: content, cwd: nil, env: nil, timeout: 10)
        XCTAssertEqual(String(decoding: named.stdout, as: UTF8.self), "93fbb4d0f7ae295f67bfdb8f110400065fc36190\n")

        let limiter = ProcessLimiter(limit: 1)
        let gauge = Gauge()
        let held = Task { try await limiter.withSlot { gauge.enter(); try await Task.sleep(nanoseconds: 60_000_000_000) } }
        await until { gauge.most == 1 }
        let waiting = Task { try await GitRunner(limiter: limiter).runData("git", ["version"], stdin: nil, cwd: nil, env: nil, timeout: 10) }
        await until { limiter.waiting == 1 }
        waiting.cancel()
        switch await waiting.result {
        case .success: XCTFail("it ran while the only slot was taken")
        case .failure(let error): XCTAssertTrue(error is CancellationError)
        }
        held.cancel()
    }

    /// The first git of the PATH, with Apple's stand-in resolved to the one it would start.
    func testTheRealGitIsFound() async throws {
        let bin = try Fixture.tempDir("git-binary").appendingPathComponent("bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let own = bin.appendingPathComponent("git").path
        FileManager.default.createFile(atPath: own, contents: Data(), attributes: [.posixPermissions: 0o755])
        let first = await GitBinary.resolve(searchPath: "/nowhere:\(bin.path):/usr/bin")
        XCTAssertEqual(first, own, "the user's own git comes first")

        let xcrun = MockRunner(results: [ProcessResult(exitCode: 0, stdout: own + "\n", stderr: "")])
        let resolved = await GitBinary.resolve(searchPath: "/usr/bin:/bin", runner: xcrun)
        XCTAssertEqual(resolved, own)
        XCTAssertEqual(xcrun.invocations.first?.args, ["-f", "git"])

        let noTools = MockRunner(results: [ProcessResult(exitCode: 1, stdout: "", stderr: "xcrun: error")])
        let unresolved = await GitBinary.resolve(searchPath: "/usr/bin:/bin", runner: noTools)
        XCTAssertEqual(unresolved, "git")
        let none = await GitBinary.resolve(searchPath: "/nowhere")
        XCTAssertEqual(none, "git")
    }
}
