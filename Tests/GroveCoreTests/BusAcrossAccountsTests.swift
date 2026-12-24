// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import XCTest
@testable import GroveCore

/// Two sessions of two accounts, each with the server Claude Code starts for it: nothing but the
/// user's home is common to them. Within one account Claude Code can do this itself.
final class BusAcrossAccountsTests: XCTestCase {
    private var home: McpHome!
    private var claudes: [Process] = []

    override func setUpWithError() throws {
        home = try McpHome()
        // Whether two sessions may write to each other unasked depends on what each may do, not here.
        try McpSwitches(folder: home.brow).setCrossesModes(true)
    }

    override func tearDown() {
        for claude in claudes { claude.terminate() }
        claudes = []
        home = nil
    }

    /// A session of its own account, in the environment that account's Claude Code gives its servers.
    private func server(_ account: String, session: String, folder: String) throws -> McpServer {
        let dir = try home.account(account, org: "org-" + account)
        let claude = Process()
        claude.executableURL = URL(fileURLWithPath: "/bin/sleep")
        claude.arguments = ["600"]
        try claude.run()
        claudes.append(claude)
        let pid = claude.processIdentifier
        try home.write(["pid": Int(pid), "sessionId": session, "cwd": "/tmp/" + folder], to: "\(dir)/sessions/\(pid).json")
        return McpServer(context: McpContext(
            home: home.home, browFolder: home.brow,
            environment: ["CLAUDE_CONFIG_DIR": dir, "CLAUDE_CODE_SESSION_ID": session, "CLAUDE_CODE_ENTRYPOINT": "cli"],
            parent: { pid }, timeZone: TimeZone(secondsFromGMT: 0)!, captures: FileStatuslineCaptures(home: home.home)))
    }

    private func list(_ answer: [String: Any], _ key: String) -> [[String: Any]] { answer.structured[key] as? [[String: Any]] ?? [] }

    func testTheySeeEachOtherTalkAndTakeTurns() throws {
        let shop = try server("work", session: "shop-1", folder: "acme-shop")
        let media = try server("personal", session: "media-1", folder: "media-upload")

        XCTAssertEqual(list(shop.call("around"), "sessions").map { $0["name"] as? String }, ["media-upload"])
        XCTAssertEqual(list(media.call("around"), "sessions").map { $0["name"] as? String }, ["acme-shop"])

        // One thing, two accounts: the second one waits, and knows for whom.
        let turn: [String: Any] = ["thing": "staging", "minutes": 20, "for": "full e2e", "about": "one deploy at a time"]
        _ = shop.call("reserve", turn)
        _ = media.call("reserve", turn)
        let staging = list(media.call("around"), "things").first
        XCTAssertEqual(staging?["held_by"] as? String, "acme-shop")
        XCTAssertEqual(staging?["in_line"] as? [String], ["media-upload"])

        // A question, and its answer.
        let asked = media.call("send", ["to": "acme-shop", "text": "How long will the run take?", "asks": true])
        XCTAssertNotEqual(asked["isError"] as? Bool, true, asked.text)
        let question = try XCTUnwrap(list(shop.call("around"), "messages").first)
        XCTAssertEqual(question["from"] as? String, "media-upload")
        XCTAssertEqual(question["text"] as? String, "How long will the run take?")
        let answered = shop.call("send", ["to": "media-upload", "text": "Ten more minutes.", "answers": try XCTUnwrap(question["id"])])
        XCTAssertNotEqual(answered["isError"] as? Bool, true, answered.text)
        XCTAssertEqual(list(media.call("around"), "messages").map { $0["text"] as? String }, ["Ten more minutes."])

        // Given back, it is the other account's.
        _ = shop.call("release", ["thing": "staging"])
        _ = media.call("reserve", turn)
        XCTAssertEqual(list(shop.call("around"), "things").first?["held_by"] as? String, "media-upload")
    }
}
