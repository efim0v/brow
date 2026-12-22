// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Foundation

/// The accounts a conversation may go on under, in the order the user put them in. An
/// account is its config folder, absolute (`AccountQueue.key`).
public struct AccountQueue: Codable, Sendable, Equatable {
    public var accounts: [String]

    public init(_ accounts: [String]) {
        var seen: Set<String> = []
        self.accounts = accounts.map(Self.key).filter { seen.insert($0).inserted }
    }

    /// One spelling for one folder: `~` expanded, no slash at the end.
    public static func key(_ configDir: String) -> String {
        var dir = expandTilde(configDir.trimmingCharacters(in: .whitespacesAndNewlines))
        while dir.count > 1, dir.hasSuffix("/") { dir.removeLast() }
        return dir
    }

    /// At this much of a window an account is as good as full: a turn begun there would not
    /// be finished.
    public static let threshold: Double = 95

    // MARK: - What is known of an account

    /// An account's limits, as the caller last read them.
    public struct Reading: Sendable, Equatable {
        public struct Window: Sendable, Equatable {
            public enum Kind: Sendable, Equatable {
                case fiveHour
                /// The week every model counts into.
                case week
                /// The week of one family of models.
                case model(ModelFamily)
            }

            public let kind: Kind
            /// Per cent.
            public let used: Double
            /// nil: not known.
            public let resetsAt: Date?

            public init(_ kind: Kind, used: Double, resetsAt: Date?) {
                self.kind = kind
                self.used = used
                self.resetsAt = resetsAt
            }
        }

        public let isSignedIn: Bool
        /// Empty: never read. An account without a five-hour limit simply has no such window.
        public let windows: [Window]

        public init(isSignedIn: Bool = true, windows: [Window]) {
            self.isSignedIn = isSignedIn
            self.windows = windows
        }
    }

    public enum Decision: Sendable, Equatable {
        /// Go on under this account.
        case move(String)
        /// Every account that could take the conversation is full. This one is the first to
        /// have room again, then; it may be the one the conversation is under.
        case wait(until: Date, account: String)
        case nobody(Reason)

        public enum Reason: Sendable, Equatable {
            /// The queue is empty: this conversation never moves.
            case noQueue
            /// There is no account in it but the one the conversation is under.
            case onlyThisAccount
            /// None of the others is signed in, or none has been read.
            case unknown
            /// All are full, and nothing says until when.
            case noResetKnown
        }
    }

    /// Where the conversation goes next: the account further DOWN the queue that has room, the
    /// first of them; then the ones from the top. The account it is under now is never the
    /// answer, whatever its own limits say, and one the queue does not hold is taken to stand
    /// before the first.
    ///
    /// An account has room when it is signed in, has been read, and every window that counts
    /// for this conversation is under `threshold`. Those are the week, the five hours if the
    /// account has them, and the week of each family in `models`: the ones this session uses.
    /// A window whose reset has passed holds nothing any more, whatever its last number was.
    public static func next(for queue: AccountQueue, current: String, readings: [String: Reading],
                            models: Set<ModelFamily>, now: Date, threshold: Double = threshold) -> Decision {
        guard !queue.accounts.isEmpty else { return .nobody(.noQueue) }
        let current = key(current)
        let place = queue.accounts.firstIndex(of: current).map { $0 + 1 } ?? 0
        let others = (queue.accounts[place...] + queue.accounts[..<place]).filter { $0 != current }
        guard !others.isEmpty else { return .nobody(.onlyThisAccount) }
        let known = Dictionary(readings.map { (key($0.key), $0.value) }) { first, _ in first }

        var isFull = false
        var first: (account: String, date: Date)?
        for account in others + [current] {
            guard let reading = known[account], reading.isSignedIn, !reading.windows.isEmpty else { continue }
            let full = reading.windows.filter { window in
                if case .model(let family) = window.kind, !models.contains(family) { return false }
                return window.used >= threshold && window.resetsAt.map { $0 > now } ?? true
            }
            if full.isEmpty {
                if account == current { continue }
                return .move(account)
            }
            isFull = isFull || account != current
            // Room only once the last of its full windows has reset.
            let resets = full.compactMap(\.resetsAt)
            guard resets.count == full.count, let free = resets.max() else { continue }
            if first.map({ free < $0.date }) ?? true { first = (account, free) }
        }
        if let first { return .wait(until: first.date, account: first.account) }
        return .nobody(isFull ? .noResetKnown : .unknown)
    }
}

/// The queues on disk: one for each conversation that has one, under the id of its first
/// session, so that a queue stays with its conversation through every move.
public struct AccountQueueStore: Sendable {
    private let file: URL
    /// A queue nobody has touched for this long is dropped at the next change: its
    /// conversation is over.
    static let keep: TimeInterval = 180 * 24 * 3600

    public init(folders: SessionFolders) { file = folders.queues }

    public func queue(for lineage: SessionLineage) -> AccountQueue? {
        guard let entry = entries(in: load())[lineage.root], let accounts = entry["accounts"] as? [String] else { return nil }
        return AccountQueue(accounts)
    }

    /// Every queue there is, by the id of its conversation's first session.
    public func all() -> [String: AccountQueue] {
        entries(in: load()).compactMapValues { ($0["accounts"] as? [String]).map(AccountQueue.init) }
    }

    /// nil, or a queue of no accounts, takes the queue away.
    public func set(_ queue: AccountQueue?, for lineage: SessionLineage, now: Date = Date()) throws {
        try change(now: now) { entries in
            guard let queue, !queue.accounts.isEmpty else { entries[lineage.root] = nil; return }
            entries[lineage.root] = ["accounts": queue.accounts, "at": now.timeIntervalSince1970]
        }
    }

    /// Says a queue is in use, so that it is not dropped with old age. A move does.
    func touch(_ lineage: SessionLineage, now: Date = Date()) throws {
        guard queue(for: lineage) != nil else { return }
        try change(now: now) { $0[lineage.root]?["at"] = now.timeIntervalSince1970 }
    }

    private func change(now: Date, _ body: (inout [String: [String: Any]]) -> Void) throws {
        // Another Brow, or the command-line tool, may change another queue at the same moment.
        try HotJSONFile.update(path: file.path, mode: 0o600) { object in
            var entries = entries(in: object).filter { _, entry in
                (entry["at"] as? Double).map { now.timeIntervalSince1970 - $0 < Self.keep } ?? true
            }
            body(&entries)
            var object = object
            object["v"] = 1
            object["queues"] = entries
            return object
        }
    }

    private func load() -> [String: Any] {
        guard let data = FileManager.default.contents(atPath: file.path) else { return [:] }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
    }

    private func entries(in object: [String: Any]) -> [String: [String: Any]] {
        object["queues"] as? [String: [String: Any]] ?? [:]
    }
}
