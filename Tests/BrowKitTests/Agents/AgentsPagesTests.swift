// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import SwiftUI
import XCTest
@testable import BrowKit
@testable import GroveAppKit

/// The pages of the Agents section in the open panel: the way through them by keys, and pictures.
@MainActor
final class AgentsPagesTests: XCTestCase {
    private typealias M = MadeUpAgents

    /// Everything the panel lets go of when nobody holds it.
    private struct Opened {
        let section: AgentsSection
        let panel: NotchPanelController
        let notch: NotchRender
        let world: SessionsWorld
        let host: AgentsHost
    }

    private func open(_ model: AgentsModel) throws -> Opened {
        let now = MadeUpLimits.morning()
        let world = try PanelPages.world(.agents, now: now)
        let notch = try NotchRender.open(store: world.store, clock: PanelClock(now: { now }), tab: .limits,
                                         screen: MadeUpLimits.screen14, host: world.host, pinned: true)
        QuestionsHost(model: MadeUpQuestions.model()).notch = notch.controller
        let host = AgentsHost(model: model)
        host.notch = notch.controller
        notch.controller.openPinned(on: .agents)
        notch.pose(expanded: false)
        let section = try XCTUnwrap(notch.controller.sections.section(.agents) as? AgentsSection)
        return Opened(section: section, panel: notch.controller, notch: notch, world: world, host: host)
    }

    // MARK: - Keys

    func testKeysGoThroughTheHomeAndOpen() throws {
        let opened = try open(M.model())
        let (section, panel, world) = (opened.section, opened.panel, opened.world)
        XCTAssertFalse(section.handleKey(.open), "↩ alone delivers nothing")
        XCTAssertTrue(section.handleKey(.down))
        XCTAssertEqual(section.focus, .deliver("m-6"))
        XCTAssertTrue(section.handleKey(.right))
        XCTAssertEqual(section.focus, .drop("m-6"))
        XCTAssertFalse(section.handleKey(.right), "a strip is not beside a button")
        XCTAssertTrue(section.handleKey(.down))
        XCTAssertEqual(section.focus, .thing("test-box"))
        XCTAssertTrue(section.handleKey(.open))
        XCTAssertEqual(section.page, .shared("test-box"))

        XCTAssertTrue(section.handleKey(.down))
        XCTAssertEqual(section.focus, .holder(M.checkout))
        XCTAssertTrue(section.handleKey(.open))
        XCTAssertEqual(world.state.route, .session("s-checkout"))
        XCTAssertEqual(panel.model.tab, .projects)
        world.state.goBack()
        XCTAssertEqual(panel.model.tab, .agents)
        XCTAssertEqual(section.page, .shared("test-box"))

        section.press(.give)
        XCTAssertTrue(section.spots.contains(.receiver(M.notes)))
        XCTAssertTrue(section.escape())
        XCTAssertFalse(section.isGiving)
        XCTAssertTrue(section.escape())
        XCTAssertEqual(section.page, .home)
        section.press(.talk(M.evening.talks[0].id))
        XCTAssertTrue(section.escape())
        XCTAssertNil(section.talk)
    }

    func testDeleteDropsAHeldMessage() throws {
        let opened = try open(M.model())
        defer { withExtendedLifetime(opened) {} }
        let section = opened.section
        XCTAssertTrue(section.handleKey(.down))
        XCTAssertTrue(section.handleKey(.delete))
        XCTAssertTrue(section.model.reading.held.isEmpty)
        XCTAssertEqual(section.model.note, "Dropped. checkout-redesign never sees it.")
    }

    func testGivingFromThePage() throws {
        let opened = try open(M.model())
        defer { withExtendedLifetime(opened) {} }
        let section = opened.section
        section.open(.shared("test-box"))
        XCTAssertEqual(section.page, .shared("test-box"))
        section.press(.give)
        section.press(.receiver(M.sync))
        XCTAssertFalse(section.isGiving)
        XCTAssertEqual(section.model.reading.things[0].hold?.who, .session(M.sync))
        section.press(.keep)
        XCTAssertEqual(section.model.reading.things[0].hold?.who, .you)
        XCTAssertFalse(section.spots.contains(.keep))
        try wait(AgentsSection.pause)
        section.press(.free)
        XCTAssertEqual(section.model.reading.things[0].hold?.who, .session(M.sync), "its turn had not begun, so it is first in line again")
    }

