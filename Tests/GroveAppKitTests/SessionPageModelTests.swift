// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import XCTest
@testable import GroveCore
@testable import GroveAppKit

/// The session page while it is in front: what it reads, when it reads again, and that it
/// stops.
@MainActor
final class SessionPageModelTests: XCTestCase {
    private let id = "0b1c2d3e-0000-4000-8000-00000000000a"

    /// Says what the test tells it to, and counts what it was asked.
    private final class Script: SessionPageReading, @unchecked Sendable {
        private let lock = NSLock()
        private var _talk: SessionTalk?
        private var _usage: Result<SessionUsage, Error> = .success(SessionUsage())
        private var _questions: SessionQuestions? = SessionQuestions()
        private var _asked: (talk: Int, usage: Int, questions: Int, closed: Int) = (0, 0, 0, 0)
        private var _since: [Date?] = []
        var steps: [Double] = []
        var countTakes: Duration = .zero
        var outline: SessionOutline?
        var talkTakes: Duration = .zero
        var files: [String] = []

        var talkNow: SessionTalk? { get { lock.withLock { _talk } } set { lock.withLock { _talk = newValue } } }
        var usageNow: Result<SessionUsage, Error> { get { lock.withLock { _usage } } set { lock.withLock { _usage = newValue } } }
        var questionsNow: SessionQuestions? { get { lock.withLock { _questions } } set { lock.withLock { _questions = newValue } } }
        var asked: (talk: Int, usage: Int, questions: Int, closed: Int) { lock.withLock { _asked } }
        var since: [Date?] { lock.withLock { _since } }

        func talk() async -> SessionTalk? {
            let talk = lock.withLock { _asked.talk += 1; return _talk }
            // Like a real read, which goes on when nobody waits for it any more.
            if talkTakes > .zero { await Task.detached { [talkTakes] in try? await Task.sleep(for: talkTakes) }.value }
            return talk
        }
        func questions() async -> SessionQuestions? { lock.withLock { _asked.questions += 1; return _questions } }
        func questionFiles() async -> [String] { files }
        func usage(runningSince: Date?, outline: (@Sendable (SessionOutline) -> Void)?, progress: @escaping @Sendable (Double) -> Void) async throws -> SessionUsage {
            lock.withLock { _asked.usage += 1; _since.append(runningSince) }
            if let known = self.outline { outline?(known) }
            for step in steps {
                progress(step)
                try await Task.sleep(for: countTakes / steps.count)
            }
            return try usageNow.get()
        }
        func close() async { lock.withLock { _asked.closed += 1 } }
    }

    @MainActor private final class Clock {
        var now: Date
        init(_ now: Date) { self.now = now }
    }

    private func messages(_ reply: String) -> SessionMessages {
        SessionMessages(newestFirst: [SessionMessage(author: .claude, text: reply, at: Date(timeIntervalSince1970: 200)),
                                      SessionMessage(author: .you, text: "start with the header", at: Date(timeIntervalSince1970: 100))])
    }

