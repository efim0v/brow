// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import XCTest
@testable import GroveCore

/// The life of a question, on one store and a clock of the test's own.
final class HarnessStoreTests: XCTestCase {
    private var fixture: HarnessFixture!
    private var store: HarnessStore!
    private let media = Asker(id: "media-upload")

    override func setUpWithError() throws {
        fixture = try HarnessFixture()
        store = try fixture.store()
    }

    override func tearDown() {
        store = nil
        fixture = nil
    }

    private func ask(_ question: NewQuestion = HarnessFixture.choice(), from asker: Asker? = nil, at seconds: TimeInterval = 0) throws -> String {
        try store.ask([question], from: asker ?? media, now: fixture.at(seconds))[0].id
    }

    private func assertRefused(_ part: String, file: StaticString = #filePath, line: UInt = #line, _ body: () throws -> Void) {
        XCTAssertThrowsError(try body(), file: file, line: line) { error in
            guard case QuestionError.refused(let why) = error else { return XCTFail("\(error)", file: file, line: line) }
            XCTAssertTrue(why.contains(part), why, file: file, line: line)
        }
    }

    // MARK: - Files

    func testOnlyTheUserCanReadTheFiles() throws {
        _ = try ask()
        let names = try FileManager.default.contentsOfDirectory(atPath: fixture.folder.root.path)
        XCTAssertTrue(names.contains("harness.db-wal"), "\(names)")
        for name in names {
            let mode = try FileManager.default.attributesOfItem(atPath: fixture.folder.root.path + "/" + name)[.posixPermissions] as? Int
            XCTAssertEqual(mode, 0o600, name)
        }
        let folder = try FileManager.default.attributesOfItem(atPath: fixture.folder.root.path)[.posixPermissions] as? Int
        XCTAssertEqual(folder, 0o700)
    }