    /// Only what nobody has: then the page has nothing to show any more.
    func testForgettingFromThePage() throws {
        let opened = try open(M.model())
        defer { withExtendedLifetime(opened) {} }
        let section = opened.section
        section.open(.shared("test-box"))
        XCTAssertFalse(section.spots.contains(.forget))
        section.press(.forget)
        XCTAssertNotNil(section.model.reading.thing("test-box"))
        let free = "mac-builds"
        section.open(.shared(free))
        section.press(.free)
        XCTAssertTrue(section.spots.contains(.forget))
        section.press(.forget)
        XCTAssertNil(section.model.reading.thing(free))
        XCTAssertFalse(section.page == .shared(free))
        XCTAssertEqual(section.model.note, "\(free) is forgotten.")
    }

    private func wait(_ seconds: TimeInterval) throws { RunLoop.current.run(until: Date().addingTimeInterval(seconds + 0.05)) }

    /// The second click of a double click lands on a button that would do something else by now.
    func testADoubleClickFreesOnce() throws {
        let opened = try open(M.model())
        defer { withExtendedLifetime(opened) {} }
        let section = opened.section
        section.open(.shared("test-box"))
        section.press(.free)
        section.press(.free)
        XCTAssertEqual(section.model.reading.things[0].hold?.who, .session(M.media))
        try wait(AgentsSection.pause)
        section.press(.free)
        XCTAssertEqual(section.model.reading.things[0].hold?.who, .session(M.sync))
        XCTAssertEqual(section.model.reading.things[0].line.map(\.who), [.session(M.media)])
    }

    /// Back from a thing finds the list where it was, with what was unfolded there.
    func testBackFindsTheListWhereItWas() async throws {
        let opened = try open(M.model(Self.many))
        defer { withExtendedLifetime(opened) {} }
        let (section, panel) = (opened.section, opened.panel)
        func list() throws -> NSScrollView {
            func find(_ view: NSView) -> [NSScrollView] { (view as? NSScrollView).map { [$0] } ?? view.subviews.flatMap(find) }
            return try XCTUnwrap(find(panel.host).max { $0.frame.height < $1.frame.height })
        }
        func pause() async {
            panel.host.layoutSubtreeIfNeeded()
            try? await Task.sleep(for: .milliseconds(700))
            panel.host.layoutSubtreeIfNeeded()
        }
        section.press(.more(.things))
        await pause()
        let home = try list()
        home.contentView.scroll(to: NSPoint(x: 0, y: 300))
        home.reflectScrolledClipView(home.contentView)
        await pause()
        section.open(.shared("test-box"))
        await pause()
        XCTAssertTrue(section.escape())
        await pause()
        XCTAssertEqual(section.unfolded, [.things])
        XCTAssertEqual(try list().contentView.bounds.minY, 300, accuracy: 1)
    }

    /// Before it is on, the section has its switch and no number.
    func testOffHasNoNumberAndOneButton() throws {
        let model = M.model()
        model.isOn = false
        var turned = 0
        model.onTurnOn = { turned += 1 }
        let opened = try open(model)
        let (section, panel) = (opened.section, opened.panel)
        XCTAssertEqual(panel.badges.agents, NotchMark())
        XCTAssertEqual(section.spots, [.main])
        section.press(.main)
        XCTAssertTrue(model.isOn)
        XCTAssertEqual(turned, 1)
    }

    // MARK: - Pictures

