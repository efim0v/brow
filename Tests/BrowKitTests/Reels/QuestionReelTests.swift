// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import SwiftUI
import XCTest
@testable import GroveCore
@testable import BrowKit

/// The parts of the loop with a question in it, drawn by the app's own views from `DemoWorld`:
/// Glim's wave beside the camera, the panel opening on Questions, and the tree before the question,
/// with it, after the answer and with its session at work again. The camera, the pointer and the
/// desktop are composited later, from `frames.json`.
///
/// Skipped unless `README_REELS_DIR` names the output folder (see `ReadmeReelTests`).
@MainActor
final class QuestionReelTests: XCTestCase {
    /// Pixels a point: the camera comes close to the tree.
    private static let scale: CGFloat = 2.6

    func testRenderTheQuestion() throws {
        let env = ProcessInfo.processInfo.environment
        guard let folder = env["README_REELS_DIR"], !folder.isEmpty else { throw XCTSkip("set README_REELS_DIR to render the README reels") }
        if let only = env["README_REELS_ONLY"], !only.isEmpty, !only.contains("question") { throw XCTSkip("not asked for") }
        let dir = URL(fileURLWithPath: folder, isDirectory: true).appendingPathComponent("question")
        try? FileManager.default.removeItem(at: dir)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let now = Calendar.current.date(bySettingHour: 9, minute: 41, second: 0, of: Date()) ?? Date()
        let world = try DemoWorld.make(now: now)
        let screen = DemoScreenshotTests.closeScreen
        let render = try NotchRender.open(store: world.store, clock: PanelClock(now: { now }), tab: .projects, screen: screen, host: world.base.host, pinned: true)
        let controller = render.controller
        world.addRooms(to: controller)
        world.base.host.syncBadges(live: world.state.liveSessions, state: world.state)
        controller.openPinned(on: .questions)
        render.pose(expanded: false)
        let section = try XCTUnwrap(world.section(controller))

        var frames: [String: Any] = [:]
        func write(_ name: String, progress: CGFloat = 1) throws {
            let size = controller.model.frames.expanded.size
            try ReelOutput.writePNG(try ReelOutput.image(render.view(outlineProgress: progress), scale: Self.scale), to: dir.appendingPathComponent(name + ".png"))
            frames[name] = ["w": Double(size.width), "h": Double(size.height)]
        }

        // Glim beside the camera: at rest, then its wave.
        let wave = PetTuning.Feelings.needsYou, waveAt = 0.3
        let collapsed = NotchGeometry.frames(for: screen, expandedHeight: 200, placement: .beside)
        let strip = PetLayout.window(collapsed.collapsed, in: collapsed)
        let layer = PetLayer()
        layer.zones = PetLayout.zones(frames: collapsed, aggregate: world.store.aggregate, showEars: true, fiveHour: nil)
        layer.timeline = PetReelScript([(0, .idle(.content)), (waveAt, .feeling(.needsYou)), (waveAt + wave, .idle(.content))], hunger: 22).timeline
        layer.seed = 7
        let crop = CGRect(x: strip.minX - 10, y: 0, width: strip.width + 20, height: 60)
        let count = Int(((waveAt + wave + 0.6) * 30).rounded())
        for index in 0..<count {
            layer.now = { Double(index) / 30 }
            let model = NotchPanelModel(frames: collapsed, pet: layer)
            model.ears = AnyView(EarsView(aggregate: world.store.aggregate, frames: collapsed, drawsBackground: false)
                .frame(width: collapsed.collapsed.width, height: collapsed.collapsed.height))
            let view = NotchRootView(model: model, outlineProgress: 0).snapshotRender()
                .frame(width: collapsed.expanded.width, height: collapsed.expanded.height).offset(x: -crop.minX)
                .frame(width: crop.width, height: crop.height, alignment: .topLeading).clipped()
            try ReelOutput.writePNG(try ReelOutput.image(view, scale: Self.scale * 1.6), to: dir.appendingPathComponent(String(format: "f%04d.png", index)))
        }

        // The panel opening on Questions, along the app's own spring.
        let opening = 16
        for index in 0..<opening {
            let progress = PetLayout.springProgress(Double(index + 1) / 30, response: PetTuning.Hop.openResponse, damping: PetTuning.Hop.openDamping)
            try write(String(format: "open-%02d", index), progress: progress)
        }
        try write("home")

        // The tree: whole, then the question, then answered, then its branch with the session at work.
        controller.open(.tree(at: nil))
        world.lookAtAll(section.canvas, room: DemoScreenshotTests.closeCanvas)
        try write("tree-whole")
        // The question beside the tree, which makes room for it on its way.
        let whole = try XCTUnwrap(section.canvas.camera), sliding = 14
        world.lookAtAll(section.canvas, room: DemoScreenshotTests.closeCanvas, panel: 400)
        let aside = try XCTUnwrap(section.canvas.camera)
        for index in 0..<sliding {
            let part = CGFloat(index + 1) / CGFloat(sliding), eased = part * part * (3 - 2 * part)
            world.look(section.canvas, zoom: whole.zoom + (aside.zoom - whole.zoom) * eased, at: CGPoint(x: whole.offset.x + (aside.offset.x - whole.offset.x) * eased, y: whole.offset.y + (aside.offset.y - whole.offset.y) * eased))
            try write(String(format: "slide-%02d", index))
        }
        section.canvas.go(to: DemoWorld.first)
        try write("tree-question")
        var parts = world.parts.answering([DemoWorld.first])
        parts.answers[DemoWorld.first] = .init(reply: nil, words: [.init(question: nil, answer: "Raise it to 200 MB, for video only", advised: true)])
        section.canvas.loadNow(parts, now: now)
        try write("tree-answered")
        section.canvas.go(to: DemoWorld.media)
        try write("tree-branch")
        for index in parts.sessions.indices where parts.sessions[index].id == DemoWorld.media {
            parts.sessions[index].state = .working
            parts.sessions[index].doing = "Raising the limit to 200 MB, for video only."
        }
        var piece = HarnessStore.Progress(key: "limit", title: "Raise the limit for video", topic: "Media upload", percent: 10, done: false)
        piece.session = DemoWorld.media
        piece.saidAt = now
        parts.progress.append(piece)
        section.canvas.loadNow(parts, now: now)
        try write("tree-working")

        try ReelOutput.writeJSON([
            "reel": "question", "scale": Double(Self.scale), "stripScale": Double(Self.scale * 1.6), "stripFrames": count, "openFrames": opening, "slideFrames": sliding,
            "waveAt": waveAt, "wave": wave, "notch": ["w": 140, "h": 24], "strip": ReelOutput.rect(crop.offsetBy(dx: -strip.midX, dy: 0)),
            "collapsed": ReelOutput.rect(strip.offsetBy(dx: -strip.midX, dy: 0)), "sizes": frames,
            "coordinates": "points; every picture hangs from the display's top edge, centred on the notch",
        ], to: dir.appendingPathComponent("frames.json"))
        withExtendedLifetime(world) {}
    }
}
