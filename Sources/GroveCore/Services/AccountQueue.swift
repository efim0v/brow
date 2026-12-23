// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Foundation

/// The accounts a conversation may go on under, in the order the user put them in. An
/// account is its config folder, absolute (`AccountQueue.key`).
public struct AccountQueue: Codable, Sendable, Equatable {
    public var accounts: [String]
    /// One more step after the last account: its usage credits. The conversation is not taken
    /// away from there when the account is full, and goes on for money. Brow only lets it: it
    /// never switches credits on and never sets their limit.
    public var endsOnCredits: Bool

    public init(_ accounts: [String], endsOnCredits: Bool = false) {
        var seen: Set<String> = []
        self.accounts = accounts.map(Self.key).filter { seen.insert($0).inserted }
        self.endsOnCredits = endsOnCredits
    }

    /// One spelling for one folder: `~` expanded, no slash at the end.
    public static func key(_ configDir: String) -> String {
        var dir = expandTilde(configDir.trimmingCharacters(in: .whitespacesAndNewlines))
        // In bytes: the characters of a path take longer to count than all the rest, and one
        // drawing of the Projects list asks for thousands of these.
        while dir.utf8.count > 1, dir.utf8.last == UInt8(ascii: "/") { dir.removeLast() }
        return dir
    }

    /// At this much of a window an account is as good as full: a turn begun there would not
    /// be finished.
    public static let threshold: Double = 95
    /// Nothing is left of the limit: a turn fails.
    public static let empty: Double = 100

    /// An account whose sign-in ends sooner than this comes after the others: a conversation that
    /// went there would stop in the middle of the night.
    public static let signInMargin: TimeInterval = 12 * 3600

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

        /// Whether an account goes on for money once it is full.
        public enum Credits: Sendable, Equatable {
            case off
            case on
            /// On, and the limit the user set for them is reached. nil: until when is not known.
            case spent(until: Date?)
        }

        public let isSignedIn: Bool
        /// Empty: never read. An account without a five-hour limit simply has no such window.
        public let windows: [Window]
        /// nil: the answer with the limits does not say.
        public let credits: Credits?
        /// When the account has to sign in again; nil: not known.
        public let signInEndsAt: Date?

        public init(isSignedIn: Bool = true, windows: [Window], credits: Credits? = nil, signInEndsAt: Date? = nil) {
            self.isSignedIn = isSignedIn
            self.windows = windows
            self.credits = credits
            self.signInEndsAt = signInEndsAt
        }

        func signInEndsSoon(_ now: Date) -> Bool { signInEndsAt.map { $0 < now.addingTimeInterval(AccountQueue.signInMargin) } ?? false }