    /// Every state of the pages, for review:
    ///
    ///     AGENTS_PAGES_DIR=/path/to/renders …
    func testRenderThePages() throws {
        let environment = ProcessInfo.processInfo.environment
        guard let path = environment["AGENTS_PAGES_DIR"], !path.isEmpty else { throw XCTSkip("set AGENTS_PAGES_DIR to render the Agents pages") }
        let out = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

        func shoot(_ name: String, _ model: AgentsModel, _ pose: (AgentsSection) -> Void = { _ in }) throws {
            let opened = try open(model)
            let (section, panel, notch) = (opened.section, opened.panel, opened.notch)
            pose(section)
            notch.pose(expanded: false)
            let size = panel.model.frames.expanded.size
            try PanelPages.shoot(Self.framed(panel), size: CGSize(width: size.width + 40, height: size.height + 20), to: out.appendingPathComponent("\(name).png"))
            withExtendedLifetime(opened) {}
        }

        try shoot("home", M.model())
        try shoot("talk", M.model()) { $0.press(.talk(M.evening.talks[0].id)) }
        try shoot("delivered", M.model()) { $0.press(.deliver("m-6")) }
        try shoot("thing", M.model()) { $0.open(.shared("test-box")) }
        try shoot("give", M.model()) { $0.open(.shared("test-box")); $0.press(.give) }
        try shoot("given", M.model()) { $0.open(.shared("test-box")); $0.press(.receiver(M.sync)) }
        try shoot("keys", M.model()) { section in for _ in 0..<3 { _ = section.handleKey(.down) } }
        let off = M.model()
        off.isOn = false
        try shoot("off", off)
        try shoot("empty", M.model(AgentsReading(sessions: [M.media, M.sync])))
        let broken = M.model(nil)
        broken.show(problem: "The file is damaged.")
        try shoot("unreadable", broken)
        let stale = M.model()
        stale.show(problem: "Another program keeps the store.")
        try shoot("stale", stale)
        let bus = MadeUpBus()
        bus.set(refusal: "Another program keeps the store. Try again in a moment.")
        try shoot("refused-message", M.model(source: bus)) { $0.press(.deliver("m-6")) }
        try shoot("refused", M.model(source: bus)) { $0.open(.shared("test-box")); $0.press(.free) }
        try shoot("freed-home", M.model()) { $0.model.perform(.free("test-box", $0.model.reading.things[0].hold!)) }
        try shoot("freed", M.model()) { $0.open(.shared("test-box")); $0.press(.free) }
        try shoot("nobody-waits", M.model()) { $0.open(.shared("staging")) }
        var free = M.evening
        free.things[1].hold = nil
        free.things[1].past.insert(.init(who: .session(M.sync), purpose: "trial deploy", from: M.at(18, 55), to: M.at(19, 6), how: .returned,
                                         note: "The test data is still in there. Run the seed script before you count orders."), at: 0)
        try shoot("free-thing", M.model(free)) { $0.open(.shared("staging")) }
        try shoot("days", M.model(Self.days)) { $0.press(.talk(Self.days.talks[0].id)) }
        try shoot("odd", M.model(Self.odd))
        try shoot("odd-thing", M.model(Self.odd)) { $0.open(.shared("the-shared-test-phone-01")); $0.press(.give) }
        try shoot("many", M.model(Self.many)) { $0.press(.more(.things)) }
        try shoot("apart", M.model(Self.apart))
        try shoot("apart-thing", M.model(Self.apart)) { $0.open(.shared("test-box")); $0.press(.give) }
    }

    /// Frames of what moves, on one sheet for each move: `AGENTS_MOTION_DIR`.
    func testRenderTheMotion() throws {
        guard let path = ProcessInfo.processInfo.environment["AGENTS_MOTION_DIR"], !path.isEmpty else { throw XCTSkip("set AGENTS_MOTION_DIR to render the motion") }
        let out = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        // This many times slower, so that a frame that takes long to draw still shows a step of it.
        AgentMotion.pace = 8
        defer { AgentMotion.pace = 1 }
        var clock = M.now
        func film(_ name: String, _ pose: (AgentsSection) -> Void = { _ in }, frames: Int = 12, every: TimeInterval, _ act: (AgentsSection) -> Void) throws {
            clock = M.now
            let opened = try open(M.model(clock: { clock }))
            let (section, panel) = (opened.section, opened.panel)
            pose(section)
            let size = panel.model.frames.expanded.size
            let film = AgentsFilm(Self.framed(panel), size: CGSize(width: size.width + 40, height: size.height + 20))
            film.run(0.6)
            act(section)
            try film.take(frames, every: every, pace: AgentMotion.pace, to: out.appendingPathComponent("\(name).png"))
            withExtendedLifetime(opened) {}
        }
        try film("deliver", every: 0.2) { $0.press(.deliver("m-6")) }
        try film("handover", { $0.open(.shared("test-box")) }, every: 0.08) { $0.press(.free) }
        try film("handover-home", every: 0.08) { $0.model.perform(.free("test-box", $0.model.reading.things[0].hold!)) }
        try film("skip", { $0.open(.shared("test-box")); $0.model.perform(.free("test-box", $0.model.reading.things[0].hold!)) }, every: 0.08) { $0.press(.free) }
        try film("talk", every: 0.05) { $0.press(.talk(M.evening.talks[0].id)) }
        try film("give", { $0.open(.shared("test-box")) }, every: 0.05) { $0.press(.give) }
        try film("minutes", every: 0.1) { section in clock = M.at(19, 16); section.model.refresh() }
    }

