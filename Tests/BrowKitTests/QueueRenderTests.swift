// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import AppKit
import SwiftUI
import XCTest
@testable import GroveAppKit
import GroveCore
@testable import BrowKit

/// The queue as it looks: on a card, in its editor, in the launch form, and moving. The
/// pictures are written only when a folder is named, and the ones in motion only then drawn:
/// they put a window on the screen for a few seconds, all but transparent and deaf to clicks.
///
///     QUEUE_RENDERS=<folder> … -XCTest BrowKitTests.QueueRenderTests
@MainActor
final class QueueRenderTests: XCTestCase {
    private var folder: URL? { ProcessInfo.processInfo.environment["QUEUE_RENDERS"].map { URL(fileURLWithPath: $0, isDirectory: true) } }
    private let accounts = MadeUpQueue()

    private func world(work: Double = 88, queue: [String] = ["default", "work", "team"], mover: any SessionMoving = StillEngine()) throws -> SessionsWorld {
        let world = try SessionsWorld.make(now: MadeUpLimits.morning())
        accounts.accounts[0].week = work
        accounts.fill(world.state, queue: queue, mover: mover)
        return world
    }

    private func page<V: View>(_ view: V, height: CGFloat? = nil, width: CGFloat = 432) -> some View {
        view.environment(\.groveHost, .notch(width: width))
            .environment(\.groveAccent, NotchTheme.cream)
            .environment(\.colorScheme, .dark)
            .frame(width: width, height: height, alignment: .top)
            .padding(14)
            .background(Color.black)
    }

    private func draw<V: View>(_ name: String, _ view: V, height: CGFloat? = nil, width: CGFloat = 432) throws {
        let view = page(view, height: height, width: width).snapshotRender()
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        XCTAssertNotNil(renderer.cgImage, name)
        if let folder { try RenderKit.write(view, to: folder.appendingPathComponent(name + ".png")) }
    }

    private func card(_ state: AppState, hovered: Bool = false) -> some View {
        let row = state.recentSessionsByProject.values.joined().first { $0.sessionId == state.queues.current(of: MadeUpQueue.session) }!
        return SessionPreviewCard(state: state, row: row, hoveredInRender: hovered)
    }

    // MARK: - Standing still

    func testTheCards() async throws {
        let engine = StillEngine()
        var cards: [(String, AnyView)] = []
        func add(_ label: String, _ world: SessionsWorld, hovered: Bool = false) { cards.append((label, AnyView(card(world.state, hovered: hovered)))) }
        add("with a queue", try world())
        add("without a queue", try world(queue: []))
        add("without a queue, under the pointer", try world(queue: []), hovered: true)
        let full = try world(work: 96, queue: ["default", "team", "work", "spare"])
        // Every card is drawn at once, at the numbers it was made with.
        full.state.queues.now = { MadeUpQueue.now }
        for (index, (label, view)) in cards.enumerated() { try draw("card-\(index + 1)-\(label.replacingOccurrences(of: ",", with: "").replacingOccurrences(of: " ", with: "-"))", view) }
        try draw("card-4-nearly-full", card(full.state))
        full.state.queues.move(accounts.ref(full.state), to: "work")
        try draw("card-5-asked", card(full.state))
        let waiting = try world(work: 100, queue: ["default", "team"])
        try draw("card-6-waits", card(waiting.state))
        accounts.accounts[1].week = 98
        let paying = try world(work: 97)
        paying.state.queues.save(QueueOrder(["default", "work", "team"], endsOnCredits: true), for: MadeUpQueue.session)
        try draw("card-9-on-credits", card(paying.state))
        accounts.accounts[1].week = 34
        let moving = try world(work: 96, mover: engine)
        moving.state.queues.move(accounts.ref(moving.state), to: "work")
        moving.state.queues.confirm(MadeUpQueue.session)
        try await until { !engine.asked.isEmpty }
        engine.say(.step(.starting))
        try await until { moving.state.queues.moves[MadeUpQueue.session]?.phase == .running(.starting) }
        try draw("card-7-moving", card(moving.state, hovered: true))
        engine.finish(.returned("Claude Code did not copy the conversation: the network is down."))
        try await until { moving.state.queues.moves[MadeUpQueue.session]?.isUnderWay == false }
        try draw("card-8-back", card(moving.state))
    }

