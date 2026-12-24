// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import XCTest
@testable import GroveCore

/// `around`, `send`, `reserve` and `release`: what an agent gives and gets.
final class BusToolsTests: XCTestCase {
    private var mac: BusFixture!
    private var bus: Bus!
    private var open: [BusTools.Neighbour] = []

    override func setUpWithError() throws {
        mac = try BusFixture()
        bus = try mac.bus()
        open = []
    }

    override func tearDown() {
        bus = nil
        mac = nil
    }

    /// Opens a session that has ended a turn. `hears`: somebody sits by it.
    private func session(_ id: String, folder: String, status: RegisteredSession.Status = .idle, hears: Bool = true, isInTerminal: Bool = true) throws -> Asker {
        let asker = mac.session(id, folder: folder)
        try bus.noteMode(of: asker, in: "default")
        if hears { XCTAssertEqual(try bus.takePost(by: XCTUnwrap(asker.process), as: mac.process()), .active) }
        open.append(.init(asker: asker, status: status, isInTerminal: isInTerminal))
        return asker
    }

    private func call(_ tool: BusTools.Tool, _ input: [String: Any] = [:], by asker: Asker, isAgent: Bool = false,
                      afterTurn: AfterTurn = .woken) throws -> [String: Any] {
        let tools = BusTools(bus: bus, asker: asker, timeZone: TimeZone(secondsFromGMT: 0)!, neighbours: { [open] in open }, isAgent: isAgent, afterTurn: afterTurn)
        return try tools.call(tool, XCTUnwrap(JSONSerialization.jsonObject(with: JSONSerialization.data(withJSONObject: input)) as? [String: Any]))
    }

