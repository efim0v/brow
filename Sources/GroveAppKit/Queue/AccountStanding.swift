// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Foundation
import GroveCore

/// How an account stands for one session, now: whether it could take the session over, the
/// limit that says most about it, and who else counts on it. What the queue's rows, the strip
/// on a card and the move's button are drawn from. Pure.
struct AccountStanding: Equatable {
    enum Place: Equatable {
        /// It has room.
        case ready
        /// It was full, and its limit has begun anew since.
        case free(since: Date)
        /// nil: until when is not known.
        case full(until: Date?)
        /// No limits read yet.
        case unread
        case signedOut
        /// Claude Code would stop at a question there first.
        case blocked(AccountReadiness.Obstacle)
    }

    /// The limit nearest its end among those that count for the session, in the words of the
    /// account pickers.
    struct Meter: Equatable {
        var label: String
        /// Per cent.
        var used: Double
        /// The reading is older than the host calls fresh.
        var stale = false
    }

    /// Other sessions that use the account.
    struct Others: Equatable {
        /// Run on it now.
        var running = 0
        /// Have it further down their own queues.
        var queued = 0
    }

    var place: Place
    var signIn: AccountLimits.SignIn?
    var credits: UsageCredits?
    var meter: Meter?
    /// When the limit in `meter` begins anew.
    var resetsAt: Date?
    var others = Others()
    /// Claude Code has this question there first, in the terminal the session opens in.
    var asks: AccountReadiness.Obstacle?

    var isFull: Bool { if case .full = place { true } else { false } }
    /// Whether the session could go on there now.
    var canTake: Bool {
        switch place {
        case .ready, .free: return true
        case .full, .unread, .signedOut, .blocked: return false
        }
    }

    /// Whether it comes after the others: its sign-in ends in the next hours.
    func comesLast(_ now: Date) -> Bool { signIn.map { $0.endsAt < now.addingTimeInterval(AccountQueue.signInMargin) } ?? false }

    /// `models`: the families the session uses; another family's week does not count for it.
    static func of(limits: AccountLimits?, isSignedOut: Bool, obstacle: AccountReadiness.Obstacle?, opensTerminal: Bool = false,
                   models: Set<ModelFamily>, others: Others = Others(), now: Date) -> AccountStanding {
        let windows = limits?.windows(for: models) ?? []
        // One that has begun anew since it was read holds nothing any more.
        let current = windows.map { window in
            window.resetsAt.map { $0 <= now } == true
                ? Window(label: window.label, used: 0, resetsAt: nil, endedAt: window.used >= AccountQueue.threshold ? window.resetsAt : nil)
                : window
        }
        // The week when nothing stands out: it is the one everybody plans by.
        let widest = current.max { ($0.used, $1.label == "week" ? 1 : 0) < ($1.used, $0.label == "week" ? 1 : 0) }
        var standing = AccountStanding(place: .ready, others: others)
        standing.meter = widest.map { Meter(label: $0.label, used: min(max($0.used, 0), 100), stale: limits?.stale ?? false) }
        standing.resetsAt = widest?.resetsAt
        (standing.signIn, standing.credits) = (limits?.signIn, limits?.credits)
        let full = current.filter { $0.used >= AccountQueue.threshold }
        if opensTerminal, let obstacle, obstacle.isAsked { standing.asks = obstacle }
        if isSignedOut { standing.place = .signedOut }
        else if let obstacle, !(opensTerminal && obstacle.isAsked) { standing.place = .blocked(obstacle) }
        else if windows.isEmpty { standing.place = .unread }
        else if !full.isEmpty {
            // Room only once the last of them has begun anew.
            let resets = full.compactMap(\.resetsAt)
            standing.place = .full(until: resets.count == full.count ? resets.max() : nil)
        } else if let ended = current.compactMap(\.endedAt).max() { standing.place = .free(since: ended) }
        return standing
    }

    /// One limit of an account as it is read here.
    struct Window: Equatable {
        var label: String
        var used: Double
        var resetsAt: Date?
        var endedAt: Date?
    }

    // MARK: - In words

    /// "Work is at 97% of its Opus week.", "Work is full.": the number the card shows, and of what.
    func says(_ name: String) -> String {
        guard let meter, meter.used < 99.5 else { return "\(name) is full." }
        let window = meter.label == "5h" ? "5 hours" : meter.label == "week" ? "week" : "\(meter.label) week"
        return "\(name) is at \(Int(meter.used.rounded()))% of its \(window)."
    }

    /// Why it is, or is not, the next one: "full until Thu 07:00". nil when it simply has room.
    /// `name`: the account's.
    func reason(name: String, now: Date, timeZone: TimeZone = .current) -> String? {
        switch place {
        case .ready: return nil
        case .free(let since): return "free since \(QueueClock.time(since, now: now, timeZone: timeZone))"
        case .full(let until): return until.map { "full until \(QueueClock.time($0, now: now, timeZone: timeZone))" } ?? "full"
        case .unread: return "limits not read yet"
        case .signedOut: return "not signed in"
        case .blocked(let obstacle): return Self.words(obstacle, name: name)
        }
    }