    func testAFileOthersCouldReadIsClosedToThem() throws {
        store = nil
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: fixture.folder.database.path)
        store = try fixture.store()
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: fixture.folder.database.path)[.posixPermissions] as? Int, 0o600)
    }

    func testADamagedFileIsReportedAndLeftAlone() throws {
        store = nil
        let other = HarnessFolder(root: fixture.root.appendingPathComponent("other"))
        try FileManager.default.createDirectory(at: other.root, withIntermediateDirectories: true)
        let bytes = Data(String(repeating: "not a database ", count: 200).utf8)
        try bytes.write(to: other.database)
        XCTAssertThrowsError(try HarnessStore(folder: other)) { XCTAssertEqual($0 as? HarnessError, .damaged(other.database.path)) }
        XCTAssertEqual(try Data(contentsOf: other.database), bytes)
    }

    /// The app is newer than the `brow` a session still runs: columns and tables that one does
    /// not know do not disturb it.
    func testAnOlderBrowWorksOnANewerFile() throws {
        try store.db.run("ALTER TABLE question ADD COLUMN mood TEXT")
        try store.db.run("ALTER TABLE answer ADD COLUMN mood TEXT")
        try store.db.run("CREATE TABLE lease(id TEXT)")
        try store.db.run("PRAGMA user_version=99")
        store = try fixture.store()
        let id = try ask()
        try store.answer(id, with: Reply(.picks([.option("2")])), pause: 0, now: fixture.at(1))
        XCTAssertEqual(try store.takeAnswers(for: media, now: fixture.at(2)).map(\.answer.words.first?.answer), ["Keep 25 MB"])
        XCTAssertEqual(try store.db.rows("PRAGMA user_version").first?.int("user_version"), 99)
    }

    /// And the other way round: a file an older one made gets the columns it lacks.
    func testANewerBrowAddsWhatAnOlderFileLacks() throws {
        let id = try ask()
        try store.db.run("ALTER TABLE question DROP COLUMN minutes")
        try store.db.run("DROP TABLE progress")
        try store.db.run("PRAGMA user_version=0")
        store = try fixture.store()
        XCTAssertEqual(try store.question(id)?.title, HarnessFixture.choice().title)
        try store.say([.init(key: "a", title: "Upload in parts")], from: media, now: fixture.at(1))
        XCTAssertNotNil(try ask(HarnessFixture.choice("Another?", minutes: 3)))
    }

    func testDeletedTextIsNotInTheFileAnyMore() throws {
        let id = try ask(HarnessFixture.choice("Zanzibar or Quito?"))
        try store.clear(session: media.id)
        XCTAssertNil(try store.question(id))
        store = nil   // The last one out folds the log into the file.
        for name in try FileManager.default.contentsOfDirectory(atPath: fixture.folder.root.path) {
            let data = try Data(contentsOf: fixture.folder.root.appendingPathComponent(name))
            XCTAssertNil(data.range(of: Data("Zanzibar".utf8)), name)
        }
    }

    // MARK: - Asking

    func testTheSameQuestionTwiceIsOneQuestion() throws {
        let id = try ask()
        let again = try store.ask([HarnessFixture.choice()], from: media, now: fixture.at(5))
        XCTAssertEqual(again, [.init(id: id, alreadyAsked: true, changed: false)])
        XCTAssertEqual(try store.open().map(\.revision), ["1"])
    }

    func testAnotherSessionMayAskTheSame() throws {
        let id = try ask()
        XCTAssertNotEqual(id, try ask(from: Asker(id: "offline-sync")))
    }

    func testAChangedQuestionTakesTheChoiceAndLeavesTheNote() throws {
        let id = try ask()
        let shown = try XCTUnwrap(store.question(id))
        try store.setDraft(ReplyDraft(picks: [0: .option("2")], note: "not on mobile data"), for: id, now: fixture.at(1))
        let changed = try store.ask([HarnessFixture.choice(options: ["100 MB", "200 MB", "Keep 25 MB"])], from: media, now: fixture.at(2))
        XCTAssertEqual(changed, [.init(id: id, alreadyAsked: true, changed: true)])
        XCTAssertEqual(try store.draft(id), ReplyDraft(note: "not on mobile data"))
        XCTAssertThrowsError(try store.answer(id, with: Reply(.picks([.option("2")])), revision: shown.revision, now: fixture.at(3))) {
            XCTAssertEqual($0 as? QuestionError, .changed)
        }
        XCTAssertEqual(try store.question(id)?.askedAt, fixture.at(0), "it waits since it was first asked")
    }

    func testAChangeWithinThePauseVoidsTheAnswer() throws {
        let id = try ask()
        try store.answer(id, with: Reply(.picks([.text("50 MB for all")])), now: fixture.at(10))
        _ = try store.ask([HarnessFixture.choice(options: ["A", "B"])], from: media, now: fixture.at(15))
        XCTAssertEqual(try store.question(id)?.state, .open)
        XCTAssertEqual(try store.takeAnswers(for: media, now: fixture.at(60)), [])
        XCTAssertEqual(try store.draft(id), ReplyDraft(note: "50 MB for all"), "what the user wrote is not lost")
    }

    func testAnAnswerThatWaitsIsReadBeforeTheQuestionChanges() throws {
        let id = try ask()
        try store.answer(id, with: Reply(.picks([.option("2")])), pause: 0, now: fixture.at(10))
        assertRefused("Call `answers`") { _ = try store.ask([HarnessFixture.choice(options: ["A", "B"])], from: media, now: fixture.at(20)) }
        XCTAssertEqual(try store.ask([HarnessFixture.choice()], from: media, now: fixture.at(20))[0].id, id)
        _ = try store.takeAnswers(for: media, now: fixture.at(21))
        XCTAssertNotEqual(try ask(at: 22), id, "asked again after the answer, it is a new question")
    }

    func testTheCapsAreWholeCalls() throws {
        for index in 0..<11 { _ = try ask(HarnessFixture.choice("Question \(index)?", holds: index < 3)) }
        assertRefused("12 open questions") {
            _ = try store.ask([HarnessFixture.choice("Twelve?"), HarnessFixture.choice("Thirteen?")], from: media, now: fixture.at(1))
        }
        XCTAssertEqual(try store.open().count, 11, "none of the two was left")
        assertRefused("hold up work") { _ = try ask(HarnessFixture.choice("Fourth?", holds: true)) }
        assertRefused("At most 5") { _ = try store.ask((0..<6).map { HarnessFixture.choice("Q\($0)?") }, from: Asker(id: "x")) }
    }

    func testWhatIsRefused() throws {
        func refuse(_ part: String, line: UInt = #line, _ change: (inout NewQuestion) -> Void) {
            var question = HarnessFixture.choice()
            change(&question)
            assertRefused(part, line: line) { _ = try ask(question) }
        }
        refuse("title") { $0.title = " " }
        refuse("120") { $0.title = String(repeating: "a", count: 121) }
        refuse("`why`") { $0.why = "" }
        refuse("1500") { $0.why = String(repeating: "a", count: 1_501) }
        refuse("`options`, `advice`") { $0.parts = [.init()] }
        refuse("one option is no choice") { $0.parts = [.init(options: [.init(key: "1", text: "A")])] }
        refuse("http") { $0.link = "file:///etc/passwd" }
        refuse("`steps`") { $0.kind = .check; $0.parts = [] }
        refuse("approval waits") { $0.kind = .approval; $0.parts = []; $0.withoutAnswer = .init(after: 3600, action: "Go on") }
        refuse("only a choice") { $0.kind = .check; $0.parts = []; $0.steps = ["Open it"]; $0.withoutAnswer = .init(after: 3600, action: "Go on") }
        refuse("0.25 to 168") { $0.withoutAnswer = .init(after: 60, action: "Go on") }
        XCTAssertEqual(try store.open(), [])
    }

    // MARK: - Publishing, paying, deleting

    func testADefaultIsNeverAboutPublishingPayingOrDeleting() throws {
        for (title, action) in [("Which build goes first?", "Publish the newer one"), ("Buy the bigger plan?", "Take the yearly one"),
                                ("What about the old backups?", "Delete them"), ("Deploy tonight?", "At 23:00"),
                                ("Что с прежней сборкой?", "Удалю её"), ("Оплатить домен?", "Да, на год"), ("Выкатить сегодня?", "Вечером")] {
            assertRefused("publishing, paying or deleting") {
                _ = try ask(HarnessFixture.choice(title, options: ["A", "B"], default: .init(after: 3600, action: action)))
            }
        }
        for (title, action) in [("Tab order in the picker?", "Recent first"), ("How big may a payload be?", "2 KB"), ("Which display font?", "The system's")] {
            _ = try ask(HarnessFixture.choice(title, default: .init(after: 3600, action: action)))
        }
    }

    /// Even when the file says otherwise: written by another version, or by hand.
    func testTheClockChecksTheRuleAgain() throws {
        let id = try ask(HarnessFixture.choice("Tab order?", default: .init(after: 3600, action: "Recent first")))
        let other = try ask(HarnessFixture.choice("Theme?", default: .init(after: 3600, action: "Dark")))
        try store.db.run("UPDATE question SET kind='approval' WHERE id=?", [.text(id)])
        try store.db.run("UPDATE question SET default_do='Delete the light one' WHERE id=?", [.text(other)])
        XCTAssertEqual(try store.settle(now: fixture.at(7200)), [])
        XCTAssertEqual(try store.open().count, 2)
        XCTAssertEqual(try store.takeAnswers(for: media, now: fixture.at(7201)), [])
    }

    // MARK: - Answering

    func testAnAnswerLeavesAfterThePauseAndOnlyOnce() throws {
        let id = try ask()
        try store.answer(id, with: Reply(.picks([.option("1")]), note: "not on mobile data"), now: fixture.at(100))
        XCTAssertEqual(try store.nextMoment(after: fixture.at(100)), fixture.at(110))
        XCTAssertEqual(try store.takeAnswers(for: media, now: fixture.at(109)), [])
        let taken = try store.takeAnswers(for: media, now: fixture.at(110))
        XCTAssertEqual(taken.map(\.answer.words), [[AnswerWords(question: nil, answer: "200 MB for video only", advised: true)]])
        XCTAssertEqual(taken.first?.answer.note, "not on mobile data")
        XCTAssertEqual(try store.takeAnswers(for: media, now: fixture.at(111)), [])
        XCTAssertEqual(try store.takeAnswers(for: media, again: true, now: fixture.at(112)).count, 1, "a session that lost it may ask again")
        XCTAssertEqual(try store.takeAnswers(for: media, again: true, now: fixture.at(110 + 86_401)).count, 0)
    }

    func testUndoGivesTheAnswerBackAsADraft() throws {
        let id = try ask()
        let reply = Reply(.picks([.option("2")]), note: "for now")
        try store.answer(id, with: reply, now: fixture.at(0))
        XCTAssertTrue(try store.undo(id, now: fixture.at(5)))
        XCTAssertEqual(try store.question(id)?.state, .open)
        XCTAssertEqual(try store.draft(id), ReplyDraft(reply))
        try store.answer(id, with: reply, now: fixture.at(10))
        XCTAssertFalse(try store.undo(id, now: fixture.at(30)), "it has left")
    }

    func testClosingThePanelGivesAMinute() throws {
        let id = try ask()
        try store.answer(id, with: Reply(.picks([.option("2")])), now: fixture.at(0))
        try store.release(media.id, at: fixture.at(63), now: fixture.at(3))
        XCTAssertEqual(try store.takeAnswers(for: media, now: fixture.at(30)), [])
        try store.release(at: fixture.at(31), now: fixture.at(31))
        XCTAssertEqual(try store.takeAnswers(for: media, now: fixture.at(31)).count, 1)
    }

    func testACorrectionIsDeliveredAsOne() throws {
        let id = try ask()
        try store.answer(id, with: Reply(.picks([.option("1")])), pause: 0, now: fixture.at(0))
        XCTAssertEqual(try store.takeAnswers(for: media, now: fixture.at(1)).map(\.corrects), [false])
        try store.answer(id, with: Reply(.picks([.option("2")])), pause: 0, now: fixture.at(2))
        let second = try store.takeAnswers(for: media, now: fixture.at(3))
        XCTAssertEqual(second.map(\.corrects), [true])
        XCTAssertEqual(second.first?.answer.words.first?.answer, "Keep 25 MB")
        XCTAssertEqual(second.first?.answer.number, 2)
    }

    func testTwoAnswersBeforeTheSessionLooksAreOne() throws {
        let id = try ask()
        try store.answer(id, with: Reply(.picks([.option("1")])), pause: 0, now: fixture.at(0))
        try store.answer(id, with: Reply(.picks([.option("2")])), pause: 0, now: fixture.at(2))
        let taken = try store.takeAnswers(for: media, now: fixture.at(3))
        XCTAssertEqual(taken.map(\.answer.words.first?.answer), ["Keep 25 MB"])
        XCTAssertEqual(taken.map(\.corrects), [false], "it has never heard the first one")
        XCTAssertEqual(try store.takeAnswers(for: media, now: fixture.at(4)), [])
    }

    /// Several parts leave together or not at all.
    func testAnAnswerWithAPartMissingIsNotOne() throws {
        let id = try ask(NewQuestion(title: "How do uploads go on?", why: "Three things hang together.", parts: [
            .init(title: "Part size?", advice: .text("5 MB")), .init(title: "At once?", options: [.init(key: "1", text: "2"), .init(key: "2", text: "4")]),
        ]))
        XCTAssertThrowsError(try store.answer(id, with: Reply(.picks([.advised])))) { XCTAssertEqual($0 as? QuestionError, .partsLeft(1)) }
        XCTAssertThrowsError(try store.answer(id, with: Reply(.picks([.advised, .advised])))) { XCTAssertNotNil($0 as? QuestionError) }
        try store.answer(id, with: Reply(.picks([.advised, .option("2")])), pause: 0, now: fixture.at(0))
        XCTAssertEqual(try store.takeAnswers(for: media, now: fixture.at(1)).first?.answer.words, [
            AnswerWords(question: "Part size?", answer: "5 MB", advised: true), AnswerWords(question: "At once?", answer: "4", advised: false),
        ])
    }

    func testAnApprovalTakesOnlyAYesOrANo() throws {
        let id = try ask(NewQuestion(title: "Publish 2.1?", why: "All tests pass.", kind: .approval))
        for verdict in [Reply.Verdict.works, .picks([.text("sure")]), .picks([]), .noChanges] {
            XCTAssertThrowsError(try store.answer(id, with: Reply(verdict)), "\(verdict)")
        }
        try store.answer(id, with: Reply(.yes), pause: 0, now: fixture.at(0))
        XCTAssertEqual(try store.takeAnswers(for: media, now: fixture.at(1)).first?.answer.words.first?.answer, "Yes")
    }

    func testACheckThatFailsSaysWhat() throws {
        let id = try ask(NewQuestion(title: "The panel opens at once", why: "It took a second.", kind: .check, steps: ["Open a chat"]))
        XCTAssertThrowsError(try store.answer(id, with: Reply(.doesNotWork)))
        try store.answer(id, with: Reply(.doesNotWork, note: "It flickers"), pause: 0, now: fixture.at(0))
        XCTAssertEqual(try store.takeAnswers(for: media, now: fixture.at(1)).first?.answer.note, "It flickers")
    }

    // MARK: - Later, never, by itself

    func testLaterIsNotAnAnswer() throws {
        let id = try ask()
        try store.putOff([id], until: fixture.at(3600), now: fixture.at(0))
        XCTAssertEqual(try store.question(id)?.laterUntil, fixture.at(3600))
        XCTAssertEqual(try store.takeAnswers(for: media, now: fixture.at(1)), [])
        XCTAssertEqual(try store.question(id)?.state, .open)
        try store.putOff([id], until: nil, now: fixture.at(1))
        XCTAssertNil(try store.question(id)?.laterUntil)
    }

    func testAnAgentWithdrawsItsOwnAndNoOthers() throws {
        let id = try ask()
        assertRefused("not an open question of this session") { try store.withdraw([id], from: Asker(id: "offline-sync")) }
        try store.withdraw([id], from: media, now: fixture.at(1))
        XCTAssertEqual(try store.open(), [])
        XCTAssertThrowsError(try store.answer(id, with: .init(.picks([.option("1")])))) { XCTAssertEqual($0 as? QuestionError, .withdrawn) }
    }

    func testNotNeededReachesTheAgent() throws {
        let id = try ask()
        try store.answer(id, with: Reply(.notNeeded), pause: 0, now: fixture.at(0))
        XCTAssertEqual(try store.takeAnswers(for: media, now: fixture.at(1)).first?.answer.reply?.verdict, .notNeeded)
    }

    func testSilenceHasAResultAtTheTimeNamed() throws {
        let id = try ask(HarnessFixture.choice("Tab order?", default: .init(after: 8 * 3600, action: "Recent first")))
        XCTAssertEqual(try store.settle(now: fixture.at(8 * 3600 - 1)), [])
        XCTAssertEqual(try store.nextMoment(after: fixture.at(0)), fixture.at(8 * 3600))
        XCTAssertEqual(try store.settle(now: fixture.at(8 * 3600)), [id])
        XCTAssertEqual(try store.settle(now: fixture.at(8 * 3600)), [], "once")
        let taken = try store.takeAnswers(for: media, now: fixture.at(8 * 3600 + 1))
        XCTAssertEqual(taken.map(\.answer.by), [.nobody])

        XCTAssertEqual(try store.decidedWithoutYou(now: fixture.at(9 * 3600)).map(\.question.id), [id])
        try store.answer(id, with: Reply(.picks([.option("2")])), pause: 0, now: fixture.at(9 * 3600))
        XCTAssertEqual(try store.decidedWithoutYou(now: fixture.at(9 * 3600 + 1)).count, 0)
        XCTAssertEqual(try store.takeAnswers(for: media, now: fixture.at(9 * 3600 + 1)).map(\.corrects), [true])
    }

    func testFineEndsIt() throws {
        let id = try ask(HarnessFixture.choice("Tab order?", default: .init(after: 3600, action: "Recent first")))
        try store.settle(now: fixture.at(3600))
        try store.fine(id, now: fixture.at(3700))
        XCTAssertEqual(try store.decidedWithoutYou(now: fixture.at(3701)).count, 0)
    }

    func testAnAnswerInTimeStopsTheClock() throws {
        let id = try ask(HarnessFixture.choice("Tab order?", default: .init(after: 3600, action: "Recent first")))
        try store.answer(id, with: Reply(.picks([.option("2")])), pause: 0, now: fixture.at(3599))
        XCTAssertEqual(try store.settle(now: fixture.at(3601)), [])
        XCTAssertEqual(try store.takeAnswers(for: media, now: fixture.at(3602)).map(\.answer.by), [.user])
    }

    // MARK: - Keeping and deleting

    func testClosedQuestionsGoAfterThirtyDaysAndOpenOnesStay() throws {
        let day: TimeInterval = 86_400
        let read = try ask(HarnessFixture.choice("Read?"))
        let unread = try ask(HarnessFixture.choice("Unread?"))
        let gone = try ask(HarnessFixture.choice("Gone?"))
        let open = try ask(HarnessFixture.choice("Open?"))
        try store.answer(read, with: Reply(.picks([.option("1")])), pause: 0, now: fixture.at(1))
        _ = try store.takeAnswers(for: media, now: fixture.at(2))
        try store.answer(unread, with: Reply(.picks([.option("1")])), pause: 0, now: fixture.at(3))
        try store.withdraw([gone], from: media, now: fixture.at(4))
        try store.settle(now: fixture.at(29 * day))
        XCTAssertNotNil(try store.question(read))
        try store.settle(now: fixture.at(31 * day))
        XCTAssertNil(try store.question(read))
        XCTAssertNil(try store.question(gone))
        XCTAssertEqual(try store.answers(to: read), [])
        XCTAssertNotNil(try store.question(unread), "the session never got it")
        try store.settle(now: fixture.at(100 * day))
        XCTAssertNil(try store.question(unread))
        XCTAssertNotNil(try store.question(open), "an open question is never deleted by time")
    }

    // MARK: - Moving between accounts

    func testQuestionsFollowEveryMove() throws {
        let id = try ask()
        try store.recordMove(from: "media-upload", to: "second", now: fixture.at(1))
        try store.recordMove(from: "second", to: "third", now: fixture.at(2))
        XCTAssertEqual(try store.currentSession(of: "media-upload"), "third")
        try store.answer(id, with: Reply(.picks([.option("1")])), pause: 0, now: fixture.at(3))
        XCTAssertEqual(try store.open(for: "third"), [])
        XCTAssertEqual(try store.waitingAnswers(for: "third", now: fixture.at(4)), 1)
        XCTAssertEqual(try store.takeAnswers(for: Asker(id: "third"), now: fixture.at(4)).map(\.question.id), [id])
    }

    /// Three sessions can share one first id. Only a move Brow made carries questions along.
    func testABranchMadeByHandGetsNothing() throws {
        _ = try ask()
        XCTAssertEqual(try store.open(for: "branch"), [])
        XCTAssertEqual(Heir.of("media-upload", current: "media-upload", live: ["branch": ["media-upload"]]), .suggested("branch"))
        XCTAssertEqual(Heir.of("media-upload", current: "media-upload", live: ["b": ["media-upload"], "a": ["x", "media-upload"]]), .several(["a", "b"]))
        XCTAssertEqual(Heir.of("media-upload", current: "media-upload", live: ["branch": ["media-upload"], "media-upload": []]), .known("media-upload"))
        XCTAssertEqual(Heir.of("media-upload", current: "second", live: ["branch": ["media-upload"]]), .known("second"))
        XCTAssertEqual(Heir.of("media-upload", current: "media-upload", live: ["other": []]), .none)
    }

    /// The old session was opened again and goes on by itself: what it had asked stays with
    /// the moved one, what it asks now is its own.
    func testASessionThatSpeaksAfterItsMoveIsItsOwnAgain() throws {
        let old = try ask()
        try store.say([.init(key: "a", title: "Upload")], from: media, now: fixture.at(0))
        try store.recordMove(from: "media-upload", to: "second", now: fixture.at(1))
        let new = try ask(HarnessFixture.choice("Another?"), at: 2)
        XCTAssertEqual(try store.open(for: "second").map(\.id), [old])
        XCTAssertEqual(try store.open(for: "media-upload").map(\.id), [new])
        XCTAssertEqual(try store.progress(of: "second").map(\.key), ["a"])
        XCTAssertEqual(try store.progress(of: "media-upload"), [])
    }

    func testAMoveThatDidNotHappen() throws {
        let id = try ask()
        try store.recordMove(from: "media-upload", to: "second", now: fixture.at(1))
        try store.cancelMove(from: "media-upload")
        XCTAssertEqual(try store.open(for: "media-upload").map(\.id), [id])
        XCTAssertEqual(try store.open(for: "second"), [])
    }

    func testAMoveInACircleIsRefused() throws {
        try store.recordMove(from: "a", to: "b", now: fixture.at(1))
        assertRefused("already") { try store.recordMove(from: "b", to: "a", now: fixture.at(2)) }
        XCTAssertEqual(try store.currentSession(of: "a"), "b")
    }

    // MARK: - Progress

    func testProgressIsOneItemPerKey() throws {
        try store.say([.init(key: "upload", title: "Upload in parts", topic: "Upload", percent: 40)], from: media, now: fixture.at(0))
        try store.say([.init(key: "upload", title: "", percent: 60)], from: media, now: fixture.at(1))
        var item = try XCTUnwrap(store.progress(of: media.id).first)
        XCTAssertEqual([item.title, item.topic, item.percent.map(String.init)], ["Upload in parts", "Upload", "60"])
        try store.say([.init(key: "upload", title: "", done: true)], from: media, now: fixture.at(2))
        item = try XCTUnwrap(store.progress().first)
        XCTAssertEqual(item.percent, 100)
        XCTAssertTrue(item.done)
        assertRefused("needs a `title`") { try store.say([.init(key: "new", title: "")], from: media) }
        assertRefused("0 to 100") { try store.say([.init(key: "upload", title: "", percent: 101)], from: media) }
        assertRefused("At most 100") { try store.say((0..<100).map { .init(key: "k\($0)", title: "t") }, from: media) }
        XCTAssertEqual(try store.progress().count, 1)
    }

    // MARK: - A call that waits

    func testAWaitingCallReturnsWithTheAnswer() throws {
        let id = try ask(at: -86_400)
        let other = try fixture.store()
        XCTAssertFalse(try store.hasWaitingCall(media.id))
        let answered = expectation(description: "answered")
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.4) {
            XCTAssertEqual(try? other.hasWaitingCall("media-upload"), true)
            _ = try? other.answer(id, with: Reply(.picks([.option("1")])), pause: 0.3)
            answered.fulfill()
        }
        let began = Date()
        let taken = try store.waitForAnswers(for: media, until: Date().addingTimeInterval(20))
        XCTAssertEqual(taken.map(\.question.id), [id])
        XCTAssertGreaterThan(Date().timeIntervalSince(began), 0.65, "not before the pause is over")
        XCTAssertLessThan(Date().timeIntervalSince(began), 10)
        wait(for: [answered], timeout: 30)
        XCTAssertFalse(try store.hasWaitingCall(media.id))
        XCTAssertEqual(try store.waitForAnswers(for: media, until: Date().addingTimeInterval(0.1)), [])
    }
}
