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

    private func reader(_ transcript: String?, configDir: String? = nil) -> SessionPageReader {
        SessionPageReader(id: id, cwd: nil, transcript: transcript, configDir: configDir, accounts: [], claude: ClaudeService(), folder: harness)
    }

    func testASessionOfAnUnknownAccountIsReadAndCounted() async throws {
        let file = try transcript(), reader = reader(file.path)
        let found = await reader.talk()
        let talk = try XCTUnwrap(found)
        XCTAssertEqual(SessionExchange.all(in: talk.messages).map(\.prompt?.text), ["draw the map"])
        XCTAssertEqual(SessionExchange.all(in: talk.messages).map(\.reply?.text), ["The map is drawn."])
        let usage = try await reader.usage(runningSince: nil, outline: nil) { _ in }
        XCTAssertEqual(usage.all.total, TokenCount(written: 40, newInput: 210, cacheRead: 3_000))
        await reader.close()
    }

    /// Nobody knows its transcript, but its process or the store knows the folder it is in.
    func testItsOwnFolderIsSearchedToo() async throws {
        let file = try transcript(), somebody = root.appendingPathComponent("somebody").path
        let unknown = await reader(nil).talk()
        XCTAssertNil(unknown, "no account has it")

        let running = await reader(nil, configDir: somebody).talk()
        XCTAssertEqual(running?.path, file.path)

        _ = try HarnessStore(folder: harness).ask(
            [NewQuestion(title: "Which map first?", why: "The two differ.", parts: [.init(options: [.init(key: "1", text: "Blue"), .init(key: "2", text: "Green")])])],
            from: Asker(id: id, configDir: somebody, cwd: "/Users/demo/trail-guide"))
        let asked = reader(nil)
        let talk = await asked.talk()
        XCTAssertEqual(talk?.path, file.path)
        let usage = try await asked.usage(runningSince: nil, outline: nil) { _ in }
        XCTAssertEqual(usage.all.total.written, 40)
        let session = await asked.session()
        XCTAssertEqual(session?.cwd, "/Users/demo/trail-guide")
        await asked.close()
    }

    func testWithoutATranscriptThereIsNothingAndNoStoreIsMade() async throws {
        let reader = reader(nil)
        let talk = await reader.talk()
        XCTAssertNil(talk)
        do {
            _ = try await reader.usage(runningSince: nil, outline: nil) { _ in }
            XCTFail("there is nothing to count")
        } catch {}
        let questions = await reader.questions()
        XCTAssertEqual(questions, SessionQuestions())
        let files = await reader.questionFiles()
        XCTAssertEqual(files, [harness.root.path])
        XCTAssertFalse(FileManager.default.fileExists(atPath: harness.database.path), "looking made a store")
    }

    /// The store was deleted while the page was open, and the session has asked again.
    func testItsQuestionsAreThoseOfTheStoreThatIsThereNow() async throws {
        func ask(_ title: String) throws {
            _ = try HarnessStore(folder: harness).ask([NewQuestion(title: title, why: "The two maps differ.", parts: [.init(options: [.init(key: "1", text: "Blue"), .init(key: "2", text: "Green")])])],
                                                      from: Asker(id: id))
        }
        let reader = reader(nil)
        try ask("Which map first?")
        let first = await reader.questions()
        XCTAssertEqual(first?.open.map(\.title), ["Which map first?"])
        try FileManager.default.removeItem(at: harness.root)
        let none = await reader.questions()
        XCTAssertEqual(none, SessionQuestions())
        try ask("Which font?")
        let next = await reader.questions()
        XCTAssertEqual(next?.open.map(\.title), ["Which font?"])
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
        let prompt = await answers(sending: true)
        XCTAssertTrue(try XCTUnwrap(prompt).text.contains("Green"))
        let again = await answers(sending: true)
        XCTAssertEqual(again?.text, prompt?.text, "it did not start: they wait")
        await prompt?.started()
        let last = await answers(sending: true)
        XCTAssertNil(last, "it has them now")
    }

    private var somebody: String { root.appendingPathComponent("somebody").path }

    private func answers(sending: Bool) async -> StartWords? {
        await SessionPageReader.answers(for: id, openingOn: AccountConfig(name: "work", configDir: somebody), folder: harness, sending: sending)
    }

    /// Asked a while ago, and answered just now: the user can still take it back.
    private func answerJustNow() throws -> HarnessStore {
        let store = try HarnessStore(folder: harness)
        let asked = try store.ask([NewQuestion(title: "Which font?", why: "Two fit.", parts: [.init(options: [.init(key: "1", text: "Serif"), .init(key: "2", text: "Sans")])])],
                                  from: Asker(id: id), now: Date().addingTimeInterval(-600))
        try store.answer(asked[0].id, with: Reply(.picks([.option("2")])))
        return store
    }

    /// Without Brow's tools the session would never hear of an answer that comes after its start.
    func testAnAnswerGivenAMomentAgoGoesAlong() async throws {
        let store = try answerJustNow()
        let questions = await reader(nil).questions()
        XCTAssertEqual(questions?.answersWaiting, 1, "the button says that it goes along")
        let words = await answers(sending: true)
        XCTAssertTrue(try XCTUnwrap(words).text.contains("Sans"))
        await words?.started()
        XCTAssertEqual(try store.waitingAnswers(for: id, now: .distantFuture), 0)
    }

    /// A list and the launch form say nothing about answers, and "kept until it is resumed" holds
    /// for them too. With Brow's tools the session is told by itself as soon as it is up.
    func testAnyOtherResumeBringsThemWhereNothingElseDoes() async throws {
        let store = try answerJustNow()
        try FileManager.default.createDirectory(atPath: somebody, withIntermediateDirectories: true)
        try Data(#"{"enabledPlugins":{"brow@brow-app":true}}"#.utf8).write(to: URL(fileURLWithPath: somebody + "/settings.json"))
        let told = await answers(sending: false)
        XCTAssertNil(told, "it is told by itself")
        XCTAssertEqual(try store.waitingAnswers(for: id), 0, "the user can still take it back")

        // The user has taken this account out, and its plugin has not gone yet.
        try McpSwitches(folder: harness.root.path).set(account: somebody, .leaving)
        let words = await answers(sending: false)
        XCTAssertTrue(try XCTUnwrap(words).text.contains("Sans"))
    }
}