    static func words(_ obstacle: AccountReadiness.Obstacle, name: String) -> String {
        switch obstacle {
        case .untrusted: return "open this folder once as \(name)"
        case .neverOpened: return "open Claude Code once as \(name)"
        case .bypassNotAccepted: return "allow skipping permissions once as \(name)"
        case .unansweredServers: return "answer the question about MCP servers once as \(name)"
        case .brokenLink: return "a link of \(name) leads nowhere, repair it in Settings"
        }
    }

    /// What Claude Code asks there before it opens the session; nil: nothing.
    static func question(_ obstacle: AccountReadiness.Obstacle?) -> String? {
        switch obstacle {
        case .untrusted: return "asks first if you trust this folder"
        case .bypassNotAccepted: return "asks first about skipping permissions"
        case .unansweredServers: return "asks first about its MCP servers"
        case .neverOpened, .brokenLink, nil: return nil
        }
    }

    /// "2 sessions run on it now", "next for 1 more session".
    var othersText: String? {
        func sessions(_ count: Int) -> String { "\(count) session\(count == 1 ? "" : "s")" }
        switch (others.running, others.queued) {
        case (0, 0): return nil
        case (let running, 0): return "\(sessions(running)) run\(running == 1 ? "s" : "") on it now"
        case (0, let queued): return "next for \(queued) more session\(queued == 1 ? "" : "s")"
        case (let running, let queued): return "\(sessions(running)) on it, \(queued) more to come"
        }
    }

    /// "sign in again by Thursday", of an account that has room: another has other worries first.
    func signInText(now: Date, timeZone: TimeZone = .current) -> String? {
        canTake ? signIn?.words(now: now, timeZone: timeZone) : nil
    }

    /// The line under the account's name: what stops it, or its plan; how long its sign-in lasts,
    /// who else uses it, or when its limit begins anew.
    func line(name: String, plan: String?, now: Date, timeZone: TimeZone = .current) -> String {
        let reason = reason(name: name, now: now, timeZone: timeZone)
        let reset = resetsAt.map { "resets \(QueueClock.time($0, now: now, timeZone: timeZone))" }
        // There is something to do about it, which is more than who else is on it.
        if let ends = signInText(now: now, timeZone: timeZone) { return [reason ?? Self.question(asks) ?? plan, ends].compactMap { $0 }.joined(separator: " · ") }
        // When it has room again is all that matters of a full one, and all that fits.
        if isFull, let reason { return reason }
        return [reason ?? Self.question(asks) ?? plan, othersText ?? (reason == nil ? reset : nil)].compactMap { $0 }.joined(separator: " · ")
    }
}

extension AccountLimits {
    /// The limits that count for a session of these model families, the general ones first.
    func windows(for models: Set<ModelFamily>) -> [AccountStanding.Window] {
        var windows: [AccountStanding.Window] = []
        if let fiveHour { windows.append(.init(label: "5h", used: fiveHour, resetsAt: fiveHourResetsAt)) }
        if let weekly { windows.append(.init(label: "week", used: weekly, resetsAt: weeklyResetsAt)) }
        for scoped in scoped {
            guard let model = scoped.model, let family = ModelFamily(model), models.contains(family) else { continue }
            windows.append(.init(label: model, used: scoped.used, resetsAt: scoped.resetsAt))
        }
        return windows
    }

    /// The same as the engine's rule takes them.
    func reading(isSignedOut: Bool, credits: AccountQueue.Reading.Credits?) -> AccountQueue.Reading {
        var windows: [AccountQueue.Reading.Window] = []
        if let fiveHour { windows.append(.init(.fiveHour, used: fiveHour, resetsAt: fiveHourResetsAt)) }
        if let weekly { windows.append(.init(.week, used: weekly, resetsAt: weeklyResetsAt)) }
        for scoped in scoped {
            guard let family = scoped.model.flatMap(ModelFamily.init) else { continue }
            windows.append(.init(.model(family), used: scoped.used, resetsAt: scoped.resetsAt))
        }
        return AccountQueue.Reading(isSignedIn: !isSignedOut, windows: windows, credits: credits, signInEndsAt: signIn?.endsAt)
    }
}

/// A time as the queue writes it: "07:00" today, "Thu 07:00" within the week, "3 Jan" beyond.
enum QueueClock {
    static func time(_ date: Date, now: Date, timeZone: TimeZone = .current) -> String {
        let days = days(from: now, to: date, timeZone: timeZone)
        return DateFormats.text(date, days == 0 ? "HH:mm" : days < 7 ? "EEE HH:mm" : "d MMM", timeZone: timeZone)
    }

    /// The same behind a verb: "at 07:00", "on Thu 07:00", "on 3 Jan".
    static func when(_ date: Date, now: Date, timeZone: TimeZone = .current) -> String {
        (days(from: now, to: date, timeZone: timeZone) == 0 ? "at " : "on ") + time(date, now: now, timeZone: timeZone)
    }

    private static func days(from now: Date, to date: Date, timeZone: TimeZone) -> Int {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return abs(calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: date)).day ?? 0)
    }

    /// "3 s", "2 min": how long a session stood still while it moved.
    static func pause(_ seconds: TimeInterval) -> String {
        seconds < 90 ? "\(max(1, Int(seconds.rounded()))) s" : "\(Int((seconds / 60).rounded())) min"
    }
}
