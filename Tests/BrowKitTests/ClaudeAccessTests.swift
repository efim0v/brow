// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import AppKit
import GroveCore
import SwiftUI
import XCTest
@testable import BrowKit

/// Accounts that say what a test wants them to, and write down what was asked of them.
private final class MadeUpPlugin: ClaudePluginInstalling, @unchecked Sendable {
    private let lock = NSLock()
    private var states: [String: ClaudePlugin.State]
    private var log: [String] = []
    private var busy = 0
    let refuses: Set<String>

    init(_ states: [String: ClaudePlugin.State] = [:], refuses: Set<String> = []) { (self.states, self.refuses) = (states, refuses) }

    var calls: [String] { lock.withLock { let calls = log; log = []; return calls } }

    private func turn(_ verb: String, _ dir: String, _ change: (ClaudePlugin.State) -> ClaudePlugin.State) async throws -> ClaudePlugin.State {
        XCTAssertFalse(Thread.isMainThread)
        lock.withLock { log.append("\(verb) \(dir)"); busy += 1; XCTAssertEqual(busy, 1, "one Claude Code at a time") }
        defer { lock.withLock { busy -= 1 } }
        await Task.yield()
        if verb != "state", refuses.contains(dir) { throw ClaudePlugin.Failure.refused("Claude Code said: disk is full") }
        return lock.withLock { let next = change(states[dir] ?? .missing); states[dir] = next; return next }
    }

    func state(configDir: String) async throws -> ClaudePlugin.State { try await turn("state", configDir) { $0 } }
    func install(configDir: String) async throws -> ClaudePlugin.State { try await turn("install", configDir) { $0 == .switchedOff ? $0 : .inStep } }
    func uninstall(configDir: String) async throws { _ = try await turn("uninstall", configDir) { _ in .missing } }
}

@MainActor
final class ClaudeAccessTests: XCTestCase {
    private var switches: McpSwitches!

    override func setUp() async throws { switches = McpSwitches(folder: try Fixture.tempDir("claude-access").path) }

    private func access(_ plugin: MadeUpPlugin) -> ClaudeAccess { ClaudeAccess(switches: switches, plugin: { plugin }) }

    func testNothingRunsUntilTheUserHasSaidSo() async {
        let plugin = MadeUpPlugin()
        let access = access(plugin)
        access.keep(["/a", "/b"])
        access.refresh()
        await access.settle()
        XCTAssertFalse(access.isOn)
        XCTAssertEqual(plugin.calls, [])
    }

    func testMessagesAreDeletedNow() async throws {
        let access = access(MadeUpPlugin())
        let nothing = await access.deleteMessages()
        XCTAssertTrue(nothing)
        XCTAssertFalse(FileManager.default.fileExists(atPath: switches.folder.database.path), "no store is made for it")
        // No folder of that name can be: what the store says is passed on.
        try FileManager.default.createDirectory(at: switches.folder.database, withIntermediateDirectories: true)
        let broken = await access.deleteMessages()
        XCTAssertFalse(broken)
        XCTAssertTrue(access.problem?.hasPrefix("Brow could not delete the messages: ") ?? false)
    }

    func testOnAndOffForEveryAccount() async {
        let plugin = MadeUpPlugin(["/off": .switchedOff], refuses: ["/full"])
        let access = access(plugin)
        access.keep(["/a", "/full", "/off"])
        access.turn(on: true)
        XCTAssertEqual(access.statuses["/a"], .working)
        await access.settle()
        XCTAssertEqual(plugin.calls, ["install /a", "install /full", "install /off"], "one that fails does not stop the next")
        XCTAssertEqual(access.statuses, ["/a": .known(.inStep), "/full": .failed("Claude Code said: disk is full"), "/off": .known(.switchedOff)])

        access.turn(on: false)
        await access.settle()
        XCTAssertEqual(plugin.calls, ["uninstall /a", "uninstall /full", "uninstall /off"])
        XCTAssertNil(switches.account("/a"), "as if never seen")
    }

    /// The next launch, with the switch on.
    func testALaunchLooksAndAddsOnlyWhatIsNew() async throws {
        try switches.letClaudeIn(true)
        for (dir, isIn) in [("/a", true), ("/gone", true), ("/out", false)] { try switches.set(account: dir, isIn) }
        let plugin = MadeUpPlugin(["/a": .inStep])
        let access = access(plugin)
        access.keep(["/a", "/gone", "/out", "/new"])
        access.keep(["/a", "/gone", "/out", "/new"])
        await access.settle()
        XCTAssertEqual(plugin.calls, ["state /a", "state /gone", "install /new"])
        XCTAssertFalse(access.isTicked(["/gone"]), "the user took it out in Claude Code: it is not put back")
        XCTAssertFalse(access.isTicked(["/a", "/out"]))
        XCTAssertTrue(access.isTicked(["/a", "/new"]))

        access.tick(["/gone"], true)
        access.tick(["/a"], false)
        await access.settle()
        XCTAssertEqual(plugin.calls, ["install /gone", "uninstall /a"])
        XCTAssertEqual([switches.account("/gone"), switches.account("/a")], [true, false])
    }

