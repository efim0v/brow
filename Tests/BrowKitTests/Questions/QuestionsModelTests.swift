// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import XCTest
@testable import GroveAppKit
@testable import BrowKit
@testable import GroveCore

/// A made-up Brow folder with the real store in it, a connected tree, two accounts, and a clock
/// that can be put forward.
@MainActor
final class QuestionsWorld {
    final class Clock: @unchecked Sendable {
        private let lock = NSLock()
        private var ahead: TimeInterval = 0
        var now: Date { lock.withLock { Date().addingTimeInterval(ahead) } }
        func pass(_ seconds: TimeInterval) { lock.withLock { ahead += seconds } }
    }

    let root: URL
    let clock = Clock()
    /// The session's own side: the store as its tool server has it open.
    let agent: HarnessStore
    let model: QuestionsModel
    var answersFile: String { root.path + "/pages/checklist/answers/answers.json" }
    var tree: String { root.path + "/pages/tree" }
    var account: String { root.path + "/account" }

    init(tree withTree: Bool = false) throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("questions-\(UUID().uuidString)")
        let files = FileManager.default
        for path in ["pages/tree/sources", "pages/checklist/answers", "account/sessions", "account/projects"] {
            try files.createDirectory(at: root.appendingPathComponent(path), withIntermediateDirectories: true)
        }
        let folder = HarnessFolder(root: root.appendingPathComponent("brow"))
        agent = try HarnessStore(folder: folder)
        let clock = clock
        model = QuestionsModel(folder: folder, isLive: { _ in true }, clock: { clock.now })
        var around = QuestionSurroundings()
        around.configDirs = [root.path + "/account"]
        around.projects = [root.path + "/acme-shop": "acme-shop"]
        model.surroundings = around
        if withTree {
            try publish()
            try WorkTrees(store: agent).connect(tree, now: clock.now)
        }
        model.start()
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    func publish(title: String = "Keep the paper map?", state: String = "ask") throws {
        let source: [String: Any] = [
            "contract": 1, "source": "guide", "title": "Trail guide", "updated": "20.12 10:00", "branches": [["path": "guide", "name": "Guide"]],
            "leaves": [
                ["id": "guide-map", "path": "guide", "title": title, "kind": "decide", "state": state, "options": ["Yes", "No"], "recommend": "Yes, for a year."],
                ["id": "guide-parts", "path": "guide", "title": "Two things", "kind": "decide", "state": "ask",
                 "questions": [["q": "Which paper?", "rec": "The thin one"], "How many copies?"]],
                ["id": "guide-check", "path": "guide", "title": "The map opens at once", "kind": "phone", "state": "ask", "build": "101", "steps": ["Open it"]],
            ],
        ]
        try JSONSerialization.data(withJSONObject: source).write(to: URL(fileURLWithPath: tree + "/sources/guide.json"), options: .atomic)
    }

    /// `inPlace`, as Claude Code writes it: over the old one, so that its folder has nothing to say.
    func session(_ id: String, name: String, status: String, pid: Int32, since: TimeInterval = 300, inPlace: Bool = false) throws {
        let cwd = root.path + "/acme-shop"
        let record: [String: Any] = ["pid": Int(pid), "sessionId": id, "cwd": cwd, "status": status, "kind": "interactive", "name": name,
                                     "statusUpdatedAt": Int(clock.now.addingTimeInterval(-since).timeIntervalSince1970 * 1000)]
        try JSONSerialization.data(withJSONObject: record).write(to: URL(fileURLWithPath: account + "/sessions/\(pid).json"), options: inPlace ? [] : .atomic)
    }

    @discardableResult
    func ask(_ title: String, from session: String, holds: Bool = true, kind: Question.Kind = .choice, build: String? = nil,
             default action: NewQuestion.Default? = nil) throws -> String {
        let parts = kind == .choice ? [Question.Part(options: [.init(key: "1", text: "Yes"), .init(key: "2", text: "No")], advice: .option("1"))] : []
        let new = NewQuestion(title: title, why: "It decides what comes next.", kind: kind, parts: parts,
                              steps: kind == .check ? ["Open it"] : [], expect: kind == .check ? "It opens." : nil, build: build,
                              holds: holds, minutes: 2, withoutAnswer: action)
        return try agent.ask([new], from: Asker(id: session, configDir: account, cwd: root.path + "/acme-shop"), now: clock.now)[0].id
    }

