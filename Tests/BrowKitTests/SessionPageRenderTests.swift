// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import AppKit
import SwiftUI
import XCTest
@testable import GroveCore
@testable import GroveAppKit
@testable import BrowKit

/// The session page in every state it can be in, drawn on the panel's black at its real width.
/// Skipped unless asked for:
///
///     SESSION_PAGE_DIR=/path/to/renders … -XCTest BrowKitTests.SessionPageRenderTests
@MainActor
final class SessionPageRenderTests: XCTestCase {
    private let now = MadeUpLimits.morning()

    private func folder() throws -> URL {
        guard let path = ProcessInfo.processInfo.environment["SESSION_PAGE_DIR"], !path.isEmpty else {
            throw XCTSkip("set SESSION_PAGE_DIR to render the session page")
        }
        let folder = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    private func panel(_ state: AppState, _ id: String, height: CGFloat = 556) -> some View {
        SessionScreen(state: state, sessionID: id)
            .environment(\.groveHost, .notch(width: 560))
            .environment(\.groveAccent, NotchTheme.cream)
            .frame(width: 560, height: height)
            .padding(14)
            .background(Color.black)
            .environment(\.colorScheme, .dark)
    }

    private struct Shot {
        var name: String
        var session: String
        var page: (String, Date) -> SessionPage
        var opened: Set<SessionPageRow> = []
        var earlier = false
        var focus: SessionPageRow?
        var height: CGFloat = 556
        var isGone = false
        var state: (AppState) -> Void = { _ in }
    }

    func testRenderEveryState() throws {
        let folder = try folder(), now = now
        let firstPrompt = SessionExchange.all(in: MadeUpSessionPages.working("", now).messages)[0].id
        let accounts = MadeUpQueue()
        let shots = [
            Shot(name: "working", session: "s-checkout", page: MadeUpSessionPages.working, height: 700, state: { accounts.fill($0) }),
            Shot(name: "waits", session: "s-offline", page: MadeUpSessionPages.waits),
            Shot(name: "permission", session: "s-webhooks", page: { id, now in
                var page = MadeUpSessionPages.waits(id, now); page.questions = []; return page
            }),
            Shot(name: "opened", session: "s-checkout", page: { id, now in
                var page = MadeUpSessionPages.working(id, now)
                page.messages = MadeUpSessionPages.messages(now, [
                    (.claude, MadeUpSessionPages.longReply, 0.5),
                    (.you, "make the address step validate inline, with errors under each field", 6),
                    (.claude, "Kept. Two of them were never shown.", 60), (.you, "and keep the old error texts", 62),
                    (.claude, "Draft is open: three commits, 12 files.", 119), (.you, "open a draft pull request when the tests pass", 121),
                    (.claude, "The form has four fields and one shared error line.", 170), (.you, "look at the address form first", 172),
                ])
                return page
            }, opened: [.reply(firstPrompt)], earlier: true, focus: .reply(firstPrompt), height: 760),
            Shot(name: "counting", session: "s-checkout", page: MadeUpSessionPages.counting, height: 640),
            Shot(name: "another-day", session: "s-checkout", page: { id, now in
                var page = MadeUpSessionPages.working(id, now)
                if case .done(var usage) = page.count { usage.day = now.addingTimeInterval(-86_400); page.count = .done(usage) }
                return page
            }, height: 640),
            Shot(name: "first-frame", session: "s-checkout", page: { id, now in
                SessionPage(id: id, messages: SessionPageModel.messages(of: MadeUpSessionPages.preview(now)))
            }),
            Shot(name: "unreadable", session: "s-checkout", page: { id, now in
                var page = MadeUpSessionPages.working(id, now)
                if case .done(var usage) = page.count { usage.isTrustworthy = false; page.count = .unreadable(usage) }
                return page
            }),
            Shot(name: "unknown-folder", session: "s-live-only", page: { id, _ in SessionPage(id: id, hasTranscript: false) }, state: { state in
                state.liveSessions = [LiveProcess(
                    pid: 1, sessionId: "s-live-only", cwd: "/Users/demo/Workspaces/trail-guide", status: "idle", accountName: "")]
            }),
            Shot(name: "just-started", session: "s-live-only", page: { id, _ in SessionPage(id: id, hasTranscript: false) }, state: { state in
                state.liveSessions = [LiveProcess(
                    pid: 1, sessionId: "s-live-only", cwd: "/Users/demo/Workspaces/trail-guide", status: "idle", accountName: "", configDir: "/Users/demo/.claude-somebody")]
            }),
            Shot(name: "closed", session: "s-promo", page: { id, now in
                var page = MadeUpSessionPages.waits(id, now)
                page.questions = []
                page.count = .done(SessionUsage(all: MadeUpSessionPages.span(41_200, 0, 380_000, 12_400_000), startedAt: now.addingTimeInterval(-300 * 86_400)))
                return page
            }),
            Shot(name: "previews-off", session: "s-webhooks", page: MadeUpSessionPages.working, height: 640, state: { $0.showsMessagePreviews = false }),
            Shot(name: "deleting", session: "s-promo", page: MadeUpSessionPages.waits, state: { $0.confirmingDelete = "s-promo" }),
            Shot(name: "gone", session: "s-nowhere", page: { id, _ in SessionPage(id: id) }, isGone: true),
        ]
        for shot in shots {
            let world = try SessionsWorld.make(now: now)
            shot.state(world.state)
            world.state.sessionPage.show(shot.page(shot.session, now), now: now, opened: shot.opened, showsEarlier: shot.earlier, focus: shot.focus,
                                         isGone: shot.isGone)
            try PanelPages.shoot(panel(world.state, shot.session, height: shot.height), size: CGSize(width: 588, height: shot.height + 28),
                                 to: folder.appendingPathComponent("\(shot.name).png"))
        }
        withExtendedLifetime(accounts) {}
        let world = try SessionsWorld.make(now: now, .init(longNames: true))
        world.state.sessionPage.show(MadeUpSessionPages.crowded("s-webhooks", now), now: now)
        try PanelPages.shoot(panel(world.state, "s-webhooks", height: 1_000), size: CGSize(width: 588, height: 1_028),
                             to: folder.appendingPathComponent("crowded.png"))
    }

    /// Frames of what moves, twelve to a sheet, 40 ms of the page's time apart, each with the time
    /// it was really taken at: the messages come after the first frame; the count comes in; a
    /// line opens in place; a subagent ends and a question comes. The page goes ten times slower
    /// than life for it: a photograph takes longer than a frame does.
    func testRenderTheMotion() async throws {
        let folder = try folder(), now = now, id = "s-checkout"
        let world = try SessionsWorld.make(now: now)
        let model = world.state.sessionPage
        let first = SessionPageRow.reply(SessionExchange.all(in: MadeUpSessionPages.working(id, now).messages)[0].id)
        var long = MadeUpSessionPages.working(id, now)
        long.messages = MadeUpSessionPages.messages(now, [
            (.claude, MadeUpSessionPages.longReply, 0.5),
            (.you, "make the address step validate inline, with errors under each field", 6),
            (.claude, "Kept. Two of them were never shown.", 60), (.you, "and keep the old error texts", 62)])
        var counting = long
        counting.count = .counting(0.9)
        counting.outline = SessionOutline(startedAt: now, subagents: .init(startedBySession: 44, startedByWorkflows: 96, workflows: 4))
        counting.questions = []
        var later = long
        if case .done(var usage) = later.count {
            usage.today.total.written = 1_300_000
            usage.subagents.working.removeFirst()
            later.count = .done(usage)
        }
        later.questions.append(MadeUpSessionPages.question("q-9", "One table or two?", minutes: 2))

        let film = try Film(panel(world.state, id, height: 620), size: CGSize(width: 588, height: 648))
        defer { film.close() }
        SessionScreen.pace = 10
        defer { SessionScreen.pace = 1 }
        let known = MadeUpSessionPages.preview(now, reply: MadeUpSessionPages.longReply)
        model.show(SessionPage(id: id, messages: SessionPageModel.messages(of: known)), now: now)
        film.settle()
        for (name, change) in [("came", { model.show(counting, now: now) }), ("counted", { model.show(long, now: now) }), ("opened", { model.show(long, now: now, opened: [first]) }),
                               ("later", { model.show(later, now: now, opened: [first]) })] {
            change()
            try film.shoot(frames: 12, every: 0.04, pace: SessionScreen.pace, to: folder.appendingPathComponent("motion-\(name).png"))
            film.settle()
        }
    }
}

/// A view in a window off every screen, photographed while it moves.
@MainActor
private final class Film {
    private let window: NSWindow
    private let host: NSView
    private let size: CGSize

