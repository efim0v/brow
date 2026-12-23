// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Foundation

/// An account's limits as Brow last read them. The server never asks Anthropic itself, and
/// never opens the Keychain: that is the app's to do, once for all sessions.
struct McpReading {
    struct Limit {
        /// "5-hour", "week" or "Fable week": also what `wait` takes.
        let name: String
        let used: Double
        let resetsAt: Date?
        let readAt: Date
        /// The one model it counts, "Fable"; nil: all of them.
        let model: String?

        func hasReset(by now: Date) -> Bool { resetsAt.map { $0 <= now } ?? false }
    }

    let org: String
    let account: String
    let limits: [Limit]
    let hasNoFiveHourLimit: Bool
    let readAt: Date?
    let isBrowRunning: Bool

    /// From here on a limit is near its end: a session is told at its start, and "the reset" means
    /// this limit's. The skill names the same number.
    static let nearlyFull: Double = 90

    /// Brow writes `limits.json` at the end of every cycle, about twice a minute.
    static let browIsRunningWithin: TimeInterval = 90

    /// nil: the folder is not signed in to claude.ai.
    static func of(configDir: String, context: McpContext) -> McpReading? {
        func identity() -> AccountDirectory.Identity? { AccountDirectory.identity(configDir: configDir, home: context.home) }
        // A second look, for a file that was just being written.
        guard let org = (identity() ?? (unreadable(configDir: configDir, context: context) == nil ? identity() : nil))?.org else { return nil }
        let now = context.now()
        let file = LimitSnapshotStore(directory: context.browFolder).loadFile()
        let written = (try? FileManager.default.attributesOfItem(atPath: context.browFolder + "/limits.json"))?[.modificationDate] as? Date
        var snapshot = file.snapshots[org]
        // Brow reads Claude Code's status-line captures too. They are looked at here only
        // when it has fallen behind, closed for instance.
        if snapshot?.isStale(now: now) ?? true,
           let capture = context.captures.latest(configDirs: [configDir], newerThan: snapshot?.fetchedAt) {
            snapshot = snapshot?.merging(capture) ?? LimitSnapshot(organizationUuid: org, capture: capture)
        }
        return McpReading(org: org, account: McpAccounts(context, limits: file).name(of: org),
                          limits: snapshot.map(limits) ?? [],
                          hasNoFiveHourLimit: snapshot?.noFiveHourLimit ?? false,
                          readAt: snapshot?.fetchedAt,
                          isBrowRunning: written.map { now.timeIntervalSince($0) < browIsRunningWithin } ?? false)
    }

    /// At this much a limit counts as full. The account queue's threshold, too.
    static let full: Double = 95

    /// The limit whose reset gives the account room again; nil when it has room, or its reset has
    /// passed since the reading. With two full there is room only after the later reset. One
    /// model's week does not count: the session may use another model.
    var fullLimit: Limit? {
        limits.filter { $0.model == nil && $0.resetsAt != nil && $0.used >= Self.full }.max { $0.resetsAt! < $1.resetsAt! }
    }

    /// Until when the account has nothing left.
    func fullUntil(_ now: Date) -> Date? { fullLimit?.resetsAt.flatMap { $0 > now ? $0 : nil } }

    /// What to say when it cannot be known who the folder is signed in as, for its file
    /// cannot be read; nil when it can.
    static func unreadable(configDir: String, context: McpContext) -> String? {
        do { _ = try McpFiles.read(McpFiles.account(configDir: configDir, home: context.home)) } catch {
            return "Claude Code's file of this account cannot be read, so Brow cannot tell which account it is. Try again in a minute."
        }
        return nil
    }

    private static func limits(_ snapshot: LimitSnapshot) -> [Limit] {
        func limit(_ name: String, _ window: CapturedWindow, readAt: Date, model: String? = nil) -> Limit {
            Limit(name: name, used: window.usedPercentage, resetsAt: RateLimitModel.resetInstant(window.resetsAt),
                  readAt: readAt, model: model)
        }
        return [snapshot.fiveHour.map { limit("5-hour", $0, readAt: snapshot.fetchedAt) },
                snapshot.sevenDay.map { limit("week", $0, readAt: snapshot.fetchedAt) }].compactMap { $0 }
            + snapshot.scoped.map {
                limit(($0.model ?? "one model") + " week", $0.window,
                      readAt: snapshot.scopedFetchedAt ?? snapshot.fetchedAt, model: $0.model ?? "one model")
            }
    }