    /// What the session's call of `answers` hands it now.
    func answers(to session: String) throws -> [String] {
        try agent.takeAnswers(for: Asker(id: session), now: clock.now).flatMap { $0.answer.words.map(\.answer) + [$0.answer.note].compactMap { $0 } }
    }

    func read() async {
        model.refresh()
        await model.caughtUp()
    }

    func question(_ id: String) throws -> Question { try XCTUnwrap(model.question(id)) }

    func leaf(_ id: String) throws -> [String: AnyHashable]? { try AnswersFile.read(answersFile)[id] as? [String: AnyHashable] }

    /// Waits for something that happens by itself.
    func eventually(_ what: String, within seconds: TimeInterval = 30, _ isTrue: () throws -> Bool) async throws {
        let end = Date().addingTimeInterval(seconds)
        while try !isTrue() {
            guard Date() < end else { return XCTFail("never: \(what)") }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
    }
}

@MainActor
final class QuestionsModelTests: XCTestCase {
    // MARK: - An answer on its way

    /// Given on the form, it reaches the session's call once, and no second time.
    func testAnAnswerReachesItsSessionOnce() async throws {
        let world = try QuestionsWorld()
        let id = try world.ask("Raise the limit?", from: "media")
        await world.read()
        var next: Question?
        let form = world.model.form(for: try world.question(id)) { next = $0 }
        form.write("for video only", in: nil)
        form.press(.answer)
        XCTAssertEqual(next?.id, id)
        XCTAssertEqual(world.model.open, [], "gone at once")
        await world.model.caughtUp()
        XCTAssertEqual(try world.answers(to: "media"), [], "it can still be undone")
        world.clock.pass(11)
        XCTAssertEqual(try world.answers(to: "media"), ["Yes", "for video only"])
        XCTAssertEqual(try world.answers(to: "media"), [])
        await world.read()
        XCTAssertNotNil(world.model.sent.first?.readAt)
        XCTAssertEqual(world.model.open, [])
    }

    func testUndoTakesItBackAsADraft() async throws {
        let world = try QuestionsWorld()
        let id = try world.ask("Raise the limit?", from: "media")
        await world.read()
        let form = world.model.form(for: try world.question(id)) { _ in }
        form.choose(.option("2"))
        form.write("too dear", in: nil)
        form.answer()
        await world.model.caughtUp()
        XCTAssertEqual(world.model.leaving.map(\.question.id), [id])
        let back = await world.model.undo("media")
        XCTAssertEqual(back, id)
        XCTAssertEqual(world.model.leaving, [])
        world.clock.pass(3600)
        XCTAssertEqual(try world.answers(to: "media"), [])
        let again = world.model.form(for: try world.question(id)) { _ in }
        XCTAssertEqual(again.chosen(), .option("2"))
        XCTAssertEqual(again.draft.note, "too dear")
    }

    /// Answers to one session travel together: none leaves while its next card is in front.
    func testAnswersWaitForTheOtherCardsOfTheirSession() async throws {
        let world = try QuestionsWorld()
        let first = try world.ask("Raise the limit?", from: "media")
        world.clock.pass(2)
        let second = try world.ask("Keep the old format?", from: "media")
        world.clock.pass(2)
        let other = try world.ask("Which court?", from: "lease")
        await world.read()
        XCTAssertEqual(world.model.begin([first, second, other]), first)
        world.model.turned(to: first)
        world.model.answer(try world.question(first), with: .advised(for: try world.question(first)))
        XCTAssertEqual(world.model.next(after: first), second)
        world.model.turned(to: second)
        await world.model.caughtUp()
        world.clock.pass(60)
        XCTAssertEqual(try world.answers(to: "media"), [])
        world.model.answer(try world.question(second), with: .advised(for: try world.question(second)))
        XCTAssertEqual(world.model.next(after: second), other)
        world.model.turned(to: other)
        await world.model.caughtUp()
        XCTAssertEqual(try world.answers(to: "media"), [], "ten seconds more to undo")
        world.clock.pass(11)
        XCTAssertEqual(try world.answers(to: "media"), ["Yes", "Yes"])
    }

