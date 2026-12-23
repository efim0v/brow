// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import XCTest
@testable import BrowKit
@testable import GroveCore

/// The canvas without its drawing: where nodes stand, where one looks, what moves, and what a
/// click, a key and a filter do.
@MainActor
final class TreeCanvasTests: XCTestCase {
    private let tree = MadeUpTree.tree()

    private func index(_ name: String) throws -> Int { try XCTUnwrap(tree.nodes.firstIndex { $0.name == name }, name) }

    // MARK: - Places

    func testAParentStandsInTheMiddleOfItsOpenChildren() throws {
        let layout = TreeLayout(tree, open: MadeUpTree.all(tree))
        for (index, node) in tree.nodes.enumerated() where layout.places[index].isOpen {
            let children = node.children.filter { layout.places[$0].isShown }.map { layout.places[$0].frame }
            XCTAssertEqual(layout.places[index].frame.midY, (children.first!.midY + children.last!.midY) / 2, accuracy: 0.001)
            XCTAssertTrue(children.allSatisfy { $0.minX == layout.places[index].frame.maxX + TreeLayout.gap }, "every wire is as long as the gap")
        }
    }

    func testNothingLiesOnAnythingElse() {
        let layout = TreeLayout(tree, open: MadeUpTree.all(tree))
        let columns = Dictionary(grouping: layout.shown.map { layout.places[$0].frame }) { $0.minX }
        for frames in columns.values {
            let rows = frames.sorted { $0.minY < $1.minY }
            for (above, below) in zip(rows, rows.dropFirst()) { XCTAssertGreaterThanOrEqual(below.minY, above.maxY) }
        }
        XCTAssertTrue(layout.shown.allSatisfy { CGRect(origin: .zero, size: layout.size).contains(layout.places[$0].frame) })
    }

    func testWhatIsFoldedWaitsAtItsParent() throws {
        let layout = TreeLayout(tree, open: [QuestionTree.rootID])
        XCTAssertEqual(layout.shown.count, 1 + tree.root.children.count)
        let shop = try index("acme-shop"), checkout = try index("Checkout")
        XCTAssertEqual(layout.places[checkout].frame.minX, layout.places[shop].frame.maxX - 40)
        XCTAssertEqual(layout.places[checkout].frame.midY, layout.places[shop].frame.midY)
        XCTAssertTrue(layout.places[shop].opens)
        XCTAssertFalse(layout.places[shop].isOpen)
    }

    func testArrowsWalk() throws {
        let layout = TreeLayout(tree, open: MadeUpTree.all(tree))
        let shop = try index("acme-shop")
        XCTAssertEqual(layout.step(.left, from: shop, in: tree), 0)
        let below = try XCTUnwrap(layout.step(.down, from: shop, in: tree))
        XCTAssertEqual(tree.nodes[below].name, "field-notes")
        XCTAssertEqual(layout.step(.up, from: below, in: tree), shop)
        let child = try XCTUnwrap(layout.step(.right, from: shop, in: tree))
        XCTAssertEqual(tree.nodes[child].parent, shop)
    }

    // MARK: - The camera

    func testZoomKeepsThePointUnderThePointer() {
        let camera = TreeCamera(zoom: 0.8, offset: CGPoint(x: 120, y: -40)), pointer = CGPoint(x: 333, y: 210)
        let before = camera.inTree(pointer)
        let after = camera.zoomed(to: 1.3, about: pointer).inTree(pointer)
        XCTAssertEqual(before.x, after.x, accuracy: 0.0001)
        XCTAssertEqual(before.y, after.y, accuracy: 0.0001)
        XCTAssertEqual(camera.zoomed(to: 9, about: pointer).zoom, 1.6)
        XCTAssertEqual(camera.zoomed(to: 0, about: pointer).zoom, 0.08)
    }

