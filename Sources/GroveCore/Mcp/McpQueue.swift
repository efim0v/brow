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
        })
    }
}

extension AccountQueueStore {
    /// Where a session goes next, by its queue and what Brow last read of the accounts in it.
    /// nil: it has no queue.
    public func decision(for session: RegisteredSession, context: McpContext = McpContext()) -> AccountQueue.Decision? {
        guard let queue = queue(for: session.sessionId) else { return nil }
        let readings = queue.accounts.reduce(into: [String: AccountQueue.Reading]()) {
            $0[$1] = AccountQueue.Reading.last(configDir: $1, context: context)
        }
        let path = "\(AccountQueue.key(session.configDir))/projects/\(ClaudeService.mangle(session.cwd))/\(session.sessionId).jsonl"
        let models = Set([TranscriptTail.preview(path: path, reach: .near)?.model.flatMap(ModelFamily.init)].compactMap { $0 })
        return AccountQueue.next(for: queue, current: session.configDir, readings: readings, models: models, now: context.now())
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
