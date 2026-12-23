// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import XCTest
@testable import GroveCore

/// The three calls of an agent, as JSON in and JSON out.
final class AgentToolsTests: XCTestCase {
    private final class Clock: @unchecked Sendable { var now = Date(timeIntervalSince1970: 1_790_000_000) }

    private var fixture: HarnessFixture!
    private var store: HarnessStore!
    private let clock = Clock()

    override func setUpWithError() throws {
        fixture = try HarnessFixture()
        store = try fixture.store()
    }

    override func tearDown() {
        store = nil
        fixture = nil
    }

    private func tools(_ session: String = "media-upload") -> AgentTools {
        AgentTools(store: store, asker: Asker(id: session), timeZone: TimeZone(secondsFromGMT: 3 * 3600)!, now: { [clock] in clock.now })
    }

    private func call(_ tool: AgentTools.Tool, _ input: String, as session: String = "media-upload") throws -> [String: Any] {
        try jsonObject(String(decoding: tools(session).call(tool, Data(input.utf8)), as: UTF8.self))
    }

    private func refusal(_ tool: AgentTools.Tool, _ input: String, line: UInt = #line) -> String {
        do {
            _ = try call(tool, input)
            XCTFail("not refused", line: line)
        } catch { return error.localizedDescription }
        return ""
    }

