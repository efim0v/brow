// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import XCTest
@testable import GroveAppKit

/// One scan of a project at a time, whoever asks.
@MainActor
final class ScanQueueTests: XCTestCase {
    /// A scan that ends when the test says so; one that comes later ends at once. On the main actor,
    /// as its test: `open` between a scan's coming in and its waiting would never let it go.
    @MainActor
    private final class Gate {
        private var waiting: [CheckedContinuation<Void, Never>] = []
        private(set) var entered = 0
        private var isOpen = false
        func pass() async {
            entered += 1
            if isOpen { return }
            await withCheckedContinuation { waiting.append($0) }
        }
        func open() {
            isOpen = true
            let all = waiting
            waiting = []
            all.forEach { $0.resume() }
        }
    }

    /// Until `count` scans have started, however busy the machine is.
    private func wait(for gate: Gate, entered count: Int = 1) async throws {
        try await waitUntil("\(count) scans to start") { gate.entered >= count }
    }

    func testAnotherRequestJoinsTheScanThatRuns() async throws {
        let queue = ScanQueue(), gate = Gate(), id = UUID()
        let first = queue.scan(id, priority: .medium) { await gate.pass() }
        let second = queue.scan(id, priority: .medium) { XCTFail("a second scan of one project") }
        XCTAssertEqual(first, second)
        XCTAssertTrue(queue.isScanning(id))
        try await wait(for: gate)
        gate.open()
        await second.value
        XCTAssertEqual(gate.entered, 1)
        XCTAssertFalse(queue.isBusy)
    }

    /// Something changed after the scan began: one more follows it, and not one per change.
    func testAFreshRequestIsAnsweredByOneScanAfterTheRunningOne() async throws {
        let queue = ScanQueue(), gate = Gate(), id = UUID()
        var order: [String] = []
        queue.scan(id, priority: .medium) { await gate.pass(); order.append("first") }
        let next = queue.scan(id, fresh: true, priority: .medium) { order.append("next") }
        let another = queue.scan(id, fresh: true, priority: .medium) { XCTFail("a third scan") }
        let joined = queue.scan(id, priority: .medium) { XCTFail("a third scan") }
        XCTAssertEqual(next, another)
        XCTAssertEqual(next, joined)
        try await wait(for: gate)
        XCTAssertEqual(order, [], "never two at once")
        gate.open()
        await next.value
        XCTAssertEqual(order, ["first", "next"])
        XCTAssertFalse(queue.isBusy)
    }

    func testProjectsAreScannedAtTheSameTime() async throws {
        let queue = ScanQueue(), gate = Gate()
        let scans = (0..<3).map { _ in queue.scan(UUID(), priority: .medium) { await gate.pass() } }
        try await wait(for: gate, entered: 3)
        XCTAssertEqual(gate.entered, 3)
        gate.open()
        for scan in scans { await scan.value }
    }

    func testACancelledScanIsOutOfTheWayAtOnce() async throws {
        let queue = ScanQueue(), gate = Gate(), id = UUID()
        var busy: [Bool] = []
        queue.onBusyChange = { busy.append($0) }
        var wasCancelled = false
        let old = queue.scan(id, priority: .medium) { await gate.pass(); wasCancelled = Task.isCancelled }
        let waiting = queue.scan(id, fresh: true, priority: .medium) { XCTFail("cancelled before it started") }
        try await wait(for: gate)
        queue.cancel(id)
        XCTAssertFalse(queue.isBusy)
        var ran = false
        let new = queue.scan(id, priority: .medium) { ran = true }
        await new.value
        XCTAssertTrue(ran, "the project can be scanned again before the old scan has noticed")
        gate.open()
        await old.value
        await waiting.value
        XCTAssertTrue(wasCancelled)
        XCTAssertFalse(queue.isBusy)
        XCTAssertEqual(busy, [true, false, true, false])
    }
}