    func testTheTreeIsNeverLost() {
        let room = CGRect(x: 0, y: 0, width: 900, height: 600), size = CGSize(width: 1_700, height: 2_400)
        for offset in [CGPoint(x: 9_999, y: 9_999), CGPoint(x: -9_999, y: -9_999)] {
            let kept = TreeCamera(zoom: 0.5, offset: offset).kept(size, in: room)
            let seen = kept.onScreen(CGRect(origin: .zero, size: size)).intersection(room)
            XCTAssertGreaterThanOrEqual(min(seen.width, seen.height), TreeCamera.keeps - 0.001)
        }
    }

    func testTheWholeTreeFitsAndShowingMovesNoMoreThanItTakes() {
        let room = CGRect(x: 0, y: 0, width: 900, height: 600), size = CGSize(width: 1_700, height: 1_400)
        let whole = TreeCamera.whole(size, in: room)
        XCTAssertTrue(room.contains(whole.onScreen(CGRect(origin: .zero, size: size))))
        let near = TreeCamera(zoom: 1, offset: .zero)
        let tall = CGSize(width: 1_724, height: 8_640), all = TreeCamera.whole(tall, in: room)
        XCTAssertTrue(room.contains(all.onScreen(CGRect(origin: .zero, size: tall))), "however small it gets")
        XCTAssertEqual(near.showing(CGRect(x: 100, y: 100, width: 200, height: 30), in: room), near)
        let far = near.showing(CGRect(x: 100, y: 3_000, width: 200, height: 30), in: room)
        XCTAssertEqual(far.offset.x, 0)
        XCTAssertEqual(far.onScreen(CGPoint(x: 0, y: 3_015)).y, room.midY, accuracy: 0.001)
        XCTAssertEqual(TreeCamera(zoom: 0.2, offset: .zero).showing(CGRect(x: 0, y: 0, width: 440, height: 30), in: room).zoom, 1, "a name one cannot read is no answer")
    }

    /// A tree of the size of a real one, 440 nodes, does not open as a grey column.
    func testATallTreeOpensWhereItCanBeRead() {
        let room = CGRect(x: 0, y: 0, width: 1_364, height: 632), size = CGSize(width: 1_144, height: 2_200), all = CGRect(origin: .zero, size: size), nodes = [all]
        XCTAssertLessThan(TreeCamera.whole(size, in: room).zoom, TreeCamera.small)
        let top = TreeCamera.opening(size, nodes: nodes, first: CGRect(x: 276, y: 200, width: 330, height: 34), in: room)
        XCTAssertEqual(top.zoom, TreeCamera.readable)
        XCTAssertEqual(top.onScreen(.zero).y, 28, accuracy: 0.001, "at its top, when what counts is in sight there")
        for y in [1_000.0, 2_160] {
            let first = CGRect(x: 652, y: y, width: 440, height: 30), camera = TreeCamera.opening(size, nodes: nodes, first: first, in: room)
            XCTAssertTrue(room.contains(camera.onScreen(first)), "\(y)")
            XCTAssertGreaterThanOrEqual(camera.onScreen(all).maxY, room.maxY - 28.001, "no empty room under the tree")
        }
        let small = CGSize(width: 1_144, height: 700)
        XCTAssertEqual(TreeCamera.opening(small, nodes: [], first: .zero, in: room), .whole(small, in: room), "a small one as a whole")
        let wide = CGSize(width: 1_900, height: 5_000), deep = CGRect(x: 1_460, y: 40, width: 440, height: 30)
        XCTAssertTrue(room.contains(TreeCamera.opening(wide, nodes: [CGRect(origin: .zero, size: wide)], first: deep, in: room).onScreen(deep)))
        // The root is far below: what stands at the top is in the middle, not at the far right of nothing.
        let above = CGRect(x: 800, y: 0, width: 1_000, height: 700), root = CGRect(x: 0, y: 2_500, width: 230, height: 38)
        XCTAssertEqual(TreeCamera.opening(wide, nodes: [root, above], first: .zero, in: room).onScreen(above).midX, room.midX, accuracy: 0.001)
    }

