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
    /// Notices of an earlier launch have been taken back.
    private var isCleared = false
    /// A button that was pressed before the sessions were read: that click may have started Brow.
    private var pressed: (notice: QueueNotice, at: Date)?
    /// A session does not move long after the click, when nobody remembers it.
    private static let patience: TimeInterval = 120
    /// Posts and removals, in the order they were decided.
    private(set) var delivery: Task<Void, Never>?

    private enum Notice: Equatable {
        /// This account is full, and that one has room; or it only has its usage credits.
        case move(from: String, to: String, onCredits: Bool)
        /// Handed to macOS for the reset of this account.
        case reset(of: String, at: Date)
    }

    init(state: AppState, poster: NotificationPosting, open: @escaping (PanelPlace) -> Void, now: @escaping () -> Date = { Date() }) {
        self.state = state
        self.poster = poster
        self.open = open
        self.now = now
        let queues = state.queues
        changes = Publishers.Merge7(queues.$limits.map { _ in }, queues.$queues.map { _ in }, queues.$isRead.map { _ in },
                                    queues.$obstacles.map { _ in }, queues.$moves.map { _ in },
                                    state.$recentSessionsByProject.map { _ in }, state.$liveSessions.map { _ in })
            // They come in bursts, and each is sent before its value is set.
            .debounce(for: .milliseconds(300), scheduler: RunLoop.main)
            .sink { [weak self] in MainActor.assumeIsolated { self?.look() } }
        state.queues.onFirstQueue = { [weak self] in self?.enqueue { poster in
            if await poster.authorization() == .notDetermined { _ = await poster.requestAuthorization() }
        } }
        state.queues.noticesAreOff = { await poster.authorization() == .denied }
        (poster as? NotificationAnswering)?.onAnswer = { [weak self] in self?.answer($0, isAction: $1) }
    }

    func look() {
        guard let state else { return }
        if let pressed {
            if now().timeIntervalSince(pressed.at) < Self.patience { press(pressed.notice) } else { self.pressed = nil }
        }
        clearOnce()
        guard !(state.queues.queues.isEmpty && told.isEmpty) else { return }
        var here: Set<String> = []
        for ref in state.liveRefs where state.queues.queues[ref.sessionId] != nil {
            here.insert(ref.sessionId)
            // It is on its way: the button has nothing left to do. Should it come back, it has
            // been told of already.
            if state.queues.moves.values.contains(where: { $0.session == ref.sessionId && $0.isUnderWay }) { takeBack(ref.sessionId); continue }
            switch state.queues.advice(for: ref) {
            case .move(let account): sessionIsFull(ref, next: account, onCredits: false)
            case .credits(let step): sessionIsFull(ref, next: step.account, onCredits: true)
            case .waits(let account, let until): waits(ref, for: account, until: until)
            case .none, .spendsCredits, .stuck: forget(ref.sessionId)
            }
        }
        for session in told.keys where !here.contains(session) { forget(session) }
    }

    /// A session's account is as good as full, and its queue goes on with `account`: one with
    /// room, or, when nobody has any, its last one for its usage credits. This is the one place
    /// that says what then happens: Brow tells the user, whose click moves it.
    private func sessionIsFull(_ ref: SessionRef, next account: String, onCredits: Bool) {
        tell(ref, next: account, onCredits: onCredits)
    }

    /// Notices of an earlier launch know nothing of what has happened since. What still holds is
    /// said again.
    private func clearOnce() {
        guard !isCleared, let state, state.queues.isRead else { return }
        isCleared = true
        let ids = state.queues.queues.keys.filter { told[$0] == nil }.sorted().map(Self.id)
        if !ids.isEmpty { enqueue { $0.removePending(ids: ids); $0.removeDelivered(ids: ids) } }
    }

    /// Projects are switched off, and nobody looks after its notices any more.
    func end() {
        changes = nil
        for session in Array(told.keys) { forget(session) }
    }

    // MARK: - Telling

    private func tell(_ ref: SessionRef, next account: String, onCredits: Bool) {
        guard let state else { return }
        let notice = Notice.move(from: ref.accountName, to: account, onCredits: onCredits)
        guard told[ref.sessionId] != notice else { return }
        // The notice of the reset it waited for has said so.
        if !onCredits, case .reset(account, let at)? = told[ref.sessionId], at <= now() {
            told[ref.sessionId] = notice
            return
        }
        forget(ref.sessionId)
        told[ref.sessionId] = notice
        let from = state.displayName(forAccountNamed: ref.accountName), to = state.displayName(forAccountNamed: account)
        let full = state.queues.says(of: ref) ?? "\(from) is full."
        post(LimitNotice(id: Self.id(ref.sessionId), kind: .queue(.init(session: ref.sessionId, account: account, onCredits: onCredits)),
                         title: state.noticeTitle(of: ref), body: onCredits ? QueueText.credits(full, next: to) : QueueText.full(full, next: to), deliverAt: nil,
                         action: onCredits ? "Move to \(to), on credits" : "Move to \(to)"))
    }

    private func waits(_ ref: SessionRef, for account: String, until: Date) {
        guard let state else { return }
        let notice = Notice.reset(of: account, at: until)
        guard told[ref.sessionId] != notice else { return }
        takeBack(ref.sessionId)
        told[ref.sessionId] = notice
        let name = state.displayName(forAccountNamed: account)
        post(LimitNotice(id: Self.id(ref.sessionId), kind: .queue(.init(session: ref.sessionId, account: account)), title: state.noticeTitle(of: ref),
                         body: QueueText.free(name), deliverAt: until, action: account == ref.accountName ? nil : "Move to \(name)"))
    }

    /// Nothing to say of it any more.
    private func forget(_ session: String) {
        guard told[session] != nil else { return }
        takeBack(session)
        told[session] = nil
        withdrawn.remove(session)
    }

    /// What was said is not true any more, and what was to be said later will not be.
    private func takeBack(_ session: String) {
        guard let notice = told[session], withdrawn.insert(session).inserted else { return }
        let id = Self.id(session)
        if case .reset(_, let at) = notice, at > now() { enqueue { $0.removePending(ids: [id]) } } else { enqueue { $0.removeDelivered(ids: [id]) } }
    }
    /// Sessions whose notice has been taken back.
    private var withdrawn: Set<String> = []

    /// One for each session: the newest takes the place of the one before.
    static func id(_ session: String) -> String { idPrefix + session }

    private func post(_ notice: LimitNotice) {
        if case .queue(let queue) = notice.kind { withdrawn.remove(queue.session) }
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
    func answer(_ notice: QueueNotice, isAction: Bool) {
        guard let state else { return }
        if isAction { press(notice) }
        open(.session(state.queues.current(of: notice.session)))
    }

    private func keep(_ notice: QueueNotice?) {
        pressed = notice.map { ($0, pressed?.notice == $0 ? pressed!.at : now()) }
    }

    /// The notice may be hours old: what it offered is asked for again before anything moves.
    private func press(_ notice: QueueNotice) {
        guard let state else { return }
        let id = state.queues.current(of: notice.session)
        guard state.queues.isReady, let ref = state.liveRefs.first(where: { $0.sessionId == id }) else {
            // Not read yet; `look` comes back to it. Once they are read, it runs nowhere.
            keep(state.hasReadSessions && state.queues.isReady ? nil : notice)
            if pressed == nil, let closed = state.session(id: id) { state.queues.refuse(closed, to: notice.account, because: "It does not run any more.") }
            return
        }
        // Whether Claude Code would start there is read first.
        guard state.queues.obstacles[state.queues.place(ref.cwd)] != nil else {
            keep(notice)
            return state.queues.lookOnce(in: ref.cwd)
        }
        pressed = nil
        guard ref.accountName != notice.account else { return }
        if notice.onCredits, case .credits(let step) = state.queues.advice(for: ref), step.account == notice.account {
            state.queues.move(ref, to: notice.account, onCredits: true)
        } else if state.queues.reason(against: notice.account, for: ref) != nil {
            state.queues.refuse(ref, to: notice.account)
        } else {
            state.queues.move(ref, to: notice.account)
        }
    }
}

/// What the notices of a queue say; the title is the session's.
enum QueueText {
    /// `account`: a sentence, "Work is at 97% of its week."
    static func full(_ account: String, next: String) -> String { "\(account) \(next) has room." }

    static func credits(_ account: String, next: String) -> String {
        "\(account) No other account has room. On \(next) it would go on with usage credits, for money."
    }

    static func free(_ account: String) -> String { "\(account) has room again: the session can go on." }
}
