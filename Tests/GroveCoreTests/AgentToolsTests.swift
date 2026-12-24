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
          "without_answer":{"after_hours":8,"do":1,"can_be_undone":true}}]}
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

    /// The user must read what the agent wrote, and their terminal must not obey it.
    func testNothingHiddenGetsIntoAQuestion() throws {
        _ = try call(.ask, #"""
            {"questions":[{"title":"Keep \u202Eton od\u202C the draft?\u001b]52;c;cm0=\u0007","why":"a\u200bb","topic":["Shop\u001b[2J","Up\u202eload"],
              "options":["Yes\u0008\u0008No","No"],"advice":"N\u200bo"},
             {"title":"Try it","why":"c","kind":"check","steps":["Open\u001b[31m it"],"expect":"O\u2066K"}]}
            """#)
        _ = try call(.progress, #"{"items":[{"key":"port","title":"Port\u001b[2J","percent":40}]}"#)
        XCTAssertEqual(try store.progress(of: "media-upload").map(\.title), ["Port[2J"])
        for question in try store.open() {
            let texts = [question.title, question.why, question.topic, question.expect].compactMap { $0 } + question.steps
                + question.parts.flatMap { [$0.adviceText].compactMap { $0 } + $0.options.map(\.text) }
            for text in texts { XCTAssertEqual(text, text.withoutHidden, "in \(text.debugDescription)") }
        }
        XCTAssertEqual(try store.open().map(\.title), ["Keep ton od the draft?]52;c;cm0=", "Try it"])
        XCTAssertEqual(try store.open().first?.parts.first?.advice, .option("2"), "the option it repeats")
        let shown = try fixture.run(["questions"]).output
        XCTAssertTrue(shown.contains("Keep ton od the draft?"), shown)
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
        XCTAssertTrue(refusal(.ask, #"{"questions":[{"title":"Old files?","why":"b","options":["Keep","Delete them"],"without_answer":{"after_hours":1,"do":2,"can_be_undone":true}}]}"#)
            .contains("publishing, paying or deleting"))
        XCTAssertTrue(refusal(.ask, #"{"questions":[{"title":"A?","why":"b","options":["x","y"],"without_answer":{"after_hours":1,"do":2}}]}"#)
            .contains("`can_be_undone`"), "only the agent knows, so it has to say it")
        XCTAssertTrue(refusal(.ask, #"{"questions":[{"title":"A?","why":"b","options":["x","y"],"topic":[1]}]}"#).contains("`topic`"))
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

    func testATopicCanBeAPath() throws {
        let asked = try call(.ask, #"{"questions":[{"title":"A?","why":"b","options":["x","y"],"topic":["acme-shop","Upload","Limits"]}]}"#)
        let id = try XCTUnwrap((asked["asked"] as? [[String: Any]])?.first?["id"] as? String)
        XCTAssertEqual(try store.question(id)?.path, ["acme-shop", "Upload", "Limits"])
        _ = try call(.progress, #"{"items":[{"key":"a","title":"Upload in parts","topic":["acme-shop","Upload"]},{"key":"b","title":"B","topic":"Upload"}]}"#)
        XCTAssertEqual(Set(try store.progress().compactMap(\.topic)), ["acme-shop › Upload", "Upload"])
    }

    func testAWithdrawalThatComesTooLateGetsTheAnswer() throws {
        let asked = try call(.ask, #"{"questions":[{"title":"A?","why":"b","options":["x","y"]}]}"#)
        let id = try XCTUnwrap((asked["asked"] as? [[String: Any]])?.first?["id"] as? String)
        try store.answer(id, with: Reply(.picks([.option("1")])), pause: 0, now: clock.now)
        let output = try call(.answers, #"{"withdraw":["\#(id)"]}"#)
        XCTAssertEqual(output["withdrawn"] as? [String], [])
        XCTAssertEqual(output["already_answered"] as? [String], [id])
        XCTAssertEqual((output["answers"] as? [[String: Any]])?.first?["answer"] as? String, "x")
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
            Asker.current(of: 400, environment: environment, home: fixture.root.path, isLive: { _ in true },
                          isClaudeCode: { _ in false }, parent: { parents[$0] })
        }
        XCTAssertNil(current())
        XCTAssertEqual(current(["CLAUDE_CODE_SESSION_ID": "from-environment"])?.id, "from-environment")
        try record(200, "first", in: ".claude-accounts/personal")
        XCTAssertEqual(current(["CLAUDE_CODE_SESSION_ID": "from-environment"])?.id, "first", "the record is newer than the environment")
        XCTAssertEqual(current()?.configDir, fixture.root.path + "/.claude-accounts/personal")
        try record(200, "after-clear", in: ".claude-accounts/personal")
        XCTAssertEqual(current()?.id, "after-clear", "/clear makes another session in the same process")
    }

    /// One session has started another in its shell, with `-p`, which writes no record. It is
    /// not the outer one, whose record is further up.
    func testANestedSessionIsNotTheOuterOne() throws {
        // brow (400) ← claude -p (300) ← zsh (250) ← claude (200)
        let parents: [Int32: Int32] = [400: 300, 300: 250, 250: 200, 200: 1]
        try record(200, "outer", in: ".claude")
        func current(_ environment: [String: String]) -> Asker? {
            Asker.current(of: 400, environment: environment, home: fixture.root.path, isLive: { _ in true },
                          isClaudeCode: { [200, 300].contains($0) }, parent: { parents[$0] })
        }
        XCTAssertNil(current([:]), "nobody can say who it is")
        XCTAssertEqual(current(["CLAUDE_CODE_SESSION_ID": "inner"])?.id, "inner")
        XCTAssertFalse(Asker.isClaudeCode(getpid()))
    }

    /// An agent runs `brow` in its shell: it sees its own questions and speaks for nobody else.
    /// Here this very test is the session, in a home folder of its own.
    func testASessionSeesAndDoesOnlyItsOwnFromTheCommandLine() throws {
        let home = fixture.root.path
        try record(getpid(), "own", in: ".claude")
        let real = try HarnessStore(folder: .standard(home: home))
        let foreign = try real.ask([HarnessFixture.choice("Keep the old address format?")], from: Asker(id: "other"))[0].id
        let own = try real.ask([HarnessFixture.choice()], from: Asker(id: "own"))[0].id
        try real.answer(foreign, with: Reply(.picks([.option("1")])), pause: 0)
        let open = try real.ask([HarnessFixture.choice("Which court?")], from: Asker(id: "other"))[0].id
        func brow(_ arguments: String...) throws -> (status: Int32, output: String) {
            let process = Process(), pipe = Pipe()
            process.executableURL = try HarnessFixture.tool()
            process.arguments = arguments
            process.environment = ["HOME": home, "CFFIXED_USER_HOME": home, "PATH": "/usr/bin:/bin"]
            process.standardOutput = pipe
            process.standardError = pipe
            try process.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return (process.terminationStatus, String(decoding: data, as: UTF8.self))
        }
        XCTAssertEqual(try brow("questions", "show", own).status, 0)
        for id in [open, foreign] { XCTAssertEqual(try brow("questions", "show", id).status, 1) }
        let list = try brow("questions")
        XCTAssertTrue(list.output.contains(own), list.output)
        XCTAssertFalse(list.output.contains(open), list.output)
        XCTAssertEqual(try brow("questions", "answers", "--session", "other").status, 1)
        XCTAssertEqual(try real.waitingAnswers(for: "other"), 1, "it is still there for whoever it is for")
        XCTAssertEqual(try brow("ask", "Mine?", "--why", "b", "--option", "x", "--option", "y", "--session", "other").status, 1)
        XCTAssertEqual(try brow("questions", "answer", own, "--option", "1").status, 1)
        XCTAssertEqual(try brow("questions", "answers", "--session", "own").status, 0)
    }

    /// A person reads folders, not ids.
    func testTheListNamesSessionsByTheirFolder() throws {
        _ = try store.ask([HarnessFixture.choice()], from: Asker(id: "0f3a9c21-1111-4222-8333-444455556666", cwd: "/work/acme-shop"))
        let list = try fixture.run(["questions"]).output
        XCTAssertTrue(list.contains("acme-shop · 0f3a9c21 "), list)
        XCTAssertFalse(list.contains("4222"), list)
    }

    func testARecordOfAProcessThatIsGoneDoesNotCount() throws {
        try record(200, "gone", in: ".claude")
        XCTAssertNil(Asker.current(of: 400, environment: [:], home: fixture.root.path, isLive: { _ in false },
                                   isClaudeCode: { _ in false }, parent: { [400: 200][$0] }))
        XCTAssertEqual(Asker.parent(of: getpid()), getppid())
    }
}
