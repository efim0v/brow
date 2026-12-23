// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Foundation
import GroveCore

/// One account's use of its 5-hour and weekly limits as the host app last read them —
/// Brow's notch — for the account pickers: "which account has room" next to "move the
/// work there". The engine itself never fetches a limit.
public struct AccountLimits: Equatable, Sendable {
    /// Percent used, 0…100; nil when the window is not known.
    public var fiveHour: Double?
    public var weekly: Double?
    /// The reading is older than the host calls fresh.
    public var stale: Bool
    /// When each window resets; nil when it has not started.
    public var fiveHourResetsAt: Date?
    public var weeklyResetsAt: Date?
    /// The account has no 5-hour limit: `fiveHour` is nil because there is nothing to know.
    public var noFiveHourLimit: Bool
    /// The models that have a week of their own, the active one first.
    public var scoped: [Scoped]
    /// When the two windows were read.
    public var readAt: Date?
    /// The account's usage credits; nil when nothing says.
    public var credits: UsageCredits?
    /// nil: the host does not know when it ends.
    public var signIn: SignIn?

    /// The end of an account's sign-in: a session on it stops there, whatever room it has.
    public struct SignIn: Equatable, Sendable {
        public var endsAt: Date
        /// What signs in again, for any terminal.
        public var command: String

        public init(endsAt: Date, command: String) {
            self.endsAt = endsAt
            self.command = command
        }

        /// From two days before: "sign in again by Thursday", with the time once a day has to do,
        /// or when it is over before the day begins. nil: there is time.
        public func words(now: Date, timeZone: TimeZone = .current) -> String? {
            let left = endsAt.timeIntervalSince(now)
            guard left < ClaudeToken.signInNotice else { return nil }
            guard left > 0 else { return "sign in again" }
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = timeZone
            let isDay = left > 86_400 && calendar.component(.hour, from: endsAt) >= 6
            return "sign in again by " + (isDay ? DateFormats.text(endsAt, "EEEE", timeZone: timeZone) : QueueClock.time(endsAt, now: now, timeZone: timeZone))
        }
    }

    /// One model's week.
    public struct Scoped: Equatable, Sendable {
        /// The model as Anthropic names it ("Fable"); nil when it did not say.
        public var model: String?
        public var used: Double
        public var resetsAt: Date?
        /// Its own: a status-line capture dates the other windows and never brings this one.
        public var readAt: Date

        public init(model: String?, used: Double, resetsAt: Date?, readAt: Date) {
            self.model = model
            self.used = used
            self.resetsAt = resetsAt
            self.readAt = readAt
        }
    }

    public init(fiveHour: Double?, weekly: Double?, stale: Bool, fiveHourResetsAt: Date? = nil,
                weeklyResetsAt: Date? = nil, noFiveHourLimit: Bool = false, scoped: [Scoped] = [],
                readAt: Date? = nil, credits: UsageCredits? = nil, signIn: SignIn? = nil) {
        self.fiveHour = fiveHour
        self.weekly = weekly
        self.stale = stale
        self.fiveHourResetsAt = fiveHourResetsAt
        self.weeklyResetsAt = weeklyResetsAt
        self.noFiveHourLimit = noFiveHourLimit
        self.scoped = scoped
        self.readAt = readAt
        self.credits = credits
        self.signIn = signIn
    }

    /// "5h 42% · week 61%", with "· old" when the reading is stale; nil when neither
    /// window is known.
    public var label: String? {
        let parts = [fiveHour.map { "5h \(Self.percent($0))" }, weekly.map { "week \(Self.percent($0))" }]
            .compactMap { $0 }
        guard !parts.isEmpty else { return nil }
        return parts.joined(separator: " · ") + (stale ? " · old" : "")
    }

    static func percent(_ used: Double) -> String { "\(Int(min(max(used, 0), 100).rounded()))%" }
}

/// One account as the host app shows it — Brow's notch and Settings › Accounts — so
/// Workspaces calls it the same: the name the user gave it there (else its email) and
/// its plan as the notch writes it ("Ultra"), not Grove's own account name and the
/// raw tier id.
public struct AccountLabel: Equatable, Sendable {
    public var name: String
    /// nil when the host does not know the plan.
    public var plan: String?

    public init(name: String, plan: String?) {
        self.name = name
        self.plan = plan
    }
}

/// Where the account pickers get those numbers, and the names: the app hosting the
/// engine. Both are joined to an account by its config folders.
@MainActor
public protocol AccountLimitsProviding: AnyObject {
    /// The limits of the account that owns any of `dirs` (its config folder or an alias).
    func limits(forConfigDirs dirs: [String]) -> AccountLimits?
    /// What the host calls the account that owns any of `dirs`; nil when it does not know
    /// the account. A provider without names leaves Grove's own.
    func label(forConfigDirs dirs: [String]) -> AccountLabel?
    /// Whether the account's login is dead, so that no session can start as it.
    func isSignedOut(forConfigDirs dirs: [String]) -> Bool
    /// Whether the account goes on for money once it is full; nil when nothing says.
    func credits(forConfigDirs dirs: [String]) -> AccountQueue.Reading.Credits?
}

public extension AccountLimitsProviding {
    func label(forConfigDirs dirs: [String]) -> AccountLabel? { nil }
    func isSignedOut(forConfigDirs dirs: [String]) -> Bool { false }
    func credits(forConfigDirs dirs: [String]) -> AccountQueue.Reading.Credits? { limits(forConfigDirs: dirs)?.credits?.state }

    /// What `account`, one of Grove's `accounts`, is called: the host's name for it, else
    /// Grove's own. Two of Grove's accounts can get one name from the host — two folders of
    /// an organisation the notch shows as one account — and would then read alike in every
    /// picker. Only the first keeps the host's name, as Settings › Accounts gives the
    /// notch's card the first; the others keep Grove's own names, which tell them apart.
    func displayName(for account: AccountConfig, among accounts: [AccountConfig]) -> String {
        func hostName(_ account: AccountConfig) -> String? {
            label(forConfigDirs: account.allConfigDirs.map(expandTilde))?.name
        }
        guard let name = hostName(account) else { return account.name }
        let first = accounts.first { hostName($0) == name }
        return first == nil || first?.name == account.name ? name : account.name
    }
}