    func testClosingThePanelGivesAMinuteAndSendNowNone() async throws {
        let world = try QuestionsWorld()
        for title in ["One?", "Two?"] { try world.ask(title, from: "media") }
        await world.read()
        let ids = world.model.home.all
        world.model.begin(ids)
        world.model.turned(to: ids[0])
        world.model.answer(try world.question(ids[0]), with: .advised(for: try world.question(ids[0])))
        world.model.panelClosed()
        await world.model.caughtUp()
        world.clock.pass(50)
        XCTAssertEqual(try world.answers(to: "media"), [])
        world.clock.pass(11)
        XCTAssertEqual(try world.answers(to: "media"), ["Yes"])
        await world.read()
        world.model.answer(try world.question(ids[1]), with: .advised(for: try world.question(ids[1])))
        await world.model.caughtUp()
        world.model.sendNow("media")
        await world.model.caughtUp()
        XCTAssertEqual(try world.answers(to: "media"), ["Yes"])
    }

    /// Killed in the middle: the answer and its time are in the store, and it arrives.
    func testNothingIsLostWhenBrowIsGone() async throws {
        let world = try QuestionsWorld(tree: true)
        let id = try world.ask("Raise the limit?", from: "media")
        try world.ask("And the other?", from: "media")
        await world.read()
        world.model.begin([id])
        world.model.turned(to: id)
        world.model.answer(try world.question(id), with: .advised(for: try world.question(id)))
        let leaf = try world.question("tree/guide-map")
        world.model.answer(leaf, with: Reply(.picks([.option("2")]), note: "too heavy"))
        await world.model.caughtUp()
        world.model.kill()
        world.clock.pass(QuestionDesk.inHand + 1)
        XCTAssertEqual(try world.answers(to: "media"), ["Yes"])
        XCTAssertNil(try world.leaf("guide-map"))
        let next = QuestionsModel(folder: world.agent.db.folder, isLive: { _ in true }, clock: { [clock = world.clock] in clock.now })
        next.start()
        await next.caughtUp()
        XCTAssertEqual(try world.leaf("guide-map"), ["opt": "2", "text": "too heavy"])
    }

    /// Quit from the menu: what was answered goes at once, the half-written stays.
    func testQuittingSendsWhatWasAnswered() async throws {
        let world = try QuestionsWorld(tree: true)
        let id = try world.ask("Raise the limit?", from: "media")
        let half = try world.ask("And the other?", from: "media")
        await world.read()
        world.model.answer(try world.question(id), with: .advised(for: try world.question(id)))
        world.model.answer(try world.question("tree/guide-check"), with: Reply(.doesNotWork, note: "It stays grey."))
        world.model.form(for: try world.question(half)) { _ in }.write("not sure yet", in: nil)
        world.model.finish()
        XCTAssertEqual(try world.answers(to: "media"), ["Yes"])
        XCTAssertEqual(try world.leaf("guide-check"), ["status": "bad", "text": "It stays grey."])
        XCTAssertEqual(try world.agent.draft(half)?.note, "not sure yet")
    }

    // MARK: - A tree

    /// The very fields its page writes, and nobody had to look for them to get there.
    func testATreesAnswerGetsIntoItsFileByItself() async throws {
        let world = try QuestionsWorld(tree: true)
        await world.read()
        world.model.answer(try world.question("tree/guide-parts"), with: Reply(.picks([.advised, .text("200")])))
        world.model.answer(try world.question("tree/guide-map"), with: .advised(for: try world.question("tree/guide-map")))
        await world.model.caughtUp()
        XCTAssertNil(try world.leaf("guide-parts"))
        try WorkTrees(store: world.agent).release(at: world.clock.now.addingTimeInterval(0.3))
        try await world.eventually("the answers are in the file") { try world.leaf("guide-parts") != nil && world.leaf("guide-map") != nil }
        XCTAssertEqual(try world.leaf("guide-parts"), ["r1": true, "q2": "200"])
        XCTAssertEqual(try world.leaf("guide-map"), ["rec": true])
    }

    func testAChangedLeafIsSeenAndItsAnswerIsNotSent() async throws {
        let world = try QuestionsWorld(tree: true)
        await world.read()
        let form = world.model.form(for: try world.question("tree/guide-map")) { _ in }
        form.write("the blue one", in: nil)
        try world.publish(title: "Keep the paper map for a year?")
        try await world.eventually("the page's folder is watched") { form.hasChanged }
        XCTAssertNil(form.chosen())
        XCTAssertEqual(form.draft.note, "the blue one")
    }

