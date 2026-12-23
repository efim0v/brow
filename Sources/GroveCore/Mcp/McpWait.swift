// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Foundation

/// A wait, whole, in the few characters that travel as its task's id. Nothing about it is
/// kept anywhere else.
enum McpWait: Equatable {
    case time(Date)
    /// `account`: the start of the organisation id, enough to notice that the session now
    /// runs as another one. `used` and `readAt`: the limit when the wait began.
    case reset(Date, account: String, used: Int, readAt: Date, limit: String)

    var date: Date {
        switch self {
        case .time(let date), .reset(let date, _, _, _, _): return date
        }
    }

    var payload: String {
        func seconds(_ date: Date) -> Int { Int(date.timeIntervalSince1970) }
        switch self {
        case .time(let date): return "t.\(seconds(date))"
        case .reset(let date, let account, let used, let readAt, let limit):
            return "r.\(seconds(date)).\(account).\(used).\(seconds(readAt)).\(limit.prefix(40))"
        }
    }

    init?(payload: String) {
        let parts = payload.split(separator: ".", maxSplits: 5, omittingEmptySubsequences: false).map(String.init)
        guard parts.count > 1, let seconds = Int(parts[1]) else { return nil }
        let date = Date(timeIntervalSince1970: TimeInterval(seconds))
        switch (parts[0], parts.count) {
        case ("t", 2): self = .time(date)
        case ("r", 6):
            guard let used = Int(parts[3]), let readAt = Int(parts[4]) else { return nil }
            self = .reset(date, account: parts[2], used: used, readAt: Date(timeIntervalSince1970: TimeInterval(readAt)), limit: parts[5])
        default: return nil
        }
    }

    static func account(_ org: String) -> String { String(org.prefix(8)) }
}

extension McpTool {
    static let wait = McpTool(
        name: "wait", group: .limits, title: "Wait for a reset",
        summary: "Waits for a limit's reset or for a time, then wakes this session. No tokens are spent meanwhile.",
        arguments: [
            "until": ["type": "string", "description": "\"reset\", HH:MM, or an ISO 8601 time"],
            "limit": ["type": "string", "description": "For reset: a limit as `limits` names it. Default: the full one, else the one near its end, else the next to reset"],
        ],
        required: ["until"], readOnly: true,
        call: { arguments, context in
            guard let until = arguments["until"] as? String else { return .problem("Say `until`: \"reset\" or a time.") }
            if until.lowercased() == "reset" { return resetWait(limit: arguments["limit"] as? String, context) }
            guard let date = time(until, context) else {
                return .problem("Brow cannot read the time \"\(until.prefix(40))\". Use HH:MM or 2026-01-31T07:00.")
            }
            guard date > context.now() else { return .problem("That time has passed.") }
            return hold(.time(date), context)
        },
        follow: { payload, context in McpWait(payload: payload).map { progress(of: $0, context) } })

    /// A run that nobody can wake is not kept standing for longer than this.
    private static let longestStandstill: TimeInterval = 10 * 60

    private static func hold(_ wait: McpWait, _ context: McpContext) -> McpOutcome {
        guard context.canBeWoken || wait.date.timeIntervalSince(context.now()) <= longestStandstill else {
            return .problem("This run ends with its turn: nobody can wake it, and it would stand still until \(McpText.time(wait.date, in: context.timeZone)). "
                + "Do now what still fits, and say at the end what is left and from when on it can be done.")
        }
        return .wait(payload: wait.payload)
    }

    /// At this much a limit counts as full. The account queue's threshold, too.
    private static let full: Double = 95
    /// Within one period a limit only fills. The two sources of a reading round differently,
    /// so a point or two less says nothing; this much less, and it was reset or raised.
    private static let drop: Double = 5

