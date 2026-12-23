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
        try store.db.run("DROP INDEX question_session")
        store = try fixture.store()
        XCTAssertEqual(try store.question(id)?.title, HarnessFixture.choice().title)
        try store.say([.init(key: "a", title: "Upload in parts")], from: media, now: fixture.at(1))
        XCTAssertNotNil(try ask(HarnessFixture.choice("Another?", minutes: 3)))
        XCTAssertNotNil(try store.db.rows("SELECT name FROM sqlite_master WHERE name='question_session'").first)
    }

    /// The panel opens while another process is in the middle of a long change.
    func testLookingDoesNotWaitForWhoeverWrites() throws {
        let id = try ask()
        try store.settle(now: fixture.at(0))   // the daily cleaning, which writes
        let other = try fixture.store()
        let holds = expectation(description: "the other one has the write lock")
        let done = DispatchSemaphore(value: 0)
        let ended = expectation(description: "ended")
        DispatchQueue.global().async {
            try? other.db.write { db in
                try db.run("UPDATE question SET title='Half way' WHERE id=?", [.text(id)])
                holds.fulfill()
                _ = done.wait(timeout: .now() + 60)
            }
            ended.fulfill()
        }
        wait(for: [holds], timeout: 30)
        // Another thread of its own process is in line for the write lock, with the same store.
        let store = self.store!, now = fixture.at(1)
        let wrote = expectation(description: "wrote")
        DispatchQueue.global().async {
            try? store.putOff([id], until: nil, now: now)
            wrote.fulfill()
        }
        usleep(200_000)      // it is in line by now, or soon
        let began = Date()
        XCTAssertEqual(try store.open().map(\.title), [HarnessFixture.choice().title], "what is not finished is not seen")
        XCTAssertEqual(try store.settle(now: fixture.at(1)), [])
        XCTAssertNotNil(try fixture.store().question(id), "nor does opening it wait")
        XCTAssertLessThan(Date().timeIntervalSince(began), 20, "a busy Mac takes a while, the other one a minute")
        done.signal()
        wait(for: [ended, wrote], timeout: 30)
        XCTAssertEqual(try store.open().map(\.title), ["Half way"])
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

    /// Somebody reads at every moment, and as long SQLite does not begin the log of changes anew.
    /// It must not keep the length it had then.
    func testTheLogOfChangesBecomesShortAgain() throws {
        func length() throws -> Int {
            try XCTUnwrap(FileManager.default.attributesOfItem(atPath: fixture.folder.root.path + "/harness.db-wal")[.size] as? Int)
        }
        func write(_ rows: Range<Int>) throws {
            try store.db.write { db in
                for n in rows { try db.run("INSERT INTO progress(session, key, title) VALUES('x', ?, ?)", [SQLValue(n), .text(String(repeating: "x", count: 4000))]) }
            }
        }
        let reader = try fixture.store()
        try reader.db.read { db in
            _ = try db.rows("SELECT * FROM question")
            try write(0..<2000)
            try write(2000..<2001)
        }
        XCTAssertGreaterThan(try length(), 8_000_000)
        try write(2001..<2002)
        XCTAssertLessThan(try length(), 1_000_000)
        XCTAssertEqual(try reader.db.rows("SELECT COUNT(*) AS n FROM progress").first?.int("n"), 2002)
    }

    func testAStoreKnowsThatItsFileIsGone() throws {
        let files = FileManager.default, path = fixture.folder.database.path
        _ = try ask()
        XCTAssertFalse(store.isGone)
        try files.moveItem(atPath: path, toPath: path + ".old")
        XCTAssertTrue(store.isGone)
        for name in try files.contentsOfDirectory(atPath: fixture.folder.root.path) { try files.removeItem(atPath: fixture.folder.root.path + "/" + name) }
        let new = try fixture.store()
        XCTAssertTrue(store.isGone, "another file is there now")
        XCTAssertFalse(new.isGone)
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
        XCTAssertEqual(try store.question(id)?.cameBack, .changed, "and whoever opens the panel next can say so")
        store = try fixture.store()
        XCTAssertEqual(try store.question(id)?.cameBack, .changed)
        try store.noticed(id)
        XCTAssertNil(try store.question(id)?.cameBack)
        XCTAssertNotNil(try store.draft(id))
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
        refuse("approval waits") { $0.kind = .approval; $0.parts = []; $0.withoutAnswer = .init(after: 3600, action: "Go on", canBeUndone: true) }
        refuse("only a choice") { $0.kind = .check; $0.parts = []; $0.steps = ["Open it"]; $0.withoutAnswer = .init(after: 3600, action: "Go on", canBeUndone: true) }
        refuse("can_be_undone") { $0.withoutAnswer = .init(after: 3600, action: "Go on", canBeUndone: false) }
        refuse("list of up to 4") { $0.topic = "a › b › c › d › e" }
        refuse("list of up to 4") { $0.topic = "acme-shop › " + String(repeating: "a", count: 41) }
        refuse("0.25 to 168") { $0.withoutAnswer = .init(after: 60, action: "Go on", canBeUndone: true) }
        XCTAssertEqual(try store.open(), [])
    }

    // MARK: - Publishing, paying, deleting

    func testADefaultIsNeverAboutPublishingPayingOrDeleting() throws {
        for (title, action) in [("Which build goes first?", "Publish the newer one"), ("Buy the bigger plan?", "Take the yearly one"),
                                ("What about the old backups?", "Delete them"), ("Deploy tonight?", "At 23:00"),
                                ("Что с прежней сборкой?", "Удалю её"), ("Оплатить домен?", "Да, на год"), ("Выкатить сегодня?", "Вечером")] {
            assertRefused("publishing, paying or deleting") {
                _ = try ask(HarnessFixture.choice(title, options: ["A", "B"], default: .init(after: 3600, action: action, canBeUndone: true)))
            }
        }
        for (title, action) in [("Tab order in the picker?", "Recent first"), ("How big may a payload be?", "2 KB"), ("Which display font?", "The system's")] {
            _ = try ask(HarnessFixture.choice(title, default: .init(after: 3600, action: action, canBeUndone: true)))
        }
    }

    func testTheWordsOfAnyPartOfTheQuestionCount() throws {
        let refused = ["Merge the pull request?", "Merge the branch to main?", "Push the tag?", "Push the commits?", "Upload the build to TestFlight?",
                       "Reset the staging database?", "Clear the old backups?", "Drop the old table?", "Prune unused images?", "Post it to the forum?",
                       "Email the customers?", "Order the second phone?", "Upgrade to the yearly plan?", "Discard?", "Смержить в мастер?", "Сбросить базу?",
                       "Разослать письма?", "Почистить старые файлы?", "Залить на сервер?"]
        let mild = NewQuestion.Default(after: 3600, action: "Go on", canBeUndone: true)
        for title in refused {
            assertRefused("publishing, paying or deleting") { _ = try ask(HarnessFixture.choice(title, options: ["A", "B"], default: mild)) }
        }
        assertRefused("publishing, paying or deleting") {
            _ = try ask(HarnessFixture.choice("What about the build folder?", default: .init(after: 3600, action: "rm -rf build", canBeUndone: true)))
        }
        assertRefused("publishing, paying or deleting") {
            _ = try ask(HarnessFixture.choice("What about the old ones?", options: ["Keep them", "Move them"], advice: .text("Delete them all"), default: mild))
        }
        assertRefused("publishing, paying or deleting") { _ = try ask(HarnessFixture.choice("Old backups?", options: ["Keep", "Remove them"], default: mild)) }
        var reason = HarnessFixture.choice("Go on with step 3?", options: ["Yes", "Wait"], default: mild)
        reason.why = "Step 3 deletes the old backups."
        assertRefused("publishing, paying or deleting") { _ = try ask(reason) }

        for title in ["Raise the upload limit for video?", "What happens to an upload that breaks off?", "Where does the reset button go?", "Which order for the tabs?", "Post layout in the feed?",
                      "Clear or frosted glass?", "Drop shadow on cards?", "Порядок вкладок?", "Как назвать папку?"] {
            _ = try ask(HarnessFixture.choice(title, options: ["A", "B"], default: mild))
        }
    }

    /// Even when the file says otherwise: written by another version, or by hand.
    func testTheClockChecksTheRuleAgain() throws {
        let id = try ask(HarnessFixture.choice("Tab order?", default: .init(after: 3600, action: "Recent first", canBeUndone: true)))
        let other = try ask(HarnessFixture.choice("Theme?", default: .init(after: 3600, action: "Dark", canBeUndone: true)))
        try store.db.run("UPDATE question SET kind='approval' WHERE id=?", [.text(id)])
        try store.db.run("UPDATE question SET default_do='Delete the light one' WHERE id=?", [.text(other)])
        let third = try ask(HarnessFixture.choice("Font?", default: .init(after: 3600, action: "Small", canBeUndone: true)))
        try store.db.run("UPDATE question SET why='It deletes the big one.', default_do='Go on' WHERE id=?", [.text(third)])
        XCTAssertEqual(try store.settle(now: fixture.at(7200)), [])
        XCTAssertEqual(try store.open().count, 3)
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
        XCTAssertNil(try store.question(id)?.cameBack, "the user did it")
        try store.answer(id, with: reply, now: fixture.at(10))
        XCTAssertFalse(try store.undo(id, now: fixture.at(30)), "it has left")
    }

    /// Taken back at the last moment, the question must not go on without the user a second later.
    func testUndoLeavesTimeBeforeTheDefault() throws {
        let id = try ask(HarnessFixture.choice("Tab order?", default: .init(after: 3600, action: "Recent first", canBeUndone: true)))
        try store.answer(id, with: Reply(.picks([.option("2")])), now: fixture.at(3595))
        XCTAssertTrue(try store.undo(id, now: fixture.at(3602)))
        XCTAssertEqual(try store.settle(now: fixture.at(3602)), [])
        XCTAssertEqual(try store.question(id)?.defaultAt, fixture.at(3602 + 900))
        try store.setDraft(nil, for: id, now: fixture.at(3700))
        XCTAssertEqual(try store.nextMoment(after: fixture.at(3700)), fixture.at(3700 + 900), "the time counts from when they let go of it")
        XCTAssertEqual(try store.settle(now: fixture.at(3700 + 900)), [id])
    }

    func testAQuestionTheUserHasBegunToAnswerWaitsForThem() throws {
        let id = try ask(HarnessFixture.choice("Tab order?", default: .init(after: 3600, action: "Recent first", canBeUndone: true)))
        try store.setDraft(ReplyDraft(note: "not on the small"), for: id, now: fixture.at(60))
        XCTAssertEqual(try store.settle(now: fixture.at(9000)), [])
        XCTAssertNil(try store.nextMoment(after: fixture.at(9000)), "or the clock would come back at once, for ever")
        XCTAssertEqual(try store.question(id)?.state, .open)
        try store.setDraft(ReplyDraft(), for: id, now: fixture.at(9000))
        XCTAssertNil(try store.draft(id), "an empty one is none")
        XCTAssertEqual(try store.settle(now: fixture.at(9901)), [id])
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

    /// The user was quicker by seconds: the agent hears what they said, and nothing is taken back.
    func testWithdrawingWhatHasBeenAnswered() throws {
        let sent = try ask(), leaving = try ask(HarnessFixture.choice("Another?")), open = try ask(HarnessFixture.choice("A third?"))
        try store.answer(sent, with: Reply(.picks([.option("1")])), pause: 0, now: fixture.at(1))
        try store.answer(leaving, with: Reply(.picks([.option("1")])), pause: 10, now: fixture.at(1))
        XCTAssertEqual(try store.withdraw([sent, leaving, open, open], from: media, now: fixture.at(2)), [leaving, open])
        XCTAssertEqual(try store.takeAnswers(for: media, now: fixture.at(60)).map(\.question.id), [sent])
        XCTAssertEqual(try store.question(leaving)?.state, .withdrawn)
        assertRefused("not an open question") { try store.withdraw([leaving], from: media, now: fixture.at(61)) }
    }

    func testNotNeededReachesTheAgent() throws {
        let id = try ask()
        try store.answer(id, with: Reply(.notNeeded), pause: 0, now: fixture.at(0))
        XCTAssertEqual(try store.takeAnswers(for: media, now: fixture.at(1)).first?.answer.reply?.verdict, .notNeeded)
    }

    func testSilenceHasAResultAtTheTimeNamed() throws {
        let id = try ask(HarnessFixture.choice("Tab order?", default: .init(after: 8 * 3600, action: "Recent first", canBeUndone: true)))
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
        let id = try ask(HarnessFixture.choice("Tab order?", default: .init(after: 3600, action: "Recent first", canBeUndone: true)))
        try store.settle(now: fixture.at(3600))
        try store.fine(id, now: fixture.at(3700))
        XCTAssertEqual(try store.decidedWithoutYou(now: fixture.at(3701)).count, 0)
    }

    func testAnAnswerInTimeStopsTheClock() throws {
        let id = try ask(HarnessFixture.choice("Tab order?", default: .init(after: 3600, action: "Recent first", canBeUndone: true)))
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
        try store.finishMove(from: "media-upload", to: "second", now: fixture.at(1))
        let new = try ask(HarnessFixture.choice("Another?"), at: 2)
        XCTAssertEqual(try store.open(for: "second").map(\.id), [old])
        XCTAssertEqual(try store.open(for: "media-upload").map(\.id), [new])
        XCTAssertEqual(try store.progress(of: "second").map(\.key), ["a"])
        XCTAssertEqual(try store.progress(of: "media-upload"), [])
    }

    /// Between the record of a move and its end the old session still runs, and what it says
    /// then must not part it from anything: the move may fail.
    func testAMoveThatFailsLosesNothing() throws {
        let id = try ask()
        try store.answer(id, with: Reply(.picks([.option("1")])), pause: 0, now: fixture.at(1))
        try store.recordMove(from: "media-upload", to: "second", now: fixture.at(2))
        let late = try ask(HarnessFixture.choice("Another?"), at: 3)
        try store.say([.init(key: "a", title: "Upload")], from: media, now: fixture.at(3))
        XCTAssertEqual(try store.takeAnswers(for: media, now: fixture.at(4)), [], "it is about to be stopped")
        XCTAssertEqual(try store.waitingAnswers(for: "media-upload", now: fixture.at(4)), 0)
        XCTAssertNil(try store.claimKnock(for: "media-upload", now: fixture.at(4)))
        XCTAssertEqual(try store.open(for: "second").map(\.id), [late], "what it asks now is for both")
        XCTAssertEqual(try store.waitingAnswers(for: "second", now: fixture.at(4)), 1)

        try store.cancelMove(from: "media-upload")
        XCTAssertEqual(try store.open(for: "second"), [])
        XCTAssertEqual(try store.open(for: "media-upload").map(\.id), [late])
        XCTAssertEqual(try store.progress(of: "media-upload").map(\.key), ["a"])
        XCTAssertEqual(try store.takeAnswers(for: media, now: fixture.at(5)).map(\.question.id), [id])
    }

    /// The new session had said a word before the move failed.
    func testWhatTheCopyAskedGoesBackToo() throws {
        try store.say([.init(key: "a", title: "Upload", percent: 10)], from: media, now: fixture.at(0))
        try store.recordMove(from: "media-upload", to: "second", now: fixture.at(1))
        let id = try ask(from: Asker(id: "second"), at: 2)
        try store.say([.init(key: "a", title: "Upload", percent: 20)], from: Asker(id: "second"), now: fixture.at(3))
        try store.cancelMove(from: "media-upload")
        XCTAssertEqual(try store.open(for: "media-upload").map(\.id), [id])
        XCTAssertEqual(try store.progress().map(\.percent), [20])
    }

    /// Three accounts in a row, and the middle one is opened again: all there was goes to the last.
    func testAChainOfMovesStaysWholeWhenItsMiddleSpeaks() throws {
        let first = try ask()
        try store.say([.init(key: "a", title: "Upload")], from: media, now: fixture.at(0))
        try store.db.run("INSERT INTO tree(folder, source, session) VALUES('/tree','lease','media-upload')")
        for (from, to) in [("media-upload", "second"), ("second", "third")] {
            try store.recordMove(from: from, to: to, now: fixture.at(1))
            try store.finishMove(from: from, to: to, now: fixture.at(2))
        }
        let own = try ask(HarnessFixture.choice("Another?"), from: Asker(id: "second"), at: 3)
        XCTAssertEqual(try store.open(for: "third").map(\.id), [first])
        XCTAssertEqual(try store.open(for: "second").map(\.id), [own])
        XCTAssertEqual(try store.progress(of: "third").map(\.key), ["a"])
        XCTAssertEqual(try store.currentSession(of: "media-upload"), "third")
        XCTAssertEqual(try store.db.rows("SELECT session FROM tree").first?.text("session"), "third")
    }

    /// The first word of the new session ends the move, also when nobody said `finishMove`. A last
    /// word of the old one can come even later: the mover's own word joins the two again.
    func testTheEndOfAMoveIsSaidByEitherSide() throws {
        try store.recordMove(from: "media-upload", to: "second", now: fixture.at(1))
        try store.sessionStarted(Asker(id: "second"), now: fixture.at(2))
        let late = try ask(at: 3)
        XCTAssertEqual(try store.open(for: "second"), [], "two conversations now")
        for second in 4...5 { try store.finishMove(from: "media-upload", to: "second", now: fixture.at(TimeInterval(second))) }
        XCTAssertEqual(try store.open(for: "second").map(\.id), [late])
    }

    /// The mover was killed and nobody cancelled: the session that goes on is the old one.
    func testAMoveNobodyEndedIsForgotten() throws {
        let id = try ask()
        try store.recordMove(from: "media-upload", to: "second", now: fixture.at(1))
        try store.sessionStarted(media, now: fixture.at(1 + 901))
        XCTAssertEqual(try store.open(for: "media-upload").map(\.id), [id])
        XCTAssertEqual(try store.currentSession(of: "media-upload"), "media-upload")
    }

    func testAMoveThatDidNotHappen() throws {
        let id = try ask()
        try store.recordMove(from: "media-upload", to: "second", now: fixture.at(1))
        try store.cancelMove(from: "media-upload")
        XCTAssertEqual(try store.open(for: "media-upload").map(\.id), [id])
        XCTAssertEqual(try store.open(for: "second"), [])
    }

    /// The rows of old sessions go after a month; the tree they were named for must not lose its
    /// session with them.
    func testATreeKeepsItsSessionWhenOldMovesAreForgotten() throws {
        try store.db.run("INSERT INTO tree(folder, source, session) VALUES('/tree','lease','media-upload')")
        try store.finishMove(from: "media-upload", to: "second", now: fixture.at(1))
        try store.settle(now: fixture.at(40 * 86_400))
        try store.settle(now: fixture.at(80 * 86_400))
        XCTAssertEqual(try store.db.rows("SELECT session FROM tree").first?.text("session"), "second")
        XCTAssertNotNil(try store.db.rows("SELECT id FROM session WHERE id='second'").first)
    }

    // MARK: - Telling the session

    /// One timer for everything the clock does.
    func testTheNextMomentOfAll() throws {
        XCTAssertNil(try store.nextMoment(after: fixture.at(0)))
        let id = try ask()
        try store.putOff([id], until: fixture.at(5000), now: fixture.at(0))
        XCTAssertEqual(try store.nextMoment(after: fixture.at(0)), fixture.at(5000), "it is in the list again then")
        try store.db.run("INSERT INTO tree_answer(folder, leaf, release_at) VALUES('/tree','a',?)", [SQLValue(fixture.at(4000))])
        XCTAssertEqual(try store.nextMoment(after: fixture.at(0)), fixture.at(4000))
        let other = try ask(HarnessFixture.choice("Another?"))
        try store.answer(other, with: Reply(.picks([.option("1")])), pause: 10, now: fixture.at(0))
        XCTAssertEqual(try store.nextMoment(after: fixture.at(0)), fixture.at(10))
        XCTAssertNotNil(try store.claimKnock(for: media.id, now: fixture.at(20)))
        XCTAssertEqual(try store.nextMoment(after: fixture.at(20)), fixture.at(620), "the second knock")
        XCTAssertNotNil(try store.claimKnock(for: media.id, now: fixture.at(620)))
        XCTAssertEqual(try store.nextMoment(after: fixture.at(620)), fixture.at(4000), "there is no third")
    }

    /// Told twice, then closed: the one that is started next has heard nothing.
    func testAStartedSessionIsToldAnew() throws {
        let id = try ask()
        try store.answer(id, with: Reply(.picks([.option("1")])), pause: 0, now: fixture.at(0))
        for second in [1, 601] { XCTAssertNotNil(try store.claimKnock(for: media.id, now: fixture.at(TimeInterval(second)))) }
        XCTAssertNil(try store.claimKnock(for: media.id, now: fixture.at(5000)))
        try store.sessionStarted(media, now: fixture.at(5001))
        XCTAssertEqual(try store.claimKnock(for: media.id, now: fixture.at(5002))?.again, false)
        try store.finishMove(from: media.id, to: "second", now: fixture.at(5003))
        XCTAssertEqual(try store.claimKnock(for: "second", now: fixture.at(5004))?.again, false)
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
        assertRefused("At most 100") { try store.say((0..<101).map { .init(key: "k\($0)", title: "t") }, from: media) }
        XCTAssertEqual(try store.progress().count, 1)
    }

    /// A session that works for days finishes more than a hundred things.
    func testOnlyUnfinishedItemsAreCounted() throws {
        try store.say((0..<100).map { .init(key: "k\($0)", title: "t", done: true) }, from: media, now: fixture.at(0))
        try store.say((0..<100).map { .init(key: "n\($0)", title: "t") }, from: media, now: fixture.at(1))
        assertRefused("unfinished") { try store.say([.init(key: "more", title: "t")], from: media, now: fixture.at(2)) }
    }

    // MARK: - An answer that did not arrive

    func testAnAnswerThatWasLostOnItsWayWaitsAgain() throws {
        let id = try ask()
        try store.answer(id, with: Reply(.picks([.option("1")])), pause: 0, now: fixture.at(0))
        try store.answer(id, with: Reply(.picks([.option("2")])), pause: 0, now: fixture.at(1))
        let taken = try store.takeAnswers(for: media, now: fixture.at(2))
        XCTAssertEqual(try store.waitingAnswers(for: media.id, now: fixture.at(3)), 0)
        try store.giveBack(taken)
        XCTAssertEqual(try store.takeAnswers(for: media, now: fixture.at(4)), taken, "the same, and still no correction of something it knows")
        let again = try store.takeAnswers(for: media, again: true, now: fixture.at(5))
        try store.giveBack(again)
        XCTAssertEqual(try store.waitingAnswers(for: media.id, now: fixture.at(6)), 0, "what it had read once is read")
    }

    func testACancelledCallTakesNothing() throws {
        let id = try ask()
        let cancellation = Cancellation()
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.2) { cancellation.cancel() }
        let began = Date()
        XCTAssertEqual(try store.waitForAnswers(for: media, until: Date().addingTimeInterval(20), cancelled: cancellation), [])
        XCTAssertLessThan(Date().timeIntervalSince(began), 10)
        try store.answer(id, with: Reply(.picks([.option("1")])), pause: 0)
        XCTAssertEqual(try store.waitForAnswers(for: media, until: Date().addingTimeInterval(20), cancelled: cancellation), [], "cancelled before it began")
        XCTAssertEqual(try store.waitingAnswers(for: media.id), 1)
    }

    // MARK: - A call that waits

    /// Two calls of one process: the end of one is not the end of the other. And a pid says
    /// nothing by itself: after a crash another process has it.
    func testWaitingCallsAreCountedOneByOne() throws {
        let one = try store.beginWait(media.id), two = try store.beginWait(media.id)
        try store.endWait(one)
        XCTAssertTrue(try store.hasWaitingCall(media.id))
        try store.endWait(two)
        XCTAssertFalse(try store.hasWaitingCall(media.id))
        _ = try store.beginWait(media.id, in: ProcessIdentity(pid: getpid(), startedAt: 1_000))
        XCTAssertFalse(try store.hasWaitingCall(media.id))
        try store.settle(now: fixture.at(0))
        XCTAssertEqual(try store.db.rows("SELECT id FROM waits").count, 0)
    }

    func testAWaitingCallReturnsWithTheAnswer() throws {
        let id = try ask(at: -86_400)
        let other = try fixture.store()
        XCTAssertFalse(try store.hasWaitingCall(media.id))
        let answered = expectation(description: "answered")
        nonisolated(unsafe) var at = Date.distantPast
        DispatchQueue.global().async {
            eventually(30, "the call says that it waits") { (try? other.hasWaitingCall("media-upload")) == true }
            at = Date()
            _ = try? other.answer(id, with: Reply(.picks([.option("1")])), pause: 0.3)
            answered.fulfill()
        }
        let taken = try store.waitForAnswers(for: media, until: Date().addingTimeInterval(60))
        let ended = Date()
        XCTAssertEqual(taken.map(\.question.id), [id])
        wait(for: [answered], timeout: 30)
        XCTAssertGreaterThan(ended.timeIntervalSince(at), 0.25, "not before the pause is over")
        XCTAssertLessThan(ended.timeIntervalSince(at), 30, "and long before the call ends by itself")
        XCTAssertFalse(try store.hasWaitingCall(media.id))
        XCTAssertEqual(try store.waitForAnswers(for: media, until: Date().addingTimeInterval(0.1)), [])
    }
}
