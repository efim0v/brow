// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import XCTest
@testable import GroveCore

/// Whose a session is, and when it was last active, when neither its folder nor the
/// file's date can say: a workspace shared between accounts, and a Claude Code that
/// writes to a transcript just by opening it.
final class SessionOwnerTests: XCTestCase {
    private let fm = FileManager.default
    private let cwd = "/Users/demo/Code/harbor"
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private var root: URL!
    private var home: AccountConfig!
    private var work: AccountConfig!

    override func setUpWithError() throws {
        root = try Fixture.tempDir("session-owner")
        home = try account("home", login: "acc-home")
        work = try account("work", login: "acc-work")
    }

    private func account(_ name: String, login: String) throws -> AccountConfig {
        let dir = root.appendingPathComponent(name)
        try fm.createDirectory(at: dir.appendingPathComponent("projects"), withIntermediateDirectories: true)
        try Data(#"{"oauthAccount":{"accountUuid":"\#(login)","organizationUuid":"org-\#(login)"}}"#.utf8)
            .write(to: dir.appendingPathComponent(".claude.json"))
        return AccountConfig(name: name, configDir: dir.path)
    }

    private func folder(_ account: AccountConfig) -> String {
        account.configDir + "/projects/" + ClaudeService.mangle(cwd)
    }

    /// `work`'s workspace is a link into `home`'s, as the shared store makes it.
    private func share() throws {
        try SharedSessionStore().ensureWorkspaceLinked(accountDir: work.configDir, canonicalDir: home.configDir,
                                                       mangledCwd: ClaudeService.mangle(cwd))
    }

    private func write(_ id: String, owners: [String], in account: AccountConfig,
                       said: TimeInterval, touched: TimeInterval) throws {
        let at = ISO8601DateFormatter().string(from: now.addingTimeInterval(said))
        var lines = [#"{"type":"user","cwd":"\#(cwd)","timestamp":"\#(at)","message":{"role":"user","content":"go"}}"#]
        lines += owners.map { #"{"type":"session-owner","accountUuid":"\#($0)","organizationUuid":"org-\#($0)","via":"login"}"# }
        try fm.createDirectory(atPath: folder(account), withIntermediateDirectories: true)
        let path = folder(account) + "/" + id + ".jsonl"
        try Data((lines.joined(separator: "\n") + "\n").utf8).write(to: URL(fileURLWithPath: path))
        try fm.setAttributes([.modificationDate: now.addingTimeInterval(touched)], ofItemAtPath: path)
    }

    private func names(_ sessions: [ClaudeSession]) -> [String: String] {
        Dictionary(sessions.map { ($0.id, $0.accountName) }, uniquingKeysWith: { a, _ in a })
    }

    func testASharedSessionIsItsOwnersInEveryListing() throws {
        try write("s-work", owners: ["acc-home", "acc-work"], in: home, said: -60, touched: -60)
        try write("s-home", owners: ["acc-home"], in: home, said: -120, touched: -120)
        try share()
        let claude = ClaudeService()
        let accounts = [home!, work!]
        let expected = ["s-work": "work", "s-home": "home"]
        XCTAssertEqual(names(claude.allRecentSessions(accounts: accounts, limit: 9, sinceDays: 7, now: now)), expected)
        XCTAssertEqual(names(claude.recentSessions(underRoots: [cwd], accounts: accounts, limit: 9)), expected)
        let here = claude.sessions(for: cwd, accounts: accounts)
        XCTAssertEqual(here.map(\.id), ["s-work", "s-home"], "each once, though both accounts reach it")
        XCTAssertEqual(names(here), expected)
        XCTAssertEqual(claude.session(id: "s-work", cwd: cwd, accounts: accounts)?.accountName, "work")
    }

    func testTheFolderDecidesWhenTheOwnerCannot() throws {
        try write("s-unknown", owners: ["acc-gone"], in: home, said: -60, touched: -60)
        try write("s-old", owners: [], in: home, said: -60, touched: -60)
        // `work` owns it but does not reach the folder: it could not resume it.
        try write("s-apart", owners: ["acc-work"], in: home, said: -60, touched: -60)
        let rows = ClaudeService().allRecentSessions(accounts: [home, work], limit: 9, sinceDays: 7, now: now)
        XCTAssertEqual(names(rows), ["s-unknown": "home", "s-old": "home", "s-apart": "home"])
    }

    func testAnAccountSignedInAgainIsReadAgain() throws {
        try write("s", owners: ["acc-new"], in: home, said: -60, touched: -60)
        try share()
        let claude = ClaudeService()
        XCTAssertEqual(claude.session(id: "s", cwd: cwd, accounts: [home, work])?.accountName, "home")
        _ = try account("work", login: "acc-new-longer").configDir
        _ = try account("work", login: "acc-new")
        XCTAssertEqual(claude.session(id: "s", cwd: cwd, accounts: [home, work])?.accountName, "work")
    }

    /// Opened today, last used days ago: neither first in the list, nor in place of a
    /// session that was used since, nor inside a window it is out of.
    func testATouchedFileIsNotANewSession() throws {
        try write("s-touched", owners: [], in: home, said: -3 * 86_400, touched: -1)
        try write("s-ancient", owners: [], in: home, said: -30 * 86_400, touched: -2)
        try write("s-recent", owners: [], in: home, said: -3_600, touched: -3_600)
        try write("s-older", owners: [], in: home, said: -7_200, touched: -7_200)
        let claude = ClaudeService()
        let all = claude.allRecentSessions(accounts: [home], limit: 9, sinceDays: 7, now: now)
        XCTAssertEqual(all.map(\.id), ["s-recent", "s-older", "s-touched"])
        XCTAssertEqual(all.last?.lastActivity, now.addingTimeInterval(-3 * 86_400))
        XCTAssertEqual(claude.allRecentSessions(accounts: [home], limit: 1, sinceDays: 7, now: now).map(\.id), ["s-recent"])
        let listing = claude.sessionListing(underRoots: [cwd], accounts: [home], limit: 2)
        XCTAssertEqual(listing.sessions.map(\.id), ["s-recent", "s-older"])
        XCTAssertEqual(listing.total, 4)
    }
}