    func testAFlightEndsWhereItIsToAndItsMiddleGoesStraight() {
        let from = TreeCamera(zoom: 0.3, offset: CGPoint(x: 200, y: 50)), to = TreeCamera(zoom: 1.2, offset: CGPoint(x: -900, y: -700)), middle = CGPoint(x: 450, y: 300)
        XCTAssertEqual(TreeCamera.between(from, to, at: 1, middle: middle), to)
        let start = TreeCamera.between(from, to, at: 0, middle: middle)
        XCTAssertEqual(start.offset.x, from.offset.x, accuracy: 0.01)
        XCTAssertEqual(TreeCamera.between(from, to, at: 0.5, middle: middle).zoom, 0.6, accuracy: 0.0001, "half way by the ratio")
    }

    func testTheMapShowsWhereOneIs() {
        let room = CGRect(x: 0, y: 0, width: 900, height: 600), size = CGSize(width: 1_700, height: 1_400)
        let map = TreeMap(tree: size, room: room)
        let place = map.inTree(CGPoint(x: map.onMap(CGRect(x: 800, y: 700, width: 0, height: 0)).minX, y: map.onMap(CGRect(x: 800, y: 700, width: 0, height: 0)).minY))
        XCTAssertEqual(place.x, 800, accuracy: 0.001)
        XCTAssertEqual(place.y, 700, accuracy: 0.001)
        XCTAssertTrue(map.frame.contains(map.window(TreeCamera(zoom: 1, offset: .zero), room: room)))
        XCTAssertEqual(map.window(TreeCamera(zoom: 1, offset: CGPoint(x: 5_000, y: 0)), room: room).width, 0, accuracy: 6)
    }

    // MARK: - Motion

    private func settled(_ motion: inout TreeMotion, from time: TimeInterval) -> TimeInterval? {
        for frame in 0..<400 where !motion.advance(to: time + Double(frame) / 120) { return Double(frame) / 120 }
        return nil
    }

    func testFoldingMovesEveryNodeAndStops() throws {
        var motion = TreeMotion()
        motion.move(to: TreeLayout(tree, open: [QuestionTree.rootID]), before: tree.nodes.map { _ in nil }, at: 0)
        XCTAssertFalse(motion.advance(to: 0), "the first picture stands still")
        motion.move(to: TreeLayout(tree, open: MadeUpTree.all(tree)), at: 1)
        XCTAssertTrue(motion.advance(to: 1.05))
        XCTAssertFalse(motion.isSteady)
        let checkout = try index("Checkout"), shop = try index("acme-shop")
        XCTAssertEqual(motion.nodes[checkout].from.x, Float(TreeLayout(tree, open: [QuestionTree.rootID]).places[shop].frame.maxX - 40), "out of its parent")
        XCTAssertEqual([motion.nodes[checkout].alphaFrom, motion.nodes[checkout].alphaTo], [0, 1])
        let time = try XCTUnwrap(settled(&motion, from: 1))
        XCTAssertLessThan(time, 1)
        XCTAssertTrue(motion.isSteady)
        let end = TreeLayout(tree, open: MadeUpTree.all(tree))
        XCTAssertEqual(motion.nodes[checkout].from, SIMD2(Float(end.places[checkout].frame.minX), Float(end.places[checkout].frame.minY)))
    }

    func testAnotherFoldOnTheWayGoesOnFromWhereNodesAre() throws {
        var motion = TreeMotion()
        let folded = TreeLayout(tree, open: [QuestionTree.rootID]), open = TreeLayout(tree, open: MadeUpTree.all(tree))
        motion.move(to: folded, before: tree.nodes.map { _ in nil }, at: 0)
        motion.move(to: open, at: 1)
        let part = motion.frame(size: CGSize(width: 9, height: 9), backing: 2, glyphScale: 2, map: nil, window: .zero, at: 1.1).moves
        let node = try index("field-notes")
        let expected = motion.nodes[node].from.y + (motion.nodes[node].to.y - motion.nodes[node].from.y) * part
        motion.move(to: folded, at: 1.1)
        XCTAssertEqual(motion.nodes[node].from.y, expected, accuracy: 0.01)
    }

