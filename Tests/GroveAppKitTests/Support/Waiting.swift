// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import XCTest

extension XCTestCase {
    /// Until `condition` holds, looked at every few milliseconds. A test that expects a change waits for it
    /// here and not for a fixed time: a busy Mac takes seconds for what takes milliseconds alone. After
    /// `timeout` it says what never happened.
    @MainActor
    func waitUntil(_ what: String = "the change", timeout: TimeInterval = 30, file: StaticString = #filePath, line: UInt = #line,
                   _ condition: () throws -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while try !condition() {
            guard Date() < deadline else { return XCTFail("timed out waiting for \(what)", file: file, line: line) }
            try await Task.sleep(nanoseconds: 2_000_000)
        }
    }
}
