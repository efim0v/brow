// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import XCTest
@testable import GroveCore

/// The tool answers to `brow` and, for Grove's scripts, to `grove`.
final class ToolNameTests: XCTestCase {
    func testTheNameItWasRunAsDecides() {
        XCTAssertEqual(ToolName.resolve(argv0: "/opt/homebrew/bin/grove"), "grove")
        XCTAssertEqual(ToolName.resolve(argv0: "grove"), "grove")
        XCTAssertEqual(ToolName.resolve(argv0: "/usr/local/bin/brow"), "brow")
        XCTAssertEqual(ToolName.resolve(argv0: ".build/release/brow"), "brow")
        XCTAssertEqual(ToolName.resolve(argv0: "grove-cli"), "brow", "only the exact old name is the old name")
        XCTAssertEqual(ToolName.resolve(argv0: ""), "brow")
    }

    /// Run as `grove`, the help text is Grove's tool's, byte for byte.
    func testUnderTheOldNameTheHelpTextIsUnchanged() {
        let grove022 = """
        grove — git-worktree / Claude Code orchestration

        usage:
          grove scan <path> [--json]
          grove workspaces <path> [--json]
          grove sessions <cwd> [--json]
          grove create <path> <name> [--repos a,b] [--branch x] [--from workspace] [--from-branch <repoDir>=<branch>] [--json]
          grove graph <repoPath> [--limit N] [--json]
          grove doctor [--json]
          grove --version

        create flags:
          --from-branch <repoDir>=<branch>   Fork a specific repo from <branch> instead of the default
                                             start point. Repeatable; takes precedence over --from.

        doctor:
          Exits 1 when it can't run git or claude. cmux is optional.
        """
        XCTAssertEqual(ToolName.usage("grove"), grove022)
    }

    func testUnderItsOwnNameEveryLineSaysBrow() {
        let text = ToolName.usage("brow")
        XCTAssertTrue(text.hasPrefix("brow — "))
        XCTAssertFalse(text.contains("grove"))
        XCTAssertTrue(text.contains("  brow doctor [--json]"))
        XCTAssertTrue(text.contains("  brow session <id> [--json]"))
        XCTAssertTrue(text.contains("  brow plugin install <account folder>..."))
        XCTAssertTrue(text.contains("  brow move <session> --to <account>"))
        XCTAssertFalse(text.contains("orchestration"), "Grove's words stay with Grove's name")
    }

    /// `brow queue --help` says what `brow help` says about it, and no command is missing there.
    func testEveryCommandHasHelp() {
        let text = ToolName.usage("brow")
        for command in ["scan", "workspaces", "sessions", "create", "graph", "doctor", "session", "move", "queue", "run", "plugin", "mcp", "hook"] {
            let part = ToolName.usage("brow", of: command)
            XCTAssertTrue(part?.contains("  brow \(command)") == true || part?.contains("| brow \(command)") == true, command)
            XCTAssertTrue(text.contains(part ?? "?"), command)
        }
        for command in ["ask", "questions", "bus"] {
            XCTAssertNil(ToolName.usage("brow", of: command), "\(command) has a text of its own")
            XCTAssertTrue(text.contains("  brow \(command) "), command)
        }
    }
}