    private func until(_ what: String, within seconds: Double = 30, _ isTrue: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async {
        let end = Date().addingTimeInterval(seconds)
        while !isTrue(), Date() < end { try? await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(isTrue(), what, file: file, line: line)
    }

    /// Reads come late on a busy Mac: waits until none came for a while.
    private func untilQuiet(_ script: Script, file: StaticString = #filePath, line: UInt = #line) async throws {
        let end = Date().addingTimeInterval(30)
        var before = script.asked
        repeat {
            try await Task.sleep(for: SessionPageModel.rest + .milliseconds(800))
            let now = script.asked
            if now == before { return }
            before = now
        } while Date() < end
        XCTFail("it goes on reading: \(before)", file: file, line: line)
    }

    private func transcript() throws -> URL {
        let file = try FixtureLite.tempDir("session-page").appendingPathComponent(id + ".jsonl")
        try Data("{}\n".utf8).write(to: file)
        return file
    }

    private func append(to file: URL) throws {
        let handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("{}\n".utf8))
        try handle.close()
    }

    func testAllOfThePageComesAndFollowsTheTranscript() async throws {
        let file = try transcript(), script = Script(), model = SessionPageModel()
        script.talkNow = SessionTalk(messages: messages("Looking at it."), path: file.path)
        script.usageNow = .success(SessionUsage(contextTokens: 1_000))
        script.questionsNow = SessionQuestions(open: [Question(id: "q-1", kind: .choice, title: "Keep it?", revision: "1")], answersWaiting: 2)
        let following = Task { await model.follow(id, reader: script) { nil } }
        await until("everything is there") {
            model.page?.usage?.contextTokens == 1_000 && model.page?.questions.count == 1 && model.exchanges.first?.reply?.text == "Looking at it."
        }
        XCTAssertEqual(model.page?.answersWaiting, 2)
        XCTAssertEqual(model.page?.hasTranscript, true)

        // Claude goes on writing: the open line stays open, with its new words.
        let row = SessionPageRow.reply(try XCTUnwrap(model.exchanges.first?.id))
        model.toggle(row)
        script.talkNow = SessionTalk(messages: messages("The header is done."), path: file.path)
        try append(to: file)
        await until("the reply grew") { model.exchanges.first?.reply?.text == "The header is done." }
        XCTAssertTrue(model.opened.contains(row))

        following.cancel()
        await following.value
        XCTAssertEqual(script.asked.closed, 1)
    }

    func testNothingIsReadWhileNothingChangesAndNothingAfterItIsClosed() async throws {
        let file = try transcript(), script = Script(), model = SessionPageModel()
        script.talkNow = SessionTalk(messages: messages("Done."), path: file.path)
        let following = Task { await model.follow(id, reader: script) { nil } }
        await until("it was counted") { model.page?.usage != nil && script.asked.talk > 0 && script.asked.questions > 0 }
        // The count looks once more when the transcript begins to be watched.
        try await untilQuiet(script)
        let before = script.asked
        try await Task.sleep(for: SessionPageModel.rest + .milliseconds(500))      // nothing is to happen
        XCTAssertEqual(script.asked.usage, before.usage, "a closed session is not counted again")
        XCTAssertEqual(script.asked.talk, before.talk)
        XCTAssertEqual(script.asked.questions, before.questions)

        following.cancel()
        await following.value
        try append(to: file)
        try await Task.sleep(for: .milliseconds(700))      // nothing is to happen
        XCTAssertEqual(script.asked.talk, before.talk, "a page that is gone reads nothing")
        XCTAssertEqual(script.asked.usage, before.usage)
    }

    func testASessionAtWorkIsCountedAgainAndAgain() async throws {
        let script = Script(), model = SessionPageModel(), start = Date(timeIntervalSince1970: 1_000)
        let file = try transcript()
        script.talkNow = SessionTalk(messages: messages("Working."), path: file.path)
        let live = LiveProcess(pid: 1, sessionId: id, cwd: "/", status: "busy", accountName: "work", startedAt: start)
        let following = Task { await model.follow(id, reader: script) { live } }
        await until("counted twice") { script.asked.usage >= 2 }
        XCTAssertEqual(script.since.first ?? nil, start, "subagents work only since the process started")
        following.cancel()
        await following.value
    }

    func testTheRestGrowsWithTheRound() {
        XCTAssertEqual(SessionPageModel.rest(after: .milliseconds(20)), .seconds(5))
        XCTAssertEqual(SessionPageModel.rest(after: .milliseconds(800)), .seconds(8))
        XCTAssertEqual(SessionPageModel.rest(after: .seconds(30)), .seconds(15), "a busy Mac does not stop the page")
    }

    func testTheFirstCountSaysHowFarItIsAndLaterOnesDoNot() async throws {
        let script = Script(), model = SessionPageModel()
        script.steps = [0, 0.2, 0.1, 0.6]
        script.countTakes = .milliseconds(400)
        var seen: [Double] = []
        // The page is published for other reasons too, with the same count as before.
        let watch = model.$page.sink { if case .counting(let part)? = $0?.count, part != seen.last { seen.append(part) } }
        defer { watch.cancel() }
        var following = Task { await model.follow(id, reader: script) { nil } }
        await until("it is counted") { model.page?.usage != nil }
        XCTAssertEqual(seen, [0, 0.2, 0.6], "never back")
        following.cancel()
        await following.value

        // Opened again: the last numbers are there at once, and stay while it counts.
        seen = []
        model.show("another")
        XCTAssertNil(model.page?.usage)
        following = Task { await model.follow(id, reader: script) { nil } }
        await until("the page is back") { model.page?.id == self.id }
        XCTAssertNotNil(model.page?.usage)
        await until("counted once more") { script.asked.usage >= 2 }
        try await Task.sleep(for: .milliseconds(400))      // nothing is to happen
        XCTAssertEqual(seen, [])
        following.cancel()
        await following.value
    }

    /// The first count of a long session takes a minute: what needs no count is there meanwhile.
    func testAllButTheTokensIsThereWhileItCounts() async throws {
        let script = Script(), model = SessionPageModel()
        script.outline = SessionOutline(contextTokens: 412_000, startedAt: Date(timeIntervalSince1970: 1_000), subagents: .init(startedBySession: 44))
        script.steps = [0.2, 0.4]
        script.countTakes = .seconds(20)
        let following = Task { await model.follow(id, reader: script) { nil } }
        await until("the outline is there") { model.page?.known?.subagents.started == 44 }
        XCTAssertNil(model.page?.usage)
        XCTAssertTrue(model.page?.footer(now: Date())?.hasPrefix("context 412K · started ") == true)
        following.cancel()
        await following.value
    }

    /// Closed while it counted and opened again: it goes on from there, not still until it is over.
    func testTheProgressGoesOnAfterAPause() async throws {
        let script = Script(), model = SessionPageModel()
        script.steps = [0.5, 0.8]
        script.countTakes = .seconds(20)
        var following = Task { await model.follow(id, reader: script) { nil } }
        await until("it counts") { model.page?.count == .counting(0.5) }
        following.cancel()
        await following.value
        // The counter reports its share of the whole, what it read before included.
        script.steps = [0.55, 0.6]
        following = Task { await model.follow(id, reader: script) { nil } }
        await until("it goes on") { model.page?.count == .counting(0.55) }
        following.cancel()
        await following.value
    }

    /// An evening's count is not this morning's today, and at midnight a quiet page is counted anew.
    func testANewDayIsCountedAnew() async throws {
        // Six minutes before midnight, also on a day of 23 or 25 hours.
        let today = try XCTUnwrap(Calendar.current.dateInterval(of: .day, for: Date()))
        let clock = Clock(today.end.addingTimeInterval(-360))
        let script = Script(), model = SessionPageModel(time: { clock.now }, tick: .milliseconds(20))
        let file = try transcript()
        script.talkNow = SessionTalk(messages: messages("Done."), path: file.path)
        let following = Task { await model.follow(id, reader: script) { nil } }
        await until("it was counted") { model.page?.usage != nil && model.page?.hasTranscript == true }
        try await untilQuiet(script)
        let before = script.asked.usage
        try await Task.sleep(for: SessionPageModel.rest + .milliseconds(300))      // nothing is to happen
        XCTAssertEqual(script.asked.usage, before, "nothing is counted on the same day")
        clock.now += 3600
        await until("counted for the new day") { script.asked.usage > before }
        following.cancel()
        await following.value
    }

    /// The panel closed and opened again while a slow read of the first time still went on.
    func testAnOldFollowTakesNothingFromTheNewOne() async throws {
        let slow = Script(), script = Script(), model = SessionPageModel()
        slow.talkTakes = .milliseconds(600)
        let old = Task { await model.follow(id, reader: slow) { nil } }
        await until("the first reads") { slow.asked.talk == 1 }
        old.cancel()
        let following = Task { await model.follow(id, reader: script) { nil } }
        await until("the second has read") { script.asked.talk == 1 }
        await old.value
        try await Task.sleep(for: .milliseconds(100))
        model.stateChanged()
        await until("it hears of the change") { script.asked.talk > 1 }
        following.cancel()
        await following.value
    }

    /// What a list knows is the page's first frame, and the messages that then come go on from it:
    /// the same lines, with the same ages.
    func testTheFirstFrameGoesOverIntoTheMessages() throws {
        let start = Date(timeIntervalSince1970: 1_000), all = SessionMessages(newestFirst: [
            SessionMessage(author: .claude, text: "Fixing the rule.", at: start.addingTimeInterval(10_000)),
            SessionMessage(author: .you, text: "go on", at: start),
            SessionMessage(author: .claude, text: "Kept.", at: start.addingTimeInterval(-50)),
            SessionMessage(author: .you, text: "go on", at: start.addingTimeInterval(-60))])
        // Its newest entry is a tool's result, much later than both.
        let preview = SessionPreview(prompt: "go on", reply: "Fixing the rule.", tool: nil, title: nil, turn: .working, at: start.addingTimeInterval(11_000),
                                     promptAt: start, replyAt: start.addingTimeInterval(10_000))
        let first = SessionExchange.all(in: SessionPageModel.messages(of: preview))
        XCTAssertEqual(first, Array(SessionExchange.all(in: all).prefix(1)))
        let unknown = SessionPreview(prompt: "go on", reply: nil, tool: nil, title: nil, turn: .working, at: start)
        XCTAssertNil(SessionPageModel.messages(of: unknown).ownPrompt?.at, "no age rather than a wrong one")
    }

    func testTheFocusGoesToANeighbourWhenItsLineGoes() {
        let model = SessionPageModel(), now = Date()
        func questions(_ range: ClosedRange<Int>) -> [Question] { range.map { Question(id: "q-\($0)", kind: .choice, title: "Question \($0)", revision: "1") } }
        func rows() -> [SessionPageRow] { model.rows(showsMessages: true, terminal: false) }
        model.show(SessionPage(id: id, questions: questions(1...9)), now: now)
        model.moveFocus(by: -1, in: rows())
        XCTAssertEqual(model.focus, .allQuestions)
        model.showAllQuestions()
        XCTAssertEqual(model.focus, .question("q-6"), "the first that was hidden")
        model.keepFocus(in: rows())

        // Answered elsewhere: the next one; the last: the one before it.
        var page = SessionPage(id: id, questions: questions(1...9).filter { $0.id != "q-6" })
        model.show(page, now: now, focus: model.focus)
        model.keepFocus(in: rows())
        XCTAssertEqual(model.focus, .question("q-7"))
        page.questions = questions(1...5)
        model.show(page, now: now, focus: model.focus)
        model.keepFocus(in: rows())
        XCTAssertEqual(model.focus, .question("q-5"))
        page.questions = []
        model.show(page, now: now, focus: model.focus)
        model.keepFocus(in: rows())
        XCTAssertNil(model.focus)
    }

    func testACountThatCannotBeTrustedShowsNoNumbers() async throws {
        let script = Script(), model = SessionPageModel()
        let usage = SessionUsage(all: .init(total: TokenCount(written: 5)), contextTokens: 9, subagents: .init(startedBySession: 3), isTrustworthy: false)
        script.usageNow = .success(usage)
        let following = Task { await model.follow(id, reader: script) { nil } }
        await until("it says so") { model.page?.count == .unreadable(usage) }
        XCTAssertNil(model.page?.usage)
        XCTAssertNil(model.page?.footer(now: Date()), "the context is a number like the others")
        XCTAssertEqual(model.page?.known?.subagents.started, 3, "its subagents are known all the same")
        following.cancel()
        await following.value
    }

    func testASessionWithoutATranscriptGetsOneLater() async throws {
        let script = Script(), model = SessionPageModel()
        script.usageNow = .failure(GroveError.io("no transcript"))
        let live = LiveProcess(pid: 1, sessionId: id, cwd: "/", status: "idle", accountName: "work")
        let following = Task { await model.follow(id, reader: script) { live } }
        await until("it knows there is none") { model.page?.hasTranscript == false }
        XCTAssertEqual(model.page?.count, .waiting, "no count, and no zeros")
        let file = try transcript()
        script.talkNow = SessionTalk(messages: messages("Hello."), path: file.path)
        script.usageNow = .success(SessionUsage(contextTokens: 7))
        await until("it is found") { model.page?.hasTranscript == true && model.page?.usage?.contextTokens == 7 }
        following.cancel()
        await following.value
    }

    func testQuestionsThatCannotBeReadNowStay() async throws {
        let script = Script(), model = SessionPageModel()
        let signal = try transcript()
        script.files = [signal.path]
        script.questionsNow = SessionQuestions(open: [Question(id: "q-1", kind: .choice, title: "Keep it?", revision: "1")])
        let following = Task { await model.follow(id, reader: script) { nil } }
        await until("one question") { model.page?.questions.count == 1 }
        script.questionsNow = nil
        let before = script.asked.questions
        try append(to: signal)
        await until("asked again") { script.asked.questions > before }
        XCTAssertEqual(model.page?.questions.count, 1)
        script.questionsNow = SessionQuestions()
        try await Task.sleep(for: .milliseconds(600))
        try append(to: signal)
        await until("answered") { model.page?.questions.isEmpty == true }
        following.cancel()
        await following.value
    }

    /// Deleted and made anew between two looks, the store has the same path and is another file.
    func testTheQuestionsOfANewStoreAreHeard() async throws {
        let script = Script(), model = SessionPageModel()
        let signal = try transcript()
        script.files = [signal.path]
        let following = Task { await model.follow(id, reader: script) { nil } }
        await until("read") { script.asked.questions > 0 }
        try await untilQuiet(script)
        var before = script.asked.questions
        try FileManager.default.removeItem(at: signal)
        try Data().write(to: signal)
        await until("heard that it went") { script.asked.questions > before }
        try await untilQuiet(script)
        before = script.asked.questions
        try append(to: signal)
        await until("heard the new one", within: 5) { script.asked.questions > before }
        following.cancel()
        await following.value
    }

    func testTheKeyboardGoesThroughEveryLine() {
        let model = SessionPageModel()
        var prompts: [SessionMessage] = []
        for index in 0..<5 {
            let at = Date(timeIntervalSince1970: 1_000 - Double(index) * 10)
            prompts.append(SessionMessage(author: .claude, text: "reply \(index)", at: at.addingTimeInterval(1)))
            prompts.append(SessionMessage(author: .you, text: "prompt \(index)", at: at))
        }
        let questions = (0..<9).map { Question(id: "q-\($0)", kind: .choice, title: "Question \($0)", revision: "1") }
        model.show(SessionPage(id: id, messages: SessionMessages(newestFirst: prompts), questions: questions), now: Date())
        let rows = model.rows(showsMessages: true, terminal: true)
        XCTAssertEqual(rows.count, 3 * 2 + 1 + 1 + 5 + 1)
        XCTAssertEqual(rows.last, .allQuestions)
        model.moveFocus(by: 1, in: rows)
        XCTAssertEqual(model.focus, rows.first)
        model.moveFocus(by: -1, in: rows)
        XCTAssertEqual(model.focus, rows.first, "it stops at the ends")
        model.focus = nil
        model.moveFocus(by: -1, in: rows)
        XCTAssertEqual(model.focus, .allQuestions)
        model.toggleEarlier()
        model.showAllQuestions()
        XCTAssertEqual(model.rows(showsMessages: true, terminal: false).count, 5 * 2 + 1 + 9)
        XCTAssertEqual(model.rows(showsMessages: false, terminal: false).count, 9, "with previews off no message is a line")
        model.moveFocus(by: 1, in: [])
        XCTAssertNil(model.focus)
    }
}