    /// Its author rewrites a question between the answer and its leaving: the user hears of it.
    func testAnAnswerToAnOlderQuestionComesBack() async throws {
        let world = try QuestionsWorld(tree: true)
        await world.read()
        world.model.answer(try world.question("tree/guide-map"), with: .advised(for: try world.question("tree/guide-map")))
        await world.model.caughtUp()
        try world.publish(title: "Keep the paper map for a year?")
        world.clock.pass(11)
        await world.read()
        XCTAssertNil(try world.leaf("guide-map"))
        let form = world.model.form(for: try world.question("tree/guide-map")) { _ in }
        XCTAssertEqual(form.notice, "This question has changed. Your answer did not go out.")
    }

    // MARK: - The home

    func testTheHomeIsInTheOrderToAnswer() async throws {
        let world = try QuestionsWorld()
        try world.session("media", name: "media-upload", status: "idle", pid: 11)
        try world.session("search", name: "search-filters", status: "busy", pid: 12)
        try world.session("ship", name: "checkout-redesign", status: "waiting", pid: 13)
        let limit = try world.ask("Raise the limit?", from: "media")
        try world.ask("Filters?", from: "search")
        try world.ask("Does it close?", from: "search", holds: false, kind: .check, build: "99")
        try world.ask("Does it open?", from: "media", holds: false, kind: .check, build: "101")
        world.model.isInView(true)
        await world.model.caughtUp()
        let home = world.model.home
        XCTAssertEqual(home.standing.map(\.name), ["media-upload"])
        XCTAssertEqual(home.standing.first?.project, "acme-shop")
        XCTAssertEqual(home.standing.first?.questions, [limit])
        XCTAssertEqual(home.canWait.map(\.name), ["search-filters"])
        XCTAssertEqual(home.inTerminal.map(\.name), ["checkout-redesign"])
        XCTAssertEqual(home.checks.map(\.build), ["101", "99"])
        XCTAssertEqual(world.model.mark, NotchMark(needsYou: 1, quiet: 4))
        XCTAssertEqual(home.working, 1)
    }

    /// The yellow number follows what the session does, without a timer and with the panel shut.
    func testTheNumberFollowsTheSession() async throws {
        let world = try QuestionsWorld()
        try world.session("media", name: "media-upload", status: "busy", pid: 11)
        try world.ask("Raise the limit?", from: "media")
        try await world.eventually("the question is read") { world.model.open.count == 1 }
        XCTAssertEqual(world.model.standing, 0)
        try world.session("media", name: "media-upload", status: "idle", pid: 11)
        try await world.eventually("the session stands still") { world.model.standing == 1 }
    }

    /// Claude Code writes the state into the same file. Closed and open, the panel sees it.
    func testAStateWrittenInPlaceIsSeen() async throws {
        let world = try QuestionsWorld()
        try world.session("media", name: "media-upload", status: "busy", pid: 11)
        try world.ask("Raise the limit?", from: "media")
        try await world.eventually("the question is read") { world.model.open.count == 1 }
        try world.session("media", name: "media-upload", status: "idle", pid: 11, inPlace: true)
        try await world.eventually("it stands still") { world.model.standing == 1 }
        world.model.isInView(true)
        await world.model.caughtUp()
        try world.session("media", name: "media-upload", status: "busy", pid: 11, since: 0, inPlace: true)
        try await world.eventually("it works again") { world.model.standing == 0 }
    }

    /// Fourteen sessions change their records all day. With the panel closed only the one that a
    /// question holds up matters, and nothing is read for the others.
    func testOtherSessionsCostNothingWhileThePanelIsClosed() async throws {
        let world = try QuestionsWorld()
        try world.session("media", name: "media-upload", status: "idle", pid: 11)
        try world.session("search", name: "search-filters", status: "busy", pid: 12)
        try world.ask("Raise the limit?", from: "media")
        try await world.eventually("the question is read") { world.model.standing == 1 }
        // The look that follows a new watch.
        let reads = try await quiet(world.model, for: 3.5)
        for round in 0..<20 {
            try world.session("search", name: "search-filters", status: round % 2 == 0 ? "idle" : "busy", pid: 12, since: 0, inPlace: round % 4 < 2)
            try world.session("extra-\(round)", name: "field-notes", status: "busy", pid: Int32(20 + round), since: 0)
            try await Task.sleep(nanoseconds: 200_000_000)
        }
        await world.model.caughtUp()
        XCTAssertEqual(world.model.reads, reads)
    }

