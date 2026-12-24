// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Foundation
import GroveCore

/// A key in the queue's editor.
public enum QueueKey: Sendable { case up, down, toggle, raise, lower }

extension AppState {
    /// Opens the accounts of a session.
    public func openQueue(of ref: SessionRef) {
        openedSession = ref
        queues.focus = nil
        go(to: .queue(ref.sessionId))
    }

    /// The sessions have been listed since the launch: one that is not among them is not there.
    public var hasReadSessions: Bool { hasIndex }

    /// The sessions of the lists that run now, each once.
    public var liveRefs: [SessionRef] {
        var seen: Set<String> = []
        return recentSessionsByProject.values.joined().filter { $0.isLive && seen.insert($0.sessionId).inserted }.map { SessionRef(row: $0) }
            + otherSessions.filter { state(of: $0).isLive && seen.insert($0.id).inserted }.map { SessionRef(session: $0, isLive: true) }
    }

    /// The model families a session uses: those whose own weeks count for it.
    func models(of session: String) -> Set<ModelFamily> {
        let preview = recentSessionsByProject.values.joined().first { $0.sessionId == session }?.preview
            ?? otherSessions.first { $0.id == session }?.preview
        return Self.models(of: preview)
    }

    static func models(of preview: SessionPreview?) -> Set<ModelFamily> {
        Set([preview?.model.flatMap { ModelFamily($0) }].compactMap { $0 })
    }

    /// Keeps the queue chosen in the launch form, and answers with what the launch needs for it:
    /// a new session's id, which the queue is kept under. A queue nobody has changed there stays as
    /// it is: the form shows it from the account the session starts on, which is not its order.
    func queueLaunch(_ request: LaunchRequest) -> [String] {
        let isNew = request.sessionId?.isEmpty ?? true
        let session = isNew ? UUID().uuidString.lowercased() : request.sessionId!
        if queues.queues[session] == nil || request.hasNewOrder {
            queues.save(QueueOrder([request.account] + request.nextAccounts, endsOnCredits: request.endsOnCredits), for: session)
        }
        return isNew && queues.queues[session] != nil ? [Self.sessionID, session] : []
    }
    private static let sessionID = "--session-id"

    /// The shell command every launch and every resume goes by. A session with a queue, which
    /// nobody may be watching, does not wait for ever for an answer, and runs under the
    /// supervisor: a later move then types nothing into its terminal.
    func launchCommand(cwd: String, account: AccountConfig, resume sessionId: String?, model: String?, effort: String?,
                       skipPermissions: Bool, arguments: [String] = []) async -> String {
        var arguments = arguments
        let session = arguments.firstIndex(of: Self.sessionID).flatMap { arguments.indices.contains($0 + 1) ? arguments[$0 + 1] : nil } ?? sessionId
        let isQueued = session.map { queues.queues[$0] != nil } ?? false
        if isQueued {
            arguments = (try? LaunchSettings.adding(LaunchSettings.whenQueued, to: arguments, in: cwd, file: URL(fileURLWithPath: "/dev/null"))) ?? arguments
        }
        let command = ClaudeService.launchCommand(account: account, resume: sessionId, model: model, effort: effort,
                                                  skipPermissions: skipPermissions, browser: browserRouter, claude: claudePath?(),
                                                  environment: launchEnvironment?(expandTilde(account.configDir)), arguments: arguments)
        guard isQueued, let supervise = queues.supervise else { return command }
        // Without the supervisor it starts all the same: a move types into its terminal then.
        return await Task.detached(priority: .userInitiated) { try? supervise(command) }.value ?? command
    }

    // MARK: - The keys on a session with something to say

    /// The session the keys are about: the page's, or the card's with the focus.
    private var keyedSession: SessionRef? {
        switch route {
        case .session(let id): return pageHead(of: id)?.ref
        case .projects: return focusedSessionRow.map { SessionRef(row: $0) }
        default: return nil
        }
    }

    /// ↩ and Esc while a session asks whether to move, and Esc on what came of it.
    public func answerMove(_ yes: Bool) -> Bool {
        // A line of the page has the focus: ↩ is its own.
        if yes, case .session = route, sessionPage.focus != nil { return false }
        guard let ref = keyedSession, let move = queues.moves[queues.card(of: ref.sessionId)] else { return false }
        switch move.phase {
        case .asking: yes ? queues.confirm(move.card) : queues.dismiss(move.card)
        case .failed where !yes, .lost where !yes: queues.dismiss(move.card)
        default: return false
        }
        return true
    }

    /// ⌘↩ on a session that runs: the button under its accounts, "Move to Personal".
    public func moveKey() -> Bool {
        guard let ref = keyedSession, ref.isLive else { return false }
        if let move = queues.moves[queues.card(of: ref.sessionId)] {
            if case .asking = move.phase { queues.confirm(move.card); return true }
            // On its way: the key is still the card's, and there is nothing to do.
            if move.isUnderWay { return true }
        }
        switch queues.advice(for: ref) {
        case .move(let account): queues.move(ref, to: account)
        case .credits(let step): queues.move(ref, to: step.account, onCredits: true)
        case .none, .waits, .spendsCredits, .stuck: return false
        }
        return true
    }

    /// Whether the list of accounts in front, the queue's editor or the launch form, took the key.
    public func queueKey(_ key: QueueKey) -> Bool {
        if route == .launch { return launchKey(key) }
        guard case .queue(let id) = route, let ref = session(id: queues.current(of: id)) ?? session(id: id) else { return false }
        switch key {
        case .up, .down: queues.moveFocus(by: key == .up ? -1 : 1, in: queues.order(of: ref.sessionId, runningAs: ref.accountName))
        case .toggle:
            guard let focus = queues.focus else { return false }
            queues.toggle(focus, in: ref)
        case .raise, .lower:
            guard let focus = queues.focus else { return false }
            queues.shift(focus, by: key == .raise ? -1 : 1, in: ref)
        }
        return true
    }

    private func launchKey(_ key: QueueKey) -> Bool {
        guard let request = launchRequest else { return false }
        if key == .up || key == .down {
            queues.moveFocus(by: key == .up ? -1 : 1, in: request.order, showsCredits: queues.showsCredits(in: request))
            return true
        }
        guard let focus = queues.focus else { return false }
        if key == .toggle { launchRequest?.toggle(focus) } else if let index = request.order.accounts.firstIndex(of: focus) {
            launchRequest?.order.move(focus, to: index + (key == .raise ? -1 : 1))
        }
        return true
    }
}
