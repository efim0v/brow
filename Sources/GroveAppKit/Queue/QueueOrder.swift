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

    /// Whether the account stands before the one it runs on: it comes up again only after the others.
    func isBefore(_ account: String) -> Bool {
        guard let place = accounts.firstIndex(where: { $0 == current }), let index = accounts.firstIndex(of: account) else { return false }
        return index < place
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
    /// Nobody has room, and the queue ends on the usage credits of its last account: the session
    /// can go there and go on for money.
    case credits(CreditsStep)
    /// It is there, and goes on for money. `areOn`: the limits say so.
    case spendsCredits(areOn: Bool)
    /// Its account is as good as full, and there is nowhere to go.
    case stuck

    /// `queue` nil: the session has none, and `offered`, every account in the panel's order,
    /// stands in for it, so that the button is there for somebody who never made a queue.
    static func of(queue: AccountQueue?, offered: [String], current: String, isLive: Bool,
                   readings: [String: AccountQueue.Reading], models: Set<ModelFamily>, now: Date) -> QueueAdvice {
        guard isLive, let own = readings[AccountQueue.key(current)], own.isFull(for: models, now: now) else { return .none }
        func next(_ queue: AccountQueue) -> AccountQueue.Decision {
            AccountQueue.next(for: queue, current: current, readings: readings, models: models, now: now)
        }
        let used = queue ?? AccountQueue(offered)
        func credits(_ account: String) -> QueueAdvice {
            var step = CreditsStep(account: account, areOn: readings[account]?.credits == .on)
            if case .wait(let until, let first) = next(AccountQueue(used.accounts)) { (step.firstFree, step.freeAt) = (first, until) }
            return .credits(step)
        }
        // The rule takes no session to an account whose credits nothing is known of; its user may.
        let mayHaveCredits = used.accounts.last.flatMap { last in
            used.endsOnCredits && last != AccountQueue.key(current) && readings[last].map { $0.isSignedIn && $0.credits == nil } == true ? last : nil
        }
        switch next(used) {
        case .move(let account):
            // It names a full account for one reason: the step after it.
            return readings[account]?.isFull(for: models, now: now) == true ? credits(account) : .move(to: account)
        case .wait(let until, let account):
            return mayHaveCredits.map(credits) ?? (queue == nil ? .stuck : .waits(for: account, until: until))
        case .spendCredits: return .spendsCredits(areOn: own.credits == .on)
        case .nobody: return mayHaveCredits.map(credits) ?? .stuck
        }
    }

    /// The same with the accounts called by another name than their folders'.
    func named(_ name: (String) -> String?) -> QueueAdvice {
        switch self {
        case .move(let folder): return name(folder).map { .move(to: $0) } ?? .stuck
        case .waits(let folder, let until): return name(folder).map { .waits(for: $0, until: until) } ?? .stuck
        case .credits(var step):
            guard let account = name(step.account) else { return .stuck }
            step.account = account
            step.firstFree = step.firstFree.flatMap(name)
            return .credits(step)
        case .none, .spendsCredits, .stuck: return self
        }
    }
}

/// The last step of a queue, when it is the only one left.
public struct CreditsStep: Equatable, Sendable {
    public var account: String
    /// The limits say that usage credits are on there; false: they do not say.
    public var areOn: Bool
    /// What waiting comes to instead: the account that has room first, and when.
    public var firstFree: String?
    public var freeAt: Date?
}