    /// What a move takes for good: before it, and all of it afterwards.
    func testWhatAMoveCosts() async throws {
        let session = MadeUpQueue.session
        for (index, end) in [MoveEnd.moved(session: "s-checkout-2", pause: 3, note: "The scheduled jobs did not come along. Have Claude create them again. "
                                            + "/deploy, which you had typed ahead, did not run. Type it again."),
                             .returned("The session did not start.", note: "A command you had started with ! was stopped. Start it again.")].enumerated() {
            let engine = StillEngine()
            engine.losses = ["Your command “make run” stops. Start it again yourself.", "Anything typed and not sent is lost. Send it or copy it first."]
            let state = try world(work: 96, mover: engine).state
            state.queues.work = { _, _, _, _ in StoppedWork(agents: 2, commands: ["npm run dev"]) }
            state.queues.move(accounts.ref(state), to: "work")
            try await until { if case .asking(let question)? = state.queues.moves[session]?.phase { question.contains("make run") } else { false } }
            if index == 0 { try draw("card-10-asked-what-is-lost", card(state)) }
            state.queues.confirm(session)
            try await until { !engine.asked.isEmpty }
            if index == 0 { engine.say(.session("s-checkout-2")) }
            engine.finish(end)
            try await until { state.queues.moves[session]?.isUnderWay == false }
            try draw(index == 0 ? "card-11-moved-with-notes" : "card-12-back-with-notes", card(state))
        }
    }

    func testTheEditor() async throws {
        let world = try world()
        let state = world.state
        state.config.projects[0].path = "/Users/demo/Workspaces/acme.shop"
        try draw("editor", AccountQueueScreen(state: state, sessionID: MadeUpQueue.session), height: 560)
        state.queues.noticesAreOff = { true }
        await state.queues.askAboutNotices()
        try draw("editor-silent", AccountQueueScreen(state: state, sessionID: MadeUpQueue.session), height: 560)
        state.queues.noticesAreOff = nil
        await state.queues.askAboutNotices()
        accounts.accounts[1].credits = .on
        accounts.accounts[3].isSignedOut = true
        state.queues.save(QueueOrder(["default", "work", "team"], endsOnCredits: true), for: MadeUpQueue.session)
        state.queues.focus = "work"
        try draw("editor-credits", AccountQueueScreen(state: state, sessionID: MadeUpQueue.session), height: 640)
        state.queues.save(QueueOrder([]), for: MadeUpQueue.session)
        try draw("editor-none", AccountQueueScreen(state: state, sessionID: MadeUpQueue.session), height: 480)
        try draw("editor-gone", AccountQueueScreen(state: state, sessionID: "nobody"), height: 120)
    }

    func testTheLaunchForm() throws {
        let state = try world(queue: []).state
        state.launchRequest = LaunchRequest(sessionId: nil, cwd: "/Users/demo/Desktop/acme.shop", title: "acme-shop", account: "default",
                                            nextAccounts: ["work"], skipPermissions: true)
        try draw("launch", LaunchFormScreen(state: state), height: 560)
        state.queues.save(QueueOrder(["default", "work", "team"], endsOnCredits: true), for: "s-closed")
        state.beginResume(SessionRef(sessionId: "s-closed", cwd: "/Users/demo/Desktop/acme.shop", accountName: "work", title: "Checkout", isLive: false,
                                     lastActivity: MadeUpQueue.now))
        try draw("launch-resume-credits", LaunchFormScreen(state: state), height: 620)
    }

    /// Beside "Moved from Work just now" stand the numbers of the account it runs on by then.
    func testAfterAMoveTheLineStartsAtTheNewAccount() async throws {
        let engine = StillEngine()
        let state = try world(work: 96, mover: engine).state
        state.queues.move(accounts.ref(state), to: "work")
        state.queues.confirm(MadeUpQueue.session)
        try await until { !engine.asked.isEmpty }
        engine.say(.session("s-checkout-2"))
        engine.finish(.moved(session: "s-checkout-2", pause: 3, note: nil))
        try await until { state.queues.moves[MadeUpQueue.session]?.isUnderWay == false }
        let told = AccountQueueStrip(state: state, ref: accounts.ref(state), models: []).help
        XCTAssertTrue(told.hasPrefix("Runs on Personal, week 34%; then Team"), told)
        try draw("card-10-moved", card(state))
    }

    /// Long names, one account, and two hundred of them.
    func testTheOddOnes() throws {
        accounts.accounts[0].name = "Client — Northwind Enterprise, payments and checkout"
        accounts.accounts[1].name = "alexandra.personal.account@example.com"
        let long = try world(work: 97)
        try draw("long-card", card(long.state))
        try draw("long-editor", AccountQueueScreen(state: long.state, sessionID: MadeUpQueue.session), height: 560)
        accounts.accounts = [accounts.accounts[0]]
        try draw("one-account", AccountQueueScreen(state: try world(queue: []).state, sessionID: MadeUpQueue.session), height: 300)
        accounts.accounts = (0..<200).map { .init(key: $0 == 0 ? "default" : "a\($0)", name: "Account \($0 + 1)", plan: "Max", week: Double($0 % 100), resets: 40) }
        let many = try world(queue: accounts.accounts.map(\.key))
        try draw("many-card", card(many.state))
        try draw("many-editor", AccountQueueScreen(state: many.state, sessionID: MadeUpQueue.session), height: 560)
    }