        /// Whether a full account can be gone on with for money. nil: nothing is known.
        func hasCredits(at now: Date) -> Bool? {
            switch credits {
            case nil: return nil
            case .on: return true
            case .off: return false
            case .spent(let until): return until.map { $0 <= now } ?? false
            }
        }
    }

    public enum Decision: Sendable, Equatable {
        /// Go on under this account.
        case move(String)
        /// Stay, full as the account is: this is the queue's last one, and its usage credits
        /// are the step after it.
        case spendCredits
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
    /// One whose sign-in is about to end (`signInMargin`) is taken only when no other has room.
    ///
    /// With `endsOnCredits` a conversation on the last account stays there when its credits are
    /// on. One that is elsewhere, with no room in any account, goes to the last one for them.
    /// Credits of which nothing is known are the user's word against no other: a conversation that
    /// is there already stays when no account has room, and none is moved into a full account
    /// for them. If they were off, it would stand still there, and the first reset pass it by.
    public static func next(for queue: AccountQueue, current: String, readings: [String: Reading],
                            models: Set<ModelFamily>, now: Date, threshold: Double = threshold) -> Decision {
        guard !queue.accounts.isEmpty else { return .nobody(.noQueue) }
        let current = key(current)
        let place = queue.accounts.firstIndex(of: current).map { $0 + 1 } ?? 0
        let others = (queue.accounts[place...] + queue.accounts[..<place]).filter { $0 != current }
        guard !others.isEmpty || queue.endsOnCredits else { return .nobody(.onlyThisAccount) }
        let known = Dictionary(readings.map { (key($0.key), $0.value) }) { first, _ in first }
        let credits = queue.endsOnCredits ? known[queue.accounts.last!].flatMap { $0.hasCredits(at: now) } : false
        if credits == true, current == queue.accounts.last { return .spendCredits }

        var isFull = false
        var first: (account: String, date: Date)?
        let ending = others.filter { known[$0]?.signInEndsSoon(now) == true }
        for account in others.filter({ !ending.contains($0) }) + ending + [current] {
            guard let reading = known[account], reading.isSignedIn, !reading.windows.isEmpty else { continue }
            let full = reading.full(for: models, now: now, threshold: threshold)
            if full.isEmpty {
                if account == current { continue }
                return .move(account)
            }
            isFull = isFull || account != current
            // Room only once the last of its full windows has reset.
            let resets = full.compactMap(\.resetsAt)
            guard resets.count == full.count, let free = resets.max() else { continue }
            // At the same moment as another, the account it is on: nothing has to be moved.
            if first.map({ free < $0.date || (free == $0.date && account == current) }) ?? true { first = (account, free) }
        }
        if credits == nil, current == queue.accounts.last { return .spendCredits }
        if credits == true, let last = queue.accounts.last, known[last]?.isSignedIn == true { return .move(last) }
        if let first { return .wait(until: first.date, account: first.account) }
        return .nobody(isFull ? .noResetKnown : others.isEmpty ? .onlyThisAccount : .unknown)
    }

    /// The accounts whose usage credits are on though the queue does not end there. Worth a
    /// warning: a turn that fills such an account goes on for money before the conversation
    /// leaves it.
    public func spendsCreditsEarly(_ readings: [String: Reading]) -> [String] {
        let known = Dictionary(readings.map { (Self.key($0.key), $0.value) }) { first, _ in first }
        return (endsOnCredits ? accounts.dropLast() : accounts[...]).filter { account in
            switch known[account]?.credits {
            case .on, .spent: return true
            case .off, nil: return false
            }
        }
    }
}

/// The queues on disk: one for each conversation that has one, under the session it goes on
/// as. A move takes the queue along (`follow`); nothing else does, so a branch the user makes by
/// hand starts without one.
public struct AccountQueueStore: Sendable {
    private let file: URL
    /// A queue nobody has touched for this long is dropped at the next change: its
    /// conversation is over.
    static let keep: TimeInterval = 180 * 24 * 3600

    public init(folders: SessionFolders) { file = folders.queues }

    public func queue(for session: String) -> AccountQueue? { Self.queue(in: entries(in: load())[session]) }

    /// Every queue there is, by session.
    public func all() -> [String: AccountQueue] { entries(in: load()).compactMapValues(Self.queue) }

    /// nil, or a queue of no accounts, takes the queue away.
    public func set(_ queue: AccountQueue?, for session: String, now: Date = Date()) throws {
        try change(now: now) { entries in
            entries[session] = queue.flatMap { $0.accounts.isEmpty ? nil : Self.entry($0, now: now) }
        }
    }

    private static func entry(_ queue: AccountQueue, now: Date) -> [String: Any] {
        var entry: [String: Any] = ["accounts": queue.accounts, "at": now.timeIntervalSince1970]
        if queue.endsOnCredits { entry["credits"] = true }
        return entry
    }

    /// Changes a session's queue as it stands on disk at this moment, whoever wrote it last, and
    /// answers with what it is now.
    @discardableResult
    public func update(_ session: String, now: Date = Date(), _ body: (AccountQueue?) -> AccountQueue?) throws -> AccountQueue? {
        var result: AccountQueue?
        try change(now: now) { entries in
            let old = Self.queue(in: entries[session])
            let new = body(old)
            result = new?.accounts.isEmpty == true ? nil : new
            if result != old { entries[session] = result.map { Self.entry($0, now: now) } }
        }
        return result
    }

    /// `old` goes on as `new`: so does its queue, unless `new` has been given one already.
    func follow(from old: String, to new: String, now: Date = Date()) throws {
        guard queue(for: old) != nil else { return }
        try change(now: now) { entries in
            guard var entry = entries.removeValue(forKey: old) else { return }
            entry["at"] = now.timeIntervalSince1970
            if entries[new] == nil { entries[new] = entry }
        }
    }

    private static func queue(in entry: [String: Any]?) -> AccountQueue? {
        (entry?["accounts"] as? [String]).map { AccountQueue($0, endsOnCredits: entry?["credits"] as? Bool ?? false) }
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