    init<V: View>(_ view: V, size: CGSize) throws {
        _ = NSApplication.shared
        self.size = size
        host = NSHostingView(rootView: view)
        window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = host
        window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        window.orderFrontRegardless()
    }

    func settle() { RunLoop.current.run(until: Date().addingTimeInterval(SessionScreen.pace)) }
    func close() { window.close() }

    func shoot(frames: Int, every step: Double, pace: Double, to url: URL) throws {
        var pictures: [NSImage] = [], times: [Int] = []
        let start = Date()
        for index in 0..<frames {
            RunLoop.current.run(until: start.addingTimeInterval(Double(index) * step * pace))
            times.append(Int(Date().timeIntervalSince(start) / pace * 1000))
            let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: rep)
            let picture = NSImage(size: size)
            picture.addRepresentation(rep)
            pictures.append(picture)
        }
        let columns = 4, scale: CGFloat = 0.8
        let sheet = VStack(spacing: 6) {
            ForEach(0..<((frames + columns - 1) / columns), id: \.self) { row in
                HStack(spacing: 6) {
                    ForEach(row * columns..<min(frames, (row + 1) * columns), id: \.self) { index in
                        Image(nsImage: pictures[index]).resizable().frame(width: self.size.width * scale, height: self.size.height * scale)
                            .overlay(alignment: .bottomTrailing) {
                                Text("\(times[index]) ms").font(.system(size: 13, weight: .semibold)).monospacedDigit().foregroundStyle(.white).padding(8)
                            }
                    }
                }
            }
        }
        .padding(6).background(Color(white: 0.4))
        try RenderKit.write(sheet, to: url)
    }
}
