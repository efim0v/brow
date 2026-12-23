// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import XCTest
@testable import GroveCore

/// grove#10: the pickers offer Claude Code's aliases, which never go stale, its own list of
/// versions, and any id.
final class ModelCatalogTests: XCTestCase {
    private let builtIn = ModelCatalog.builtIn

    // MARK: - The list in this build

    func testTheAliasesComeFirstAndSayWhatTheyMeanNow() {
        XCTAssertEqual(builtIn.aliases.map { builtIn.label($0.name) },
                       ["Opus, now 5.6", "Fable, now 5.2", "Sonnet, now 5.6", "Haiku, now 5.5"])
        for alias in builtIn.aliases { XCTAssertNotNil(builtIn.models.first { $0.id == alias.target }, alias.name) }
    }

    /// Ids and defaults as Claude Code 2.1.355 has them.
    func testEveryModelTakesTheLevelsClaudeCodeGivesIt() {
        XCTAssertEqual(builtIn.model("opus")?.defaultEffort, "medium")
        XCTAssertEqual(builtIn.model("claude-opus-4-8")?.defaultEffort, "high")
        XCTAssertEqual(builtIn.model("claude-opus-4-7")?.defaultEffort, "xhigh")
        XCTAssertEqual(builtIn.model("claude-opus-4-6[1m]")?.efforts, ["low", "medium", "high", "max"])
        XCTAssertEqual(builtIn.model("claude-haiku-4-5-20251001")?.efforts, [], "no effort at all")
        for model in builtIn.models {
            XCTAssertTrue(Set(model.efforts).isSubset(of: ClaudeService.effortLevels), model.id)
            XCTAssertEqual(model.defaultEffort.map(model.efforts.contains) ?? model.efforts.isEmpty, true, model.id)
        }
    }

    func testAValueTheListsDoNotKnowIsCustomAndShownAsItIs() {
        XCTAssertFalse(builtIn.isCustom("opus"))
        XCTAssertFalse(builtIn.isCustom("claude-opus-4-8"))
        XCTAssertTrue(builtIn.isCustom("claude-opus-6-0"))
        XCTAssertEqual(builtIn.label("claude-opus-4-8"), "Opus 4.8")
        XCTAssertEqual(builtIn.label("claude-opus-4-8-20260101"), "Opus 4.8", "with a date after it, the same model")
        XCTAssertEqual(builtIn.label("claude-opus-4-6[1m]"), "claude-opus-4-6[1m]", "the long context is part of the choice")
        XCTAssertEqual(builtIn.label("claude-opus-6-0"), "claude-opus-6-0")
        XCTAssertNil(builtIn.model("claude-opus-6-0"))
    }

    func testANewerModelIsOfTheSameFamily() {
        XCTAssertEqual(builtIn.newer(than: "claude-opus-4-8")?.id, "claude-opus-5-6")
        XCTAssertEqual(builtIn.newer(than: "claude-sonnet-5")?.id, "claude-sonnet-5-6")
        XCTAssertEqual(builtIn.newer(than: "claude-opus-4-6[1m]")?.id, "claude-opus-5-6")
        XCTAssertEqual(builtIn.newer(than: "claude-haiku-4-5-20251001")?.id, "claude-haiku-5-5")
        XCTAssertEqual(builtIn.newer(than: "claude-opus-4-1")?.id, "claude-opus-5-6", "one no longer listed")
        for value in ["claude-opus-5-6", "opus", "claude-opus-6", "claude-3-5-sonnet-20241022", "my-model", ""] {
            XCTAssertNil(builtIn.newer(than: value), value)
        }
    }

    // MARK: - Claude Code's list

    /// An account folder with a list in it.
    private func folder(_ name: String, fetchedAt: Double, _ config: String, file: String = "org-abc-cc.json") throws -> String {
        let dir = try Fixture.tempDir("catalog-\(name)").path
        try FileManager.default.createDirectory(atPath: dir + "/cache/model-catalog", withIntermediateDirectories: true)
        try #"{"version":2,"fetchedAt":\#(fetchedAt),"staleAt":1,"catalog":{"config":\#(config)}}"#
            .write(toFile: dir + "/cache/model-catalog/" + file, atomically: true, encoding: .utf8)
        return dir
    }

