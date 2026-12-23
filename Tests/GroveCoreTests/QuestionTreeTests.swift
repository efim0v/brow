// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import XCTest
@testable import GroveCore

/// One tree out of the connected trees and what sessions said through Brow.
final class QuestionTreeTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_790_000_000)

    private func item(_ id: String, _ branch: String, _ state: String, kind: String = "task", percent: Int? = nil) -> WorkTree.Item {
        var item = WorkTree.Item(id: id, source: "lease", branch: branch, title: id, state: state, kind: kind, percent: percent, who: nil, due: nil, note: nil)
        item.asks = state == "ask"
        return item
    }

    private func tree(_ leaves: [WorkTree.Item], folder: String = "/made-up/lease/artifacts/tree", keeper: String? = nil) -> WorkTree {
        var tree = WorkTree(folder: folder)
        tree.sources = [.init(name: "lease", title: "Lease review", updated: "today", hash: "", session: keeper)]
        tree.branches = [.init(path: "lease", name: "Lease", source: "lease"), .init(path: "lease/deposit", name: "Deposit", source: "lease")]
        tree.leaves = leaves
        tree.questions = leaves.filter(\.asks).map {
            Question(id: "tree/" + $0.id, origin: .tree(folder: folder, source: "lease", leaf: $0.id), kind: .choice, title: $0.title, revision: "1")
        }
        return tree
    }

    private func names(_ tree: QuestionTree, under index: Int = 0) -> [String] { tree.nodes[index].children.map { tree.nodes[$0].name } }

    // MARK: - Shape

    func testOneProjectIsTheRootItself() {
        let made = QuestionTree(.init(trees: [tree([item("a", "lease", "todo")])]), now: now)
        XCTAssertEqual(made.root.name, "lease", "named after the folder the tree is about")
        XCTAssertEqual(made.root.id, QuestionTree.rootID)
        XCTAssertEqual(names(made), ["Lease"])
        XCTAssertEqual(made.nodes.map(\.depth), [0, 1, 2, 2])
    }

    func testProjectsThenDirectionsThenSessions() throws {
        func ask(_ id: String, _ topic: String?, _ session: String) -> Question {
            var question = Question(id: id, session: session, kind: .choice, title: id, revision: "1")
            question.topic = topic
            return question
        }
        var piece = HarnessStore.Progress(key: "part", title: "Upload in parts", topic: "media", percent: 40)
        piece.session = "s1"
        let made = QuestionTree(.init(trees: [tree([item("a", "lease", "todo")])], questions: [ask("q-1", "Media", "s1"), ask("q-2", nil, "s2")], progress: [piece],
                                      sessions: [.init(id: "s1", name: "media-upload", folder: "/made-up/acme/app", state: .working),
                                                 .init(id: "s2", name: "checkout", folder: "/made-up/acme", state: .closed)],
                                      projects: [.init(name: "acme-shop", folder: "/made-up/acme/")]), now: now)
        XCTAssertEqual(made.root.name, "All projects")
        XCTAssertEqual(names(made), ["lease", "acme-shop"])
        let shop = try XCTUnwrap(made.nodes.firstIndex { $0.name == "acme-shop" })
        XCTAssertEqual(names(made, under: shop), ["Media", "checkout"], "a direction, and a session that named none")
        let media = try XCTUnwrap(made.nodes.firstIndex { $0.name == "Media" })
        XCTAssertEqual(names(made, under: media), ["q-1", "Upload in parts"], "the same direction however it is written")
        XCTAssertEqual(made.nodes[media].session?.name, "media-upload")
        XCTAssertEqual(made.sources.map(\.name), ["Lease review", "media-upload", "checkout"])
    }

    func testOrderWithinABranch() {
        let made = QuestionTree(.init(trees: [tree([
            item("drop", "lease", "drop"), item("done", "lease", "done"), item("later", "lease", "later"), item("todo", "lease", "todo"),
            item("work", "lease", "work"), item("ask", "lease", "ask", kind: "decide"),
        ])]), now: now)
        XCTAssertEqual(names(made, under: 1), ["Deposit", "ask", "work", "todo", "later", "done", "drop"])
    }

    func testAnAnsweredQuestionKeepsItsPlace() {
        var parts = QuestionTree.Parts(trees: [tree([item("one", "lease", "ask", kind: "decide"), item("two", "lease", "ask", kind: "decide"), item("work", "lease", "work")])])
        parts.trees[0].questions[0].state = .answered
        let made = QuestionTree(parts, now: now)
        XCTAssertEqual(names(made, under: 1), ["Deposit", "one", "two", "work"])
        XCTAssertEqual(made.node("tree/one")?.leaf?.state, .answered)
    }

    func testAQuestionPutOffIsLaterUntilItsTime() {
        var parts = QuestionTree.Parts(trees: [tree([item("one", "lease", "ask", kind: "decide")])])
        parts.trees[0].questions[0].laterUntil = now.addingTimeInterval(60)
        XCTAssertEqual(QuestionTree(parts, now: now).node("tree/one")?.leaf?.state, .later)
        XCTAssertEqual(QuestionTree(parts, now: now.addingTimeInterval(61)).node("tree/one")?.leaf?.state, .ask)
    }

    func testALeafOnABranchThatIsNotThereHangsOnTheProject() {
        let made = QuestionTree(.init(trees: [tree([item("lost", "gone/away", "todo")])]), now: now)
        XCTAssertEqual(names(made), ["Lease", "lost"])
    }

    func testTheSessionStandsOnItsSourcesTopBranchOnly() {
        let made = QuestionTree(.init(trees: [tree([item("a", "lease/deposit", "work")], keeper: "s9")], sessions: [.init(id: "s9", name: "lease-review", state: .working)]), now: now)
        XCTAssertEqual(made.nodes.filter(\.isBranch).map { $0.session?.name }, [nil, "lease-review", nil])
    }

    func testNothingAtAll() {
        let made = QuestionTree()
        XCTAssertTrue(made.isEmpty)
        XCTAssertEqual(made.nodes.count, 1)
        XCTAssertNil(made.nextOpen(after: nil))
        XCTAssertEqual(made.search("a"), [])
    }

    // MARK: - Counts

    /// The two scales as the page of a connected folder counts them.
    func testScales() {
        let parts = QuestionTree.Parts(trees: [tree([
            item("open", "lease", "ask", kind: "decide"), item("settled", "lease", "done", kind: "decide"), item("put", "lease", "later", kind: "decide"),
            item("half", "lease/deposit", "work", percent: 50), item("next", "lease/deposit", "todo"), item("ready", "lease/deposit", "done"),
            item("not", "lease/deposit", "drop"), item("parked", "lease/deposit", "todo", kind: "parked"),
        ])])
        let made = QuestionTree(parts, now: now)
        let tally = made.root.tally
        XCTAssertEqual(tally.answersPercent, 50)
        XCTAssertEqual([tally.settled, tally.asked], [1, 2])
        XCTAssertEqual(tally.workPercent, 50)
        XCTAssertEqual([tally.finished, tally.pieces], [1, 3])
        XCTAssertEqual(parts.trees[0].work()?.percent, 50, "the same number the command line prints")
        XCTAssertNil(made.node("branch//made-up/lease/artifacts/tree#lease/deposit")?.tally.answersPercent, "nothing was asked there")
        XCTAssertEqual(tally.leaves, 8)
    }

    // MARK: - Filters

    func testWhatIsDoneShowsOnlyUnderItsFilter() {
        let made = QuestionTree(.init(trees: [tree([item("open", "lease", "ask", kind: "decide"), item("old", "lease/deposit", "done")])]), now: now)
        func shown(_ filter: QuestionTree.Filter?) -> [String] { zip(made.nodes, made.sight(under: filter).shown).filter(\.1).map(\.0.name) }
        XCTAssertEqual(shown(nil), ["lease", "Lease", "open"], "a branch with nothing but done leaves goes with them")
        XCTAssertEqual(shown(.done), ["lease", "Lease", "Deposit", "old", "open"])
        let lit = made.sight(under: .done).lit
        XCTAssertEqual(zip(made.nodes, lit).filter(\.1).map(\.0.name), ["lease", "Lease", "Deposit", "old"], "the way to it is lit too")
        XCTAssertEqual(made.count(.done), 1)
    }

    func testFiltersMeanWhatTheySay() {
        var leaves = [item("check", "lease", "ask", kind: "phone"), item("choice", "lease", "ask", kind: "decide"), item("build", "lease", "work"), item("page", "lease", "todo")]
        leaves[1].holds = true
        leaves[2].threads = ["r24"]
        leaves[3].links = [.init(name: "Draft", url: "http://127.0.0.1:9/")]
        let made = QuestionTree(.init(trees: [tree(leaves)]), now: now)
        func meant(_ filter: QuestionTree.Filter) -> [String] { made.nodes.filter { $0.leaf.map(filter.matches) == true }.map(\.name) }
        XCTAssertEqual(meant(.forYou), ["check", "choice"])
        XCTAssertEqual(meant(.checks), ["check"])
        XCTAssertEqual(meant(.questions), ["choice"])
        XCTAssertEqual(meant(.important), ["choice"])
        XCTAssertEqual(meant(.thread("r24")), ["build"])
        XCTAssertEqual(meant(.artifacts), ["page"])
        XCTAssertEqual(meant(.source("/made-up/lease/artifacts/tree/lease")).count, 4)
    }

    // MARK: - Going about

    func testTheNextOpenQuestionGoesDownAndAround() {
        let made = QuestionTree(.init(trees: [tree(["a", "b", "c"].map { item($0, "lease", "ask", kind: "decide") })]), now: now)
        XCTAssertEqual(made.nextOpen(after: nil), "tree/a")
        XCTAssertEqual(made.nextOpen(after: "tree/a"), "tree/b")
        XCTAssertEqual(made.nextOpen(after: "tree/c"), "tree/a")
        let one = QuestionTree(.init(trees: [tree([item("a", "lease", "ask", kind: "decide")])]), now: now)
        XCTAssertNil(one.nextOpen(after: "tree/a"), "not the same one again")
    }

    func testSearchFindsNamesFirstThenTexts() {
        var leaves = [item("Garage", "lease", "todo"), item("Letter", "lease", "todo")]
        leaves[0].about = "Écrire a letter about the parking place"
        let made = QuestionTree(.init(trees: [tree(leaves)]), now: now)
        XCTAssertEqual(made.search("letter").map { made.nodes[$0].name }, ["Letter", "Garage"])
        XCTAssertEqual(made.search("ecrire").map { made.nodes[$0].name }, ["Garage"])
        XCTAssertEqual(made.search("  ").count, 0)
    }

    // MARK: - From the store

    func testPartsFromTheStore() throws {
        let fixture = try HarnessFixture()
        let store = try fixture.store()
        let old = Asker(id: "old", cwd: "/made-up/acme")
        let asked = try store.ask([HarnessFixture.choice("Keep it?"), HarnessFixture.choice("Raise it?")], from: old, now: fixture.at(0))
        try store.say([.init(key: "part", title: "Upload in parts", percent: 10)], from: old, now: fixture.at(0))
        try store.answer(asked[0].id, with: Reply(.picks([.option("1")])), now: fixture.at(1))
        try store.recordMove(from: "old", to: "new", now: fixture.at(2))
        let sessions = [QuestionTree.Session(id: "new", name: "media-upload", folder: "/made-up/acme", state: .working)]
        var parts = QuestionTree.Parts(questions: try store.asked(), progress: try store.progress(), sessions: sessions)
        for index in parts.questions.indices { parts.questions[index].session = try store.currentSession(of: "old") }
        for index in parts.progress.indices { parts.progress[index].session = try store.currentSession(of: "old") }
        let made = QuestionTree(parts, now: fixture.at(3))
        XCTAssertEqual(made.root.name, "acme")
        XCTAssertEqual(names(made), ["media-upload"], "the session that goes on from it")
        XCTAssertEqual(made.nodes[1].children.map { made.nodes[$0].leaf?.state }, [.answered, .ask, .work])
    }

    func testALeafOfAConnectedTreeKeepsAllItWasToldWith() throws {
        let fixture = try HarnessFixture()
        let folder = fixture.root.path + "/pages/tree"
        try FileManager.default.createDirectory(atPath: folder + "/sources", withIntermediateDirectories: true)
        let source: [String: Any] = [
            "contract": 1, "source": "lease", "title": "Lease", "branches": [["path": "lease", "name": "Lease"]],
            "threads": [["id": "lease-t", "name": "Signing"]], "artifacts": [["id": "lease-a", "name": "Draft", "url": "http://127.0.0.1:9/", "on": ["lease"]]],
            "leaves": [["id": "lease-1", "path": "lease", "title": "Compare", "kind": "task", "state": "work", "progress": 40, "threads": ["lease-t"], "summary": ["One.", "Two."],
                        "steps": ["Read"], "expect": "A table", "silent": "I go on", "known": "Long", "note": "Half done", "recommend": "Short one", "agent": "reader", "eta": "today",
                        "links": [["Table", "http://127.0.0.1:9/t"]], "questions": [["q": "Which?", "rec": "This"], "Why?"], "top": true, "minutes": 3, "build": "7"]],
        ]
        try JSONSerialization.data(withJSONObject: source).write(to: URL(fileURLWithPath: folder + "/sources/lease.json"))
        let store = try fixture.store()
        let trees = WorkTrees(store: store)
        try trees.connect(folder)
        let made = QuestionTree(.init(trees: try trees.refresh().trees))
        let item = try XCTUnwrap(made.node("tree/lease-1")?.leaf?.item)
        XCTAssertEqual([item.about, item.expect, item.silent, item.known, item.note, item.advice, item.who, item.due, item.build],
                       ["One.\nTwo.", "A table", "I go on", "Long", "Half done", "Short one", "reader", "today", "7"])
        XCTAssertEqual(item.asked, ["Which?", "Why?"])
        XCTAssertEqual(item.links.map(\.name), ["Table"])
        XCTAssertEqual(made.threads.map(\.name), ["Signing"])
        XCTAssertEqual(made.nodes[1].artifacts.map(\.name), ["Draft"])
        XCTAssertEqual(made.node("tree/lease-1")?.leaf?.item.minutes, 3)
    }
}