    /// The store cannot be read, and something in it has long been due: it is not tried again
    /// and again, the page says why it shows nothing newer, and it goes on by itself afterwards.
    func testAStoreThatCannotBeReadIsNotReadOverAndOver() async throws {
        let world = try QuestionsWorld()
        try world.ask("Raise the limit?", from: "media")
        let due = try world.ask("Tab order?", from: "media", holds: false, default: .init(after: 3600, action: "Yes", canBeUndone: true))
        await world.read()
        XCTAssertNil(world.model.problem)
        try world.agent.db.write { try $0.run("ALTER TABLE question RENAME TO gone") }
        world.clock.pass(3601)
        await world.read()
        XCTAssertNotNil(world.model.problem)
        XCTAssertEqual(world.model.open.count, 2, "what was read last stays")
        try await Task.sleep(nanoseconds: 500_000_000)
        await world.model.caughtUp()
        let reads = world.model.reads
        try await Task.sleep(nanoseconds: 1_500_000_000)
        XCTAssertLessThanOrEqual(world.model.reads - reads, 1)
        try world.agent.db.write { try $0.run("ALTER TABLE gone RENAME TO question") }
        await world.read()
        XCTAssertNil(world.model.problem)
        XCTAssertEqual(world.model.decided.map(\.question.id), [due])
    }

    /// Deleted under the running app, the store is not read and written on as if somebody heard it.
    func testADeletedStoreIsLeft() async throws {
        let world = try QuestionsWorld()
        try world.ask("Raise the limit?", from: "media")
        await world.read()
        XCTAssertEqual(world.model.open.count, 1)
        let folder = world.agent.db.folder, files = FileManager.default
        for name in try files.contentsOfDirectory(atPath: folder.root.path).sorted(by: >) { try files.removeItem(at: folder.root.appendingPathComponent(name)) }
        try await world.eventually("it is seen") { world.model.open.isEmpty }
        XCTAssertFalse(files.fileExists(atPath: folder.database.path), "looking makes no new one")
        // The next session that asks makes it anew.
        let agent = try HarnessStore(folder: folder)
        let id = try agent.ask([NewQuestion(title: "Tab order?", why: "It decides what comes next.", kind: .check, steps: ["Open it"], expect: "It opens.", build: "1")],
                               from: Asker(id: "sync"), now: world.clock.now)[0].id
        try await world.eventually("the new question is there") { world.model.open.map(\.id) == [id] }
    }

    /// A check that keeps its session waiting stands with the session's questions, and the number on
    /// the page is the number of cards.
    func testACheckThatHoldsItsSessionUpIsCounted() async throws {
        let world = try QuestionsWorld()
        try world.session("media", name: "media-upload", status: "idle", pid: 11)
        let question = try world.ask("Raise the limit?", from: "media")
        let holding = try world.ask("Does the upload finish?", from: "media", kind: .check, build: "101")
        let other = try world.ask("Does it open?", from: "media", holds: false, kind: .check, build: "101")
        await world.read()
        XCTAssertEqual(Set(try XCTUnwrap(world.model.home.standing.first).questions), [question, holding])
        XCTAssertEqual(world.model.home.checks.flatMap(\.questions), [other])
        XCTAssertEqual(Set(world.model.questions(of: "media")), [question, holding, other])
        XCTAssertEqual(world.model.questionsBySession["media"], SessionQuestionCount(count: 3, holdsUp: true))
    }

    // MARK: - An answer that did not go

    /// The session's last question was rewritten in the very moment. He is told, and turning the
    /// page or typing elsewhere does not take the line away.
    func testARefusedAnswerIsSaidUntilItIsLookedAt() async throws {
        let world = try QuestionsWorld()
        let id = try world.ask("Raise the limit?", from: "media")
        let other = try world.ask("Which court?", from: "lease")
        await world.read()
        world.model.begin([id, other])
        world.model.turned(to: id)
        let old = try world.question(id)
        try world.agent.db.write { try $0.run("UPDATE question SET revision = 'newer' WHERE id = '\(id)'") }
        world.model.answer(old, with: .advised(for: old))
        world.model.turned(to: other)
        world.model.form(for: try world.question(other)) { _ in }.write("the clay one", in: nil)
        await world.model.caughtUp()
        await world.read()
        XCTAssertEqual(world.model.troubles.map(\.id), [id])
        XCTAssertEqual(world.model.troubles.first?.text, "Your answer to “Raise the limit?” did not go out. This question has changed. Look at it again.")
        XCTAssertEqual(world.model.troubles.first?.action, "Look again")
        XCTAssertTrue(world.model.open.contains { $0.id == id })
        world.model.turned(to: id)
        XCTAssertEqual(world.model.troubles, [])
    }

