// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Foundation

extension AccountQueue {
    /// The account a closed conversation opens on. Its own (`own`) as long as that has room for
    /// the models the conversation uses; then the next one of its queue; without a queue the one
    /// of `offered` with the most room, by the limit nearest its end, the first of equals.
    ///
    /// Its own too when nobody has room, and when nothing is known of its own limits: a number
    /// that was never read is no reason to leave. `blocked`: accounts it cannot open on.
    /// `asking`: accounts where Claude Code has a question for the user first; they come after
    /// all that would open at once.
    public static func toResume(own: String, queue: AccountQueue?, offered: [String], readings: [String: Reading],
                                models: Set<ModelFamily>, blocked: Set<String> = [], asking: Set<String> = [], now: Date,
                                threshold: Double = threshold) -> String {
        let own = key(own)
        let known = Dictionary(readings.map { (key($0.key), $0.value) }) { first, _ in first }
        guard let reading = known[own], !reading.isSignedIn || reading.isFull(for: models, now: now, threshold: threshold) else { return own }
        func hasRoom(_ account: String) -> Bool { known[account].map { !$0.isFull(for: models, now: now, threshold: threshold) } ?? false }
        let closed = Set(blocked.map(key)), asking = Set(asking.map(key))
        let open = known.filter { !closed.contains($0.key) }, ready = open.filter { !asking.contains($0.key) }
        if let queue, !queue.accounts.isEmpty {
            func next(_ readings: [String: Reading]) -> String? {
                if case .move(let account) = Self.next(for: queue, current: own, readings: readings, models: models, now: now, threshold: threshold) { return account }
                return nil
            }
            // A question is answered before money is spent.
            return next(ready).flatMap { hasRoom($0) ? $0 : nil } ?? next(open) ?? own
        }
        return mostRoom(offered, but: own, ready, models: models, now: now, threshold: threshold)
            ?? mostRoom(offered, but: own, open, models: models, now: now, threshold: threshold) ?? own
    }

    private static func mostRoom(_ offered: [String], but own: String, _ readings: [String: Reading], models: Set<ModelFamily>, now: Date,
                                 threshold: Double) -> String? {
        let ready = offered.map(key).compactMap { account -> (account: String, order: (Int, Double))? in
            guard account != own, let reading = readings[account], reading.isSignedIn, !reading.windows.isEmpty,
                  !reading.isFull(for: models, now: now, threshold: threshold) else { return nil }
            // One that has to sign in again tonight only when there is no other (`signInMargin`).
            return (account, (reading.signInEndsSoon(now) ? 1 : 0, reading.tightest(for: models, now: now)))
        }
        // `min` keeps the first of equals.
        return ready.min { $0.order < $1.order }?.account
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
