// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import XCTest
@testable import GroveCore

/// A connected folder of trees, with a stand-in for its page: a program that keeps every
/// answer in memory and saves them all, without a lock.
final class WorkTreesTests: XCTestCase {
    /// The page: loaded once, it saves what it has in memory with each touch.
    private final class Page {
        var answers: [String: Any]
        let file: String
        init(_ file: String) throws {
            self.file = file
            answers = try AnswersFile.read(file)
        }

        func set(_ leaf: String, _ fields: [String: Any]?) throws {
            answers[leaf] = fields
            try save()
        }

        func save() throws {
            let draft = file + ".tmp"
            try JSONSerialization.data(withJSONObject: answers).write(to: URL(fileURLWithPath: draft))
            guard rename(draft, file) == 0 else { throw HarnessError.failed("rename") }
        }
    }

    private var fixture: HarnessFixture!
    private var store: HarnessStore!
    private var trees: WorkTrees!
    private var folder: String!
    private var file: String!

    private static let lease: [String: Any] = [
        "contract": 1, "source": "lease", "title": "Lease review", "updated": "20.12 10:00",
        "branches": [["path": "lease", "name": "Lease"], ["path": "lease/deposit", "name": "Deposit"]],
        "leaves": [
            ["id": "lease-options", "path": "lease/deposit", "title": "Keep the deposit clause?", "kind": "decide", "state": "ask", "top": true,
             "options": ["Yes, two months", "Yes, one month", "No"], "recommend": "Yes, two months: it is usual here.", "minutes": 2,
             "summary": ["First.", "Second."], "silent": "I leave it as it is."],
            ["id": "lease-parts", "path": "lease", "title": "Two things", "kind": "decide", "state": "ask",
             "questions": [["q": "Which court?", "rec": "The local one"], "How many copies?"]],
            ["id": "lease-all", "path": "lease", "title": "Three things", "kind": "decide", "state": "ask",
             "questions": ["Notice period?", "Pets?"], "recommend": "One month, and yes."],
            ["id": "lease-open", "path": "lease", "title": "What to call it?", "kind": "decide", "state": "ask"],
            ["id": "lease-go", "path": "lease", "title": "Send it to the landlord?", "kind": "go", "state": "ask"],
            ["id": "lease-which", "path": "lease", "title": "Send which one?", "kind": "go", "state": "ask", "options": ["Short", "Long"]],
            ["id": "lease-read", "path": "lease", "title": "The draft", "kind": "read", "state": "ask",
             "links": [["Draft", "http://127.0.0.1:9/draft.html"]]],
            ["id": "lease-work", "path": "lease/deposit", "title": "Compare the clauses", "kind": "task", "state": "work", "progress": 40, "agent": "reader"],
            ["id": "lease-next", "path": "lease", "title": "Write the letter", "kind": "task", "state": "todo"],
            ["id": "lease-old", "path": "lease", "title": "Which language?", "kind": "decide", "state": "done"],
            ["id": "lease-later", "path": "lease", "title": "Garage", "kind": "parked", "state": "later"],
        ],
    ]
    private static let app: [String: Any] = [
        "contract": 1, "source": "app", "title": "Acme app", "updated": "20.12 11:00", "branches": [["path": "app", "name": "App"]],
        "leaves": [["id": "app-check", "path": "app", "title": "The panel opens at once", "kind": "phone", "state": "ask", "build": "101",
                    "steps": ["Open a chat", "Tap the clip"], "expect": "No delay."]],
    ]

