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

    /// It is started again from another folder than the shell its user typed them in.
    func testPathsAreWrittenOutAndTheMissingOnesNamed() throws {
        let (shell, project) = (try Fixture.tempDir("shell"), try Fixture.tempDir("project"))
        for file in [shell.appendingPathComponent("servers.json"), project.appendingPathComponent("rules.md")] { try Data("{}".utf8).write(to: file) }
        var flags = ClaudeLaunchFlags(arguments: ["--mcp-config", "servers.json", #"{"mcpServers":{}}"#, "../gone.json", "--settings=./servers.json",
                                                  "--append-system-prompt-file", "rules.md", "--agents", #"{"a":{}}"#, "--agent", "reviewer",
                                                  "--append-system-prompt", "servers.json", "--plugin-dir", "/nowhere"])
        let gone = flags.resolveFiles(in: [shell.path, project.path])
        XCTAssertEqual(gone, ["../gone.json", "/nowhere"])
        let servers = shell.path + "/servers.json"
        XCTAssertEqual(flags.kept, ["--mcp-config", servers, #"{"mcpServers":{}}"#, "../gone.json", "--settings=" + servers,
                                    "--append-system-prompt-file", project.path + "/rules.md", "--agents", #"{"a":{}}"#, "--agent", "reviewer",
                                    "--append-system-prompt", "servers.json", "--plugin-dir", "/nowhere"])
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

    /// An alias is any model of its family, a full name that one: the user has changed it.
    func testAnotherModelOfTheSameFamilyIsAChangeWhenOneWasNamed() {
        func model(_ asked: String, now: String) -> String? {
            let arguments = ClaudeLaunchFlags(arguments: ["--model", asked]).arguments(resuming: "NEW", now: .init(model: now))
            return arguments.last
        }
        XCTAssertEqual(model("claude-opus-5-5", now: "claude-opus-5-6"), "claude-opus-5-6")
        XCTAssertEqual(model("claude-opus-5-5[1m]", now: "claude-opus-5-5"), "claude-opus-5-5[1m]")
        XCTAssertEqual(model("opus[1m]", now: "claude-opus-5-6"), "opus[1m]")
        XCTAssertEqual(model("opus", now: "claude-haiku-5-5"), "claude-haiku-5-5")
    }

    /// The session's own record says more than an answer: a version, and the window.
    func testTheModelInFullTakesThePlaceOfAnAlias() {
        func model(_ asked: String?, _ current: String, isChosen: Bool = false) -> String? {
            var now = ClaudeLaunchFlags.Now(model: current)
            (now.isModelExact, now.isModelChosen) = (true, isChosen)
            let arguments = ClaudeLaunchFlags(arguments: asked.map { ["--model", $0] } ?? []).arguments(resuming: "NEW", now: now)
            return arguments.count > 2 ? arguments.last : nil
        }
        XCTAssertEqual(model("sonnet", "claude-sonnet-5-5"), "claude-sonnet-5-5", "the alias may be a newer one")
        XCTAssertEqual(model("claude-opus-5-5[1m]", "claude-opus-5-5"), "claude-opus-5-5")
        XCTAssertEqual(model("opusplan", "claude-sonnet-5-6"), "opusplan", "it plans on another")
        XCTAssertEqual(model("opusplan", "claude-haiku-5-5"), "claude-haiku-5-5")
        XCTAssertNil(model(nil, "claude-haiku-5-5"), "a conversation keeps its own")
        XCTAssertEqual(model(nil, "claude-haiku-5-5", isChosen: true), "claude-haiku-5-5", "no answer has come from it yet")
    }

    func testTheEffortOfTheStartIsLaterThanThatOfOlderAnswers() {
        var now = ClaudeLaunchFlags.Now()
        now.earlierEffort = "low"
        XCTAssertEqual(ClaudeLaunchFlags(arguments: ["--effort", "high"]).arguments(resuming: "NEW", now: now).last, "high")
        XCTAssertEqual(ClaudeLaunchFlags(arguments: []).arguments(resuming: "NEW", now: now).last, "low")
    }

    /// Moved twice before it has said a word, a session has no answer that says what it runs on.
    func testWhatWasChosenIsTheStartsOwnForTheNextMove() {
        var now = ClaudeLaunchFlags.Now(model: "claude-opus-5-5", effort: "max")
        now.isModelChosen = true
        let flags = ClaudeLaunchFlags(arguments: ["--model", "haiku", "--effort", "low", "--verbose"]).brought(to: now)
        XCTAssertEqual(flags.arguments(resuming: "NEW"), ["--resume", "NEW", "--model", "claude-opus-5-5", "--effort", "max", "--verbose"])
    }

    func testEveryValueOfAListGoesAlong() {
        let arguments = ["--channels", "plugin:a", "plugin:b", "--rc", "--advisor", "opus", "--add-dir", "/a", "/b", "--add-dir=/c"]
        let flags = ClaudeLaunchFlags(arguments: arguments)
        XCTAssertEqual(flags.kept, arguments)
        XCTAssertEqual(flags.values(of: "--add-dir"), ["/a", "/b", "/c"])
        XCTAssertEqual(flags.values(of: "--tools"), [])
    }

    func testBypassIsSeenHoweverTheSessionCameToIt() {
        XCTAssertTrue(ClaudeLaunchFlags(arguments: ["--dangerously-skip-permissions"]).needsBypass(now: .init(permissionMode: "plan")))
        XCTAssertTrue(ClaudeLaunchFlags(arguments: ["--permission-mode", "bypassPermissions"]).needsBypass(now: .init()))
        XCTAssertTrue(ClaudeLaunchFlags(arguments: []).needsBypass(now: .init(permissionMode: "bypassPermissions")))
        XCTAssertFalse(ClaudeLaunchFlags(arguments: ["--permission-mode", "bypassPermissions"]).needsBypass(now: .init(permissionMode: "plan")))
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
