// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Foundation
import GroveCore

/// The accounts of one queue while they are being chosen and put in order, by their names in
/// Grove's config. The editor of a running session and the launch form change the same value.
public struct QueueOrder: Equatable, Sendable {
    /// Used, in this order.
    public private(set) var accounts: [String]
    /// "Usage credits" comes after the last of them.
    public private(set) var endsOnCredits: Bool
    /// The account the session runs on: it can be moved about, not taken out.
    public let current: String?

    public init(_ accounts: [String], endsOnCredits: Bool = false, current: String? = nil) {
        var seen: Set<String> = []
        var accounts = accounts.filter { seen.insert($0).inserted }
        // Where it is stands before what comes next (`AccountQueue.next` counts the same way).
        if let current, !accounts.contains(current) { accounts.insert(current, at: 0) }
        self.accounts = accounts
        self.endsOnCredits = endsOnCredits
        self.current = current
    }

    /// A queue says something only once there is a second step in it.
    public var isQueue: Bool { accounts.count > 1 || (endsOnCredits && !accounts.isEmpty) }

    /// A click on an account: at the end of the queue, or out of it.
    public mutating func toggle(_ account: String) {
        if let index = accounts.firstIndex(of: account) {
            if account != current { accounts.remove(at: index) }
        } else {
            accounts.append(account)
        }
        if accounts.isEmpty { endsOnCredits = false }
    }

    public mutating func toggleCredits() { endsOnCredits = !endsOnCredits && !accounts.isEmpty }

    /// Puts `account` at `index`; the others keep their order around it.
    public mutating func move(_ account: String, to index: Int) {
        guard let from = accounts.firstIndex(of: account) else { return }
        accounts.remove(at: from)
        accounts.insert(account, at: min(max(index, 0), accounts.count))
    }

    /// The accounts after the one it runs on, in the order they come up: down the queue, then
    /// from the top.
    public var upcoming: [String] { Self.upcoming(accounts, after: current) }

    /// The same round of accounts, begun so that it ends on the account `saved` ends on: the form
    /// shows a queue from the account it opens on, and only the last one pays with usage credits.
    func ending(as saved: QueueOrder) -> QueueOrder {
        guard let last = saved.accounts.last(where: accounts.contains), let index = accounts.firstIndex(of: last) else { return self }
        return QueueOrder(Array(accounts[(index + 1)...] + accounts[...index]), endsOnCredits: saved.endsOnCredits, current: current)
    }

    static func upcoming(_ accounts: [String], after current: String?) -> [String] {
        guard let index = accounts.firstIndex(where: { $0 == current }) else { return accounts }
        return Array(accounts[(index + 1)...] + accounts[..<index])
    }
}

/// What Brow has to say about a session's accounts, now.
public enum QueueAdvice: Equatable {
    /// It has room where it is, or is not running.
    case none
    /// Its account is as good as full, and this one has room.
    case move(to: String)
    /// Nobody has room; this account is the first to have some again.
    case waits(for: String, until: Date)
    /// It stays, and goes on for money.
    case spendsCredits
    /// Its account is as good as full, and there is nowhere to go.
    case stuck

    /// `queue` nil: the session has none, and `offered`, every account in the panel's order,
    /// stands in for it, so that the button is there for somebody who never made a queue.
    static func of(queue: AccountQueue?, offered: [String], current: String, isLive: Bool,
                   readings: [String: AccountQueue.Reading], models: Set<ModelFamily>, now: Date) -> QueueAdvice {
        guard isLive, let own = readings[AccountQueue.key(current)], own.isFull(for: models, now: now) else { return .none }
        switch AccountQueue.next(for: queue ?? AccountQueue(offered), current: current, readings: readings, models: models, now: now) {
        case .move(let account): return .move(to: account)
        case .wait(let until, let account): return queue == nil ? .stuck : .waits(for: account, until: until)
        case .spendCredits: return .spendsCredits
        case .nobody: return .stuck
        }
    }
}