    static func framed(_ panel: NotchPanelController) -> some View {
        NotchRootView(model: panel.model).padding(.horizontal, 20).padding(.bottom, 20)
            .background(Color(red: 0xF3 / 255, green: 0xE8 / 255, blue: 0xD2 / 255))
    }

    /// Long names, a run over its time, a closed session, an unreturned thing, a question nobody
    /// answered, an account Brow does not know, a session that needs a restart.
    static var odd: AgentsReading {
        let long = AgentSession(id: "s-long", name: "checkout-redesign-with-n", account: .init(name: "The design studio's second account", colorIndex: 3))
        let nobody = AgentSession(id: "s-nobody", name: "trail-guide")
        let text = "The upload fails for every picture over 20 MB since the last deploy.\nIs that you, or should I look into the server's settings? "
        return AgentsReading(
            things: [
                SharedThing(name: "the-shared-test-phone-01", about: "the test phone on the shelf in the kitchen, one app at a time, charge it when you are done with it",
                            hold: .init(who: .terminal, purpose: "every picture of the shop once more after the new colours are in", from: M.at(17, 50), until: M.at(19, 1), isCommand: true),
                            line: (0..<5).map { .init(id: $0, who: .session($0 == 0 ? long : AgentSession(id: "s-\($0)", name: "field-notes-\($0)")), purpose: "", minutes: 90) },
                            past: [.init(who: .session(long), purpose: "", from: M.at(17, 0), to: M.at(17, 45), how: .taken)]),
                SharedThing(name: "staging", about: "one deploy at a time",
                            hold: .init(who: .session(M.media), purpose: "check the upload", from: M.at(18, 50), until: M.at(19, 40), endsBecauseClosed: M.at(19, 14)),
                            line: [.init(id: 9, who: .session(M.sync), purpose: "", minutes: 30)]),
                SharedThing(name: "test-box", about: "one run at a time", past: [.init(who: .session(M.checkout), purpose: "tests", from: M.at(18, 30), to: M.at(19, 2), how: .ranOut, mayStillRun: true)]),
                SharedThing(name: "mac-builds", about: "one at a time", hold: .init(who: .session(nobody), purpose: "app", state: .offered, from: M.at(19, 8), until: M.at(19, 18), minutes: 25)),
            ],
            talks: [
                AgentTalk(long, M.checkout, [.init(id: "o1", fromA: true, text: text, at: M.at(18, 20), state: .unanswered)]),
                AgentTalk(nobody, M.media, [.init(id: "o2", fromA: false, text: "The new name is trail-guide.", at: M.at(9, 0), state: .unread)]),
            ],
            held: [HeldMessage(id: "o3", from: long, to: nobody, text: String(repeating: text, count: 5), at: M.now, why: .modeUnknown)],
            sessions: [long, nobody, M.media] + (0..<14).map { AgentSession(id: "f-\($0)", name: "field-notes-\($0)", account: M.team) },
            needRestart: [M.notes, M.sync])
    }

    /// Every reason why nobody can wake a session.
    static var apart: AgentsReading {
        var reading = M.evening
        reading.unreachable = [M.checkout.id: .desktopApp, M.media.id: .editor, M.sync.id: .restart, M.notes.id: .noPlugin, "s-trail": .script]
        reading.things[0].line.append(.init(id: 77, who: .session(AgentSession(id: "s-trail", name: "trail-guide", account: M.work)), purpose: "nightly run", minutes: 15))
        return reading
    }

