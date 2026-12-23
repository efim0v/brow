// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import XCTest
@testable import GroveCore

final class AccountReadinessTests: XCTestCase {
    private var root: URL!
    private var account: URL { root.appendingPathComponent("account") }
    private var home: URL { root.appendingPathComponent("home") }

    override func setUpWithError() throws {
        root = URL(fileURLWithPath: AccountReadiness.realPath(try Fixture.tempDir("readiness").path))
        for folder in ["account", "home/.claude", "work/harbor/pier"] {
            try FileManager.default.createDirectory(at: root.appendingPathComponent(folder), withIntermediateDirectories: true)
        }
    }

    override func tearDown() { try? FileManager.default.removeItem(at: root) }

    private func path(_ name: String) -> String { root.appendingPathComponent(name).path }

    private func write(_ object: [String: Any], to file: String) throws {
        try JSONSerialization.data(withJSONObject: object).write(to: root.appendingPathComponent(file))
    }

    private func trust(_ folders: [String], in file: String = "account/.claude.json", more: [String: Any] = [:]) throws {
        let projects = Dictionary(uniqueKeysWithValues: folders.map { (path($0), ["hasTrustDialogAccepted": true]) })
        try write(["hasCompletedOnboarding": true, "projects": projects].merging(more) { $1 }, to: file)
    }

    private func readiness(_ folder: String, skips: Bool = false) -> AccountReadiness {
        AccountReadiness.of(configDir: account.path, folder: path(folder), skipsPermissions: skips, home: home.path)
    }

    func testAnAccountNeverOpenedCannotTakeASession() {
        XCTAssertEqual(readiness("work").obstacles, [.neverOpened])
    }

    func testAFolderIsTrustedByItselfOrByOneAboveIt() throws {
        try trust(["work"])
        XCTAssertEqual(readiness("work").obstacles, [])
        XCTAssertEqual(readiness("work/harbor/pier").obstacles, [])
        try trust(["work/harbor/pier"])
        XCTAssertEqual(readiness("work/harbor").obstacles, [.untrusted(folder: path("work/harbor"))], "never the other way round")
    }

    /// Claude Code asks about a repository, not about the folder in it.
    func testARepositoryIsAskedAboutAtItsRoot() throws {
        try FileManager.default.createDirectory(atPath: path("work/harbor/.git"), withIntermediateDirectories: true)
        try trust(["work"])
        XCTAssertEqual(readiness("work/harbor/pier").obstacles, [.untrusted(folder: path("work/harbor"))])
        try trust(["work/harbor"])
        XCTAssertEqual(readiness("work/harbor/pier").obstacles, [])
    }

    func testAWorktreeGoesByItsMainCheckoutAndASubmoduleByItself() throws {
        let fm = FileManager.default
        try fm.createDirectory(atPath: path("work/harbor/.git/worktrees/pier"), withIntermediateDirectories: true)
        try Data("../..\n".utf8).write(to: root.appendingPathComponent("work/harbor/.git/worktrees/pier/commondir"))
        try fm.createDirectory(atPath: path("trees/pier"), withIntermediateDirectories: true)
        try Data("gitdir: \(path("work/harbor/.git/worktrees/pier"))\n".utf8).write(to: root.appendingPathComponent("trees/pier/.git"))
        XCTAssertEqual(AccountReadiness.trustFolder(for: path("trees/pier")).path, path("work/harbor"))

        try fm.createDirectory(atPath: path("work/harbor/.git/modules/buoy"), withIntermediateDirectories: true)
        try fm.createDirectory(atPath: path("work/harbor/buoy"), withIntermediateDirectories: true)
        try Data("gitdir: ../.git/modules/buoy\n".utf8).write(to: root.appendingPathComponent("work/harbor/buoy/.git"))
        XCTAssertEqual(AccountReadiness.trustFolder(for: path("work/harbor/buoy")).path, path("work/harbor/buoy"))
    }

    func testSkippingPermissionsNeedsItsWarningAccepted() throws {
        try trust(["work"])
        XCTAssertEqual(readiness("work", skips: true).obstacles, [.bypassNotAccepted])
        try write(["skipDangerousModePermissionPrompt": true], to: "account/settings.json")
        XCTAssertEqual(readiness("work", skips: true).obstacles, [])
    }

    func testTheQuestionAboutChromeIsSeenComing() throws {
        try trust(["work"])
        XCTAssertTrue(readiness("work").asksAboutChrome)
        try trust(["work"], more: ["claudeInChromeDefaultEnabled": false])
        XCTAssertFalse(readiness("work").asksAboutChrome)
    }

    /// The default account keeps its file next to its folder, not in it.
    func testTheDefaultAccountsFileIsInTheHomeFolder() throws {
        try trust(["work"], in: "home/.claude.json")
        let ready = AccountReadiness.of(configDir: home.path + "/.claude", folder: path("work"), skipsPermissions: false, home: home.path)
        XCTAssertEqual(ready.obstacles, [])
    }