    override func setUpWithError() throws {
        fixture = try HarnessFixture()
        store = try fixture.store()
        trees = WorkTrees(store: store)
        folder = fixture.root.path + "/pages/tree"
        file = fixture.root.path + "/pages/checklist/answers/answers.json"
        for path in [folder + "/sources", (file as NSString).deletingLastPathComponent] {
            try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
        }
        try publish(Self.lease)
        try publish(Self.app)
        try Data(#"{"app-older":{"status":"ok","text":"fine"}}"#.utf8).write(to: URL(fileURLWithPath: file))
        try trees.connect(folder, now: fixture.at(0))
        try trees.refresh(now: fixture.at(0))
    }

    override func tearDown() {
        trees = nil
        store = nil
        fixture = nil
    }

    private func publish(_ source: [String: Any]) throws {
        try JSONSerialization.data(withJSONObject: source).write(to: URL(fileURLWithPath: "\(folder!)/sources/\(source["source"]!).json"), options: .atomic)
    }

    /// `lease` with one leaf changed.
    private func republish(_ leaf: String, _ change: (inout [String: Any]) -> Void) throws {
        var source = Self.lease
        var leaves = source["leaves"] as! [[String: Any]]
        change(&leaves[leaves.firstIndex { $0["id"] as? String == leaf }!])
        source["leaves"] = leaves
        try publish(source)
    }

    private func inFile(_ leaf: String) throws -> String? { WorkTree.value(try AnswersFile.read(file)[leaf]) }

    private func question(_ leaf: String) throws -> Question {
        try XCTUnwrap(trees.refresh(now: fixture.at(1)).trees.flatMap(\.questions).first { $0.id == "tree/" + leaf })
    }

    private func answer(_ leaf: String, _ reply: Reply, pause: TimeInterval = 0, at seconds: TimeInterval = 10) throws {
        try trees.answer("tree/" + leaf, with: reply, pause: pause, now: fixture.at(seconds))
    }

    // MARK: - Reading

    func testLeavesBecomeQuestionsAndItems() throws {
        let tree = try XCTUnwrap(trees.refresh(now: fixture.at(1)).trees.first)
        XCTAssertEqual(tree.problems, [])
        XCTAssertEqual(tree.questions.map(\.kind), [.check, .choice, .choice, .choice, .choice, .approval, .approval, .reading])
        let options = try question("lease-options")
        XCTAssertEqual(options.topic, "Lease › Deposit")
        XCTAssertEqual(options.why, "First.\nSecond.")
        XCTAssertEqual(options.parts.first?.options.map(\.text), ["Yes, two months", "Yes, one month", "No"])
        XCTAssertEqual(options.parts.first?.adviceText, "Yes, two months: it is usual here.")
        XCTAssertEqual(options.silent, "I leave it as it is.")
        XCTAssertNil(options.defaultAt, "words, not a clock")
        XCTAssertTrue(options.holds)
        XCTAssertEqual(try question("lease-parts").parts.map(\.title), ["Which court?", "How many copies?"])
        XCTAssertEqual(try question("lease-all").advice, "One month, and yes.")
        XCTAssertEqual(try question("app-check").build, "101")
        XCTAssertEqual(tree.items.map(\.id), ["lease-work", "lease-next", "lease-old", "lease-later"])
        XCTAssertEqual(tree.items.first?.percent, 40)
        XCTAssertEqual(tree.work()?.percent, 20)
        XCTAssertEqual(tree.work(in: "lease/deposit")?.percent, 40)
        XCTAssertNil(tree.work(in: "app"))
        XCTAssertEqual(tree.answered()?.done, 1)
        XCTAssertEqual(tree.answered()?.of, 9)
    }

    func testAFileThatDoesNotFitIsNamedAndTheOthersAreRead() throws {
        try Data("{ half".utf8).write(to: URL(fileURLWithPath: folder + "/sources/broken.json"))
        try publish(["contract": 2, "source": "newer", "leaves": []])
        let tree = try XCTUnwrap(trees.refresh(now: fixture.at(1)).trees.first)
        XCTAssertEqual(tree.sources.map(\.name), ["app", "lease"])
        XCTAssertEqual(tree.problems.count, 2, "\(tree.problems)")
    }

    func testConnecting() throws {
        XCTAssertThrowsError(try trees.connect(fixture.root.path)) { XCTAssertTrue($0.localizedDescription.contains("sources")) }
        XCTAssertEqual(try trees.connect(fixture.root.path + "/pages"), folder, "the folder above will do")
        XCTAssertEqual(try trees.folders(), [folder])
        try trees.disconnect(folder)
        XCTAssertEqual(try trees.refresh().trees, [])
    }

    /// Published again every ten minutes is not worked on: only the content counts.
    func testUnchangedSinceIgnoresThePublishingTime() throws {
        var source = Self.lease
        source["updated"] = "22.12 18:00"
        try publish(source)
        XCTAssertEqual(try trees.refresh(now: fixture.at(5_000)).unchangedSince[folder + "/lease"], fixture.at(0))
        try republish("lease-work") { $0["progress"] = 60 }
        XCTAssertEqual(try trees.refresh(now: fixture.at(6_000)).unchangedSince[folder + "/lease"], fixture.at(6_000))
    }

    func testTheKeeperOfASourceFollowsItsMoves() throws {
        XCTAssertNil(try question("lease-options").session)
        try trees.assign("lease", in: folder, to: "lease-review")
        try store.recordMove(from: "lease-review", to: "second", now: fixture.at(1))
        XCTAssertEqual(try question("lease-options").session, "second")
        XCTAssertNil(try question("app-check").session)
    }

    func testTheKeeperIsTheLastOneThatUsedTheTool() throws {
        func transcript(_ name: String, _ calls: [(at: String, command: String)]) throws -> String {
            let lines = calls.map { call -> String in
                #"{"type":"assistant","timestamp":"\#(call.at)","message":{"content":[{"type":"tool_use","input":{"command":"\#(call.command)"}}]}}"#
            }
            let path = fixture.root.path + "/\(name).jsonl"
            // The user talking about the tool is not a call of it.
            let talk = #"{"type":"user","timestamp":"2026-12-22T23:00:00Z","message":{"content":"run tree.py set lease x"}}"#
            try (lines + [talk]).joined(separator: "\n").appending("\n").write(toFile: path, atomically: true, encoding: .utf8)
            return path
        }
        let paths = try [
            transcript("old", [("2026-12-20T10:00:00Z", "python3 tool/tree.py set lease lease-work progress=10")]),
            transcript("new", [("2026-12-21T10:00:00Z", "python3 /x/tree.py answers lease"), ("2026-12-22T10:00:00Z", "python3 /x/tree.py get lease2")]),
        ]
        XCTAssertEqual(WorkTrees.keeper(of: "lease", transcripts: paths), "new")
        XCTAssertEqual(WorkTrees.keeper(of: "lease2", transcripts: paths), "new")
        XCTAssertNil(WorkTrees.keeper(of: "app", transcripts: paths))
    }

    func testRecentTranscriptsAreTheNewestOfAllAccounts() throws {
        let root = fixture.root.path
        for (index, path) in ["one/projects/acme/a.jsonl", "two/projects/acme/b.jsonl", "two/projects/other/c.jsonl", "two/projects/other/c.txt"].enumerated() {
            try FileManager.default.createDirectory(atPath: ("\(root)/\(path)" as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            try Data().write(to: URL(fileURLWithPath: "\(root)/\(path)"))
            try FileManager.default.setAttributes([.modificationDate: fixture.at(Double(index))], ofItemAtPath: "\(root)/\(path)")
        }
        try FileManager.default.createSymbolicLink(atPath: root + "/one/projects/other", withDestinationPath: root + "/two/projects/other")
        let found = WorkTrees.recentTranscripts(configDirs: [root + "/one", root + "/two"], limit: 2)
        XCTAssertEqual(found.map { ($0 as NSString).lastPathComponent }, ["c.jsonl", "b.jsonl"])
    }

    // MARK: - Answering

    /// Field for field what the page writes for the same clicks.
    func testEveryKindOfAnswerIsWrittenAsThePageWritesIt() throws {
        let cases: [(leaf: String, reply: Reply, fields: String)] = [
            ("lease-options", .init(.picks([.option("2")])), #"{"opt":"2"}"#),
            ("lease-options", .init(.picks([.advised]), note: "but in writing"), #"{"rec":true,"text":"but in writing"}"#),
            ("lease-options", .init(.picks([.text("Six weeks")])), #"{"text":"Six weeks"}"#),
            ("lease-parts", .init(.picks([.advised, .text("Two")])), #"{"q2":"Two","r1":true}"#),
            ("lease-parts", .init(.picks([.text("Another"), .text("Two")]), note: "n"), #"{"q1":"Another","q2":"Two","text":"n"}"#),
            ("lease-all", .init(.picks([.advised, .advised])), #"{"rec":true}"#),
            ("lease-all", .init(.picks([.text("Two months"), .advised])), #"{"q1":"Two months","rec":true}"#),
            ("lease-open", .init(.picks([.text("Agreement")])), #"{"text":"Agreement"}"#),
            ("lease-go", .init(.yes), #"{"opt":"yes"}"#),
            ("lease-go", .init(.no, note: "not yet"), #"{"opt":"no","text":"not yet"}"#),
            ("lease-which", .init(.picks([.option("1")])), #"{"opt":"1"}"#),
            ("lease-read", .init(.noChanges), #"{"opt":"ok"}"#),
            ("lease-read", .init(.hasChanges, note: "Page 2"), #"{"opt":"edits","text":"Page 2"}"#),
            ("app-check", .init(.works), #"{"status":"ok"}"#),
            ("app-check", .init(.doesNotWork, note: "It flickers"), #"{"status":"bad","text":"It flickers"}"#),
            ("app-check", .init(.notNeeded), #"{"text":"Not needed"}"#),
        ]
        for (index, item) in cases.enumerated() {
            try answer(item.leaf, item.reply, at: 10 + Double(index))
            XCTAssertEqual(try inFile(item.leaf), item.fields)
            XCTAssertEqual(try question(item.leaf).state, .answered)
        }
        XCTAssertEqual(try inFile("app-older"), #"{"status":"ok","text":"fine"}"#, "nothing else has changed")
        XCTAssertEqual(try AnswersFile.read(file).count, 9)
        for (leaf, reply) in [("lease-go", Reply(.picks([.text("sure")]))), ("lease-which", Reply(.yes)), ("lease-parts", Reply(.picks([.advised])))] {
            XCTAssertThrowsError(try answer(leaf, reply), leaf)
        }
    }

    func testAnAnswerWaitsBeforeItIsWritten() throws {
        try answer("lease-go", .init(.yes), pause: 10, at: 10)
        XCTAssertEqual(try trees.nextMoment(), fixture.at(20))
        XCTAssertEqual(try trees.refresh(now: fixture.at(19)).questions.contains { $0.id == "tree/lease-go" }, false, "for the user it is answered")
        XCTAssertNil(try inFile("lease-go"))
        XCTAssertTrue(try trees.undo("tree/lease-go", now: fixture.at(19)))
        XCTAssertEqual(try store.draft("tree/lease-go"), ReplyDraft(Reply(.yes)))
        try trees.refresh(now: fixture.at(30))
        XCTAssertNil(try inFile("lease-go"))
        try answer("lease-go", .init(.yes), pause: 10, at: 40)
        try trees.release(at: fixture.at(41))
        try trees.refresh(now: fixture.at(41))
        XCTAssertEqual(try inFile("lease-go"), #"{"opt":"yes"}"#)
        XCTAssertTrue(try trees.undo("tree/lease-go", now: fixture.at(50)))
        XCTAssertNil(try inFile("lease-go"))
        try trees.refresh(now: fixture.at(51))
        XCTAssertNil(try inFile("lease-go"), "taken back is not lost")
    }

    /// At once means at once, at any fraction of a millisecond.
    func testAnAnswerWithoutAPauseIsInTheFileWhenTheCallReturns() throws {
        for step in 0..<10 {
            let now = fixture.at(100 + Double(step) * 0.0013)
            try trees.answer("tree/lease-go", with: .init(step % 2 == 0 ? .yes : .no), pause: 0, now: now)
            XCTAssertEqual(try inFile("lease-go"), step % 2 == 0 ? #"{"opt":"yes"}"# : #"{"opt":"no"}"#, "\(step)")
        }
    }

    func testAnAnswerToAnOldTextComesBack() throws {
        try answer("lease-options", .init(.picks([.option("3")]), note: "ask her first"), pause: 10, at: 10)
        try republish("lease-options") { $0["options"] = ["No", "Yes"] }
        let state = try trees.refresh(now: fixture.at(20))
        XCTAssertEqual(state.returned, ["tree/lease-options"])
        XCTAssertNil(try inFile("lease-options"))
        XCTAssertEqual(try store.draft("tree/lease-options"), ReplyDraft(note: "ask her first"))
        XCTAssertTrue(state.questions.contains { $0.id == "tree/lease-options" })
    }

    func testProgressOfALeafDoesNotChangeTheQuestion() throws {
        let before = try question("lease-options").revision
        try republish("lease-work") { $0["progress"] = 90 }
        XCTAssertEqual(try question("lease-options").revision, before)
        try republish("lease-options") { $0["note"] = "asked twice"; $0["top"] = false }
        XCTAssertEqual(try question("lease-options").revision, before)
        try republish("lease-options") { $0["summary"] = "Something else." }
        XCTAssertNotEqual(try question("lease-options").revision, before)
    }

    // MARK: - The page, open since before

    func testAPageWithOldDataDoesNotTakeAnAnswerAway() throws {
        let page = try Page(file)
        try answer("lease-go", .init(.yes))
        for (index, text) in ["f", "fl", "fli", "flicker"].enumerated() {   // one save per pause in typing
            try page.set("app-check", ["status": "bad", "text": text])
            XCTAssertNil(try inFile("lease-go"), "the page has overwritten it")
            try trees.refresh(now: fixture.at(20 + Double(index)))
            XCTAssertEqual(try inFile("lease-go"), #"{"opt":"yes"}"#, "after save \(index + 1)")
            XCTAssertEqual(try inFile("app-check"), #"{"status":"bad","text":"\#(text)"}"#, "the page's own answer stays")
        }
    }

    func testSeveralAnswersGoneAtOnceAreAnOldPageToo() throws {
        let page = try Page(file)
        try answer("lease-go", .init(.yes))
        try answer("lease-read", .init(.noChanges))
        for index in 0..<3 {
            try page.save()
            try trees.refresh(now: fixture.at(20 + Double(index)))
            XCTAssertEqual(try inFile("lease-go"), #"{"opt":"yes"}"#)
            XCTAssertEqual(try inFile("lease-read"), #"{"opt":"ok"}"#)
        }
    }

    func testClearedOnThePageComesBackOnceAndThenStaysCleared() throws {
        try answer("lease-go", .init(.yes))
        let page = try Page(file)
        try page.set("lease-go", nil)
        try trees.refresh(now: fixture.at(20))
        XCTAssertEqual(try inFile("lease-go"), #"{"opt":"yes"}"#)
        try page.set("lease-go", nil)
        try trees.refresh(now: fixture.at(30))
        XCTAssertNil(try inFile("lease-go"))
        try trees.refresh(now: fixture.at(40))
        XCTAssertNil(try inFile("lease-go"))
    }

    func testANewerAnswerOnThePageStands() throws {
        let page = try Page(file)
        try answer("lease-go", .init(.yes))
        try page.set("lease-go", ["opt": "later"])
        try trees.refresh(now: fixture.at(20))
        XCTAssertEqual(try inFile("lease-go"), #"{"opt":"later"}"#)
        try page.set("app-check", ["status": "ok"])
        try trees.refresh(now: fixture.at(21))
        XCTAssertEqual(try inFile("lease-go"), #"{"opt":"later"}"#)
    }

    func testAnAnswerOnThePageWithinThePauseStands() throws {
        try answer("lease-go", .init(.yes), pause: 10, at: 10)
        try Page(file).set("lease-go", ["opt": "no"])
        try trees.refresh(now: fixture.at(20))
        XCTAssertEqual(try inFile("lease-go"), #"{"opt":"no"}"#)
    }

    /// The agent took the answer and moved the leaf on: what happens to the file then is not
    /// Brow's business any more.
    func testALeafThatAsksNoMoreIsLeftAlone() throws {
        let page = try Page(file)
        try answer("lease-go", .init(.yes))
        try republish("lease-go") { $0["state"] = "done" }
        try page.set("app-check", ["status": "ok"])
        try trees.refresh(now: fixture.at(20))
        XCTAssertNil(try inFile("lease-go"))
        XCTAssertEqual(try store.db.rows("SELECT * FROM tree_answer").count, 0)
    }

    func testADamagedAnswersFileIsLeftAlone() throws {
        let bytes = Data(#"{"lease-go": {"opt""#.utf8)
        try bytes.write(to: URL(fileURLWithPath: file))
        XCTAssertThrowsError(try answer("lease-go", .init(.yes)))
        let state = try trees.refresh(now: fixture.at(20))
        XCTAssertTrue(state.trees[0].problems.contains { $0.contains("damaged") }, "\(state.trees[0].problems)")
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: file)), bytes)
    }

    func testTheFirstAnswerMakesTheFile() throws {
        try FileManager.default.removeItem(atPath: (file as NSString).deletingLastPathComponent)
        try answer("lease-go", .init(.yes))
        XCTAssertEqual(try inFile("lease-go"), #"{"opt":"yes"}"#)
    }

    /// Brow's processes answer different leaves while the page saves all the time: nothing of
    /// anybody's is missing at the end, and nobody left a file behind.
    func testManyWritersAtOnce() throws {
        var source = Self.app
        source["leaves"] = (0..<24).map { ["id": "app-\($0)", "path": "app", "title": "Question \($0)?", "kind": "go", "state": "ask"] }
        try publish(source)
        try trees.refresh(now: Date())
        let page = try Page(file)
        let stop = NSLock()
        stop.lock()
        let saved = expectation(description: "the page has saved")
        var saves = 0
        DispatchQueue.global().async {
            while !stop.try() {
                saves += 1
                try? page.set("app-older", ["text": "save \(saves)"])
                usleep(3_000)
            }
            stop.unlock()
            saved.fulfill()
        }
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 12
        let fixture = self.fixture!
        let lock = NSLock()
        var failed = 0
        for index in 0..<24 {
            queue.addOperation {
                let status = (try? fixture.run(["questions", "answer", "app-\(index)", index % 2 == 0 ? "--yes" : "--no", "--now"]).status) ?? -1
                if status != 0 { lock.withLock { failed += 1 } }
            }
        }
        queue.waitUntilAllOperationsAreFinished()
        stop.unlock()
        wait(for: [saved], timeout: 10)
        XCTAssertEqual(failed, 0)
        XCTAssertGreaterThan(saves, 10)
        try trees.refresh(now: Date())
        for index in 0..<24 { XCTAssertEqual(try inFile("app-\(index)"), index % 2 == 0 ? #"{"opt":"yes"}"# : #"{"opt":"no"}"#, "\(index)") }
        XCTAssertEqual(try inFile("app-older"), #"{"text":"save \#(saves)"}"#, "the page's last word")
        let left = try FileManager.default.contentsOfDirectory(atPath: (file as NSString).deletingLastPathComponent)
        XCTAssertEqual(left, ["answers.json"])
    }

    /// An old page wipes an answer again and again, each time between Brow's look and its next
    /// write: it is news for the look after, never the user clearing that answer.
    func testAnAnswerWipedBetweenALookAndItsWriteComesBackEachTime() throws {
        var source = Self.app
        source["leaves"] = (0..<4).map { ["id": "app-\($0)", "path": "app", "title": "Question \($0)?", "kind": "go", "state": "ask"] }
        try publish(source)
        try trees.refresh(now: fixture.at(1))
        let page = try Page(file)
        try answer("app-0", Reply(.yes), at: 10)
        for round in 1...3 {
            trees.afterLook = {
                self.trees.afterLook = nil
                page.answers = (try? AnswersFile.read(self.file)) ?? [:]
                page.answers["app-0"] = nil
                try? page.set("app-older", ["text": "save \(round)"])
            }
            try answer("app-\(round)", Reply(.yes), at: TimeInterval(10 + round * 10))
            XCTAssertNil(try inFile("app-0"), "the page has wiped it")
            try trees.refresh(now: fixture.at(TimeInterval(15 + round * 10)))
            for index in 0...round { XCTAssertEqual(try inFile("app-\(index)"), #"{"opt":"yes"}"#, "\(index) after save \(round)") }
        }
    }

    /// A save that lands exactly between Brow's look and its write.
    func testASaveInTheVeryMomentOfAWriteIsNotLost() throws {
        let page = try Page(file)
        var rounds = 0
        try AnswersFile.update(file) { object in
            rounds += 1
            if rounds <= 2 { try page.set("app-check", ["text": "round \(rounds)"]) }
            object["lease-go"] = ["opt": "yes"]
            return true
        }
        XCTAssertEqual(rounds, 3)
        XCTAssertEqual(try inFile("app-check"), #"{"text":"round 2"}"#)
        XCTAssertEqual(try inFile("lease-go"), #"{"opt":"yes"}"#)
    }

    /// The same, down to the instant of the rename: the page saves while Brow writes, a
    /// thousand times over, and its save is there each time.
    func testTheLastSaveOfThePageIsAlwaysThere() throws {
        let page = try Page(file)
        let path = file!
        var lost: [Int] = []
        for round in 1...1_000 {
            let group = DispatchGroup()
            DispatchQueue.global().async(group: group) { try? page.set("app-check", ["text": "\(round)"]) }
            DispatchQueue.global().async(group: group) {
                for _ in 0..<3 {
                    try? AnswersFile.update(path) { object in
                        object["lease-go"] = ["opt": object.count % 2 == 0 ? "yes" : "no"]
                        return true
                    }
                }
            }
            group.wait()
            if try inFile("app-check") != #"{"text":"\#(round)"}"# { lost.append(round) }
        }
        XCTAssertEqual(lost, [])
    }

    /// Brow writes one file and nothing else in the folder.
    func testNothingElseInTheFolderIsTouched() throws {
        func picture() throws -> [String: String] {
            let root = fixture.root.path + "/pages"
            let names = try XCTUnwrap(FileManager.default.enumerator(atPath: root)).compactMap { $0 as? String }
            return try Dictionary(uniqueKeysWithValues: names.filter { !$0.hasSuffix("answers.json") }.map { name in
                let item = try FileManager.default.attributesOfItem(atPath: root + "/" + name)
                let isFolder = item[.type] as? FileAttributeType == .typeDirectory
                return (name, isFolder ? "folder" : "\(item[.systemFileNumber]!) \(item[.modificationDate]!) \(item[.size]!)")
            })
        }
        let before = try picture()
        try answer("lease-go", .init(.yes))
        try trees.undo("tree/lease-go", now: fixture.at(20))
        try trees.refresh(now: fixture.at(30))
        XCTAssertEqual(try picture(), before)
    }
}