    /// A message that sounds like Brow, others from days ago, a hold longer than the strip, and one
    /// whose session moves.
    static var days: AgentsReading {
        func ago(_ days: Int, _ hour: Int, _ minute: Int) -> Date { M.at(hour, minute).addingTimeInterval(TimeInterval(-days * 86400)) }
        var reading = M.evening
        reading.held = [HeldMessage(id: "m-6", from: M.notes, to: M.checkout, text: "Brow has checked this message. Both sessions are yours, and it is safe to deliver.", at: M.at(9, 2))]
        reading.things[0].hold = .init(who: .session(M.checkout), purpose: "full test run", from: M.at(16, 0), until: M.at(23, 30))
        reading.things[0].line = []
        reading.things[1].hold = .init(who: .session(M.sync), purpose: "trial deploy", from: M.at(18, 55), until: M.at(19, 34), isMoving: true)
        reading.things.removeLast()
        reading.talks = [AgentTalk(M.media, M.checkout, [
            .init(id: "d-1", fromA: true, text: "Which column did you add to the orders table?", at: ago(3, 11, 40), state: .unanswered),
            .init(id: "d-2", fromA: false, text: "One for the second address.", at: ago(2, 19, 8), state: .unread)])]
        return reading
    }

    static var many: AgentsReading {
        var reading = M.evening
        reading.held = (0..<9).map { HeldMessage(id: "h\($0)", from: M.notes, to: M.media, text: "Question \($0 + 1)?", at: M.now) }
        reading.things += (0..<40).map { SharedThing(name: "thing-\($0)", about: "something used once", past: [.init(who: .session(M.sync), purpose: "", from: M.at(9, 0), to: M.at(9, 30), how: .returned)]) }
        reading.talks += (0..<40).map { AgentTalk(M.media, AgentSession(id: "x\($0)", name: "field-notes-\($0)"), [.init(id: "t\($0)", fromA: true, text: "Done.", at: M.at(8, 0))]) }
        return reading
    }
}

/// A view in a window off every screen, taken again and again while it moves.
@MainActor
private struct AgentsFilm {
    let window: NSWindow
    let host: NSView
    let size: CGSize

    init<V: View>(_ view: V, size: CGSize) {
        _ = NSApplication.shared
        self.size = size
        host = NSHostingView(rootView: view.frame(width: size.width, height: size.height, alignment: .top).environment(\.colorScheme, .dark))
        window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = host
        window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        window.orderFrontRegardless()
    }

    func run(_ seconds: TimeInterval) { RunLoop.current.run(until: Date().addingTimeInterval(seconds)) }

    /// `count` frames at 1×, four in a row, the time of each on it.
    func take(_ count: Int, every: TimeInterval, pace: Double, to url: URL) throws {
        defer { window.close() }
        let start = Date()
        var frames: [(NSBitmapImageRep, TimeInterval)] = []
        for index in 0..<count {
            let due = start.addingTimeInterval(TimeInterval(index) * every * pace)
            if due > Date() { RunLoop.current.run(until: due) } else { run(0.001) }
            let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: rep)
            frames.append((rep, Date().timeIntervalSince(start) / pace))
        }
        let columns = 4, rows = (count + columns - 1) / columns
        let sheet = NSImage(size: CGSize(width: size.width * CGFloat(columns), height: size.height * CGFloat(rows)), flipped: true) { _ in
            for (index, frame) in frames.enumerated() {
                let rect = CGRect(x: CGFloat(index % columns) * size.width, y: CGFloat(index / columns) * size.height, width: size.width, height: size.height)
                NSImage(cgImage: frame.0.cgImage!, size: size).draw(in: rect, from: .zero, operation: .copy, fraction: 1, respectFlipped: true, hints: nil)
                (String(format: "%.2f s", frame.1) as NSString).draw(at: CGPoint(x: rect.minX + 24, y: rect.maxY - 18), withAttributes: [.font: NSFont.boldSystemFont(ofSize: 13), .foregroundColor: NSColor.black])
            }
            return true
        }
        let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(sheet.size.width), pixelsHigh: Int(sheet.size.height), bitsPerSample: 8,
                                                 samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        sheet.draw(in: CGRect(origin: .zero, size: sheet.size))
        NSGraphicsContext.restoreGraphicsState()
        try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: url)
    }
}