    /// The name over a limit's bar is as bright as the line beside it, and follows the display's
    /// contrast as that does.
    func testTheNameOverABarCanBeRead() throws {
        func brightest(increased: Bool) throws -> Int {
            let meter = QueueMeter(meter: .init(label: "week", used: 34), increased: increased).foregroundStyle(.white).environment(\.colorScheme, .dark)
            let ink = try PetZoneRenderTests.pixels(meter, size: CGSize(width: 96, height: 24))
            return (0..<56).map { x in (0..<26).map { Int(ink.white(x, $0)) }.max()! }.max()!
        }
        let usual = try brightest(increased: false)
        XCTAssertEqual(usual, 92, accuracy: 10)
        XCTAssertGreaterThan(try brightest(increased: true), usual + 40)
    }

    /// What an account's credits and the end of its sign-in put on the screen, in the panel as it
    /// is and as wide as a session's page.
    func testCreditsAndSignIns() throws {
        func scene(_ name: String, credits: UsageCredits?, signInEnds: Double? = nil) throws {
            // Every account full: the card speaks of the credits.
            accounts.accounts[1].week = credits == nil ? 34 : 98
            (accounts.accounts[1].credits, accounts.accounts[1].signInEnds) = (credits, signInEnds)
            let state = try world(work: 96, queue: []).state
            state.queues.save(QueueOrder(["default", "team", "work"], endsOnCredits: true), for: MadeUpQueue.session)
            for width in [432, 572] as [CGFloat] {
                try draw("notices-\(name)-editor-\(Int(width))", AccountQueueScreen(state: state, sessionID: MadeUpQueue.session), height: 600, width: width)
                try draw("notices-\(name)-card-\(Int(width))", card(state), width: width)
            }
            state.queues.save(QueueOrder(["default", "work"], endsOnCredits: true), for: "s-closed")
            state.beginResume(SessionRef(sessionId: "s-closed", cwd: "/Users/demo/Desktop/acme.shop", accountName: "default", title: "Checkout", isLive: false,
                                         lastActivity: MadeUpQueue.now))
            for width in [432, 572] as [CGFloat] { try draw("notices-\(name)-launch-\(Int(width))", LaunchFormScreen(state: state), height: 640, width: width) }
        }
        try scene("on", credits: UsageCredits(isOn: true, spent: 12, limit: 50, currency: "USD"))
        try scene("off", credits: UsageCredits(isOn: false))
        try scene("used-up", credits: UsageCredits(isOn: true, isUsedUp: true, spent: 50, limit: 50, currency: "USD"))
        // Thursday evening; and in the coming hours, when another account goes first.
        try scene("sign-in-day", credits: nil, signInEnds: 43)
        try scene("sign-in-hours", credits: nil, signInEnds: 5)
    }

    // MARK: - In motion

    func testTheMotion() async throws {
        guard let folder else { throw XCTSkip("set QUEUE_RENDERS to draw the queue in motion") }
        let engine = StillEngine()
        let state = try world(mover: engine).state
        state.queues.arrival = 0.55
        let editor = Film(page(AccountQueueScreen(state: state, sessionID: MadeUpQueue.session), height: 410))
        defer { editor.close() }
        try await pause(0.6)
        // The first row's handle, taken past the second row and let go below its middle.
        let handle = CGPoint(x: 426, y: 101)
        try await editor.sheet("motion-drag", in: folder, frames: 24) {
            editor.mouse(.leftMouseDown, at: handle)
            for step in 1...12 {
                Task {
                    try? await self.pause(0.05 * Double(step))
                    editor.mouse(.leftMouseDragged, at: CGPoint(x: handle.x, y: handle.y + 6 * CGFloat(step)))
                    if step == 12 {
                        try? await self.pause(0.1)
                        editor.mouse(.leftMouseUp, at: CGPoint(x: handle.x, y: handle.y + 72))
                    }
                }
            }
        }
        XCTAssertEqual(state.queues.order(of: MadeUpQueue.session, runningAs: "default").accounts, ["work", "default", "team"], "dropped one place down")
        try await editor.sheet("motion-reorder", in: folder) { state.queues.save(QueueOrder(["work", "team", "default"], current: "default"), for: MadeUpQueue.session) }
        try await editor.sheet("motion-remove", in: folder) { state.queues.toggle("team", in: self.accounts.ref(state)) }
        try await editor.sheet("motion-add", in: folder) { state.queues.toggle("spare", in: self.accounts.ref(state)) }
        try await editor.sheet("motion-bars", in: folder) {
            self.accounts.accounts[0].week = 96
            self.accounts.accounts[1].week = 71
            state.queues.refreshLimits()
        }
        state.queues.save(QueueOrder(["default", "work", "team"]), for: MadeUpQueue.session)
        accounts.accounts[1].week = 34
        state.queues.refreshLimits()
        let list = Film(page(LiveCard(state: state), height: 150))
        defer { list.close() }
        try await pause(0.6)
        try await list.sheet("motion-ask", in: folder, columns: 3) { state.queues.move(self.accounts.ref(state), to: "work") }
        try await list.sheet("motion-move", in: folder, columns: 4, frames: 48, every: 0.08) {
            state.queues.confirm(MadeUpQueue.session)
            for (index, news) in [MoveNews.step(.checking), .step(.ending), .step(.starting), .step(.going)].enumerated() {
                Task {
                    try? await self.pause(0.05 + 0.55 * Double(index))
                    engine.say(news)
                    if index == 3 {
                        try? await self.pause(0.4)
                        engine.finish(.moved(session: "s-checkout-2", pause: 3, note: nil))
                    }
                }
            }
        }
    }