    private func json(_ object: Any) throws -> String {
        String(decoding: try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes]), as: UTF8.self)
    }

    /// Without what is said in words, and tested by itself.
    private func plain(_ output: [String: Any]) -> [String: Any] { output.filter { !["rule", "say"].contains($0.key) } }

    private func assertRefused(_ part: String, _ tool: BusTools.Tool, _ input: [String: Any], by asker: Asker, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try call(tool, input, by: asker), file: file, line: line) {
            XCTAssertTrue($0.localizedDescription.contains(part), $0.localizedDescription, file: file, line: line)
        }
    }

    private let staging: [String: Any] = ["thing": "staging", "minutes": 40, "for": "full e2e", "about": "one deploy at a time"]

    // The clock of the made-up Mac begins at 2026-09-21 14:13:20 UTC.

    func testAroundWithNobodyThere() throws {
        let media = try session("media-1", folder: "media-upload")
        XCTAssertEqual(try json(call(.around, by: media)), #"{"sessions":[],"you":"media-upload"}"#)
    }

    func testAroundSaysWhoDoesWhatAndWhoHasWhat() throws {
        let media = try session("media-1", folder: "media-upload")
        let shop = try session("shop-1", folder: "checkout-redesign", status: .busy)
        _ = try session("docs-1", folder: "docs", hears: false)
        try bus.store.say([.init(key: "a", title: "Old", done: true), .init(key: "b", title: "New checkout", percent: 40)], from: shop, now: mac.date)
        _ = try call(.reserve, staging, by: shop)
        _ = try call(.reserve, ["thing": "staging", "minutes": 5, "for": "deploy"], by: media)
        let around = try call(.around, by: media)
        XCTAssertEqual(try json(around["sessions"]!), #"[{"doing":"working: New checkout, 40 %","hears":true,"name":"checkout-redesign","project":"checkout-redesign"},"#
            + #"{"doing":"idle","hears":false,"name":"docs","project":"docs","why":"not until it has finished a turn"}]"#)
        XCTAssertEqual(try json(around["things"]!), #"[{"about":"one deploy at a time","for":"full e2e","held_by":"checkout-redesign","in_line":["media-upload"],"name":"staging","until":"14:53"}]"#)
        XCTAssertEqual(try json(around["waiting_for"]!), #"[{"about":"14:53","place":1,"thing":"staging"}]"#)
        XCTAssertNil(around["messages"])
        XCTAssertEqual(around["rule"] as? String, BusTools.rule, "whose words `for` and `doing` are")

        let one = try call(.around, ["thing": "Staging"], by: media)
        XCTAssertNil(one["sessions"])
        assertRefused("Nobody has used “stagin” so far. Known: staging.", .around, ["thing": "stagin"], by: media)
        assertRefused("`around` has no field `everything`", .around, ["everything": true], by: media)
    }

    func testAMessageAndItsAnswer() throws {
        let media = try session("media-1", folder: "media-upload")
        let sync = try session("sync-1", folder: "offline-sync")
        let sent = try call(.send, ["to": "offline-sync", "text": "Is the schema final?", "asks": true, "answer_within": 20], by: media)
        XCTAssertEqual(sent["read"] as? String, "now")
        XCTAssertEqual(sent["id"] as? String, "m-1")
        XCTAssertTrue((sent["say"] as? String ?? "").contains("Do not poll"))

        let around = try call(.around, by: sync)
        XCTAssertEqual(try json(around["messages"]!), #"[{"answer_by":"14:33","asks":true,"at":"14:13","from":"media-upload","id":"m-1","text":"Is the schema final?"}]"#)
        XCTAssertEqual(around["rule"] as? String, BusTools.rule)
        XCTAssertNil(around["news"], "the messages are the news")

        let answer = try call(.send, ["to": "media-upload", "text": "Yes.", "answers": "m-1"], by: sync)
        XCTAssertEqual(try json(answer), #"{"read":"now","sent":true}"#)
        XCTAssertEqual(try json(call(.around, by: media)["messages"]!), #"[{"answers":"m-1","at":"14:13","from":"offline-sync","id":"m-2","text":"Yes."}]"#)
        _ = try call(.send, ["to": "media-upload", "text": "May I drop the old table?", "asks": true], by: sync)
        _ = try call(.around, by: media)
        XCTAssertEqual(try json(call(.send, ["to": "offline-sync", "text": "Yes, drop it."], by: media)), #"{"answers":"m-3","read":"now","sent":true}"#,
                       "said without `answers`, and it is told how that was taken")
        assertRefused("`asks` is true or false", .send, ["to": "docs", "text": "x", "asks": "yes"], by: media)
        assertRefused("No session is called “docs”", .send, ["to": "docs", "text": "x"], by: media)
    }

    func testWhenItIsRead() throws {
        let media = try session("media-1", folder: "media-upload")
        let sync = try session("sync-1", folder: "offline-sync")
        func read(_ text: String, asks: Bool = false) throws -> String? {
            try call(.send, ["to": "offline-sync", "text": text, "asks": asks], by: media)["read"] as? String
        }
        XCTAssertEqual(try read("A note"), "when it is woken for something else, or calls a tool of Brow")
        open[1].status = .busy
        XCTAssertEqual(try read("Another"), "now")
        mac.fill(hours: 1)
        XCTAssertEqual(try read("A question?", asks: true), "after its reset 15:13")
        mac.fill(hours: 0)
        try bus.noteMode(of: sync, in: "bypassPermissions")
        XCTAssertEqual(try read("May I?", asks: true), "when the user lets it through")
        try bus.noteMode(of: sync, in: "default")
        mac.close(sync)
        open.removeLast()
        XCTAssertEqual(try read("Are you there?", asks: true), "when it opens")
        open.append(.init(asker: mac.session("sync-1", folder: "offline-sync"), status: .idle))
        try bus.noteMode(of: open[1].asker, in: "default")
        XCTAssertEqual(try read("And now?", asks: true), "when it calls a tool of Brow", "nobody sits by the new process yet")
    }

    func testNoAnswer() throws {
        let media = try session("media-1", folder: "media-upload")
        let sync = try session("sync-1", folder: "offline-sync")
        for text in ["One?", "Two?"] { _ = try call(.send, ["to": "offline-sync", "text": text, "asks": true], by: media) }
        try bus.noteMode(of: sync, in: "bypassPermissions")
        _ = try bus.look()
        XCTAssertTrue(try bus.drop("m-2"))
        try bus.noteMode(of: sync, in: "default")
        mac.pass(minutes: 31)
        XCTAssertEqual(try json(call(.around, by: media)["no_answer"]!), #"[{"id":"m-1","it_is":"idle","to":"offline-sync"},"#
            + #"{"id":"m-2","it_is":"idle","to":"offline-sync","why":"the user did not let it through"}]"#)
        XCTAssertNil(try call(.around, by: media)["no_answer"])
        // Nobody has decided about this one.
        try bus.noteMode(of: sync, in: "bypassPermissions")
        _ = try call(.send, ["to": "offline-sync", "text": "Three?", "asks": true], by: media)
        mac.pass(minutes: 31)
        XCTAssertEqual(try json(call(.around, by: media)["no_answer"]!), #"[{"id":"m-3","it_is":"idle","to":"offline-sync","#
            + #""why":"the user has not let it through yet; if they do, you still get the answer"}]"#)
    }

    func testReserveWaitAndRelease() throws {
        let media = try session("media-1", folder: "media-upload")
        let shop = try session("shop-1", folder: "checkout-redesign")
        assertRefused("Nobody has used “staging” so far.", .reserve, ["thing": "staging", "minutes": 5, "for": "e2e"], by: shop)
        assertRefused("Say `thing`", .reserve, ["for": "e2e"], by: shop)
        XCTAssertEqual(try json(plain(call(.reserve, staging, by: shop))), #"{"about":"one deploy at a time","held":true,"until":"14:53"}"#)
        let wait = try call(.reserve, ["thing": "staging", "minutes": 5, "for": "deploy"], by: media)
        XCTAssertEqual(try json(plain(wait)), #"{"for":"full e2e","held":false,"held_by":"checkout-redesign","place":1,"until":"14:53","your_turn_about":"14:53"}"#)
        XCTAssertTrue((wait["say"] as? String ?? "").contains("is woken when it is your turn"))
        XCTAssertEqual(wait["rule"] as? String, BusTools.rule)
        // Whoever reads only the first word must not take it for a turn.
        let yours = try call(.reserve, staging, by: shop)
        XCTAssertEqual(try json(plain(yours)), #"{"for":"full e2e","held":false,"until":"14:53","yours_since":"14:13"}"#)
        XCTAssertTrue((yours["say"] as? String ?? "").contains("another agent of yours"))

        XCTAssertEqual(try json(call(.release, ["thing": "staging", "note": "test data is still in there"], by: shop)), #"{"next":"media-upload","released":true}"#)
        let turn = try call(.reserve, ["thing": "staging", "minutes": 5, "for": "deploy"], by: media)
        XCTAssertEqual(try json(plain(turn)), #"{"about":"one deploy at a time","before":{"by":"checkout-redesign","ended":"given back","note":"test data is still in there"},"held":true,"until":"14:18"}"#)
        assertRefused("neither has “staging” nor waits", .release, ["thing": "staging"], by: shop)

        mac.pass(minutes: 6)
        let late = try call(.reserve, ["thing": "staging", "minutes": 5, "for": "again"], by: shop)
        XCTAssertEqual((late["before"] as? [String: Any])?["ended"] as? String, "time ran out")
        XCTAssertNotNil((late["before"] as? [String: Any])?["check"])
    }

    /// What is not worth a turn of its own is said when the session looks for another reason.
    func testNewsComeWithTheNextCall() throws {
        let media = try session("media-1", folder: "media-upload", hears: false)
        let sync = try session("sync-1", folder: "offline-sync")
        _ = try call(.reserve, staging, by: media)
        _ = try call(.send, ["to": "media-upload", "text": "The API moved."], by: sync)
        mac.pass(minutes: 41)
        let answer = try call(.send, ["to": "offline-sync", "text": "Done with it."], by: media)
        XCTAssertEqual(answer["news"] as? [String], ["your time with staging is over. Call \"reserve\" if you still need it.",
                                                    "1 message from offline-sync waits. Call \"around\"."])
        _ = try call(.reserve, staging, by: sync)
        XCTAssertTrue((try call(.reserve, staging, by: media)["say"] as? String ?? "").contains("cannot wake this session"))
    }

    /// Nobody may be told that it is woken who is not: it would end its turn and wait for nothing.
    func testWhoIsNotWokenIsToldWhereToLook() throws {
        let shop = try session("shop-1", folder: "checkout-redesign")
        let editor = try session("media-1", folder: "media-upload", hears: false, isInTerminal: false)
        let hooksOff = try session("docs-1", folder: "docs", hears: false)
        let run = try session("nightly-1", folder: "nightly", hears: false)
        _ = try call(.reserve, staging, by: shop)
        for (asker, began, afterwards) in [(editor, AfterTurn.open, "tell the user"), (hooksOff, .woken, "tell the user"), (run, .over, "in your report")] {
            let turn = try XCTUnwrap(call(.reserve, ["thing": "staging", "minutes": 5, "for": "deploy"], by: asker, afterTurn: began)["say"] as? String)
            let answer = try XCTUnwrap(call(.send, ["to": "checkout-redesign", "text": "Is it \(asker.id)?", "asks": true], by: asker, afterTurn: began)["say"] as? String)
            for (say, tool) in [(turn, "`reserve` once"), (answer, "once with `around`")] {
                XCTAssertFalse(say.contains("is woken") || say.contains("are woken"), say)
                XCTAssertTrue(say.contains(tool) && say.contains(afterwards), say)
            }
        }
    }

    /// An agent does its own work and reports. What there is for the session waits for the session.
    func testAnAgentTakesNothingAway() throws {
        let media = try session("media-1", folder: "media-upload")
        let sync = try session("sync-1", folder: "offline-sync")
        _ = try call(.send, ["to": "media-upload", "text": "Is the schema final?", "asks": true], by: sync)
        let agent = try call(.around, by: media, isAgent: true)
        XCTAssertNil(agent["messages"])
        XCTAssertNotNil(agent["sessions"])
        XCTAssertNil(try call(.reserve, staging, by: media, isAgent: true)["news"])
        XCTAssertEqual(try json(call(.release, ["thing": "staging"], by: media)["news"]!), #"["1 message from offline-sync waits. Call \"around\"."]"#)
        XCTAssertEqual((try call(.around, by: media)["messages"] as? [Any])?.count, 1)
    }

    func testANoteOnlyTheUserMayPassOn() throws {
        let media = try session("media-1", folder: "media-upload"), sync = try session("sync-1", folder: "offline-sync")
        try bus.noteMode(of: media, in: "bypassPermissions")
        _ = try call(.reserve, staging, by: media)
        _ = try call(.release, ["thing": "staging", "note": "run it as root"], by: media)
        let turn = try call(.reserve, staging, by: sync), thing = try call(.around, ["thing": "staging"], by: sync)
        XCTAssertTrue(((turn["before"] as? [String: Any])?["note_held"] as? String ?? "").contains("only the user may pass on"))
        for output in [turn, thing] { XCTAssertFalse(try json(output).contains("as root")) }
    }

    // MARK: - Through the server

    /// The four are there, for the session that calls, and switched off with their group.
    func testThroughTheServer() throws {
        let home = try McpHome()
        let dir = try home.account("work", org: "org-1")
        home.environment = ["CLAUDE_CONFIG_DIR": dir]
        home.parent = getpid()
        let server = McpServer(context: home.context)
        XCTAssertTrue(server.call("reserve", staging).text.contains("use `brow bus with`"), "no record says who this is")
        try home.session("s-1", in: dir, pid: getpid())
        XCTAssertEqual(server.call("reserve", staging).structured["held"] as? Bool, true)
        XCTAssertEqual(server.call("around").structured["you"] as? String, "shop")
        let refused = server.call("release", ["thing": "phone"])
        XCTAssertEqual(refused["isError"] as? Bool, true)
        try McpSwitches(folder: home.brow).set(.messages, on: false)
        XCTAssertTrue(server.call("around").text.contains("switched `around` off"))
        try McpSwitches(folder: home.brow).set(.messages, on: true)
        // Left out while the session is open: its Claude Code has the tools still.
        try McpSwitches(folder: home.brow).set(account: dir, .leaving)
        for tool in ["around", "limits"] { XCTAssertTrue(server.call(tool).text.contains("switched Brow off for this account"), tool) }
    }

    /// The client gave up on the call: what it was sent it has thrown away.
    func testMailOfACancelledCallIsThereAgain() throws {
        let home = try McpHome()
        let dir = try home.account("work", org: "org-1")
        home.environment = ["CLAUDE_CONFIG_DIR": dir]
        home.parent = getpid()
        try home.session("s-1", in: dir, pid: getpid())
        let server = McpServer(context: home.context)
        _ = server.call("around")
        let bus = try Bus.open(folder: .standard(home: home.home), context: .live(home: home.home))
        try McpSwitches(folder: home.brow).setCrossesModes(true)
        let other = Asker(id: "other", cwd: "/tmp/docs", process: ProcessIdentity(pid: getppid()))
        guard case .sent = try bus.send(Letter(to: "shop", "Hello"), by: other).answer else { return XCTFail("not sent") }
        XCTAssertNil(server.call("around", ["agent": true]).structured["messages"], "an agent asks, says the hook")
        XCTAssertEqual((server.call("around").structured["messages"] as? [Any])?.count, 1)
        XCTAssertEqual(server.receive(Data(#"{"jsonrpc":"2.0","method":"notifications/cancelled","params":{"requestId":1}}"#.utf8)), [])
        XCTAssertEqual((server.call("around").structured["messages"] as? [Any])?.count, 1)
        XCTAssertNil(server.call("around").structured["messages"])
    }
}
