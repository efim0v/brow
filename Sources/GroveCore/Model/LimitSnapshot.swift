// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Foundation

/// One model's week: the endpoint reports a window for each model that has its own.
public struct ScopedLimit: Sendable, Equatable {
    /// The model as Anthropic names it ("Fable"); nil when the reply had none.
    public let model: String?
    public let window: CapturedWindow
    public init(model: String?, window: CapturedWindow) {
        self.model = model
        self.window = window
    }
}

/// One account's last-known limits, dated by the fetch that produced them.
/// Persisted so a relaunch shows real numbers with their real age instead of
/// blanks until the first request returns.
public struct LimitSnapshot: Codable, Sendable, Equatable {
    public static let staleAfter: TimeInterval = 180

    public let organizationUuid: String
    public let fetchedAt: Date
    public let fiveHour: CapturedWindow?
    public let sevenDay: CapturedWindow?
    /// Every model's weekly window, the active one first: that is the one the panel draws.
    public let scoped: [ScopedLimit]
    /// The account has no 5-hour limit at all, which is not a window that has not started.
    /// Only the usage endpoint says so (`OAuthUsage.noFiveHourLimit`); a status-line capture
    /// without the window says nothing.
    public let noFiveHourLimit: Bool
    public var weeklyScoped: CapturedWindow? { scoped.first?.window }
    public var weeklyScopedModel: String? { scoped.first?.model }
    /// When `scoped` was obtained, if not at `fetchedAt`: a statusline capture
    /// refreshes the 5h and weekly windows but carries no model-scoped one, so the
    /// Fable bar keeps the API reading and its own, older, age.
    public let scopedFetchedAt: Date?
    /// The account's usage credits; nil when no reply has said. Only the usage endpoint does.
    public let credits: UsageCredits?

    public init(organizationUuid: String, fetchedAt: Date, fiveHour: CapturedWindow?,
                sevenDay: CapturedWindow?, scoped: [ScopedLimit], scopedFetchedAt: Date? = nil,
                noFiveHourLimit: Bool = false, credits: UsageCredits? = nil) {
        self.organizationUuid = organizationUuid
        self.fetchedAt = fetchedAt
        self.fiveHour = fiveHour
        self.sevenDay = sevenDay
        self.scoped = scoped
        self.scopedFetchedAt = scopedFetchedAt
        self.noFiveHourLimit = noFiveHourLimit && fiveHour == nil
        self.credits = credits
    }

    /// With one model's window at most.
    public init(organizationUuid: String, fetchedAt: Date, fiveHour: CapturedWindow?,
                sevenDay: CapturedWindow?, weeklyScoped: CapturedWindow?, weeklyScopedModel: String?,
                scopedFetchedAt: Date? = nil, noFiveHourLimit: Bool = false) {
        self.init(organizationUuid: organizationUuid, fetchedAt: fetchedAt, fiveHour: fiveHour, sevenDay: sevenDay,
                  scoped: weeklyScoped.map { [ScopedLimit(model: weeklyScopedModel, window: $0)] } ?? [],
                  scopedFetchedAt: scopedFetchedAt, noFiveHourLimit: noFiveHourLimit)
    }

    /// The 5h and weekly windows from a newer statusline capture, the scoped window
    /// kept from this reading with its date. A window the capture lacks is kept too.
    ///
    /// Usage inside one window only ever grows, and the statusline's number is the
    /// header of ONE request — rounded on Anthropic's side and, going by the data,
    /// a step behind the account page and the usage endpoint (97 beside their 98,
    /// then 98 a turn later). So a capture that reads LOWER than what is on screen,
    /// for the same window, keeps the higher figure and only refreshes the date: a
    /// bar that ticks down and back up is a lie about the account. A new window
    /// (`resetsAt` moved on) starts from the capture, whatever it says; an earlier one is
    /// a session that has not heard of the reset yet, and changes nothing. The two sources
    /// write the same reset differently, so the instants are compared, never the text.
    public func merging(_ capture: StatuslineReading) -> LimitSnapshot {
        func settle(_ new: CapturedWindow?, over current: CapturedWindow?) -> CapturedWindow? {
            guard let new else { return current }
            guard let current else { return new }
            if RateLimitModel.samePeriod(current.resetsAt, new.resetsAt) {
                return new.usedPercentage < current.usedPercentage ? current : new
            }
            if let ours = RateLimitModel.resetInstant(current.resetsAt),
               let theirs = RateLimitModel.resetInstant(new.resetsAt), theirs < ours { return current }
            return new
        }
        return LimitSnapshot(organizationUuid: organizationUuid, fetchedAt: capture.readAt,
                             fiveHour: settle(capture.fiveHour, over: fiveHour),
                             sevenDay: settle(capture.sevenDay, over: sevenDay),
                             scoped: scoped, scopedFetchedAt: scoped.isEmpty ? nil : (scopedFetchedAt ?? fetchedAt),
                             noFiveHourLimit: noFiveHourLimit, credits: credits)
    }

