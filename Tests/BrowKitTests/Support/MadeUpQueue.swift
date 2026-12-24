// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Foundation
@testable import GroveAppKit
import GroveCore
@testable import BrowKit

/// Four invented accounts at the numbers of the drawing, and a session on the first with the
/// next two behind it, for the queue's tests and pictures.
@MainActor
final class MadeUpQueue: AccountLimitsProviding {
    static let session = "s-checkout"
    /// Wednesday, 23:40, wherever the tests run.
    static let now: Date = {
        var parts = DateComponents()
        (parts.year, parts.month, parts.day, parts.hour, parts.minute) = (2026, 12, 23, 23, 40)
        return Calendar(identifier: .gregorian).date(from: parts)!
    }()

    struct Account {
        let key: String
        var name: String
        let plan: String
        var week: Double
        /// Hours from `now`.
        var resets: Double
        var isSignedOut = false
        var credits: UsageCredits?
        /// Hours from `now` to the end of its sign-in.
        var signInEnds: Double?
        /// A model's own week.
        var scoped: [AccountLimits.Scoped] = []
    }

    var accounts = [
        Account(key: "default", name: "Work", plan: "Ultra", week: 88, resets: 36 + 1 / 3),
        Account(key: "work", name: "Personal", plan: "Max", week: 34, resets: 89 + 1 / 3),
        Account(key: "team", name: "Team", plan: "Ultra", week: 100, resets: 7 + 1 / 3),
        Account(key: "spare", name: "Spare", plan: "Ultra", week: 8, resets: 105 + 1 / 3),
    ]

    private func account(_ dirs: [String]) -> Account? { accounts.first { dirs.contains("/made-up/" + $0.key) } }

    func limits(forConfigDirs dirs: [String]) -> AccountLimits? {
        account(dirs).map { account in
            AccountLimits(fiveHour: 5, weekly: account.week, stale: false, fiveHourResetsAt: Self.now.addingTimeInterval(4 * 3600),
                          weeklyResetsAt: Self.now.addingTimeInterval(account.resets * 3600), scoped: account.scoped, credits: account.credits,
                          signIn: account.signInEnds.map {
                              .init(endsAt: Self.now.addingTimeInterval($0 * 3600), command: "CLAUDE_CONFIG_DIR=~/.claude-accounts/\(account.key) claude auth login")
                          })
        }
    }
    func label(forConfigDirs dirs: [String]) -> AccountLabel? {
        account(dirs).map { AccountLabel(name: $0.name, plan: $0.plan) }
    }
    func isSignedOut(forConfigDirs dirs: [String]) -> Bool { account(dirs)?.isSignedOut ?? false }

    /// Gives `state` the accounts, their limits, the session's queue, and an engine.
    func fill(_ state: AppState, queue: [String] = ["default", "work", "team"], mover: any SessionMoving = StillEngine()) {
        state.config.accounts = accounts.map { AccountConfig(name: $0.key, configDir: "/made-up/" + $0.key) }
        state.limitsProvider = self
        state.hostAccounts = accounts.enumerated().map { index, account in
            HostAccount(name: account.name, plan: account.plan, email: nil, configDirs: ["/made-up/" + account.key], dot: NotchTheme.account(index))
        }
        state.queues.now = { Self.now }
        state.queues.readLists = { _ in }
        state.queues.readiness = { _, _, _, _ in nil }
        state.queues.work = { _, _, _, _ in StoppedWork() }
        state.queues.announce = { _ in }
        // Looked at already: every account could start in every folder.
        for row in state.recentSessionsByProject.values.joined() { state.queues.obstacles[state.queues.place(row.cwd)] = [:] }
        state.queues.mover = mover
        for (project, rows) in state.recentSessionsByProject {
            state.recentSessionsByProject[project] = rows.map { row in
                row.sessionId == Self.session
                    ? ProjectSessionRow(sessionId: row.sessionId, title: row.title, cwd: row.cwd, location: row.location, accountName: "default",
                                        lastActivity: row.lastActivity, state: row.state, cmuxWorkspaceId: row.cmuxWorkspaceId, preview: row.preview)
                    : row
            }
        }
        state.liveSessions = state.liveSessions.map { live in
            live.sessionId == Self.session
                ? LiveProcess(pid: live.pid, sessionId: live.sessionId, cwd: live.cwd, status: live.status, accountName: "default") : live
        }
        state.queues.refreshLimits()
        if !queue.isEmpty { state.queues.save(QueueOrder(queue), for: Self.session) }
    }

    func ref(_ state: AppState) -> SessionRef {
        SessionRef(row: state.recentSessionsByProject.values.joined().first { $0.sessionId == state.queues.current(of: Self.session) }!)
    }
}

extension UsageCredits {
    static let on = UsageCredits(isOn: true), off = UsageCredits(isOn: false)
}

/// An engine told from outside what to say.
final class StillEngine: SessionMoving, @unchecked Sendable {
    private let lock = NSLock()
    private var tell: ((MoveNews) -> Void)?
    private var done: CheckedContinuation<MoveEnd, Never>?
    private var moves: [(session: String, account: String)] = []
    /// What only its user could bring back after a move.
    var losses: [String] = []

    func losses(_ session: String, to account: AccountConfig, accounts: [AccountConfig]) async -> [String] { losses }
    var asked: [(session: String, account: String)] { lock.withLock { moves } }
    func say(_ news: MoveNews) { lock.withLock { tell }?(news) }
    func finish(_ end: MoveEnd) { lock.withLock { defer { done = nil }; return done }?.resume(returning: end) }

    func move(_ session: String, to account: AccountConfig, accounts: [AccountConfig], newTab: Bool,
              news: @escaping @Sendable (MoveNews) -> Void) async -> MoveEnd {
        await withCheckedContinuation { continuation in
            lock.withLock {
                (tell, done) = (news, continuation)
                moves.append((session, account.name))
            }
        }
    }
    func resume(_ session: String, cwd: String, on account: AccountConfig, accounts: [AccountConfig], options: ResumeOptions, saying: SessionMover.Saying?,
                opening: @escaping SessionMover.Opening, news: @escaping @Sendable (MoveNews) -> Void) async -> MoveEnd {
        await move(session, to: account, accounts: accounts, newTab: false, news: news)
    }
    func isReady() async -> Bool { true }
    func recover() async -> [(session: String, from: String, to: String, cwd: String, end: MoveEnd)] { [] }
}
