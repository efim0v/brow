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
    /// a new session's id, which the queue is kept under, and settings for one nobody watches.
    func queueLaunch(_ request: LaunchRequest) -> [String] {
        let isNew = request.sessionId?.isEmpty ?? true
        let session = isNew ? UUID().uuidString.lowercased() : request.sessionId!
        let order = QueueOrder([request.account] + request.nextAccounts).ending(as: queues.order(of: session, runningAs: nil))
        queues.save(order, for: session)
        return (isNew && order.isQueue ? ["--session-id", session] : []) + settings(for: session, in: request.cwd)
    }

    /// What a session with a queue is started with.
    func settings(for session: String, in cwd: String) -> [String] {
        guard queues.queues[session] != nil else { return [] }
        return (try? LaunchSettings.adding(LaunchSettings.whenQueued, to: [], in: cwd, file: URL(fileURLWithPath: "/dev/null"))) ?? []
    }

    /// Whether the queue's editor in front took the key.
    public func queueKey(_ key: QueueKey) -> Bool {
        guard case .queue(let id) = route, let ref = session(id: queues.current(of: id)) ?? session(id: id) else { return false }
        switch key {
        case .up: queues.moveFocus(by: -1, in: ref)
        case .down: queues.moveFocus(by: 1, in: ref)
        case .toggle:
            guard let focus = queues.focus else { return false }
            queues.toggle(focus, in: ref)
        case .raise, .lower:
            guard let focus = queues.focus else { return false }
            queues.shift(focus, by: key == .raise ? -1 : 1, in: ref)
        }
        return true
    }
}
