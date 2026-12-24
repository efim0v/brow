// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import XCTest
@testable import GroveCore

/// The system's file events on a folder of the test's own: what happens is told, and what
/// happened while nobody watched is told on asking from an earlier place in the journal.
final class FolderWatchTests: XCTestCase {
    private final class Heard: @unchecked Sendable {
        private let lock = NSLock()
        private var paths: [String] = []
        func add(_ changes: FolderWatch.Changes) { lock.withLock { paths += changes.paths } }
        func has(_ name: String) -> Bool { lock.withLock { paths.contains { $0.hasSuffix("/" + name) } } }
    }

    private func until(_ timeout: TimeInterval = 30, _ condition: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        return condition()
    }

    func testAChangeInTheFolderIsTold() async throws {
        let folder = try Fixture.tempDir("folder-watch")
        let heard = Heard()
        let watch = FolderWatch(folders: [folder.path], latency: 0.05) { heard.add($0) }
        XCTAssertNotNil(watch)
        try Data("1".utf8).write(to: folder.appendingPathComponent("now.txt"))
        let told = await until { heard.has("now.txt") }
        XCTAssertTrue(told)
        withExtendedLifetime(watch) {}
    }

    /// What a closed panel relies on: nothing listens, and nothing is lost.
    func testWhatHappenedWhileNobodyWatchedIsToldFromAnEarlierPlace() async throws {
        let folder = try Fixture.tempDir("folder-watch-history")
        // The journal is written a moment after the disk is: whoever watches says when.
        let earlier = Heard()
        var watched = FolderWatch(folders: [folder.path], latency: 0.05) { earlier.add($0) }
        try Data("0".utf8).write(to: folder.appendingPathComponent("before.txt"))
        let written = await until { earlier.has("before.txt") }
        XCTAssertTrue(written)
        let place = try XCTUnwrap(watched).heard
        watched = nil
        try Data("1".utf8).write(to: folder.appendingPathComponent("meanwhile.txt"))
        try await Task.sleep(nanoseconds: 1_000_000_000)

        let heard = Heard()
        let watch = FolderWatch(folders: [folder.path], since: place, latency: 0.05) { heard.add($0) }
        let told = await until { heard.has("meanwhile.txt") }
        XCTAssertTrue(told)
        XCTAssertFalse(heard.has("before.txt"), "only what came after that place")
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(watch).heard, place)
    }

    func testNoFoldersNoWatch() {
        XCTAssertNil(FolderWatch(folders: [], latency: 0.05) { _ in })
    }
}
