// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import XCTest
@testable import BrowKit
@testable import GroveCore

/// The tree page with the real store behind it: what sessions ask and say, a connected tree, and
/// answers given beside the canvas.
@MainActor
final class QuestionTreeViewTests: XCTestCase {
    private func section(_ world: QuestionsWorld) -> QuestionsSection {
        let section = QuestionsSection(model: world.model)
        section.visibilityChanged(true)
        return section
    }

    private func state(_ id: String, _ section: QuestionsSection) -> QuestionTree.State? { section.canvas.tree.node(id)?.leaf?.state }

    func testOneTreeOfAllThatIsAskedAndDone() async throws {
        let world = try QuestionsWorld(tree: true)
        try world.session("media", name: "media-upload", status: "busy", pid: 41)
        let id = try world.ask("Raise the limit?", from: "media")
        try world.agent.say([.init(key: "parts", title: "Upload in parts", percent: 60)],
                            from: Asker(id: "media", configDir: world.account, cwd: world.root.path + "/acme-shop"), now: world.clock.now)
        world.model.surroundings.colors = [world.account: 2]
        await world.read()
        let section = section(world)
        try await world.eventually("a tree") { section.canvas.isReady && section.canvas.tree.node(id) != nil }
        let tree = section.canvas.tree
        XCTAssertEqual(Set(tree.root.children.map { tree.nodes[$0].name }), [world.root.lastPathComponent, "acme-shop"], "a folder nobody named, and a project")
        let own = try XCTUnwrap(tree.nodes.first { $0.session?.id == "media" })
        XCTAssertEqual(own.session?.state, .working)
        XCTAssertEqual(own.session?.color, 2)
        XCTAssertEqual(own.children.map { tree.nodes[$0].name }, ["Raise the limit?", "Upload in parts"])
        XCTAssertEqual(state("tree/guide-map", section), .ask)
        XCTAssertFalse(FileManager.default.fileExists(atPath: world.root.path + "/brow/tree-view.json"), "nobody has looked at it yet")
    }

    /// The answer is on its way at once, the next question comes by itself, and Undo brings the first
    /// one back with what was chosen.
    func testAnsweringGoesOnToTheNextAndUndoComesBack() async throws {
        let world = try QuestionsWorld()
        let first = try world.ask("Raise the limit?", from: "media"), second = try world.ask("Keep the old format?", from: "media")
        await world.read()
        let section = section(world)
        section.turn(to: .tree(at: first))
        try await world.eventually("a tree") { section.canvas.isReady }
        section.canvas.go(to: first)
        XCTAssertEqual(section.canvas.question?.id, first)
        let form = section.form(for: try world.question(first))
        form.choose(.option("2"))
        XCTAssertTrue(section.canvas.press(.open, form: form), "↩ answers")
        try await world.eventually("it says so before the store does") { self.state(first, section) == .answered }
        try await world.eventually("the next one") { section.canvas.selected == second }
        XCTAssertEqual(section.page, .tree(at: first), "it stays on the canvas")
        await world.model.caughtUp()
        XCTAssertTrue(section.handleKey(.undo))
        try await world.eventually("the first one again") { section.canvas.selected == first && self.state(first, section) == .ask }
        XCTAssertEqual(section.form(for: try world.question(first)).chosen(), .option("2"))
        world.clock.pass(60)
        XCTAssertEqual(try world.answers(to: "media"), [])
    }

    /// An answer that is refused opens its question again.
    func testARefusedAnswerIsAQuestionAgain() async throws {
        let world = try QuestionsWorld(tree: true)
        await world.read()
        let section = section(world)
        section.turn(to: .tree(at: nil))
        try await world.eventually("a tree") { section.canvas.isReady }
        section.canvas.go(to: "tree/guide-map")
        let form = section.form(for: try world.question("tree/guide-map"))
        form.choose(.option("1"))
        // Published anew in the meantime, with other words.
        try world.publish(title: "Keep the paper map for a year?")
        form.answer()
        try await world.eventually("a reason") { world.model.troubles.map(\.id) == ["tree/guide-map"] }
        try await world.eventually("open again") { self.state("tree/guide-map", section) == .ask && section.canvas.tree.node("tree/guide-map")?.name == "Keep the paper map for a year?" }
    }

    /// Numbers, ↩ and letters are the open question's; arrows, space and 0 are the canvas's.
    func testTheKeysOfAQuestionBesideTheTree() async throws {
        let world = try QuestionsWorld()
        let id = try world.ask("Raise the limit?", from: "media")
        await world.read()
        let section = section(world)
        section.turn(to: .tree(at: nil))
        try await world.eventually("a tree") { section.canvas.isReady }
        section.canvas.go(to: id)
        let form = section.form(for: try world.question(id))
        XCTAssertTrue(section.canvas.press(.digit(2), form: form))
        XCTAssertEqual(form.chosen(), .option("2"))
        XCTAssertTrue(section.canvas.press(.text("t"), form: form))
        XCTAssertEqual(form.draft.note, "t")
        form.stopWriting()
        XCTAssertTrue(section.canvas.press(.text("0"), form: form))
        XCTAssertEqual(form.draft.note, "t", "0 shows the whole tree")
        XCTAssertTrue(section.canvas.press(.left, form: form))
        XCTAssertNotEqual(section.canvas.selected, id)
        let branch = try XCTUnwrap(section.canvas.selected.flatMap(section.canvas.tree.index(of:)))
        XCTAssertTrue(section.canvas.press(.text(" ")))
        XCTAssertFalse(section.canvas.layout.places[branch].isOpen, "space folds")
    }

    /// Where the user left the tree is kept beside the questions, and nowhere before that.
    func testTheWayItWasLeftIsKept() async throws {
        let world = try QuestionsWorld(tree: true)
        await world.read()
        let section = section(world)
        try await world.eventually("a tree") { section.canvas.isReady }
        section.canvas.unfoldAll()
        section.canvas.setPanelWidth(520, room: 1_400)
        section.canvas.rememberNow()
        let file = TreeMemory.file(in: HarnessFolder(root: world.root.appendingPathComponent("brow")))
        try await world.eventually("a file") { TreeMemory.read(file).panelWidth == 520 }
        XCTAssertEqual(QuestionsSection(model: world.model).canvas.panelWidth, 520)
    }
}
