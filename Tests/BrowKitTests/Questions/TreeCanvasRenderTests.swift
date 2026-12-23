// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import SwiftUI
import XCTest
@testable import BrowKit
@testable import GroveCore

/// The tree's page as pictures, on invented work. Written into `TREE_RENDERS` when that is set;
/// without it the test only sees that each state can be drawn.
@MainActor
final class TreeCanvasRenderTests: XCTestCase {
    private static let folder = ProcessInfo.processInfo.environment["TREE_RENDERS"].map { URL(fileURLWithPath: $0) }
    private let size = CGSize(width: 1_364, height: 676)

    private func page(_ model: TreeCanvasModel, problem: String? = nil, size: CGSize? = nil) -> some View {
        TreePage(model: model, problem: problem, close: {}) { question in AnswerForm(model: AnswerFormModel(question: question), later: [.init(title: "In 3 hours") {}]) } strip: { EmptyView() }
            .frame(width: (size ?? self.size).width, height: (size ?? self.size).height)
            .padding(14)
            .background(Color.black)
            .environment(\.colorScheme, .dark)
            .environment(\.isSnapshotRender, true)
    }

    private func write(_ name: String, _ model: TreeCanvasModel, problem: String? = nil, size: CGSize? = nil) throws {
        let view = page(model, problem: problem, size: size)
        guard let folder = Self.folder else { _ = try RenderKit.still(view); return }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try RenderKit.write(view, to: folder.appendingPathComponent(name + ".png"))
    }

    private func model(_ tree: QuestionTree = MadeUpTree.tree()) -> TreeCanvasModel {
        let model = TreeCanvasModel()
        model.loadNow(tree, now: MadeUpTree.now)
        return model
    }

    private func node(_ name: String, _ model: TreeCanvasModel) throws -> String { try XCTUnwrap(model.tree.nodes.first { $0.name == name }).id }

    func testPages() throws {
        let first = model()
        try write("first", first)
        first.unfoldAll()
        try write("unfolded", first)
        first.go(to: try node("Keep the old address format?", first))
        try write("question", first)
        first.go(to: try node("The basket keeps its items after a restart", first))
        try write("check", first)
        first.go(to: try node("Three small things about previews", first))
        try write("several", first)
        first.go(to: try node("Refund screen", first))
        try write("work", first)
        first.go(to: try node("Checkout", first))
        try write("branch", first)
        first.go(to: try node("acme-shop", first))
        try write("project", first)
        first.go(to: try node("The upload protocol, two pages", first))
        try write("links", first)
        first.go(to: try node("Free shipping from which sum?", first))
        try write("answered", first)
        first.choose(nil)
        first.set(.checks)
        try write("filter-checks", first)
        first.set(.done)
        try write("filter-done", first)
        first.set(nil)
        first.beginSearch()
        try write("search", first)
        try write("problem", first, problem: "The store is busy. This is what it said a minute ago.")
    }

    func testEdges() throws {
        try write("empty", model(QuestionTree()))
        try write("unreadable", TreeCanvasModel(), problem: "harness.sqlite is locked by another process.")
        let large = model(MadeUpTree.large(400))
        try write("large-first", large)
        large.unfoldAll()
        try write("large", large)
        large.go(to: try XCTUnwrap(large.tree.root.children.first.map { large.tree.nodes[$0].id }))
        try write("large-branch", large)
        large.set(.important)
        try write("large-important", large)
        var broken = MadeUpTree.parts()
        broken.trees[0].problems = ["checkout.json is not JSON.", "media.json has a leaf without an id, a path, a title, a kind or a state."]
        broken.trees[0].stale = ["checkout"]
        let partly = model(QuestionTree(broken, now: MadeUpTree.now))
        partly.showsProblems = true
        try write("not-all-read", partly)
        let small = model()
        small.go(to: try node("Keep the 25 MB limit, or raise it for video?", small))
        try write("small-screen", small, size: CGSize(width: 1_204, height: 520))
    }

    /// A fold, picture by picture.
    func testAFoldAsASequence() throws {
        let renderer = try XCTUnwrap(TreeRenderer.shared)
        let model = model()
        let size = CGSize(width: 1_000, height: 560), room = CGRect(origin: .zero, size: size)
        let scene = try XCTUnwrap(model.scene)
        var motion = TreeMotion(camera: .whole(TreeLayout(model.tree, open: MadeUpTree.all(model.tree)).size, in: room))
        motion.move(to: model.layout, before: model.tree.nodes.map { _ in nil }, at: 0)
        motion.move(to: TreeLayout(model.tree, open: MadeUpTree.all(model.tree)), at: 1)
        let pictures = try [0, 0.04, 0.08, 0.12, 0.18, 0.26, 0.36, 0.6, 1].map { time in
            _ = motion.advance(to: 1 + time)
            return try XCTUnwrap(renderer.image(scene, places: renderer.places(motion.nodes),
                                                frame: motion.frame(size: size, backing: 1, glyphScale: scene.page.scale, map: nil, window: .zero, at: 1 + time)))
        }
        guard let folder = Self.folder else { return }
        try RenderKit.write(VStack(spacing: 6) {
            ForEach(0..<3, id: \.self) { row in
                HStack(spacing: 6) { ForEach(0..<3, id: \.self) { Image(decorative: pictures[row * 3 + $0], scale: 1).resizable().frame(width: 500, height: 280) } }
            }
        }.background(Color.gray), to: folder.appendingPathComponent("fold-frames.png"))
    }
}