    /// The strip still says "Undo", but a call has just taken the answer.
    func testAnUndoThatComesTooLateSaysSo() async throws {
        let world = try QuestionsWorld()
        try world.session("media", name: "media-upload", status: "idle", pid: 11)
        let id = try world.ask("Raise the limit?", from: "media")
        await world.read()
        world.model.answer(try world.question(id), with: .advised(for: try world.question(id)))
        await world.model.caughtUp()
        world.clock.pass(11)
        XCTAssertEqual(try world.answers(to: "media"), ["Yes"])
        let back = await world.model.undo("media")
        XCTAssertNil(back)
        let trouble = try XCTUnwrap(world.model.troubles.first)
        XCTAssertEqual(trouble.text, "Too late: media-upload has your answer to “Raise the limit?”.")
        XCTAssertEqual(trouble.action, "Correct it")
        // It can be corrected: the answer he gave is in the form, and a new one goes after it.
        let form = world.model.form(for: try world.question(id)) { _ in }
        XCTAssertEqual(form.taken?.words, "Yes")
        XCTAssertEqual(form.taken?.isYours, true)
        XCTAssertEqual(form.chosen(), .option("1"))
        form.choose(.option("2"))
        form.answer()
        await world.model.caughtUp()
        world.clock.pass(11)
        XCTAssertEqual(try world.answers(to: "media"), ["No"])
    }

    /// The panel was closed on a card and opened again: the answers of its session still wait for
    /// each other.
    func testAnswersWaitForEachOtherAfterReopening() async throws {
        let world = try QuestionsWorld()
        for title in ["One?", "Two?", "Three?"] { try world.ask(title, from: "media") }
        await world.read()
        let ids = world.model.home.all
        let section = QuestionsSection(model: world.model)
        section.visibilityChanged(true)
        section.start(ids)
        section.visibilityChanged(false)
        world.model.panelClosed()
        section.visibilityChanged(true)
        world.model.answer(try world.question(ids[0]), with: .advised(for: try world.question(ids[0])))
        await world.model.caughtUp()
        world.clock.pass(30)
        XCTAssertEqual(try world.answers(to: "media"), [], "two cards of it are still in front")
    }

    // MARK: - A question that was rewritten

    /// He chose on it, Brow was quit, and its author rewrote it: his choice is not taken for the new one.
    func testAChoiceForAnOlderQuestionIsNotTakenAfterARestart() async throws {
        let world = try QuestionsWorld(tree: true)
        await world.read()
        let form = world.model.form(for: try world.question("tree/guide-map")) { _ in }
        form.choose(.option("2"))
        form.write("too heavy", in: nil)
        world.model.finish()
        try world.publish(title: "Print the map on both sides?")
        let next = QuestionsModel(folder: world.agent.db.folder, isLive: { _ in true }, clock: { [clock = world.clock] in clock.now })
        next.start()
        await next.caughtUp()
        let again = next.form(for: try XCTUnwrap(next.question("tree/guide-map"))) { _ in }
        XCTAssertNil(again.chosen())
        XCTAssertEqual(again.draft.note, "too heavy", "his words are his")
        XCTAssertEqual(again.notice, "This question has changed.")
    }

    // MARK: - What needs a yes

    /// Publishing and deleting are answered one by one, whoever asks and whatever is suggested.
    func testNothingThatNeedsAYesIsAcceptedTogether() async throws {
        let world = try QuestionsWorld()
        for title in ["Publish the beta to 40 testers?", "Delete the old uploads?", "Colour of a route?", "Metres or feet?", "How many maps?"] {
            try world.ask(title, from: "media", holds: false)
        }
        await world.read()
        let review = try XCTUnwrap(world.model.home.reviews.first)
        XCTAssertEqual(Set(review.questions.compactMap(world.model.question).map(\.title)), ["Colour of a route?", "Metres or feet?", "How many maps?"])
        let publish = try XCTUnwrap(world.model.open.first { $0.title.hasPrefix("Publish") })
        XCTAssertNil(world.model.form(for: publish) { _ in }.chosen(), "nor is it chosen beforehand")
        world.model.acceptAdvice(world.model.open.map(\.id))
        XCTAssertEqual(world.model.open.count, 2)
    }

