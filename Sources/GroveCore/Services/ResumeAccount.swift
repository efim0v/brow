// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Foundation

extension AccountQueue {
    /// The account a closed conversation opens on. Its own (`own`) as long as that has room for
    /// the models the conversation uses; then the next one of its queue; without a queue the one
    /// of `offered` with the most room, by the limit nearest its end, the first of equals.
    ///
    /// Its own too when nobody has room, and when nothing is known of its own limits: a number
    /// that was never read is no reason to leave. `blocked`: accounts where Claude Code would
    /// stop at a question first.
    public static func toResume(own: String, queue: AccountQueue?, offered: [String], readings: [String: Reading],
                                models: Set<ModelFamily>, blocked: Set<String> = [], now: Date,
                                threshold: Double = threshold) -> String {
        let own = key(own)
        let known = Dictionary(readings.map { (key($0.key), $0.value) }) { first, _ in first }
        guard let reading = known[own], !reading.isSignedIn || reading.isFull(for: models, now: now, threshold: threshold) else { return own }
        let blocked = Set(blocked.map(key))
        let open = known.filter { !blocked.contains($0.key) }
        if let queue, !queue.accounts.isEmpty {
            let next = next(for: queue, current: own, readings: open, models: models, now: now, threshold: threshold)
            if case .move(let account) = next { return account }
            return own
        }
        let ready = offered.map(key).compactMap { account -> (account: String, used: Double)? in
            guard account != own, let reading = open[account], reading.isSignedIn, !reading.windows.isEmpty,
                  !reading.isFull(for: models, now: now, threshold: threshold) else { return nil }
            return (account, reading.tightest(for: models, now: now))
        }
        // `min` keeps the first of equals.
        return ready.min { $0.used < $1.used }?.account ?? own
    }
}

extension AccountQueue.Reading {
    /// The windows that count for a conversation on these models, less those whose reset has
    /// passed: they hold nothing any more.
    private func counting(for models: Set<ModelFamily>, now: Date) -> [Window] {
        windows.filter { window in
            if case .model(let family) = window.kind, !models.contains(family) { return false }
            return window.resetsAt.map { $0 > now } ?? true
        }
    }

    /// The ones that are as good as reached.
    func full(for models: Set<ModelFamily>, now: Date, threshold: Double) -> [Window] {
        counting(for: models, now: now).filter { $0.used >= threshold }
    }

    /// No room.
    public func isFull(for models: Set<ModelFamily>, now: Date, threshold: Double = AccountQueue.threshold) -> Bool {
        !full(for: models, now: now, threshold: threshold).isEmpty
    }

    /// How much is used of the limit nearest its end, in per cent.
    func tightest(for models: Set<ModelFamily>, now: Date) -> Double {
        counting(for: models, now: now).map(\.used).max() ?? 0
    }
}