    private let next = #"""
        {"models":[
          {"id":"claude-opus-6","name":"Opus 6","section":"main","min_claude_code_version":"2.1.290",
           "runtime":{"family":"opus","effort_levels":["max","low","ultracode","high"],"default_effort":"high"}},
          {"id":"claude-opus-7","name":"Opus 7","section":"main","min_claude_code_version":"2.2.0","runtime":{}},
          {"id":"claude-sonnet-4-6","name":"Sonnet 4.6","section":"deprecated"},
          {"id":"claude-fable-4","name":"Fable 4","section":"overflow","disabled":true},
          {"id":"claude-haiku-9","runtime":{"family":"haiku"}},
          {"id":"--flag","name":"Not an id"},
          {"name":"No id"}],
         "provider_alias_targets":{"opus":{"default":"claude-opus-6"},"sonnet":"odd"}}
        """#

    func testTheNewestListOfAllTheAccountsIsRead() throws {
        let old = try folder("old", fetchedAt: 100, #"{"models":[{"id":"claude-opus-1","name":"Opus 1"}]}"#)
        let new = try folder("new", fetchedAt: 200, next)
        let catalog = ModelCatalog.load(configDirs: [new, old, "/nowhere"], installed: "2.1.355")
        XCTAssertEqual(catalog.models.map(\.id), ["claude-opus-6", "claude-haiku-9"],
                       "not the withdrawn ones, nor one a newer Claude Code is needed for")
        XCTAssertEqual(catalog.model("opus")?.efforts, ["low", "high", "max"], "the CLI's levels in its order, never ultracode")
        XCTAssertEqual(catalog.model("opus")?.defaultEffort, "high")
        XCTAssertEqual(catalog.label("opus"), "Opus, now 6")
        XCTAssertEqual(catalog.label("sonnet"), "Sonnet", "nothing is said of a model the list does not have")
        XCTAssertEqual(catalog.label("claude-haiku-9"), "claude-haiku-9")
        XCTAssertEqual(ModelCatalog.load(configDirs: [new], installed: nil).models.map(\.id),
                       ["claude-opus-6", "claude-opus-7", "claude-haiku-9"], "an unknown version hides nothing")
    }

    /// A key renamed in an undocumented file must not take every model's effort away.
    func testAListThatSaysNothingOfEffortsLeavesTheBuiltInOnes() throws {
        let renamed = try folder("renamed", fetchedAt: 100, #"""
            {"models":[
              {"id":"claude-opus-4-6","name":"Opus 4.6","runtime":{"family":"opus","efforts":["low"]}},
              {"id":"claude-haiku-4-5-20251001","name":"Haiku 4.5","runtime":{"family":"haiku"}},
              {"id":"claude-opus-6","name":"Opus 6","runtime":{"family":"opus","efforts":["low"]}}]}
            """#)
        let catalog = ModelCatalog.load(configDirs: [renamed], installed: nil)
        XCTAssertEqual(catalog.models.map(\.efforts),
                       [["low", "medium", "high", "max"], [], ClaudeService.effortLevels])
        XCTAssertEqual(catalog.models.map(\.defaultEffort), ["high", nil, nil])
    }

    func testAnythingUnreadableLeavesTheBuiltInList() throws {
        XCTAssertEqual(ModelCatalog.load(configDirs: [], installed: nil), builtIn)
        for config in [#"{"models":[]}"#, #"{"models":"soon"}"#, "[]", "{"] {
            XCTAssertEqual(ModelCatalog.load(configDirs: [try folder("bad", fetchedAt: 300, config)], installed: nil), builtIn, config)
        }
        let badges = try folder("badges", fetchedAt: 300, next, file: "org-abc-cc.badges.json")
        XCTAssertEqual(ModelCatalog.load(configDirs: [badges], installed: nil), builtIn)
        // A bad file does not hide a good one.
        let good = try folder("good", fetchedAt: 10, next)
        let bad = try folder("bad", fetchedAt: 300, #"{"models":[]}"#)
        XCTAssertEqual(ModelCatalog.load(configDirs: [bad, good], installed: nil).models.first?.id, "claude-opus-6")
    }

    func testTheInstalledVersionIsReadOffTheBinarysPlace() throws {
        let root = try Fixture.tempDir("claude-version").path
        let before = ClaudeService.claudeCandidatePaths
        defer { ClaudeService.claudeCandidatePaths = before }
        for (index, place) in ["versions/2.1.355", "bundles/2.1.355@ab12.cd34/claude.app/Contents/MacOS/claude"].enumerated() {
            let real = root + "/" + place, link = root + "/claude\(index)"
            try FileManager.default.createDirectory(atPath: (real as NSString).deletingLastPathComponent,
                                                    withIntermediateDirectories: true)
            XCTAssertTrue(FileManager.default.createFile(atPath: real, contents: Data(),
                                                         attributes: [.posixPermissions: 0o755]))
            try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: real)
            ClaudeService.claudeCandidatePaths = [link]
            XCTAssertEqual(ClaudeService.installedVersion(), "2.1.355", place)
        }
        ClaudeService.claudeCandidatePaths = []
        XCTAssertNil(ClaudeService.installedVersion())
    }

    // MARK: - A typed id

    func testATypedIdIsTrimmedAndMustLookLikeOne() {
        XCTAssertEqual(ModelCatalog.customID("  claude-sonnet-5  \n"), "claude-sonnet-5")
        XCTAssertEqual(ModelCatalog.customID("sonnet[1m]"), "sonnet[1m]")
        XCTAssertNil(ModelCatalog.customID("   "))
        XCTAssertNil(ModelCatalog.customID("claude opus"), "whitespace inside is not an id")
        XCTAssertNil(ModelCatalog.customID("--dangerously-skip-permissions"), "a flag is not an id")
    }

    /// Whatever the picker hands over reaches `claude` as one quoted argument.
    func testAnyIdReachesTheLaunchCommandQuoted() {
        let account = AccountConfig(name: "w", configDir: "/tmp/w-model")
        let command = ClaudeService.launchCommand(account: account, model: "sonnet[1m]")
        XCTAssertTrue(command.hasSuffix(" --model 'sonnet[1m]'"), command)
    }
}
