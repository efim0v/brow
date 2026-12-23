// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import XCTest
@testable import GroveCore
@testable import GroveAppKit

/// The session page's reader on real files: a transcript, and a store of questions.
final class SessionPageReaderTests: XCTestCase {
    private let id = "0b1c2d3e-0000-4000-8000-00000000000b"
    private var root = URL(fileURLWithPath: "/")
    private var harness: HarnessFolder { HarnessFolder(root: root.appendingPathComponent("state")) }

    override func setUpWithError() throws { root = try FixtureLite.tempDir("session-page-reader") }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }

    /// A transcript in the folder of an account no list has.
    private func transcript() throws -> URL {
        let folder = root.appendingPathComponent("somebody/projects/-Users-demo-trail-guide", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let lines = [
            #"{"type":"user","uuid":"u1","sessionId":"\#(id)","timestamp":"2026-12-01T10:00:00.000Z","cwd":"/Users/demo/trail-guide","message":{"role":"user","content":"draw the map"}}"#,
            #"{"type":"assistant","uuid":"a1","sessionId":"\#(id)","timestamp":"2026-12-01T10:00:05.000Z","requestId":"r1","message":{"id":"m1","role":"assistant","model":"claude-opus-5-5","content":[{"type":"text","text":"The map is drawn."}],"stop_reason":"end_turn","usage":{"input_tokens":10,"cache_creation_input_tokens":200,"cache_read_input_tokens":3000,"output_tokens":40}}}"#,
        ]
        let file = folder.appendingPathComponent(id + ".jsonl")
        try Data((lines.joined(separator: "\n") + "\n").utf8).write(to: file)
        return file
    }

    private func reader(_ transcript: String?) -> SessionPageReader {
        SessionPageReader(id: id, cwd: nil, transcript: transcript, accounts: [], claude: ClaudeService(), folder: harness)
    }

    func testASessionOfAnUnknownAccountIsReadAndCounted() async throws {
        let file = try transcript(), reader = reader(file.path)
        let found = await reader.talk()
        let talk = try XCTUnwrap(found)
        XCTAssertEqual(SessionExchange.all(in: talk.messages).map(\.prompt?.text), ["draw the map"])
        XCTAssertEqual(SessionExchange.all(in: talk.messages).map(\.reply?.text), ["The map is drawn."])
        let usage = try await reader.usage(runningSince: nil) { _ in }
        XCTAssertEqual(usage.all.total, TokenCount(written: 40, newInput: 210, cacheRead: 3_000))
        await reader.close()
    }

    func testWithoutATranscriptThereIsNothingAndNoStoreIsMade() async throws {
        let reader = reader(nil)
        let talk = await reader.talk()
        XCTAssertNil(talk)
        do {
            _ = try await reader.usage(runningSince: nil) { _ in }
            XCTFail("there is nothing to count")
        } catch {}
        let questions = await reader.questions()
        XCTAssertEqual(questions, SessionQuestions())
        let files = await reader.questionFiles()
        XCTAssertEqual(files, [harness.root.path])
        XCTAssertFalse(FileManager.default.fileExists(atPath: harness.database.path), "looking made a store")
    }

    func testItsQuestionsAndTheAnswersItHasNotHad() async throws {
        let store = try HarnessStore(folder: harness), long = Date().addingTimeInterval(-600)
        func question(_ title: String, holds: Bool = false) -> NewQuestion {
            NewQuestion(title: title, why: "The two maps differ.", parts: [.init(options: [.init(key: "1", text: "Blue"), .init(key: "2", text: "Green")])],
                        holds: holds)
        }
        let asked = try store.ask([question("Which colour for the rivers?"), question("Which map first?", holds: true), question("Which font?")],
                                  from: Asker(id: id), now: long)
        _ = try store.ask([question("Somebody else's")], from: Asker(id: "another"), now: long)
        try store.answer(asked[2].id, with: Reply(.picks([.option("2")])), now: long)

        let found = await reader(nil).questions()
        let questions = try XCTUnwrap(found)
        XCTAssertEqual(questions.open.map(\.title), ["Which map first?", "Which colour for the rivers?"])
        XCTAssertEqual(questions.answersWaiting, 1)

        // Resume and send: this account has no Brow tools, so the prompt carries the answer.
        let account = AccountConfig(name: "work", configDir: root.appendingPathComponent("somebody").path)
        let prompt = await SessionPageReader.answers(for: id, openingOn: account, folder: harness)
        XCTAssertTrue(try XCTUnwrap(prompt).contains("Green"))
        let again = await SessionPageReader.answers(for: id, openingOn: account, folder: harness)
        XCTAssertNil(again, "it has them now")
    }
}