    /// Each of these questions stands before the session: it would not open, and the move go back.
    func testAFolderAddedByAFlagIsAskedAboutToo() throws {
        try trust(["work"])
        func obstacles(_ added: String...) -> [AccountReadiness.Obstacle] {
            AccountReadiness.of(configDir: account.path, folder: path("work/harbor"), skipsPermissions: false, addedFolders: added, home: home.path).obstacles
        }
        XCTAssertEqual(obstacles("pier", path("work")), [])
        XCTAssertEqual(obstacles(path("home")), [.untrusted(folder: path("home"))])
    }

    func testTheProjectsOwnServersHaveToBeAnswered() throws {
        try trust(["work"])
        try write(["mcpServers": ["tides": ["command": "tides"], "gulls": ["command": "gulls"]]], to: "work/.mcp.json")
        XCTAssertEqual(readiness("work").obstacles, [.unansweredServers(["gulls", "tides"])])
        XCTAssertEqual(AccountReadiness.of(configDir: account.path, folder: path("work"), skipsPermissions: false, readsServers: false,
                                           home: home.path).obstacles, [])
        try trust(["work"], more: ["bypassPermissionsModeAccepted": true])
        XCTAssertEqual(readiness("work", skips: true).obstacles, [], "without permission prompts Claude Code does not ask")
        try FileManager.default.createDirectory(atPath: path("work/.claude"), withIntermediateDirectories: true)
        try write(["enabledMcpjsonServers": ["tides"], "disabledMcpjsonServers": ["gulls"]], to: "work/.claude/settings.local.json")
        XCTAssertEqual(readiness("work").obstacles, [])
        try write(["enableAllProjectMcpServers": true], to: "work/.claude/settings.local.json")
        XCTAssertEqual(readiness("work").obstacles, [])
    }

    /// Claude Code writes no record of the session while one of these stands.
    func testAQuestionThatCannotBeRuledOutIsNamed() throws {
        func questions(_ variable: String? = nil, previous: String? = nil) -> [AccountReadiness.Question] {
            AccountReadiness.of(configDir: account.path, folder: path("work"), skipsPermissions: false, codeMode: variable,
                                previous: previous.map(path), home: home.path).questions
        }
        try trust(["work"])
        XCTAssertEqual(questions(), [])
        XCTAssertEqual(questions("1").map { $0.words(as: "Spare") }, ["Claude Code asks as Spare whether to turn on Code Mode."
            + " Answer in the terminal within half a minute, or the session comes back."])
        try write(["env": ["CLAUDE_CODE_EXPERIMENTAL_CODE_MODE": "0"]], to: "account/settings.json")
        XCTAssertEqual(questions("1"), [], "off in one place is off")
        try write(["env": ["CLAUDE_CODE_EXPERIMENTAL_CODE_MODE": "1"]], to: "account/settings.json")
        XCTAssertEqual(questions(), [.codeMode])
        try trust(["work"], more: ["codeModeCaveatsAcceptedV1": true])
        XCTAssertEqual(questions(), [])

        func answer(_ account: String, _ keys: [String: Bool]) throws {
            let project = keys.merging(["hasTrustDialogAccepted": true]) { $1 }
            try write(["hasCompletedOnboarding": true, "projects": [path("work"): project], "codeModeCaveatsAcceptedV1": true], to: account + "/.claude.json")
        }
        let (approved, shown) = ("hasClaudeMdExternalIncludesApproved", "hasClaudeMdExternalIncludesWarningShown")
        try FileManager.default.createDirectory(atPath: path("old"), withIntermediateDirectories: true)
        try answer("old", [approved: true, shown: true])
        try answer("account", [approved: false, shown: false])
        XCTAssertEqual(questions(previous: "old"), [.imports])
        XCTAssertEqual(readiness("work").obstacles, [], "no reason to refuse")
        for given in [[approved: true, shown: true], [approved: false, shown: true]] {
            try answer("account", given)
            XCTAssertEqual(questions(previous: "old"), [], "answered, with yes or no")
        }
        try answer("account", [:])
        try answer("old", [approved: false, shown: true])
        XCTAssertEqual(questions(previous: "old"), [], "not imported there either")
    }

    func testNothingIsWrittenThere() throws {
        try trust([])
        let before = try Data(contentsOf: account.appendingPathComponent(".claude.json"))
        _ = readiness("work", skips: true)
        XCTAssertEqual(try Data(contentsOf: account.appendingPathComponent(".claude.json")), before)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: account.path), [".claude.json"])
    }

    func testAFolderThatIsALinkToNothingIsInTheWay() throws {
        let fm = FileManager.default, folder = path("work/harbor")
        try fm.createDirectory(atPath: account.path + "/projects", withIntermediateDirectories: true)
        let link = account.path + "/projects/" + ClaudeService.mangle(folder)
        try fm.createSymbolicLink(atPath: link, withDestinationPath: path("gone"))
        func isBroken() -> Bool {
            AccountReadiness.of(configDir: account.path, folder: folder, skipsPermissions: false, home: home.path).obstacles.contains(.brokenLink)
        }
        XCTAssertFalse(isBroken(), "an account that was never opened has that to say first")
        try Data(#"{"hasCompletedOnboarding":true}"#.utf8).write(to: account.appendingPathComponent(".claude.json"))
        XCTAssertTrue(isBroken())
        try fm.createDirectory(atPath: path("gone"), withIntermediateDirectories: true)
        XCTAssertFalse(isBroken())
    }
}
