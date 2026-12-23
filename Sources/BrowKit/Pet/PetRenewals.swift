// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Foundation
import GroveCore

/// One limit of one visible account, for the moment it renews: the 5-hour one, the weekly one and the
/// weekly one of a model. `PetAccount` has the first two for the appetite; this has all three, and what
/// the show needs: the account's colour in the panel and the model's name.
public struct PetLimitWindow: Sendable, Equatable {
    public var account: String
    /// The account's place in the panel, the key of the calendar's palette (`CalendarView.color`).
    public var color: Int
    public var kind: PetLimitKind
    public var model: String?
    public var used: Double
    public var resetAt: Date
}

extension PetLimitWindow {
    /// Every dated window of the panel's rows. One without a reset instant has not started, so there is
    /// nothing of it to renew.
    public static func all(rows: [AccountRow]) -> [PetLimitWindow] {
        rows.enumerated().flatMap { index, row -> [PetLimitWindow] in
            guard let snapshot = row.snapshot else { return [] }
            func window(_ kind: PetLimitKind, _ captured: CapturedWindow?, model: String? = nil) -> PetLimitWindow? {
                guard let captured, let reset = RateLimitModel.resetInstant(captured.resetsAt) else { return nil }
                return PetLimitWindow(account: row.id, color: index, kind: kind, model: model,
                                      used: captured.usedPercentage, resetAt: reset)
            }
            return [window(.weekly, snapshot.sevenDay), window(.fiveHour, snapshot.fiveHour),
                    window(.weeklyModel, snapshot.weeklyScoped, model: snapshot.weeklyScopedModel ?? "model")]
                .compactMap { $0 }
        }
    }
}

/// Watches every limit's period and says once when it is over, whoever notices first: the clock at the
/// reset instant, or a reading of the next period (a reset that came early, or one the Mac slept
/// through). Kept in `pet.json`, so a restart across a reset neither loses the show nor repeats it.
public struct PetRenewals: Codable, Sendable, Equatable {
    struct Period: Codable, Sendable, Equatable {
        var account: String
        var color: Int
        var kind: PetLimitKind
        var model: String?
        var used: Double
        var resetAt: Date
        /// Its end has been told, or was already past when it was first seen.
        var over: Bool
    }

    /// A limit that renewed, for the show and the panel's line.
    public struct Renewed: Codable, Sendable, Equatable {
        public var account: String
        public var color: Int
        public var kind: PetLimitKind
        public var model: String?
        public var at: Date
    }

    /// What one set of readings brought.
    struct News: Equatable {
        var renewed: [Renewed] = []
        /// The accounts' colours whose weekly or 5-hour limit has just been used up.
        var filled: [Int] = []
    }

    private(set) var periods: [String: Period] = [:]
    /// Renewed and not shown yet.
    var untold: [Renewed] = []

    public init() {}

    mutating func take(_ windows: [PetLimitWindow], now: Date) -> News {
        var news = News()
        var seen: Set<String> = []
        for window in windows {
            let key = "\(window.account)#\(window.kind.rawValue)"
            seen.insert(key)
            let fresh = Period(account: window.account, color: window.color, kind: window.kind, model: window.model,
                               used: window.used, resetAt: window.resetAt, over: window.resetAt <= now)
            guard var period = periods[key] else {
                periods[key] = fresh
                continue
            }
            if abs(window.resetAt.timeIntervalSince(period.resetAt)) <= PetTuning.Food.samePeriod {
                if period.used < PetTuning.Feelings.full, window.used >= PetTuning.Feelings.full,
                   !period.over, window.kind != .weeklyModel, !news.filled.contains(window.color) {
                    news.filled.append(window.color)
                }
                period.used = max(period.used, window.used)
                period.color = window.color
                period.model = window.model
                periods[key] = period
            } else if window.resetAt > period.resetAt {
                // The next period, before the clock said so: an early reset.
                if !period.over { news.renewed += Self.end(period, at: min(now, period.resetAt)) }
                periods[key] = fresh
            }
        }
        // An account hidden or gone: nobody waits for its limits.
        periods = periods.filter { seen.contains($0.key) }
        return news
    }

    /// The periods over by `now`, each told once.
    mutating func elapse(now: Date) -> [Renewed] {
        let due = periods.filter { !$0.value.over && $0.value.resetAt <= now }
        for key in due.keys { periods[key]?.over = true }
        return due.values.sorted { ($0.resetAt, $0.color) < ($1.resetAt, $1.color) }.flatMap { Self.end($0, at: $0.resetAt) }
    }

    /// A show too late to be about anything is let go.
    mutating func forgetStale(now: Date) {
        untold.removeAll {
            now.timeIntervalSince($0.at) >= ($0.kind == .fiveHour ? PetTuning.Renewal.fiveHourWaits : PetTuning.Renewal.weeklyWaits)
        }
    }

    private static func end(_ period: Period, at: Date) -> [Renewed] {
        let from = period.kind == .fiveHour ? PetTuning.Renewal.fiveHourFrom : PetTuning.Renewal.weeklyFrom
        guard period.used >= from else { return [] }
        return [Renewed(account: period.account, color: period.color, kind: period.kind, model: period.model, at: at)]
    }

    /// The next reset, or the next time to look forward to a weekly one.
    func next(after now: Date) -> Date? {
        (periods.values.filter { !$0.over }.map(\.resetAt) + anticipations.map(\.at)).filter { $0 > now }.min()
    }

    /// When the pet looks forward to a weekly reset, and in which colour.
    var anticipations: [(at: Date, color: Int)] {
        periods.values.filter { !$0.over && $0.kind == .weekly && $0.used >= PetTuning.Renewal.lookForwardFrom }
            .flatMap { period in
                PetTuning.Renewal.lookForwardAt.map { (period.resetAt.addingTimeInterval(-$0), period.color) }
            }
    }
}
