// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Foundation

/// The windows a plan is limited by: five hours, the week, and the week of one model
/// (Fable, Opus).
public enum LimitWindowKind: String, Sendable, CaseIterable { case fiveHour, weekly, weeklyScoped }

/// Tier-weighted rate-limit math (spec §C.3). Pure: every time-dependent value
/// takes an injected `now` (no Date()). The single tier->weight table lives here.
public enum RateLimitModel {
    public struct Weight: Sendable, Equatable {
        public let value: Double
        public let isUnknown: Bool
    }

    /// What a plan allows in each window, as a multiple of Pro.
    struct Capacity: Sendable, Equatable {
        let fiveHour: Double
        /// The week, and the week of one model: a share of the plan's own week.
        let weekly: Double
    }

    /// organizationRateLimitTier -> relative capacity. The ONE place to maintain these
    /// numbers (spec §C.3 open item). The ids kept their old names when the plans were
    /// renamed, so no number is read off them: `max_20x` is Ultra, 10 times Pro every week.
    ///
    /// Its 20 for five hours is the old session multiplier. Anthropic does not publish the
    /// size of the temporary 5-hour limit an unverified Ultra account has; a verified one
    /// has none, and is left out of the 5-hour figures (`LimitSnapshot.noFiveHourLimit`).
    static let capacities: [String: Capacity] = [
        "default_claude_max_20x": Capacity(fiveHour: 20, weekly: 10),
        "default_claude_max_5x": Capacity(fiveHour: 5, weekly: 5),
        "default_claude_pro": Capacity(fiveHour: 1, weekly: 1),
    ]

    /// Unknown/nil -> 1, flagged.
    public static func weight(forTier tier: String?, window: LimitWindowKind) -> Weight {
        guard let tier, let capacity = capacities[tier] else { return Weight(value: 1, isUnknown: true) }
        return Weight(value: window == .fiveHour ? capacity.fiveHour : capacity.weekly, isUnknown: false)
    }

    // MARK: - Reset instants

    /// A window's reset instant, to the nearest minute. The endpoint dates a reset a
    /// fraction of a second BEFORE the boundary it means (`18:59:59.641069+00:00` for a
    /// window claude.ai itself shows as 7 PM), and one account's Weekly and Fable windows
    /// can differ by that fraction.
    public static func resetInstant(_ resetsAt: String?) -> Date? {
        guard let raw = resetsAt, let reset = gitISODate(raw) else { return nil }
        return Date(timeIntervalSince1970: (reset.timeIntervalSince1970 / 60).rounded() * 60)
    }

    /// Two reset instants this close are one period's; two periods, even 5-hour ones, are
    /// never this close.
    public static let samePeriod: TimeInterval = 600

    /// Whether two readings are of one period. Compared as instants: the endpoint writes
    /// `…:59.64+00:00` and the status line `…:00Z` for the same reset. Two windows without a
    /// date, neither started, are the same one.
    public static func samePeriod(_ a: String?, _ b: String?) -> Bool {
        switch (resetInstant(a), resetInstant(b)) {
        case let (x?, y?): return abs(x.timeIntervalSince(y)) <= samePeriod
        case (nil, nil): return true
        default: return false
        }
    }

    /// One window's derived status. remainingFraction = 1 - used%/100.
    public struct WindowStatus: Sendable, Equatable {
        public let usedPercentage: Double
        public let remainingFraction: Double
        public let resetsIn: TimeInterval?   // nil when resets_at absent/unparseable
        public let isExpired: Bool           // resets_at already in the past
    }

    public static func window(usedPercentage: Double, resetsAt: String?, now: Date) -> WindowStatus {
        let remainingFraction = max(0, 1 - usedPercentage / 100)
        let resetDate = resetsAt.flatMap(gitISODate)
        let resetsIn = resetDate.map { $0.timeIntervalSince(now) }
        let isExpired = resetDate.map { $0 <= now } ?? false
        return WindowStatus(usedPercentage: usedPercentage,
                            remainingFraction: remainingFraction,
                            resetsIn: resetsIn,
                            isExpired: isExpired)
    }

    /// One account's contribution to an aggregate window.
    public struct AccountWindow: Sendable, Equatable {
        public let tier: String?
        public let usedPercentage: Double
        public init(tier: String?, usedPercentage: Double) {
            self.tier = tier; self.usedPercentage = usedPercentage
        }
    }

    public struct Aggregate: Sendable, Equatable {
        public let remaining: Double
        public let total: Double
        public var fraction: Double { total == 0 ? 0 : remaining / total }
        // Public init so cross-module callers/tests (e.g. AggregateBadge's no-data
        // grade, FIX I4) can construct an Aggregate directly.
        public init(remaining: Double, total: Double) {
            self.remaining = remaining
            self.total = total
        }
    }

    /// Aggregate remaining = Σ weight·(1 − used%/100); total = Σ weight (spec §C.3), each
    /// account weighing what its plan allows in `window`.
    public static func aggregateRemaining(_ accounts: [AccountWindow], window: LimitWindowKind) -> Aggregate {
        var remaining = 0.0
        var total = 0.0
        for account in accounts {
            let w = weight(forTier: account.tier, window: window).value
            remaining += w * max(0, 1 - account.usedPercentage / 100)
            total += w
        }
        return Aggregate(remaining: remaining, total: total)
    }
}
