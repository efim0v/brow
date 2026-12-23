// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Foundation

extension AccountQueue.Reading {
    /// The limits of the account in `configDir` as Brow last read them; nil when it is not signed
    /// in to claude.ai. No windows: never read.
    public static func last(configDir: String, context: McpContext = McpContext()) -> AccountQueue.Reading? {
        guard let reading = McpReading.of(configDir: configDir, context: context) else { return nil }
        return AccountQueue.Reading(windows: reading.limits.compactMap { limit in
            let kind: Window.Kind
            if let model = limit.model {
                guard let family = ModelFamily(model) else { return nil }
                kind = .model(family)
            } else {
                kind = limit.name == "week" ? .week : .fiveHour
            }
            return Window(kind, used: limit.used, resetsAt: limit.resetsAt)
        }, credits: reading.credits?.state)
    }
}

extension AccountQueueStore {
    /// Where a session goes next, by its queue and what Brow last read of the accounts in it.
    /// nil: it has no queue.
    public func decision(for session: RegisteredSession, context: McpContext = McpContext()) -> AccountQueue.Decision? {
        let path = "\(AccountQueue.key(session.configDir))/projects/\(ClaudeService.mangle(session.cwd))/\(session.sessionId).jsonl"
        return decision(for: session.sessionId, current: session.configDir, transcript: path, reach: .near, context: context)
    }

    /// The same for any conversation, running or not: under the account at `current`, as
    /// `transcript`. `readings`: the limits of its accounts, when the caller knows better than what
    /// Brow last read.
    public func decision(for session: String, current: String, transcript: String, reach: TranscriptMessages.Reach = .far,
                         readings: [String: AccountQueue.Reading]? = nil, context: McpContext = McpContext()) -> AccountQueue.Decision? {
        guard let queue = queue(for: session) else { return nil }
        let models = Set([TranscriptTail.preview(path: transcript, reach: reach)?.model.flatMap(ModelFamily.init)].compactMap { $0 })
        return AccountQueue.next(for: queue, current: current, readings: readings ?? self.readings(for: queue, context: context),
                                 models: models, now: context.now())
    }

    /// What Brow last read of the accounts in `queue`, by config folder.
    public func readings(for queue: AccountQueue, context: McpContext = McpContext()) -> [String: AccountQueue.Reading] {
        queue.accounts.reduce(into: [:]) { $0[$1] = AccountQueue.Reading.last(configDir: $1, context: context) }
    }

    /// For the `limits` tool: the account the calling session goes to next, or waits for.
    public func next(for caller: McpCaller, context: McpContext) -> String? {
        switch caller.session.flatMap({ decision(for: $0, context: context) }) {
        case .move(let account): return account
        case .wait(_, let account): return account == AccountQueue.key(caller.configDir) ? nil : account
        case .spendCredits, .nobody, nil: return nil
        }
    }
}
