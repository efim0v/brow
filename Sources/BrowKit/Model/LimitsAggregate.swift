// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Foundation
import GroveCore

public enum Severity: Sendable, Equatable { case ok, warning, critical }

/// What one ear shows: a used-percentage, an optional model initial (right ear
/// only, when it shows the model-scoped weekly window) and flags.
public struct EarReadout: Sendable, Equatable {
    public let usedPercentage: Double
    public let modelInitial: String?
    public let severity: Severity
    public let stale: Bool
    /// A word under the figure, where it is not the one that ear shows by default: "week" in
    /// the left ear when no account has a 5-hour limit.
    public var caption: String?
}

/// Tier-weighted aggregate over the visible accounts that have a reading, computed
/// the same way Grove's "Overall" is (`RateLimitModel.aggregateRemaining`), expressed
/// as used %.
public struct LimitsAggregate: Sendable, Equatable {
    /// nil when no visible account with a reading has a 5-hour limit: there is no such
    /// figure then, which is not 0 % used. An account without the limit stays out of it.
    public let fiveHour: Double?
    public let weekly: Double
    public let weeklyScoped: ScopedWeekly?
    public let stale: Bool
    /// True when at least one visible account has a snapshot. `stale` cannot stand in
    /// for it: a three-day-old capture and no capture at all are both stale, but only
    /// one of them has a percentage worth printing (spec, "never a fabricated 0 %").
    public let hasData: Bool
    /// The 5-hour figure; the weekly one when there is no 5-hour figure.
    public let leftEar: EarReadout
    /// The stricter of the weekly figure and the model's. With the weekly figure on the left
    /// it is the model's, or nil, and that ear is empty: the same number twice says nothing.
    public let rightEar: EarReadout?

    public struct ScopedWeekly: Sendable, Equatable {
        public let percentage: Double
        public let model: String
    }

    public static func severity(_ used: Double) -> Severity {
        used >= 90 ? .critical : used >= 70 ? .warning : .ok
    }

    public static func compute(accounts: [DiscoveredAccount], snapshots: [String: LimitSnapshot],
                               now: Date) -> LimitsAggregate {
        func used(_ kind: LimitWindowKind, _ pick: (LimitSnapshot) -> CapturedWindow?) -> Double? {
            var contributors: [RateLimitModel.AccountWindow] = []
            for account in accounts {
                // An account with no reading at all (just added, Keychain item withheld,
                // every fetch failed) has nothing to say about its load. Read as 0 % used
                // at its tier's weight, an Ultra with no reading took a Pro at 90 % down
                // to 4 %. It stays out of the numbers; `stale` still flags it.
                guard let snapshot = snapshots[account.organizationUuid] else { continue }
                let window = pick(snapshot)
                if window == nil && kind == .weeklyScoped { continue }
                if kind == .fiveHour && snapshot.noFiveHourLimit { continue }
                // A reading without the window ("not started") is 0 % used.
                contributors.append(.init(tier: account.tier, usedPercentage: window?.usedPercentage ?? 0))
            }
            guard !contributors.isEmpty else { return nil }
            return 100 * (1 - RateLimitModel.aggregateRemaining(contributors, window: kind).fraction)
        }
        let hasData = accounts.contains { snapshots[$0.organizationUuid] != nil }
        let five = used(.fiveHour, { $0.fiveHour }) ?? (hasData ? nil : 0)
        let weekly = used(.weekly, { $0.sevenDay }) ?? 0
        var scoped: ScopedWeekly?
        if let pct = used(.weeklyScoped, { $0.weeklyScoped }) {
            let newest = accounts.compactMap { snapshots[$0.organizationUuid] }
                .filter { $0.weeklyScoped != nil && $0.weeklyScopedModel != nil }
                .max { $0.fetchedAt < $1.fetchedAt }
            scoped = ScopedWeekly(percentage: pct, model: newest?.weeklyScopedModel ?? "Model")
        }
        let stale = accounts.isEmpty || accounts.contains { account in
            guard let snap = snapshots[account.organizationUuid] else { return true }
            return snap.isStale(now: now)
        }
        func ear(_ used: Double, _ initial: String? = nil) -> EarReadout {
            EarReadout(usedPercentage: used, modelInitial: initial, severity: severity(used), stale: stale)
        }
        let model = scoped.map { ear($0.percentage, $0.model.first.map(String.init)) }
        let left: EarReadout, right: EarReadout?
        if let five {
            left = ear(five)
            right = model.flatMap { $0.usedPercentage > weekly ? $0 : nil } ?? ear(weekly)
        } else {
            left = EarReadout(usedPercentage: weekly, modelInitial: nil, severity: severity(weekly), stale: stale,
                              caption: "week")
            right = model
        }
        return LimitsAggregate(fiveHour: five, weekly: weekly, weeklyScoped: scoped, stale: stale,
                               hasData: hasData, leftEar: left, rightEar: right)
    }
}
