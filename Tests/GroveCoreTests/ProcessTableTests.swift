// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Darwin
import XCTest
@testable import GroveCore

final class ProcessTableTests: XCTestCase {
    /// `argc`, the path, the arguments, the environment: the kernel's layout.
    private func area(argv: [String], environment: [String]) -> [UInt8] {
        var bytes = withUnsafeBytes(of: Int32(argv.count)) { Array($0) }
        for text in ["/opt/bin/claude"] { bytes += Array(text.utf8) + [0, 0, 0, 0] }
        for text in argv + environment { bytes += Array(text.utf8) + [0] }
        return bytes + [0]
    }

    func testOnlyTheVariablesAskedForAreKept() {
        let bytes = area(argv: ["claude", "--resume"],
                         environment: ["HOME=/Users/demo", "SOME_TOKEN=pear", "CLAUDE_CONFIG_DIR=/Users/demo/.claude-work",
                                       "CLAUDE_CODE_MAX_OUTPUT_TOKENS=9=9"])
        var seen: [String] = []
        let parsed = bytes.withUnsafeBytes { bytes in
            ProcessArguments.parse(bytes) { seen.append($0); return $0.hasPrefix("CLAUDE_CODE_") }
        }
        XCTAssertEqual(parsed?.environment, ["CLAUDE_CODE_MAX_OUTPUT_TOKENS": "9=9"])
        XCTAssertEqual(seen, ["HOME", "SOME_TOKEN", "CLAUDE_CONFIG_DIR", "CLAUDE_CODE_MAX_OUTPUT_TOKENS"], "names, no values")
        XCTAssertEqual(bytes.withUnsafeBytes { ProcessArguments.parse($0) }?.environment,
                       ["CLAUDE_CONFIG_DIR": "/Users/demo/.claude-work"])
    }

    func testTheFirstOfTwoVariablesCountsAsItDoesForTheProgram() {
        let bytes = area(argv: ["claude"], environment: ["CLAUDE_CONFIG_DIR=/one", "CLAUDE_CONFIG_DIR=/two"])
        XCTAssertEqual(bytes.withUnsafeBytes { ProcessArguments.parse($0) }?.claudeConfigDir, "/one")
    }

    func testAProcessIsTheOneRecordedOnlyWithItsStart() throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sleep")
        process.arguments = ["30"]
        try process.run()
        let identity = try XCTUnwrap(ProcessIdentity(pid: process.processIdentifier))
        XCTAssertTrue(identity.isRunning)
        XCTAssertFalse(ProcessIdentity(pid: identity.pid, startedAt: identity.startedAt - 60).isRunning,
                       "the same number, another process")
        XCTAssertEqual(ProcessTable.kin(of: identity.pid)?.parent, getpid())
        XCTAssertEqual(ProcessTable.kin(of: identity.pid)?.name, "sleep")
        XCTAssertEqual(ProcessTable.ancestors(of: identity.pid).first?.pid, getpid())
        process.terminate()
        process.waitUntilExit()
        XCTAssertFalse(identity.isRunning)
        XCTAssertNil(ProcessIdentity(pid: identity.pid))
    }
}
