// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import SwiftUI
import XCTest
@testable import GroveAppKit
import GroveCore
@testable import BrowKit

/// A closed session as it looks when it opens on another account: its card, its page, the form,
/// its menu, and on the way. The pictures are written only when a folder is named:
///
///     RESUME_RENDERS=<folder> … -XCTest BrowKitTests.ResumeRenderTests
@MainActor
final class ResumeRenderTests: XCTestCase {
    private let accounts = MadeUpQueue()

    private func world(work: Double, queue: [String] = [], mover: any SessionMoving = StillEngine()) throws -> AppState {
        let world = try SessionsWorld.make(now: MadeUpLimits.morning())
        accounts.accounts[0].week = work
        let state = world.state
        accounts.fill(state, queue: queue, mover: mover)
        state.liveSessions.removeAll { $0.sessionId == MadeUpQueue.session }
        state.allLiveProcessesOverride = state.liveSessions
        state.fileExists = { _ in true }
        for (project, rows) in state.recentSessionsByProject {
            state.recentSessionsByProject[project] = rows.map { row in
                row.sessionId == MadeUpQueue.session
                    ? ProjectSessionRow(sessionId: row.sessionId, title: row.title, cwd: row.cwd, location: row.location, accountName: row.accountName,
                                        lastActivity: row.lastActivity, state: .closed, cmuxWorkspaceId: nil, preview: row.preview)
                    : row
            }
        }
        return state
    }

    private func draw<V: View>(_ name: String, _ view: V, height: CGFloat? = nil) throws {
        let view = view.environment(\.groveHost, .notch(width: 432))
            .environment(\.groveAccent, NotchTheme.cream)
            .environment(\.colorScheme, .dark)
            .frame(width: 432, height: height, alignment: .top)
            .padding(14)
            .background(Color.black)
            .snapshotRender()
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        XCTAssertNotNil(renderer.cgImage, name)
        if let folder = ProcessInfo.processInfo.environment["RESUME_RENDERS"] {
            try RenderKit.write(view, to: URL(fileURLWithPath: folder).appendingPathComponent(name + ".png"))
        }
    }

    private func card(_ state: AppState, hovered: Bool = true) -> some View {
        let row = state.recentSessionsByProject.values.joined().first { $0.sessionId == state.queues.current(of: MadeUpQueue.session) }!
        return SessionPreviewCard(state: state, row: row, hoveredInRender: hovered)
    }

    func testTheCardThePageAndTheForm() throws {
        try draw("card-own-account", card(try world(work: 41)))
        let full = try world(work: 97)
        XCTAssertEqual(full.queues.offer(for: accounts.ref(full)).title, "Resume on Spare")
        try draw("card-most-room", card(full))
        try draw("card-at-rest", card(full, hovered: false))
        let queued = try world(work: 97, queue: ["default", "team", "work"])
        XCTAssertEqual(queued.queues.offer(for: accounts.ref(queued)).title, "Resume on Personal")
        try draw("card-next-of-its-queue", card(queued))
        try draw("page", SessionScreen(state: queued, sessionID: MadeUpQueue.session), height: 200)
        queued.beginResume(accounts.ref(queued))
        try draw("form", LaunchFormScreen(state: queued), height: 600)
        queued.cancelLaunch()
        queued.confirmingDelete = MadeUpQueue.session
        try draw("card-delete", card(queued))
        accounts.accounts[3].name = "alexandra.personal.account.of.mine@example.com"
        try draw("card-long-name", card(try world(work: 97)))
    }

    func testTheMenus() throws {
        let state = try world(work: 97)
        let closed = SessionMenu.items(for: accounts.ref(state), state: state, onAskDelete: {})
        XCTAssertEqual(closed.map(\.title), ["Resume on Spare", "Resume with options…", "Accounts for this session…", "Copy session ID",
                                             "Show transcript in Finder", "", "Delete transcript…"])
        let live = try XCTUnwrap(state.liveRefs.first)
        let running = SessionMenu.items(for: live, state: state, onAskDelete: {})
        XCTAssertEqual(running.map(\.title), ["Go", "Move to", "Accounts for this session…", "Copy session ID", "Show transcript in Finder"])
        try draw("menus", HStack(alignment: .top, spacing: 12) {
            MenuLook(lines: MenuLook.lines(closed, open: nil))
            MenuLook(lines: MenuLook.lines(running, open: nil))
        }.scaleEffect(0.8), height: 230)
    }

    func testOnTheWay() async throws {
        let engine = StillEngine()
        let state = try world(work: 97, mover: engine)
        await state.resume(accounts.ref(state))
        for _ in 0..<400 where engine.asked.isEmpty { try await Task.sleep(nanoseconds: 10_000_000) }
        engine.say(.step(.starting))
        for _ in 0..<400 where state.queues.moves[MadeUpQueue.session]?.phase != .running(.starting) { try await Task.sleep(nanoseconds: 10_000_000) }
        try draw("card-on-the-way", card(state, hovered: false))
        engine.finish(.kept("Claude Code did not copy the conversation: the network is down."))
        for _ in 0..<400 where state.queues.moves[MadeUpQueue.session]?.isUnderWay == true { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(state.queues.moves[MadeUpQueue.session]?.isUnderWay, false)
        try draw("card-stays-closed", card(state, hovered: false))
    }
}