    func testReduceMotionFadesInPlace() throws {
        var motion = TreeMotion()
        motion.reducesMotion = true
        motion.move(to: TreeLayout(tree, open: [QuestionTree.rootID]), before: tree.nodes.map { _ in nil }, at: 0)
        motion.move(to: TreeLayout(tree, open: MadeUpTree.all(tree)), at: 1)
        XCTAssertTrue(motion.nodes.allSatisfy { $0.from == $0.to })
        motion.fly(to: TreeCamera(zoom: 0.5, offset: .zero), middle: .zero, at: 1)
        XCTAssertEqual(motion.camera.zoom, 0.5, "it is there at once")
        _ = settled(&motion, from: 1)
        for step in 1...5 {
            motion.fly(to: motion.camera.moved(by: CGSize(width: 0, height: 30)), middle: .zero, at: 3)
            XCTAssertEqual(motion.camera.offset.y, CGFloat(step * 30))
            XCTAssertTrue(motion.nodes.allSatisfy { $0.alphaFrom == $0.alphaTo }, "a step of the camera does not blank the tree")
        }
        motion.look(TreeCamera(zoom: 0.5, offset: .zero))
        motion.throwCanvas(CGSize(width: 900, height: 0), tree: CGSize(width: 2_000, height: 2_000), room: CGRect(x: 0, y: 0, width: 500, height: 500), at: 2)
        _ = settled(&motion, from: 2)
        XCTAssertEqual(motion.camera.offset.x, 0, "and nothing glides")
    }

    func testAThrownCanvasGlidesAndAHandStopsIt() {
        var motion = TreeMotion()
        let size = CGSize(width: 9_000, height: 9_000), room = CGRect(x: 0, y: 0, width: 500, height: 500)
        motion.throwCanvas(CGSize(width: -1_000, height: 0), tree: size, room: room, at: 0)
        _ = motion.advance(to: 0.1)
        XCTAssertLessThan(motion.camera.offset.x, -60)
        motion.look(motion.camera)
        XCTAssertFalse(motion.advance(to: 0.2))
        motion.throwCanvas(CGSize(width: -1_000, height: 0), tree: size, room: room, at: 1)
        XCTAssertNotNil(settled(&motion, from: 1), "it comes to a stop by itself")
    }

    // MARK: - The model

    private final class Canvas: TreeCanvas {
        var moves: [String] = []
        var camera: TreeCamera? = TreeCamera(zoom: 0.7, offset: CGPoint(x: 5, y: 6))
        func perform(_ move: TreeMove) { moves.append(String(describing: move).components(separatedBy: "(").first!) }
        func take() -> [String] { defer { moves = [] }; return moves }
    }

    private func model(_ file: URL? = nil) -> (TreeCanvasModel, Canvas) {
        let model = TreeCanvasModel(file: file), canvas = Canvas()
        model.canvas = canvas
        model.loadNow(tree)
        _ = canvas.take()
        return (model, canvas)
    }

    func testTheFirstClickOpensTheSecondFolds() throws {
        let (model, canvas) = model()
        let checkout = try index("Checkout")
        XCTAssertFalse(model.layout.places[checkout].isOpen)
        model.click(checkout)
        XCTAssertTrue(model.layout.places[checkout].isOpen)
        XCTAssertEqual(model.selected, tree.nodes[checkout].id)
        XCTAssertEqual(canvas.take(), ["nodes", "select", "show"])
        model.click(checkout)
        XCTAssertFalse(model.layout.places[checkout].isOpen)
        XCTAssertNotNil(model.selected)
    }

    func testAnUnchangedTreeCostsNothing() async throws {
        let (model, canvas) = model()
        let scene = try XCTUnwrap(model.scene)
        model.load(MadeUpTree.parts(), now: MadeUpTree.now)
        await withCheckedContinuation { done in TreeRenderer.workshop.async { DispatchQueue.main.async { done.resume() } } }
        XCTAssertEqual(canvas.take(), [])
        XCTAssertTrue(model.scene?.marks === scene.marks)
        var parts = MadeUpTree.parts()
        parts.progress[1].percent = 90
        model.load(parts, now: MadeUpTree.now)
        await withCheckedContinuation { done in TreeRenderer.workshop.async { DispatchQueue.main.async { done.resume() } } }
        XCTAssertEqual(canvas.take(), ["scene"])
        XCTAssertEqual(model.tree.nodes.first { $0.name == "Hill shading" }?.leaf?.item.percent, 90)
    }