    func testNotNowBringsThemBackLater() async throws {
        let world = try QuestionsWorld()
        let id = try world.ask("Raise the limit?", from: "media")
        await world.read()
        world.model.putOff([id], until: world.clock.now.addingTimeInterval(3 * 3600))
        XCTAssertEqual(world.model.open, [])
        await world.model.caughtUp()
        XCTAssertEqual(world.model.open, [])
        world.clock.pass(3 * 3600 + 1)
        await world.read()
        XCTAssertEqual(world.model.open.map(\.id), [id])
    }

    func testWhatWasDecidedWithoutHimCanBeCorrected() async throws {
        let world = try QuestionsWorld()
        let id = try world.ask("Tab order?", from: "media", holds: false, default: .init(after: 3600, action: "Yes", canBeUndone: true))
        world.clock.pass(3601)
        await world.read()
        XCTAssertEqual(world.model.decided.map(\.question.id), [id])
        XCTAssertEqual(try world.answers(to: "media"), ["Yes"])
        let form = world.model.form(for: try world.question(id)) { _ in }
        XCTAssertEqual(form.taken?.words, "Yes")
        form.choose(.option("2"))
        form.answer()
        await world.model.caughtUp()
        world.clock.pass(11)
        XCTAssertEqual(try world.answers(to: "media"), ["No"])
        await world.read()
        XCTAssertEqual(world.model.decided, [])
    }

    // MARK: - Nothing for nothing

    /// No database, no reading, no timer until somebody asks something.
    func testItSleepsUntilSomethingHappens() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("questions-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = HarnessFolder(root: root)
        let model = QuestionsModel(folder: folder)
        model.start()
        await model.caughtUp()
        XCTAssertFalse(model.isOn)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.database.path))
        let store = try HarnessStore(folder: folder)
        _ = try store.ask([NewQuestion(title: "Raise the limit?", why: "Clips are 90 MB.", parts: [Question.Part(options: [.init(key: "1", text: "Yes"), .init(key: "2", text: "No")])])], from: Asker(id: "media"))
        try await waitUntil("the question to be read") { !model.open.isEmpty }
        XCTAssertTrue(model.isOn)
        // Its own reading must not wake it again.
        let reads = try await quiet(model, for: 1.5)
        try await Task.sleep(nanoseconds: 1_500_000_000)      // nothing is to happen
        XCTAssertEqual(model.reads, reads)
    }

    /// Reads come late on a busy Mac: the number of them once none came for `seconds`.
    private func quiet(_ model: QuestionsModel, for seconds: Double, file: StaticString = #filePath, line: UInt = #line) async throws -> Int {
        let end = Date().addingTimeInterval(30)
        while true {
            let reads = model.reads
            try await Task.sleep(nanoseconds: UInt64(seconds * 1e9))
            await model.caughtUp()
            if model.reads == reads { return reads }
            guard Date() < end else { XCTFail("it goes on reading", file: file, line: line); return model.reads }
        }
    }

    // MARK: - Folders connected in Settings

    /// Nobody has to know a command for it, and what goes wrong is said where the folder was chosen.
    func testAFolderIsConnectedAndDisconnected() async throws {
        let world = try QuestionsWorld()
        let model = world.model
        await world.read()
        XCTAssertFalse(model.isOn)

        let nothingThere = await model.connect(world.tree)
        XCTAssertTrue(nothingThere?.contains("no tree Brow can read") ?? false, nothingThere ?? "connected")
        XCTAssertNil(model.problem, "that is not the tab's")

        try world.publish()
        // The folder the tree's folder lies in will do.
        let connected = await model.connect(world.root.path + "/pages")
        XCTAssertNil(connected)
        XCTAssertEqual(model.trees.map(\.folder), [canonicalPath(world.tree)])
        XCTAssertTrue(model.isOn, "the tab is there, though Claude may not use Brow")

        let disconnected = await model.disconnect(model.trees[0].folder)
        XCTAssertNil(disconnected)
        XCTAssertEqual(model.trees.count, 0)
        XCTAssertFalse(model.isOn)
    }
}
