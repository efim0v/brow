// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import AppKit
import SwiftUI
import XCTest
@testable import BrowKit
@testable import GroveCore

/// The page of the tree in a window, as it lives: its view comes and goes while the tree changes.
@MainActor
final class TreePageTests: XCTestCase {
    private static let size = CGSize(width: 1_200, height: 640)
    private var window: NSWindow!

    override func setUp() async throws {
        window = NSWindow(contentRect: CGRect(origin: .zero, size: Self.size), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.orderBack(nil)
    }

    override func tearDown() async throws {
        window.contentView = nil
        window.close()
        window = nil
    }

    private struct Page: View {
        @ObservedObject var model: TreeCanvasModel
        var body: some View {
            TreePage(model: model, close: {}) { AnswerForm(model: AnswerFormModel(question: $0)) } strip: { EmptyView() }
                .environment(\.groveIsShowing, true)
        }
    }

    private func show(_ model: TreeCanvasModel) { window.contentView = NSHostingView(rootView: Page(model: model).frame(width: Self.size.width, height: Self.size.height)) }

    private func wait(_ milliseconds: Int = 40) async throws { try await Task.sleep(for: .milliseconds(milliseconds)) }

    private func canvas(_ model: TreeCanvasModel) async throws -> TreeCanvasView {
        for _ in 0..<200 where (model.canvas as? TreeCanvasView)?.camera == nil { try await wait(20) }
        return try XCTUnwrap(model.canvas as? TreeCanvasView)
    }

    private func atRest(_ canvas: TreeCanvasView) async throws {
        for _ in 0..<400 where canvas.isRunning { try await wait(20) }
        XCTAssertFalse(canvas.isRunning)
    }

    // MARK: - A tree that gets shorter

    /// The panel that fades out is still drawn, and the node it is about may not be there any more.
    func testATreeThatShrinksUnderTheSidePanel() async throws {
        let full = MadeUpTree.parts()
        var less = full
        // The last ones: an index that was good is beyond the end afterwards.
        less.trees.removeLast()
        less.progress = []
        less.questions = []
        enum Before: CaseIterable { case open, closed, moved }
        for before in Before.allCases {
            let model = TreeCanvasModel()
            model.loadNow(full, now: MadeUpTree.now)
            show(model)
            _ = try await canvas(model)
            for name in ["Photos on the route", "trail-guide", "Where do photos on a route go?"] {
                model.loadNow(full, now: MadeUpTree.now)
                model.go(to: try XCTUnwrap(model.tree.nodes.first { $0.name == name }).id)
                try await wait(60)
                switch before {
                case .open: break
                case .closed: model.choose(nil)
                case .moved: model.choose(1)
                }
                if before != .open { try await wait(20) }
                model.loadNow(less, now: MadeUpTree.now)
                for _ in 0..<8 { try await wait(30) }
                XCTAssertNil(model.tree.nodes.first { $0.name == name })
                if before != .moved { XCTAssertNil(model.selected) }
            }
        }
    }

    // MARK: - The first picture

    private func draws(_ model: TreeCanvasModel) async throws {
        let canvas = try await canvas(model)
        var frames = 0
        canvas.onFrame = { _, _ in frames += 1 }
        model.canvas?.perform(.zoom(by: 1.1))
        for _ in 0..<200 where frames == 0 { try await wait(20) }
        XCTAssertGreaterThan(frames, 0)
        try await atRest(canvas)
    }

    func testThePageIsThereBeforeTheTree() async throws {
        let model = TreeCanvasModel()
        show(model)
        try await wait(120)
        XCTAssertNil(model.canvas?.camera, "nothing to look at yet, and nothing to remember")
        model.load(MadeUpTree.parts(), now: MadeUpTree.now)
        try await draws(model)
    }

    /// From the click to the first picture, the whole page with it. The bound is on the main thread's own
    /// time, loose for an unoptimized build; `TREE_TIMES` prints what it was.
    func testTheWholePageOpensAtOnce() async throws {
        let model = TreeCanvasModel()
        model.loadNow(MadeUpTree.large(400), now: MadeUpTree.now)
        var own: [Double] = [], all: [Double] = []
        for _ in 0..<7 {
            window.contentView = nil
            try await wait(80)
            let start = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID), began = CACurrentMediaTime()
            show(model)
            window.contentView?.layoutSubtreeIfNeeded()
            own.append(Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - start) / 1_000_000)
            let canvas = try XCTUnwrap(model.canvas as? TreeCanvasView)
            var drawn: TimeInterval?
            canvas.onFrame = { _, _ in if drawn == nil { drawn = CACurrentMediaTime() } }
            for _ in 0..<2_000 where drawn == nil { try await wait(1) }
            all.append((try XCTUnwrap(drawn) - began) * 1000)
        }
        if ProcessInfo.processInfo.environment["TREE_TIMES"] != nil { print("page: own", own.map { Int($0) }, "until drawn", all.map { Int($0) }) }
        XCTAssertLessThan(own.sorted()[3], 400)
    }

    func testAnEmptyTreeThatBeginsToGrow() async throws {
        let model = TreeCanvasModel()
        model.loadNow(QuestionTree(), now: MadeUpTree.now)
        show(model)
        try await wait(120)
        model.load(MadeUpTree.parts(), now: MadeUpTree.now)
        try await draws(model)
    }

    func testACanvasThatGetsItsSizeInTheWindow() async throws {
        let model = TreeCanvasModel()
        model.loadNow(MadeUpTree.parts(), now: MadeUpTree.now)
        let canvas = TreeCanvasView(model: model)
        window.contentView = NSView(frame: CGRect(origin: .zero, size: Self.size))
        window.contentView?.addSubview(canvas)
        try await wait()
        canvas.setFrameSize(CGSize(width: 900, height: 500))
        try await draws(model)
    }

    // MARK: - Where one looks

    /// The view is made again on every way back to the page: it stands where it was left, a filter or none.
    func testTheWayBackLeadsToTheSamePlace() async throws {
        for filter in [nil, TreeCanvasModel.Filter.forYou] {
            let model = TreeCanvasModel()
            model.loadNow(MadeUpTree.parts(), now: MadeUpTree.now)
            if let filter { model.set(filter) }
            show(model)
            let first = try await canvas(model)
            first.zoom(by: 1.7, about: CGPoint(x: 300, y: 200))
            let left = try XCTUnwrap(first.camera)
            window.contentView = nil
            try await wait()
            show(model)
            let second = try await canvas(model)
            XCTAssertFalse(first === second)
            XCTAssertEqual(second.camera, left, "\(String(describing: filter))")
            XCTAssertEqual(model.filter, filter)
        }
    }

    func testASmallerTreeIsStillInSight() async throws {
        let model = TreeCanvasModel()
        model.loadNow(MadeUpTree.large(400), now: MadeUpTree.now)
        model.unfoldAll()
        show(model)
        let canvas = try await canvas(model)
        canvas.perform(.show(try XCTUnwrap(model.layout.shown.last)))
        try await atRest(canvas)
        model.loadNow(MadeUpTree.parts(), now: MadeUpTree.now)
        try await atRest(canvas)
        let seen = try XCTUnwrap(canvas.camera).onScreen(CGRect(origin: .zero, size: model.layout.size))
        XCTAssertTrue(seen.intersects(canvas.bounds), "\(seen)")
    }

    // MARK: - The pointer, and the overview

    private func event(_ type: NSEvent.EventType, at point: CGPoint, on canvas: TreeCanvasView) throws -> NSEvent {
        try XCTUnwrap(NSEvent.mouseEvent(with: type, location: canvas.convert(point, to: nil), modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                         context: nil, eventNumber: 0, clickCount: 0, pressure: 0))
    }

    private func lit(_ canvas: TreeCanvasView) -> Int {
        Int(canvas.motion.frame(size: Self.size, backing: 2, glyphScale: 2, map: nil, window: .zero, at: CACurrentMediaTime()).hovered)
    }

    func testTheNodeUnderAPointerThatRestsIsTheLitOne() async throws {
        let model = TreeCanvasModel()
        model.loadNow(MadeUpTree.parts(), now: MadeUpTree.now)
        show(model)
        let canvas = try await canvas(model)
        canvas.perform(.zoom(by: 1 / canvas.motion.camera.zoom))
        try await atRest(canvas)
        let node = try XCTUnwrap(model.tree.nodes.firstIndex { $0.name == "acme-shop" })
        let frame = canvas.motion.camera.onScreen(model.layout.places[node].frame), pointer = CGPoint(x: frame.midX, y: frame.midY)
        canvas.mouseMoved(with: try event(.mouseMoved, at: pointer, on: canvas))
        XCTAssertEqual(lit(canvas), node)
        // As two fingers do it: the pointer rests, the canvas goes.
        let wheel = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: -90, wheel2: 0, wheel3: 0).flatMap(NSEvent.init(cgEvent:)))
        canvas.scrollWheel(with: wheel)
        try await atRest(canvas)
        let under = model.layout.node(at: canvas.motion.camera.inTree(pointer)) ?? -1
        XCTAssertNotEqual(under, node)
        XCTAssertEqual(lit(canvas), under)
        // Under the side panel the pointer means the panel.
        model.choose(node)
        try await atRest(canvas)
        canvas.mouseMoved(with: try event(.mouseMoved, at: CGPoint(x: canvas.bounds.maxX - 40, y: pointer.y), on: canvas))
        XCTAssertEqual(lit(canvas), -1)
    }

    func testTheOverviewMakesRoomForWhatItCovers() async throws {
        let model = TreeCanvasModel()
        model.loadNow(MadeUpTree.large(400), now: MadeUpTree.now)
        show(model)
        let canvas = try await canvas(model)
        XCTAssertTrue(canvas.motion.showsMap, "it is shown first")
        canvas.perform(.zoom(by: 1 / canvas.motion.camera.zoom))
        try await atRest(canvas)
        // A node of the first column, and from there to the map in the corner.
        let node = canvas.motion.camera.onScreen(model.layout.places[0].frame), corner = CGPoint(x: 90, y: canvas.bounds.maxY - 60)
        canvas.scrollWheel(with: try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: Int32(corner.y - node.midY), wheel2: Int32(corner.x - node.midX), wheel3: 0)
            .flatMap(NSEvent.init(cgEvent:))))
        for _ in 0..<200 where canvas.motion.showsMap { try await wait(20) }
        XCTAssertFalse(canvas.motion.showsMap, "nodes lie under it")
        try await atRest(canvas)
        canvas.mouseMoved(with: try event(.mouseMoved, at: CGPoint(x: 60, y: canvas.bounds.maxY - 40), on: canvas))
        XCTAssertTrue(canvas.motion.showsMap, "the pointer looks for it")
        try await wait(1_200)
        XCTAssertTrue(canvas.motion.showsMap)
        canvas.mouseExited(with: try event(.mouseMoved, at: .zero, on: canvas))
        canvas.perform(.whole)
        XCTAssertTrue(canvas.motion.showsMap, "something moves")
    }

    // MARK: - VoiceOver

    func testVoiceOverHearsOfTheChoiceAndOfAFold() async throws {
        let model = TreeCanvasModel()
        model.loadNow(MadeUpTree.parts(), now: MadeUpTree.now)
        show(model)
        let canvas = try await canvas(model)
        var told: [String] = []
        canvas.tell = { element, notification in told.append("\((element as? TreeNodeElement)?.accessibilityLabel()?.prefix(9) ?? "canvas") \(notification.rawValue)") }
        model.choose(try XCTUnwrap(model.tree.nodes.firstIndex { $0.name == "acme-shop" }))
        XCTAssertEqual(told, ["acme-shop AXFocusedUIElementChanged"])
        XCTAssertEqual((canvas.accessibilityFocusedUIElement as? TreeNodeElement)?.id, model.selected)
        model.setPanelWidth(520, room: 1_200)
        XCTAssertEqual(told.count, 1, "a wider panel is no news")
        model.foldSelected()
        XCTAssertEqual(told.last, "canvas AXLayoutChanged")
        // An element VoiceOver still holds means its node, wherever that is by now, or nothing.
        let elements = try XCTUnwrap(canvas.accessibilityChildren() as? [TreeNodeElement])
        XCTAssertEqual(elements.count, model.layout.shown.count)
        model.loadNow(QuestionTree(), now: MadeUpTree.now)
        for element in elements { _ = element.accessibilityPerformPress() }
        XCTAssertEqual((canvas.accessibilityChildren() as? [TreeNodeElement])?.count, 1)
    }

    // MARK: - What a source that cannot be read leaves

    func testWhatCouldNotBeReadIsSaid() {
        var parts = MadeUpTree.parts()
        parts.trees[0].problems = ["checkout.json is not JSON."]
        let model = TreeCanvasModel()
        model.loadNow(parts, now: MadeUpTree.now)
        model.showsProblems = true
        XCTAssertTrue(model.escape(), "Esc closes the card first")
        XCTAssertFalse(model.showsProblems)
        model.showsProblems = true
        model.loadNow(MadeUpTree.parts(), now: MadeUpTree.now)
        XCTAssertFalse(model.showsProblems, "all is well again")
    }
}
