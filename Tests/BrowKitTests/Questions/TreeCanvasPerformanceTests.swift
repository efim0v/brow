// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Metal
import QuartzCore
import XCTest
@testable import BrowKit
@testable import GroveCore

/// What the canvas costs with 2,000 leaves, everything unfolded. The bounds are loose, for an
/// unoptimized build on a busy Mac: the median counts, and a fault here is a factor, not a
/// percentage. The numbers a user sees are a tenth of them.
@MainActor
final class TreeCanvasPerformanceTests: XCTestCase {
    /// The main thread's own time: what other programs do meanwhile is not in it.
    private func milliseconds(_ work: () throws -> Void) rethrows -> Double {
        let start = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        try work()
        return Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - start) / 1_000_000
    }

    private func median(_ values: [Double]) -> Double { values.sorted()[values.count / 2] }

    func testAFrameOfALargeTree() throws {
        let renderer = try XCTUnwrap(TreeRenderer.shared, "a Mac without Metal")
        let tree = MadeUpTree.large(2_000)
        let open = TreeLayout(tree, open: MadeUpTree.all(tree)), folded = TreeLayout(tree, open: [QuestionTree.rootID])
        let scene = try XCTUnwrap(TreeRenderer.workshop.sync { renderer.scene(of: tree, after: nil, scale: 2, now: MadeUpTree.now) })
        let size = CGSize(width: 1_364, height: 700)
        let description = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: 2_728, height: 1_400, mipmapped: false)
        description.usage = .renderTarget
        description.storageMode = .private
        let target = try XCTUnwrap(renderer.device.makeTexture(descriptor: description))

        func frames(_ name: String, _ step: (inout TreeMotion, Int) -> Void) throws {
            var motion = TreeMotion()
            motion.move(to: open, before: tree.nodes.map { _ in nil }, at: 0)
            var main: [Double] = [], graphics: [Double] = []
            var places = renderer.places(motion.nodes), stood = true
            for index in 0..<60 {
                let time = 1 + Double(index) / 120
                var commands: MTLCommandBuffer?
                main.append(milliseconds {
                    step(&motion, index)
                    if !motion.isSteady, stood { places = renderer.places(motion.nodes); stood = false }
                    _ = motion.advance(to: time)
                    let map = TreeMap(tree: open.size, room: CGRect(origin: .zero, size: size))
                    let frame = motion.frame(size: size, backing: 2, glyphScale: scene.page.scale, map: map,
                                             window: map.window(motion.camera, room: CGRect(origin: .zero, size: size)), at: time)
                    commands = renderer.commands()
                    renderer.draw(scene, places: places, frame: frame, into: target, commands: commands!)
                    commands?.commit()
                })
                commands?.waitUntilCompleted()
                graphics.append((commands!.gpuEndTime - commands!.gpuStartTime) * 1000)
            }
            XCTAssertLessThan(median(main), 8, "\(name): the main thread's part of a frame")
            XCTAssertLessThan(median(graphics), 8, "\(name): the graphics processor's")
        }
        try frames("pan") { motion, index in motion.look(TreeCamera(zoom: 1, offset: CGPoint(x: -200, y: -Double(index) * 40))) }
        try frames("pinch") { motion, index in motion.look(TreeCamera(zoom: 0.08 + Double(index) * 0.025, offset: CGPoint(x: 0, y: -300))) }
        try frames("fold") { motion, index in if index == 0 { motion.move(to: folded, at: 1) } }
    }

    /// From the click to the numbers of the first frame of a fold.
    func testAFoldIsLaidOutWithinAFrame() {
        let tree = MadeUpTree.large(2_000)
        var motion = TreeMotion()
        motion.move(to: TreeLayout(tree, open: MadeUpTree.all(tree)), before: tree.nodes.map { _ in nil }, at: 0)
        let all = MadeUpTree.all(tree)
        let times = (1...9).map { round in
            milliseconds { motion.move(to: TreeLayout(tree, open: round % 2 == 0 ? all : [QuestionTree.rootID]), at: Double(round)) }
        }
        XCTAssertLessThan(median(times), 60)
    }

    /// The page opens on a tree it knows: its picture is there within 100 ms.
    func testTheFirstPicture() throws {
        let tree = MadeUpTree.large(2_000)
        let model = TreeCanvasModel()
        model.loadNow(tree, now: MadeUpTree.now)
        model.unfoldAll()
        let times = try (0..<5).map { _ in try milliseconds { _ = try XCTUnwrap(TreeCanvasView.picture(of: model, size: CGSize(width: 1_364, height: 700), sharp: false)) } }
        XCTAssertLessThan(median(times), 400)
    }

    /// Nothing moves: nothing runs.
    func testAtRestTheClockStands() async throws {
        TreeCanvasView.presents = false
        defer { TreeCanvasView.presents = true }
        let tree = MadeUpTree.tree()
        let model = TreeCanvasModel()
        model.loadNow(tree, now: MadeUpTree.now)
        let view = TreeCanvasView(model: model)
        view.setFrameSize(CGSize(width: 900, height: 500))
        XCTAssertFalse(view.isRunning, "without a window there is no clock at all")
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 900, height: 500), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.contentView = view
        window.orderBack(nil)
        defer { window.contentView = nil; window.close() }
        model.click(1)
        XCTAssertTrue(view.isRunning)
        try await waitUntil("the canvas to come to rest") { !view.isRunning }
        model.click(1)
        view.isShowing = false
        XCTAssertFalse(view.isRunning, "nor while the panel is closed around it")
    }
}