    private static func resetWait(limit wanted: String?, _ context: McpContext) -> McpOutcome {
        guard let caller = context.caller() else { return .problem(McpText.unknownCaller) }
        guard let reading = McpReading.of(configDir: caller.configDir, context: context), reading.readAt != nil else {
            return .problem(McpReading.unreadable(configDir: caller.configDir, context: context)
                ?? "Brow has no reading of this account, so no reset is known. Ask the user to open Brow, or wait until a time.")
        }
        let now = context.now()
        let limit: McpReading.Limit
        if let wanted {
            guard let match = reading.limits.first(where: { $0.name.lowercased() == wanted.lowercased() }) else {
                let names = reading.limits.map { "\"\($0.name)\"" }.joined(separator: ", ")
                return .problem("This account has no limit \"\(wanted.prefix(40))\". It has: \(names).")
            }
            limit = match
        } else {
            // One model's week is not waited for unasked: the session may use another model.
            let shared = reading.limits.filter { $0.model == nil && $0.resetsAt != nil }
            let running = shared.filter { !$0.hasReset(by: now) }
            // With both full there is room only after the later reset. When that has passed,
            // since Brow last looked, there is nothing left to wait for.
            guard let match = shared.filter({ $0.used >= full }).max(by: { $0.resetsAt! < $1.resetsAt! })
                    ?? running.filter({ $0.used >= McpReading.nearlyFull }).max(by: { $0.used < $1.used })
                    ?? running.min(by: { $0.resetsAt! < $1.resetsAt! }) else {
                return .problem("No reset is known: no limit of this account has started, or each has reset since the last reading. Call `limits`.")
            }
            limit = match
        }
        guard let reset = limit.resetsAt else { return .problem("The limit \"\(limit.name)\" has not started, so it has no reset yet.") }
        guard reset > now else { return .answer(["done": "The \(limit.name) limit reset \(McpText.ago(reset, now: now)). Go on."]) }
        return hold(.reset(reset, account: McpWait.account(reading.org), used: Int(limit.used.rounded()),
                           readAt: limit.readAt, limit: limit.name), context)
    }

    private static func progress(of wait: McpWait, _ context: McpContext) -> McpProgress {
        let now = context.now()
        let left = wait.date.timeIntervalSince(now)
        var status = "Until \(McpText.time(wait.date, in: context.timeZone))"
        switch wait {
        case .time:
            if left <= 0 { return .done(["done": "It is \(McpText.time(now, in: context.timeZone)). Go on."]) }
        case .reset(let reset, let account, let used, let readAt, let limit):
            status += ", the \(limit) limit"
            if left <= 0 { return .done(["done": "The \(limit) limit has reset. Go on."]) }
            // The user may have signed the folder in to another account (`/login`), and
            // Anthropic may reset early: both end the wait. No reading, or one from before,
            // changes nothing. A session Brow moves is a copy, and Claude Code follows no
            // task of the original there: its wait has to be asked for again.
            if let caller = context.caller(), let reading = McpReading.of(configDir: caller.configDir, context: context) {
                if McpWait.account(reading.org) != account {
                    return .done(["done": "This session now runs as \(reading.account). Call `limits`, then go on."])
                }
                if let latest = reading.limits.first(where: { $0.name.prefix(40) == limit.prefix(40) }),
                   // The date in the payload is cut to the second.
                   latest.readAt.timeIntervalSince(readAt) > 1, hasRoomAgain(latest, since: reset, used: Double(used)) {
                    return .done(["done": "The \(limit) limit has reset early. Go on."])
                }
            }
        }
        return .waiting(next: min(max(left, 1), 60), status: status)
    }

    /// Whether a limit that was at `used` and due to reset at `reset` has been reset since.
    private static func hasRoomAgain(_ latest: McpReading.Limit, since reset: Date, used: Double) -> Bool {
        if latest.used <= used - drop { return true }
        // Its next period has begun; or it has not, for nobody has used the account since.
        guard let next = latest.resetsAt else { return latest.used < full }
        return next.timeIntervalSince(reset) > RateLimitModel.samePeriod
    }

    /// A time as people and models write it. Without a date it is the next one on the clock;
    /// without a zone it is the user's.
    private static func time(_ text: String, _ context: McpContext) -> Date? {
        let text = text.trimmingCharacters(in: .whitespaces)
        if let date = parseISODate(text) { return date }
        for format in ["yyyy-MM-dd'T'HH:mmXXXXX", "yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd'T'HH:mm", "yyyy-MM-dd HH:mm"] {
            if let date = McpText.formatter(format, context.timeZone).date(from: text) { return date }
        }
        let parts = text.split(separator: ":").map { Int($0) }
        guard parts.count == 2, let hour = parts[0], let minute = parts[1], (0..<24).contains(hour), (0..<60).contains(minute) else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = context.timeZone
        return calendar.nextDate(after: context.now(), matching: DateComponents(hour: hour, minute: minute), matchingPolicy: .nextTime)
    }
}