    /// The account and its limits, in as few words as say it all.
    func summary(_ context: McpContext) -> [String: Any] {
        let now = context.now()
        guard let readAt else { return ["account": account, "limits": "not read yet"] }
        var summary: [String: Any] = ["account": account, "read": McpText.ago(readAt, now: now)]
        summary["limits"] = limits.map { limit -> [String: Any] in
            var entry: [String: Any] = ["limit": limit.name]
            if limit.readAt != readAt, now.timeIntervalSince(limit.readAt) > LimitSnapshot.staleAfter {
                entry["read"] = McpText.ago(limit.readAt, now: now)
            }
            // What was used before the reset says nothing about after it.
            if limit.hasReset(by: now), let reset = limit.resetsAt {
                entry["used"] = "unknown: reset \(McpText.ago(reset, now: now)), after this reading"
                return entry
            }
            entry["used"] = Int(limit.used.rounded())
            if let reset = limit.resetsAt {
                entry["resets"] = McpText.time(reset, in: context.timeZone)
                entry["in"] = McpText.duration(reset.timeIntervalSince(now))
            }
            return entry
        }
        if hasNoFiveHourLimit { summary["no_5_hour_limit"] = true }
        return summary
    }

    /// What is wrong with the reading; nil when nothing is.
    func warning(now: Date) -> String? {
        let isOld = readAt.map { now.timeIntervalSince($0) > LimitSnapshot.staleAfter } ?? true
        switch (isBrowRunning, isOld) {
        case (true, false): return nil
        case (true, true): return "This reading is old. Brow is running and has not got a newer one."
        case (false, true): return "Brow is not running, so this reading is old. Ask the user to open Brow."
        case (false, false): return "Brow is not running. This comes from Claude Code's status line and will get old."
        }
    }
}

extension McpTool {
    static let limits = McpTool(
        name: "limits", group: .limits, title: "Usage limits",
        summary: "Claude usage limits of the account this session runs as: percent used, reset time, and the reading's age. "
            + "If the session has an account queue, the next account too.",
        readOnly: true,
        call: { _, context in
            guard let caller = context.caller() else { return .problem(McpText.unknownCaller) }
            guard let reading = McpReading.of(configDir: caller.configDir, context: context) else {
                return .problem(McpReading.unreadable(configDir: caller.configDir, context: context)
                    ?? "This session's account is not signed in to claude.ai, so it has no limits to read.")
            }
            guard reading.readAt != nil else {
                return .problem(reading.isBrowRunning
                    ? "Brow has not read this account's limits yet. Try again in two minutes."
                    : "Brow has no reading of this account and is not running. Ask the user to open Brow.")
            }
            var answer = reading.summary(context)
            answer["note"] = reading.warning(now: context.now())
            if let next = context.nextInQueue(caller) {
                answer["next_account"] = McpReading.of(configDir: next, context: context)?.summary(context)
                    ?? "not signed in"
            }
            return .answer(answer)
        })
}

enum McpText {
    static let unknownCaller = "Brow cannot tell which Claude Code session is calling, so it cannot tell the account."

    /// "2d 4h", "1h 5m", "12m", "40s".
    static func duration(_ interval: TimeInterval) -> String {
        let seconds = max(0, Int(interval.rounded()))
        let (days, hours, minutes) = (seconds / 86_400, seconds % 86_400 / 3600, seconds % 3600 / 60)
        if days > 0 { return "\(days)d \(hours)h" }
        if hours > 0 { return "\(hours)h \(minutes)m" }
        return minutes > 0 ? "\(minutes)m" : "\(seconds)s"
    }

    static func ago(_ date: Date, now: Date) -> String { duration(now.timeIntervalSince(date)) + " ago" }

    /// ISO 8601 in the user's own zone, without seconds: the model reads the clock off it,
    /// and `wait` takes it back.
    static func time(_ date: Date, in zone: TimeZone) -> String {
        formatter("yyyy-MM-dd'T'HH:mmxxx", zone).string(from: date)
    }

    static func formatter(_ format: String, _ zone: TimeZone) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = zone
        formatter.dateFormat = format
        return formatter
    }
}