    func testGoingToAQuestionOpensTheWay() throws {
        let (model, _) = model()
        let node = try index("Which wallet comes first?")
        model.go(to: tree.nodes[node].id)
        XCTAssertTrue(model.layout.places[node].isShown)
        XCTAssertEqual(model.selected, tree.nodes[node].id)
    }

    func testAQuestionAskedForBeforeTheTreeIsThere() throws {
        let model = TreeCanvasModel()
        let id = tree.nodes[try index("Which countries first?")].id
        model.go(to: id)
        XCTAssertNil(model.selected)
        model.loadNow(tree)
        XCTAssertEqual(model.selected, id)
    }

    func testADoneLeafIsShownWithItsFilter() throws {
        let (model, _) = model()
        let node = try index("GPX files")
        model.go(to: tree.nodes[node].id)
        XCTAssertEqual(model.filter, .done)
        XCTAssertTrue(model.layout.places[node].isShown)
    }

    func testAFilterOpensItsWayAndPutsItBack() throws {
        let (model, _) = model()
        let before = model.open
        model.set(.checks)
        let check = try index("The basket keeps its items after a restart"), notes = try index("Search")
        XCTAssertTrue(model.layout.places[check].isShown)
        XCTAssertTrue(model.layout.places[check].isLit)
        XCTAssertFalse(model.layout.places[notes].isLit)
        XCTAssertFalse(model.layout.places[notes].isOpen)
        model.set(.checks)
        XCTAssertNil(model.filter, "the same chip again")
        XCTAssertEqual(model.open, before)
    }