    private let video = #"""
        {"questions":[{"title":"Raise the upload limit for video?","why":"Phones now record 4K. A 20 s clip is about 90 MB.",
          "options":["200 MB for video only","Keep 25 MB"],"advice":1,"holds_up_work":true,"minutes":1,"topic":"Upload",
          "without_answer":{"after_hours":8,"do":1}}]}
        """#

    func testAskAnswerAndRead() throws {
        let asked = try call(.ask, video)
        XCTAssertEqual(asked["open"] as? Int, 1)
        let id = try XCTUnwrap((asked["asked"] as? [[String: Any]])?.first?["id"] as? String)
        let question = try XCTUnwrap(store.question(id))
        XCTAssertEqual(question.defaultDo, "200 MB for video only")
        XCTAssertEqual(question.defaultAt, clock.now.addingTimeInterval(8 * 3600))
        XCTAssertTrue(question.holds)
        XCTAssertEqual(question.minutes, 1)
        XCTAssertEqual((try call(.ask, video)["asked"] as? [[String: Any]])?.first?["already_asked"] as? Bool, true)

        try store.answer(id, with: Reply(.picks([.option("1")]), note: "not on mobile data"), pause: 0, now: clock.now)
        XCTAssertEqual((try call(.answers, "{}", as: "offline-sync")["answers"] as? [Any])?.count, 0, "another session's answers")
        let output = try call(.answers, "")
        let answer = try XCTUnwrap((output["answers"] as? [[String: Any]])?.first)
        XCTAssertEqual(answer["answer"] as? String, "200 MB for video only")
        XCTAssertEqual(answer["as_advised"] as? Bool, true)
        XCTAssertEqual(answer["note"] as? String, "not on mobile data")
        XCTAssertEqual(answer["by"] as? String, "user")
        XCTAssertEqual(answer["at"] as? String, "2026-09-21T17:13:20+03:00")
        XCTAssertEqual((output["open"] as? [Any])?.count, 0)
        XCTAssertEqual((try call(.answers, "{}")["answers"] as? [Any])?.count, 0)
        XCTAssertEqual((try call(.answers, #"{"all":true}"#)["answers"] as? [Any])?.count, 1)
    }

    func testNobodyAnswered() throws {
        _ = try call(.ask, video)
        clock.now.addTimeInterval(8 * 3600)
        let answer = try XCTUnwrap((try call(.answers, "{}")["answers"] as? [[String: Any]])?.first)
        XCTAssertEqual(answer["by"] as? String, "nobody")
        XCTAssertEqual(answer["do"] as? String, "200 MB for video only")
        XCTAssertNil(answer["answer"], "it is not the user's answer")
    }

    func testSeveralPartsAndAWithdrawal() throws {
        let asked = try call(.ask, #"""
            {"questions":[{"title":"How do uploads go on?","why":"They hang together.","parts":[
              {"title":"Part size?","advice":"5 MB"},{"title":"At once?","options":["2","4"],"advice":2}]},
              {"title":"Check the panel","why":"It was slow.","kind":"check","steps":["Open a chat"]},
              {"title":"Publish 2.1?","why":"Tests pass.","kind":"approval"}]}
            """#)
        let ids = try XCTUnwrap(asked["asked"] as? [[String: Any]]).compactMap { $0["id"] as? String }
        let question = try XCTUnwrap(store.question(ids[0]))
        try store.answer(ids[0], with: .advised(for: question), pause: 0, now: clock.now)
        let output = try call(.answers, #"{"withdraw":["\#(ids[1])"]}"#)
        XCTAssertEqual(output["withdrawn"] as? [String], [ids[1]])
        let parts = try XCTUnwrap((output["answers"] as? [[String: Any]])?.first?["parts"] as? [[String: Any]])
        XCTAssertEqual(parts.map { $0["answer"] as? String }, ["5 MB", "4"])
        XCTAssertEqual((output["open"] as? [[String: Any]])?.map { $0["id"] as? String }, [ids[2]])
    }

    /// A refusal is one sentence that says what to do.
    func testRefusals() {
        XCTAssertTrue(refusal(.ask, #"{"questions":[{"title":"A?","why":"b","options":["x","y"],"holds_work":true}]}"#).contains("`holds_work`"))
        XCTAssertTrue(refusal(.ask, #"{"questions":[{"title":"A?","options":["x","y"]}]}"#).contains("`why`"))
        XCTAssertTrue(refusal(.ask, #"{"questions":[{"title":"A?","why":"b"}]}"#).contains("`options`, `advice`"))
        XCTAssertTrue(refusal(.ask, #"{"questions":[{"title":"A?","why":"b","options":["x","y"],"advice":3}]}"#).contains("no option 3"))
        XCTAssertTrue(refusal(.ask, #"{"questions":[{"title":"A?","why":"b","options":["x","y"],"minutes":true}]}"#).contains("`minutes`"))
        XCTAssertTrue(refusal(.ask, #"{"questions":[{"title":"A?","why":"b","kind":"approval","without_answer":{"after_hours":1,"do":"Go"}}]}"#).contains("own yes"))
        XCTAssertTrue(refusal(.ask, #"{"questions":[{"title":"Old files?","why":"b","options":["Keep","Delete them"],"without_answer":{"after_hours":1,"do":2}}]}"#)
            .contains("publishing, paying or deleting"))
        XCTAssertTrue(refusal(.ask, "{}").contains("needs `questions`"))
        XCTAssertTrue(refusal(.ask, "[1]").contains("JSON object"))
        XCTAssertTrue(refusal(.answers, #"{"answer":"yes"}"#).contains("no field `answer`"), "no tool gives an answer")
        XCTAssertEqual(AgentTools.Tool.allCases.map(\.rawValue), ["ask", "answers", "progress"])
    }

    func testProgress() throws {
        XCTAssertEqual(try call(.progress, #"{"items":[{"key":"upload","title":"Upload in parts","topic":"Upload","percent":40}]}"#)["ok"] as? Bool, true)
        XCTAssertEqual(try store.progress(of: "media-upload").map(\.percent), [40])
        _ = try call(.progress, #"{"items":[{"key":"upload","done":true}]}"#)
        XCTAssertEqual(try store.progress(of: "media-upload").map(\.done), [true])
    }

    // MARK: - Who calls

    private func record(_ pid: Int32, _ session: String, in dir: String) throws {
        let folder = fixture.root.appendingPathComponent(dir + "/sessions")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(#"{"pid":\#(pid),"sessionId":"\#(session)","cwd":"/work/acme-shop"}"#.utf8).write(to: folder.appendingPathComponent("\(pid).json"))
    }

    func testTheCallerIsTheSessionAboveIt() throws {
        // brow (400) ← zsh (300) ← claude (200) ← zsh (100)
        let parents: [Int32: Int32] = [400: 300, 300: 200, 200: 100, 100: 1]
        func current(_ environment: [String: String] = [:]) -> Asker? {
            Asker.current(of: 400, environment: environment, home: fixture.root.path, isLive: { _ in true }, parent: { parents[$0] })
        }
        XCTAssertNil(current())
        XCTAssertEqual(current(["CLAUDE_CODE_SESSION_ID": "from-environment"])?.id, "from-environment")
        try record(200, "first", in: ".claude-accounts/personal")
        XCTAssertEqual(current(["CLAUDE_CODE_SESSION_ID": "from-environment"])?.id, "first", "the record is newer than the environment")
        XCTAssertEqual(current()?.configDir, fixture.root.path + "/.claude-accounts/personal")
        try record(200, "after-clear", in: ".claude-accounts/personal")
        XCTAssertEqual(current()?.id, "after-clear", "/clear makes another session in the same process")
    }

    func testARecordOfAProcessThatIsGoneDoesNotCount() throws {
        try record(200, "gone", in: ".claude")
        XCTAssertNil(Asker.current(of: 400, environment: [:], home: fixture.root.path, isLive: { _ in false }, parent: { [400: 200][$0] }))
        XCTAssertEqual(Asker.parent(of: getpid()), getppid())
    }
}
