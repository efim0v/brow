// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import XCTest
@testable import GroveCore

final class ClaudeLaunchFlagsTests: XCTestCase {
    func testTheConversationsOwnWordsAreLeftOutAndTheRestGoesAlong() {
        let flags = ClaudeLaunchFlags(arguments: [
            "--session-id", "11111111-1111-4111-8111-111111111111", "--name", "harbor lights", "--model", "opus[1m]",
            "--effort=high", "--append-system-prompt", "Speak like a sailor.", "--add-dir", "/Users/demo/a", "/Users/demo/b",
            "--strict-mcp-config", "--settings={\"a\":1}", "--worktree", "pier", "-c", "Paint the boat",
        ])
        XCTAssertEqual(flags.kept, ["--append-system-prompt", "Speak like a sailor.", "--add-dir", "/Users/demo/a", "/Users/demo/b",
                                    "--strict-mcp-config", "--settings={\"a\":1}"])
        XCTAssertEqual(flags.model, "opus[1m]")
        XCTAssertEqual(flags.effort, "high")
        XCTAssertEqual(flags.arguments(resuming: "NEW"),
                       ["--resume", "NEW", "--model", "opus[1m]", "--effort", "high"] + flags.kept)
    }

    func testAResumedSessionIsNotResumedTwiceNorItsPromptSaidAgain() {
        for old in [["--resume", "OLD", "Go on"], ["-r", "OLD", "--fork-session"], ["--resume"], ["--resume=OLD"],
                    ["--", "--model", "haiku"], ["Go on"]] {
            XCTAssertEqual(ClaudeLaunchFlags(arguments: old).arguments(resuming: "NEW"), ["--resume", "NEW"], "\(old)")
        }
    }

    /// `--add-dir a b "prompt"` would take the prompt for a third folder.
    func testThePromptStandsWhereNoListCanSwallowIt() {
        let flags = ClaudeLaunchFlags(arguments: ["--allowedTools", "Read", "Grep"])
        XCTAssertEqual(flags.arguments(resuming: "NEW", prompt: "Go on."), ["--resume", "NEW", "Go on.", "--allowedTools", "Read", "Grep"])
    }

    func testAFlagFromTheFutureKeepsItsValueAndNotThePrompt() {
        XCTAssertEqual(ClaudeLaunchFlags(arguments: ["--lantern", "red", "Paint the boat"]).kept, ["--lantern", "red"])
        XCTAssertEqual(ClaudeLaunchFlags(arguments: ["--lantern", "Paint the boat"]).kept, ["--lantern"])
    }

    func testWhatTheUserHasChangedSinceTheStartCounts() {
        let flags = ClaudeLaunchFlags(arguments: ["--model", "opus", "--effort", "low", "--permission-mode", "plan"])
        XCTAssertEqual(flags.arguments(resuming: "NEW", now: .init(model: "claude-opus-5-5", effort: "max", permissionMode: "acceptEdits")),
                       ["--resume", "NEW", "--model", "opus", "--effort", "max", "--permission-mode", "acceptEdits"])
        XCTAssertEqual(flags.arguments(resuming: "NEW", now: .init(model: "claude-haiku-5-5")),
                       ["--resume", "NEW", "--model", "claude-haiku-5-5", "--effort", "low", "--permission-mode", "plan"])
        // Never named at the start: the conversation brings its model by itself, and not the rest.
        XCTAssertEqual(ClaudeLaunchFlags(arguments: []).arguments(resuming: "NEW", now: .init(model: "claude-haiku-5-5", effort: "high")),
                       ["--resume", "NEW", "--effort", "high"])
    }

    func testSkippedPermissionsStayAndCanBeLeft() {
        let flags = ClaudeLaunchFlags(arguments: ["--dangerously-skip-permissions"])
        XCTAssertEqual(flags.arguments(resuming: "NEW", now: .init(permissionMode: "bypassPermissions")),
                       ["--resume", "NEW", "--dangerously-skip-permissions"])
        XCTAssertEqual(flags.arguments(resuming: "NEW", now: .init(permissionMode: "plan")),
                       ["--resume", "NEW", "--allow-dangerously-skip-permissions", "--permission-mode", "plan"])
    }

    func testOnlyASessionInATerminalIsOne() {
        for flag in ["-p", "--print", "--bg"] { XCTAssertTrue(ClaudeLaunchFlags(arguments: [flag, "hello"]).isHeadless) }
        XCTAssertFalse(ClaudeLaunchFlags(arguments: ["--append-system-prompt", "-p"]).isHeadless, "a value, not a flag")
    }

    func testAModelsFamilyIsReadFromAnyOfItsNames() {
        for (text, family) in ["fable": "fable", "Fable": "fable", "claude-fable-5-2": "fable", "opus[1m]": "opus",
                               "claude-3-5-haiku-20241022": "haiku"] {
            XCTAssertEqual(ModelFamily(text)?.name, family, text)
        }
        XCTAssertNil(ModelFamily("5.2"))
    }
}