    /// A reading with nothing but a statusline capture behind it.
    public init(organizationUuid: String, capture: StatuslineReading) {
        self.init(organizationUuid: organizationUuid, fetchedAt: capture.readAt,
                  fiveHour: capture.fiveHour, sevenDay: capture.sevenDay, scoped: [])
    }

    public func isScopedStale(now: Date) -> Bool {
        now.timeIntervalSince(scopedFetchedAt ?? fetchedAt) > Self.staleAfter
    }

    /// nil when the payload carries none of the windows Brow shows.
    public init?(organizationUuid: String, usage: OAuthUsage, now: Date) {
        func window(_ u: Double?, _ r: String?) -> CapturedWindow? {
            u.map { CapturedWindow(usedPercentage: min(max($0, 0), 100), resetsAt: r) }
        }
        let five = window(usage.fiveHour?.utilization, usage.fiveHour?.resetsAt)
        let seven = window(usage.sevenDay?.utilization, usage.sevenDay?.resetsAt)
        let scoped = ([usage.weeklyScoped].compactMap { $0 } + (usage.otherScoped ?? [])).compactMap { entry in
            window(entry.utilization, entry.resetsAt).map { ScopedLimit(model: entry.modelDisplayName, window: $0) }
        }
        guard five != nil || seven != nil || !scoped.isEmpty else { return nil }
        self.init(organizationUuid: organizationUuid, fetchedAt: usage.fetchedAt ?? now,
                  fiveHour: five, sevenDay: seven, scoped: scoped,
                  noFiveHourLimit: usage.noFiveHourLimit ?? false, credits: usage.credits)
    }

    public func isStale(now: Date) -> Bool { now.timeIntervalSince(fetchedAt) > Self.staleAfter }

    // CapturedWindow lives in GroveCore and is not Codable; mirror it here rather
    // than widen a type other modules own.
    private enum CodingKeys: String, CodingKey { 
        case organizationUuid, fetchedAt, fiveHour, sevenDay, weeklyScoped, weeklyScopedModel, scopedFetchedAt
        case otherScoped, noFiveHourLimit, credits
    }
    private struct Window: Codable {
        let usedPercentage: Double
        let resetsAt: String?
        /// Only in `otherScoped`.
        var model: String?
        init(_ window: CapturedWindow, model: String? = nil) {
            (usedPercentage, resetsAt, self.model) = (window.usedPercentage, window.resetsAt, model)
        }
        var captured: CapturedWindow { CapturedWindow(usedPercentage: usedPercentage, resetsAt: resetsAt) }
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func window(_ key: CodingKeys) throws -> CapturedWindow? {
            try c.decodeIfPresent(Window.self, forKey: key)?.captured
        }
        let model = try c.decodeIfPresent(String.self, forKey: .weeklyScopedModel)
        let active = try window(.weeklyScoped).map { ScopedLimit(model: model, window: $0) }
        let others = try c.decodeIfPresent([Window].self, forKey: .otherScoped) ?? []
        self.init(organizationUuid: try c.decode(String.self, forKey: .organizationUuid),
                  fetchedAt: try c.decode(Date.self, forKey: .fetchedAt),
                  fiveHour: try window(.fiveHour), sevenDay: try window(.sevenDay),
                  scoped: [active].compactMap { $0 } + others.map { ScopedLimit(model: $0.model, window: $0.captured) },
                  scopedFetchedAt: try c.decodeIfPresent(Date.self, forKey: .scopedFetchedAt),
                  noFiveHourLimit: try c.decodeIfPresent(Bool.self, forKey: .noFiveHourLimit) ?? false,
                  credits: try c.decodeIfPresent(UsageCredits.self, forKey: .credits))
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(organizationUuid, forKey: .organizationUuid)
        try c.encode(fetchedAt, forKey: .fetchedAt)
        try c.encodeIfPresent(fiveHour.map { Window($0) }, forKey: .fiveHour)
        try c.encodeIfPresent(sevenDay.map { Window($0) }, forKey: .sevenDay)
        try c.encodeIfPresent(weeklyScoped.map { Window($0) }, forKey: .weeklyScoped)
        try c.encodeIfPresent(weeklyScopedModel, forKey: .weeklyScopedModel)
        try c.encodeIfPresent(scopedFetchedAt, forKey: .scopedFetchedAt)
        // Beside the active window's old keys, so a build from before them still reads its bar.
        if scoped.count > 1 {
            try c.encode(scoped.dropFirst().map { Window($0.window, model: $0.model) }, forKey: .otherScoped)
        }
        if noFiveHourLimit { try c.encode(true, forKey: .noFiveHourLimit) }
        try c.encodeIfPresent(credits, forKey: .credits)
    }
}