    func testALaunchRepairsWhatNoLongerWorks() async throws {
        try switches.letClaudeIn(true)
        for dir in ["/broken", "/old", "/off"] { try switches.set(account: dir, true) }
        let plugin = MadeUpPlugin(["/broken": .broken("cache-miss"), "/old": .otherVersion("0.6.0"), "/off": .switchedOff])
        let access = access(plugin)
        access.keep(["/broken", "/old", "/off"])
        await access.settle()
        XCTAssertEqual(plugin.calls, ["state /broken", "install /broken", "state /old", "install /old", "state /off"])
        XCTAssertEqual(access.statuses, ["/broken": .known(.inStep), "/old": .known(.inStep), "/off": .known(.switchedOff)])
    }

    /// It could not be taken out while the account's disk was full; the next launch does it.
    func testWhatCouldNotBeTakenOutIsTriedAgain() async throws {
        try switches.set(account: "/a", true)
        try switches.letClaudeIn(false)
        let plugin = MadeUpPlugin(["/a": .inStep])
        let access = access(plugin)
        access.keep(["/a", "/never"])
        await access.settle()
        XCTAssertEqual(plugin.calls, ["uninstall /a"])
    }

    func testAChangeOfMindWhileOthersAreAtWork() async {
        let plugin = MadeUpPlugin()
        let access = access(plugin)
        access.keep(["/a", "/b"])
        access.turn(on: true)
        access.turn(on: false)
        await access.settle()
        XCTAssertEqual(plugin.calls, ["uninstall /a", "uninstall /b"])
        XCTAssertEqual(access.statuses, ["/a": .known(.missing), "/b": .known(.missing)])
    }

    func testACopyWithoutThePluginSaysSo() {
        let access = ClaudeAccess(switches: switches, isReady: { false }, plugin: { MadeUpPlugin() })
        access.turn(on: true)
        XCTAssertFalse(access.isOn)
        XCTAssertNotNil(access.problem)
    }

    func testAnAccountsLineSaysWhatMattersMost() {
        XCTAssertEqual(ClaudeSettingsTab.line([.known(.inStep)], isTicked: true).short, "Ready")
        XCTAssertEqual(ClaudeSettingsTab.line([.known(.inStep), .failed("full")], isTicked: true),
                       .init(short: "Not added", long: "full", canTryAgain: true), "one folder of two")
        XCTAssertTrue(ClaudeSettingsTab.line([.failed("full"), .working], isTicked: true).isWorking)
        XCTAssertEqual(ClaudeSettingsTab.line([nil, .known(.missing)], isTicked: false), .init())
    }

    func testRenderTheTab() throws {
        guard let dir = ProcessInfo.processInfo.environment["CLAUDE_RENDERS_DIR"], !dir.isEmpty else { throw XCTSkip("set CLAUDE_RENDERS_DIR") }
        let store = try MadeUpLimits.store(now: Date(), appDir: try Fixture.tempDir("claude-render").path)
        let folders = store.allRows.map(\.account.configDir)
        let access = access(MadeUpPlugin())
        func render(_ name: String, _ appearance: NSAppearance.Name = .darkAqua) throws {
            try RenderKit.renderInWindow(ClaudeSettingsTab(access: access, store: store, groups: Set(McpGroup.allCases)).frame(width: 620, height: 640).padding(),
                                         appearance: appearance, to: URL(fileURLWithPath: dir).appendingPathComponent(name))
        }
        try render("claude-off.png")
        try switches.letClaudeIn(true)
        access.preview(folders: folders, statuses: Dictionary(uniqueKeysWithValues: folders.map { ($0, .known(.inStep)) }))
        try render("claude-on.png")
        try render("claude-on-light.png", .aqua)
        try switches.set(account: folders[1], false)
        try switches.set(.messages, on: false)
        access.preview(folders: folders, statuses: [
            folders[0]: .known(.switchedOff), folders[1]: .working,
            folders[2]: .failed(ClaudePlugin.Failure.tooOld("2.1.280").errorDescription ?? "")])
        try render("claude-trouble.png")
    }
}
