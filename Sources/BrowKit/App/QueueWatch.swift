// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Combine
import Foundation
import GroveAppKit
import GroveCore

/// Watches the running sessions that have an account queue: one whose account is as good as
/// full, with room further down its queue, and one that waits for a reset. It looks when the
/// limits, the sessions or the queues have changed, and at nothing in between.
@MainActor
final class QueueWatch {
    /// Of every notice a session's queue makes.
    nonisolated static let idPrefix = "queue."

    private weak var state: AppState?
    private let poster: NotificationPosting
    private let open: (PanelPlace) -> Void
    private let now: () -> Date
    private var changes: AnyCancellable?
    /// What the user has been told of each session, so that it is said once.
    private var told: [String: Notice] = [:]
    /// Posts and removals, in the order they were decided.
    private(set) var delivery: Task<Void, Never>?

    private enum Notice: Equatable {
        /// This account is full, and that one has room.
        case move(from: String, to: String)
        /// Handed to macOS for the reset of this account.
        case reset(of: String, at: Date)
    }

    init(state: AppState, poster: NotificationPosting, open: @escaping (PanelPlace) -> Void, now: @escaping () -> Date = { Date() }) {
        self.state = state
        self.poster = poster
        self.open = open
        self.now = now
        changes = Publishers.Merge4(state.queues.$limits.map { _ in }, state.queues.$queues.map { _ in },
                                    state.$recentSessionsByProject.map { _ in }, state.$liveSessions.map { _ in })
            // They come in bursts, and each is sent before its value is set.
            .debounce(for: .milliseconds(300), scheduler: RunLoop.main)
            .sink { [weak self] in MainActor.assumeIsolated { self?.look() } }
        state.queues.onFirstQueue = { [weak self] in self?.enqueue { poster in
            if await poster.authorization() == .notDetermined { _ = await poster.requestAuthorization() }
        } }
        (poster as? NotificationAnswering)?.onAnswer = { [weak self] in self?.answer(session: $0, account: $1, isAction: $2) }
    }

    func look() {
        guard let state, !(state.queues.queues.isEmpty && told.isEmpty) else { return }
        var here: Set<String> = []
        for ref in state.liveRefs where state.queues.queues[ref.sessionId] != nil {
            here.insert(ref.sessionId)
            switch state.queues.advice(for: ref) {
            case .move(let account): sessionIsFull(ref, next: account)
            case .waits(let account, let until): waits(ref, for: account, until: until)
            case .none, .spendsCredits, .stuck: forget(ref.sessionId)
            }
        }
        for session in told.keys where !here.contains(session) { forget(session) }
    }

    /// A session's account is as good as full, and its queue goes on with `account`. This is the
    /// one place that says what then happens: Brow tells the user, whose click moves it.
    private func sessionIsFull(_ ref: SessionRef, next account: String) {
        tell(ref, next: account)
    }

    // MARK: - Telling

    private func tell(_ ref: SessionRef, next account: String) {
        guard let state else { return }
        let notice = Notice.move(from: ref.accountName, to: account)
        guard told[ref.sessionId] != notice else { return }
        // The notice of the reset it waited for has said so.
        if case .reset(account, let at)? = told[ref.sessionId], at <= now() {
            told[ref.sessionId] = notice
            return
        }
        forget(ref.sessionId)
        told[ref.sessionId] = notice
        let from = state.displayName(forAccountNamed: ref.accountName), to = state.displayName(forAccountNamed: account)
        let used = state.queues.limits[ref.accountName].map { max($0.fiveHour ?? 0, $0.weekly ?? 0) } ?? 100
        post(LimitNotice(id: Self.id(ref.sessionId), kind: .queue(session: ref.sessionId, account: account), title: ref.title,
                         body: QueueText.full(from, used: used, next: to), deliverAt: nil, action: "Move to \(to)"))
    }

    private func waits(_ ref: SessionRef, for account: String, until: Date) {
        guard let state else { return }
        let notice = Notice.reset(of: account, at: until)
        guard told[ref.sessionId] != notice else { return }
        told[ref.sessionId] = notice
        let name = state.displayName(forAccountNamed: account)
        post(LimitNotice(id: Self.id(ref.sessionId), kind: .queue(session: ref.sessionId, account: account), title: ref.title,
                         body: QueueText.free(name), deliverAt: until, action: account == ref.accountName ? nil : "Move to \(name)"))
    }

    /// Nothing to say of it any more: what was to be said later is taken back.
    private func forget(_ session: String) {
        guard case .reset(_, let at)? = told.removeValue(forKey: session), at > now() else { return }
        enqueue { $0.removePending(ids: [Self.id(session)]) }
    }

    /// One for each session: the newest takes the place of the one before.
    static func id(_ session: String) -> String { idPrefix + session }

    private func post(_ notice: LimitNotice) {
        enqueue { poster in
            guard await poster.authorization() == .allowed else { return }
            await poster.post(notice)
        }
    }

    private func enqueue(_ work: @escaping @MainActor (NotificationPosting) async -> Void) {
        let previous = delivery
        delivery = Task { @MainActor [poster] in
            await previous?.value
            await work(poster)
        }
    }

    // MARK: - The user's answer

    /// A click on a notice opens the session's page; its button moves the session as well, and
    /// the page shows the steps, or the question a session at work asks first.
    func answer(session: String, account: String, isAction: Bool) {
        guard let state else { return }
        let id = state.queues.current(of: session)
        if isAction, let ref = state.liveRefs.first(where: { $0.sessionId == id }) { state.queues.move(ref, to: account) }
        open(.session(id))
    }
}

/// What the notices of a queue say; the title is the session's.
enum QueueText {
    static func full(_ account: String, used: Double, next: String) -> String {
        used < 99.5 ? "\(account) is at \(Int(used.rounded()))%. \(next) has room." : "\(account) is full. \(next) has room."
    }

    static func free(_ account: String) -> String { "\(account) has room again: the session can go on." }
}
