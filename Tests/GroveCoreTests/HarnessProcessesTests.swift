// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import XCTest
@testable import GroveCore

/// The promise that nothing is lost, with real processes: many `brow`s on one store at once.
final class HarnessProcessesTests: XCTestCase {
    private var fixture: HarnessFixture!

    override func setUpWithError() throws { fixture = try HarnessFixture() }
    override func tearDown() { fixture = nil }

    private static func call(_ titles: [String]) -> String {
        let questions = titles.map { #"{"title":"\#($0)","why":"It decides the order.","advice":"The first one"}"# }
        return #"{"questions":[\#(questions.joined(separator: ","))]}"#
    }

    /// Runs `calls` with at most `atOnce` processes at a time, starting with an empty folder:
    /// the first ones also race to make the database.
    private func runAll(_ calls: [(arguments: [String], input: String?)], atOnce: Int) throws -> [(status: Int32, output: String)] {
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = atOnce
        let lock = NSLock()
        var results = [(status: Int32, output: String)?](repeating: nil, count: calls.count)
        let fixture = self.fixture!
        for (index, call) in calls.enumerated() {
            queue.addOperation {
                let result = (try? fixture.run(call.arguments, input: call.input)) ?? (-1, "did not start")
                lock.withLock { results[index] = result }
            }
        }
        queue.waitUntilAllOperationsAreFinished()
        return results.map { $0! }
    }

    func testEverythingAskedByManyProcessesIsThere() throws {
        let calls = (0..<48).map { index -> (arguments: [String], input: String?) in
            (["ask", "--json", "-", "--session", "session-\(index % 12)"], Self.call((0..<3).map { "Question \(index).\($0)?" }))
        }
        let results = try runAll(calls, atOnce: 16)
        XCTAssertEqual(results.filter { $0.status != 0 }.map(\.output), [])
        let ids = try results.flatMap { try XCTUnwrap(jsonObject($0.output)["asked"] as? [[String: Any]]).compactMap { $0["id"] as? String } }
        XCTAssertEqual(Set(ids).count, 144, "every question has an id of its own")
        let open = try fixture.store().open()
        XCTAssertEqual(Set(open.map(\.id)), Set(ids))
        XCTAssertEqual(Set(open.map(\.title)).count, 144)
    }

    /// Sixteen processes report on the same item and on one of their own.
    func testProgressOfManyProcesses() throws {
        let calls = (0..<32).map { index -> (arguments: [String], input: String?) in
            (["questions", "progress", index % 2 == 0 ? "shared" : "own-\(index)", "--title", "Part \(index)", "--percent", "\(index)",
              "--session", "media-upload"], nil)
        }
        XCTAssertEqual(try runAll(calls, atOnce: 16).filter { $0.status != 0 }.count, 0)
        XCTAssertEqual(try fixture.store().progress(of: "media-upload").count, 17)
    }

    /// The caps hold under a race: read, decide and write are one step.
    func testTheCapHoldsWhenAllAskAtOnce() throws {
        let calls = (0..<20).map { index -> (arguments: [String], input: String?) in
            (["ask", "--json", "-", "--session", "media-upload"], Self.call(["Question \(index)?"]))
        }
        let results = try runAll(calls, atOnce: 20)
        XCTAssertEqual(results.filter { $0.status == 0 }.count, 12)
        XCTAssertEqual(try fixture.store().open().count, 12)
    }

    func testEachAnswerIsHandedToOneProcess() throws {
        let store = try fixture.store()
        let asker = Asker(id: "media-upload")
        var expected: Set<String> = []
        for round in 0..<6 {
            let asked = try store.ask((0..<2).map { HarnessFixture.choice("Question \(round).\($0)?") }, from: asker)
            for id in asked.map(\.id) {
                expected.insert(id)
                try store.answer(id, with: Reply(.picks([.option("1")])), pause: 0)
            }
        }
        let results = try runAll((0..<12).map { _ in (["questions", "answers", "--session", "media-upload"], nil) }, atOnce: 12)
        let handed = try results.flatMap { try XCTUnwrap(jsonObject($0.output)["answers"] as? [[String: Any]]).compactMap { $0["id"] as? String } }
        XCTAssertEqual(handed.count, 12, "none twice")
        XCTAssertEqual(Set(handed), expected, "none lost")
    }

    /// Killed in the middle of anything: what a process had reported as asked is there, and the
    /// file is whole.
    func testKilledProcessesLeaveAWholeFile() throws {
        _ = try fixture.store()
        var reported: Set<String> = []
        var killed = 0
        for round in 0..<8 {
            let launched = try (0..<6).map { index in
                try fixture.launch(["ask", "--json", "-", "--session", "s-\(round)-\(index)"],
                                   input: Self.call((0..<5).map { "Question \(round).\(index).\($0)?" }))
            }
            // From before the first write to after the last one.
            usleep(UInt32(5_000 + round * 6_000))
            for (index, item) in launched.enumerated() where index % 2 == 0 {
                if item.process.isRunning {
                    kill(item.process.processIdentifier, SIGKILL)
                    killed += 1
                }
            }
            for item in launched {
                let data = item.output.fileHandleForReading.readDataToEndOfFile()
                item.process.waitUntilExit()
                guard item.process.terminationReason == .exit else { continue }
                XCTAssertEqual(item.process.terminationStatus, 0)
                let asked = try XCTUnwrap(jsonObject(String(decoding: data, as: UTF8.self))["asked"] as? [[String: Any]])
                reported.formUnion(asked.compactMap { $0["id"] as? String })
            }
        }
        XCTAssertGreaterThan(killed, 0)
        let store = try fixture.store()
        XCTAssertEqual(try store.db.rows("PRAGMA integrity_check").first?.text("integrity_check"), "ok")
        let open = try store.open()
        XCTAssertTrue(reported.isSubset(of: Set(open.map(\.id))))
        // A call left all of its five questions or none.
        for (session, questions) in Dictionary(grouping: open, by: \.session) { XCTAssertEqual(questions.count, 5, session ?? "") }
    }

    /// The whole way through the command-line tool: asked, waited for, answered by another
    /// process, returned by the waiting one.
    func testAskAndWaitForTheUser() throws {
        let waiting = try fixture.launch(["ask", "Raise the limit?", "--why", "Clips are big.", "--option", "Yes, to 200 MB", "--option", "No",
                                          "--advice", "1", "--session", "media-upload", "--wait", "60"])
        let store = try fixture.store()
        var id: String?
        for _ in 0..<1_200 where id == nil {
            id = try store.open().first?.id
            usleep(25_000)
        }
        let question = try XCTUnwrap(id)
        XCTAssertEqual(try fixture.run(["questions", "answer", question, "--option", "1", "--note", "video only", "--now"]).status, 0)
        let output = String(decoding: waiting.output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        waiting.process.waitUntilExit()
        XCTAssertEqual(waiting.process.terminationStatus, 0)
        XCTAssertTrue(output.contains("Yes, to 200 MB"), output)
        XCTAssertTrue(output.contains("video only"), output)
    }
}
