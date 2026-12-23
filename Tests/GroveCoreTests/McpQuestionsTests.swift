// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import XCTest
@testable import GroveCore

/// `ask`, `answers` and `progress` through the tool server, for the session its process says.
final class McpQuestionsTests: XCTestCase {
    private var home: McpHome!
    private var dir: String!

    override func setUpWithError() throws {
        home = try McpHome()
        dir = try home.account("default", org: "org-1")
        try home.session(in: dir)
    }

    override func tearDown() { home = nil }

    private func store() throws -> HarnessStore { try HarnessStore(folder: .standard(home: home.home)) }

    private let video: [String: Any] = ["questions": [["title": "Raise the upload limit for video?", "why": "Clips are big.",
                                                       "options": ["Yes", "No"], "advice": 1] as [String: Any]]]

    private func askAndAnswer(_ server: McpServer) throws -> String {
        let asked = server.call("ask", video).structured
        let id = try XCTUnwrap((asked["asked"] as? [[String: Any]])?.first?["id"] as? String)
        try store().answer(id, with: Reply(.picks([.option("1")])), pause: 0, now: home.clock.now)
        return id
    }

    func testAQuestionAndItsAnswer() throws {
        let server = McpServer(context: home.context)
        let id = try askAndAnswer(server)
        XCTAssertEqual(try store().question(id)?.session, "s-1", "whoever the process belongs to")
        try home.session("s-2", in: dir)
        XCTAssertEqual((server.call("answers").structured["answers"] as? [Any])?.count, 0, "after /clear it is another session")
        try home.session(in: dir)
        let answers = server.call("answers").structured["answers"] as? [[String: Any]]
        XCTAssertEqual(answers?.map { $0["answer"] as? String }, ["Yes"])
        XCTAssertEqual((server.call("answers").structured["answers"] as? [Any])?.count, 0, "once")
        XCTAssertEqual(server.call("progress", ["items": [["key": "a", "title": "Upload"]]]).structured["ok"] as? Bool, true)
        XCTAssertEqual(try store().progress(of: "s-1").count, 1)
        XCTAssertTrue(server.call("ask", ["questions": []]).text.contains("empty"))
    }

    func testARunThatNobodyWakesIsNotPromisedTheAnswer() throws {
        XCTAssertTrue((McpServer(context: home.context).call("ask", video).structured["next"] as? String)?.contains("arrives by itself") ?? false)
        home.environment["CLAUDE_CODE_ENTRYPOINT"] = "sdk-cli"
        let next = try XCTUnwrap(McpServer(context: home.context).call("ask", video).structured["next"] as? String)
        XCTAssertTrue(next.contains("the answer will not reach it") && next.contains("in your report"), next)
    }

    /// An answer goes back to whoever asked, so a guess is not enough.
    func testACallerNobodyCanProveIsRefused() throws {
        try FileManager.default.removeItem(atPath: "\(dir!)/sessions/\(McpHome.parent).json")
        let refused = McpServer(context: home.context).call("ask", video)
        XCTAssertEqual(refused["isError"] as? Bool, true)
        XCTAssertTrue(refused.text.contains("in the conversation"), refused.text)
        XCTAssertFalse(FileManager.default.fileExists(atPath: HarnessFolder.standard(home: home.home).database.path))
    }

    /// Escape in the moment the answer was on its way.
    func testACancelledCallGivesItsAnswersBack() throws {
        let server = McpServer(context: home.context)
        _ = try askAndAnswer(server)
        XCTAssertEqual((server.ask("tools/call", ["name": "answers"], id: 7)["result"] as? [String: Any])?.structured["answers"].map { ($0 as? [Any])?.count }, 1)
        func cancel(_ id: Int) { _ = server.receive(Data(#"{"jsonrpc":"2.0","method":"notifications/cancelled","params":{"requestId":\#(id)}}"#.utf8)) }
        cancel(6)
        XCTAssertEqual(try store().waitingAnswers(for: "s-1", now: home.clock.now), 0, "that was another call")
        cancel(7)
        XCTAssertEqual(try store().waitingAnswers(for: "s-1", now: home.clock.now), 1)
        cancel(7)
        XCTAssertEqual((server.call("answers").structured["answers"] as? [Any])?.count, 1)
    }

    /// The session ends while its answers are being written.
    func testAnswersThatCannotBeWrittenWaitAgain() throws {
        let server = McpServer(context: home.context)
        _ = try askAndAnswer(server)
        let input = Pipe(), output = Pipe()
        try output.fileHandleForReading.close()
        input.fileHandleForWriting.write(Data((#"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"answers"}}"# + "\n").utf8))
        McpStdio.serve(server, input: input.fileHandleForReading.fileDescriptor, output: output.fileHandleForWriting.fileDescriptor, client: getpid())
        XCTAssertEqual(try store().waitingAnswers(for: "s-1", now: home.clock.now), 1)
    }
}