    func testAnAnswerIsShownAtOnceAndTheNextQuestionOpens() async throws {
        let (model, _) = model()
        model.load(MadeUpTree.parts(), now: MadeUpTree.now)
        let id = "tree/checkout-1"
        model.go(to: id)
        model.answered(id, closing: [id])
        for _ in 0..<200 where model.tree.node(id)?.leaf?.state != .answered { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(model.tree.node(id)?.leaf?.state, .answered, "before the store has said so")
        for _ in 0..<200 where model.selected == id { try await Task.sleep(for: .milliseconds(10)) }
        let next = try XCTUnwrap(model.selected)
        XCTAssertEqual(model.tree.node(next)?.leaf?.state, .ask)
        // Taken back, or refused: the store has the last word.
        model.load(MadeUpTree.parts(), now: MadeUpTree.now)
        for _ in 0..<200 where model.tree.node(id)?.leaf?.state == .answered { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(model.tree.node(id)?.leaf?.state, .ask)
    }

    func testAfterTheLastAnswerOfAFilterItIsOver() {
        let (model, _) = model()
        model.set(.important)
        var parts = MadeUpTree.parts()
        for index in parts.trees.indices { for question in parts.trees[index].questions.indices { parts.trees[index].questions[question].state = .answered } }
        for index in parts.questions.indices { parts.questions[index].state = .answered }
        model.loadNow(parts, now: MadeUpTree.now)
        XCTAssertNil(model.filter)
        XCTAssertFalse(model.goToNext(after: nil))
    }

    func testTheNextQuestionStaysInItsFilter() throws {
        let (model, _) = model()
        model.set(.important)
        model.go(to: "tree/checkout-1")
        XCTAssertTrue(model.goToNext(after: "tree/checkout-1"))
        XCTAssertEqual(model.tree.node(try XCTUnwrap(model.selected))?.leaf?.item.holds, true)
    }

    func testKeysAndEsc() throws {
        let (model, canvas) = model()
        XCTAssertTrue(model.press(.right))
        XCTAssertEqual(model.selected, QuestionTree.rootID)
        XCTAssertTrue(model.press(.right))
        let first = try XCTUnwrap(model.selected)
        XCTAssertTrue(model.press(.open), "↩ folds a branch")
        XCTAssertFalse(model.layout.places[model.tree.index(of: first)!].isOpen)
        XCTAssertTrue(model.press(.find))
        XCTAssertTrue(model.isSearching)
        XCTAssertTrue(model.escape())
        XCTAssertFalse(model.isSearching)
        XCTAssertTrue(model.escape())
        XCTAssertNil(model.selected)
        XCTAssertFalse(model.escape(), "nothing left to close but the page")
        _ = canvas.take()
        XCTAssertTrue(model.press(.zoomToFit))
        XCTAssertEqual(canvas.take(), ["whole"])
        XCTAssertFalse(model.press(.digit(1)), "the form's")
        let asked = model.searchRequest
        XCTAssertTrue(model.press(.find))
        XCTAssertTrue(model.press(.find), "⌘F in the search is the search's too")
        XCTAssertEqual(model.searchRequest, asked + 2)
    }

    func testSearchFliesToTheFirstHit() async throws {
        let (model, _) = model()
        model.beginSearch()
        model.words = "wallet"
        for _ in 0..<200 where model.found.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(model.selected, tree.nodes[try index("Which wallet comes first?")].id)
        XCTAssertGreaterThan(model.found.count, 1, "a text says it as well")
        model.nextHit()
        XCTAssertEqual(model.hit, 1)
        model.nextHit(backwards: true)
        model.nextHit(backwards: true)
        XCTAssertEqual(model.hit, model.found.count - 1)
        // The tree changes meanwhile, with a node less before the hit: it stays in front, and nothing flies.
        let inFront = try XCTUnwrap(model.found.last)
        var parts = MadeUpTree.parts()
        parts.trees[0].leaves.removeAll { $0.title == "Free shipping from which sum?" }
        model.choose(nil)
        model.loadNow(parts, now: MadeUpTree.now)
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(model.found[model.hit], inFront)
        XCTAssertNil(model.selected)
    }

    /// Only the branches of a tree have pages: the filter is not over with the next reading.
    func testTheArtifactsOfBranchesKeepTheirFilter() throws {
        var parts = MadeUpTree.parts()
        for tree in parts.trees.indices { for leaf in parts.trees[tree].leaves.indices { parts.trees[tree].leaves[leaf].links = [] } }
        let model = TreeCanvasModel()
        model.loadNow(parts, now: MadeUpTree.now)
        XCTAssertEqual(model.groups.last?.items.map(\.count), [3])
        model.set(.artifacts)
        XCTAssertGreaterThan(model.meant.count, 3, "the branches with pages, and the way to them")
        parts.progress[1].percent = 91
        model.loadNow(parts, now: MadeUpTree.now)
        XCTAssertEqual(model.filter, .artifacts)
        for tree in parts.trees.indices { parts.trees[tree].artifacts = [] }
        model.loadNow(parts, now: MadeUpTree.now)
        XCTAssertNil(model.filter)
    }

    func testWhatIsRemembered() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("tree-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("tree-view.json")
        let (first, canvas) = model(file)
        first.click(try index("Checkout"))
        first.setPanelWidth(600, room: 1_400)
        first.set(.checks)
        first.rememberNow()
        TreeRenderer.workshop.sync {}
        withExtendedLifetime(canvas) {}
        let again = TreeCanvasModel(file: file)
        again.loadNow(tree)
        XCTAssertEqual(again.panelWidth, 600)
        XCTAssertTrue(again.layout.places[try index("Checkout")].isOpen)
        XCTAssertFalse(again.layout.places[try index("Sync")].isOpen, "not what a filter opened")
        XCTAssertNil(again.memory.camera, "nor where one looked under it")
        first.set(nil)
        first.rememberNow()
        TreeRenderer.workshop.sync {}
        XCTAssertEqual(TreeMemory.read(file).camera, canvas.camera)
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int, 0o600)
    }

    func testThePanelLeavesRoomForTheTree() {
        let (model, _) = model()
        model.setPanelWidth(2_000, room: 1_000)
        XCTAssertEqual(model.panelWidth, 740)
        model.setPanelWidth(10, room: 1_000)
        XCTAssertEqual(model.panelWidth, 320)
    }
}