    private struct LiveCard: View {
        @ObservedObject var state: AppState
        var body: some View {
            ForEach(state.recentSessionsByProject.values.joined().filter { $0.sessionId.hasPrefix(MadeUpQueue.session) }) { SessionPreviewCard(state: state, row: $0) }
        }
    }

    private func pause(_ seconds: Double) async throws { try await Task.sleep(nanoseconds: UInt64(seconds * 1e9)) }

    private func until(_ condition: () -> Bool) async throws {
        let end = Date().addingTimeInterval(30)
        while !condition(), Date() < end { try await pause(0.005) }
        XCTAssertTrue(condition())
    }

    /// A view in a window, and pictures of it one after another on one sheet.
    @MainActor
    private final class Film {
        private let window: NSWindow
        private let host: NSView

        init<V: View>(_ view: V) {
            _ = NSApplication.shared
            host = NSHostingView(rootView: view)
            window = NSWindow(contentRect: CGRect(origin: .zero, size: host.fittingSize), styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: .darkAqua)
            window.contentView = host
            window.alphaValue = 0.01
            window.ignoresMouseEvents = true
            window.orderFrontRegardless()
        }

        func close() { window.close() }

        /// The pointer in this window alone, at a point from its top left.
        func mouse(_ type: NSEvent.EventType, at point: CGPoint) {
            guard let event = NSEvent.mouseEvent(with: type, location: CGPoint(x: point.x, y: window.frame.height - point.y), modifierFlags: [],
                                                 timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                                                 eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1) else { return }
            window.sendEvent(event)
        }

        func sheet(_ name: String, in folder: URL, columns: Int = 4, frames: Int = 12, every step: Double = 0.045, _ change: () -> Void) async throws {
            var stills: [(Double, NSImage)] = []
            let start = CACurrentMediaTime()
            for index in 0..<frames {
                if index == 1 { change() }
                try await Task.sleep(nanoseconds: UInt64(max(0, start + Double(index) * step - CACurrentMediaTime()) * 1e9))
                let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(host.bounds.width * 1.5), pixelsHigh: Int(host.bounds.height * 1.5),
                                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
                rep.size = host.bounds.size
                host.cacheDisplay(in: host.bounds, to: rep)
                let image = NSImage(size: host.bounds.size)
                image.addRepresentation(rep)
                stills.append((CACurrentMediaTime() - start, image))
            }
            let cells = stills.map { time, image in
                VStack(alignment: .leading, spacing: 2) {
                    Image(nsImage: image)
                    Text(String(format: "%.0f ms", time * 1000)).font(.system(size: 13, weight: .semibold)).monospacedDigit()
                }
            }
            let sheet = VStack(alignment: .leading, spacing: 10) {
                ForEach(0..<((cells.count + columns - 1) / columns), id: \.self) { row in
                    HStack(spacing: 10) { ForEach(row * columns..<min(cells.count, (row + 1) * columns), id: \.self) { cells[$0] } }
                }
            }
            let renderer = ImageRenderer(content: sheet.padding(12).background(Color(white: 0.92)))
            renderer.scale = 1
            let data = try XCTUnwrap(NSBitmapImageRep(cgImage: try RenderKit.eightBit(try XCTUnwrap(renderer.cgImage))).representation(using: .png, properties: [:]))
            try data.write(to: folder.appendingPathComponent(name + ".png"))
        }
    }
}
