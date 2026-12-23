// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Foundation

/// The sentences of the Agents section, for the eye and for VoiceOver.
enum AgentsWords {
    /// "19:34", as the user's clock is set.
    static func time(_ date: Date) -> String { date.formatted(date: .omitted, time: .shortened) }

    static func range(_ from: Date, _ to: Date?) -> String {
        "\(time(from)) – \(to.map(time) ?? "until you give it back")"
    }

    /// "24 min", "1 h 5 min".
    static func minutes(_ count: Int) -> String {
        guard count >= 60 else { return "\(count) min" }
        return count % 60 == 0 ? "\(count / 60) h" : "\(count / 60) h \(count % 60) min"
    }

    /// Whole minutes until `date`, rounded up, so that nobody is told less than there is.
    static func left(until date: Date, at now: Date) -> Int { max(0, Int((date.timeIntervalSince(now) / 60).rounded(.up))) }

    static func age(_ date: Date, at now: Date) -> String {
        let minutes = Int(now.timeIntervalSince(date) / 60)
        if minutes < 1 { return "now" }
        if minutes < 60 { return "\(minutes)m" }
        return minutes < 1440 ? "\(minutes / 60)h" : "\(minutes / 1440)d"
    }

    // MARK: - A shared thing

    enum Tone { case plain, free, soon }

    /// The end of a row: how long it is taken for.
    static func trailing(_ thing: SharedThing, at now: Date) -> (text: String, tone: Tone) {
        guard let hold = thing.hold, hold.state == .held else { return ("Free", .free) }
        if let end = hold.endsBecauseClosed { return ("session closed, ends \(time(end))", .soon) }
        guard let until = hold.until else { return ("until you give it back", .plain) }
        if hold.isOver(at: now) { return ("still running", .soon) }
        let left = left(until: until, at: now)
        // For a moment: the bus takes it back at the next look.
        if left == 0 { return ("time is up", .soon) }
        return ("\(minutes(left)) left", until.timeIntervalSince(now) <= TimeScale.soon ? .soon : .plain)
    }

    /// The line under a strip. What is in `**` stands out.
    static func under(_ thing: SharedThing, at now: Date) -> String {
        if let hold = thing.hold, hold.state == .offered {
            return "**\(hold.who.name)** is being woken" + (hold.until.map { ", it is kept for \(minutes(left(until: $0, at: now)))" } ?? "")
        }
        if let first = thing.line.first {
            var words = "**\(first.who.name)** is next"
            if let start = thing.turns(at: now)?.first, thing.hold?.isOver(at: now) != true { words += ", about \(time(start))" }
            if thing.line.count == 2 { words += " · then **\(thing.line[1].who.name)**" }
            if thing.line.count > 2 { words += " · then \(thing.line.count - 1) more" }
            return words
        }
        if let run = leftover(thing, at: now) { return "**\(run.who.name)**'s run may still be going" }
        return thing.hold == nil ? "the next session that asks gets it" : "nobody waits"
    }

    /// When a place in line gets its turn.
    static func start(_ date: Date?, in thing: SharedThing, at now: Date) -> String {
        guard let date else { return "waits for you" }
        return thing.hold?.isOver(at: now) == true ? "when it ends" : "about \(time(date))"
    }

    /// The turn before this one, while what it started may still be going on.
    static func leftover(_ thing: SharedThing, at now: Date) -> SharedThing.Past? {
        thing.past.first.flatMap { $0.mayStillRun && now.timeIntervalSince($0.to) < TimeScale.behind ? $0 : nil }
    }

    static func how(_ past: SharedThing.Past) -> String {
        switch past.how {
        case .returned: return past.who == .you ? "you gave it back" : "gave it back"
        case .ranOut: return "time ran out"
        case .closed: return "session closed"
        case .taken: return past.who == .you ? "you gave it back" : "you freed it"
        }
    }

    /// What taking it means for whoever has it.
    static func consequence(_ thing: SharedThing) -> String {
        guard let hold = thing.hold else { return "Nobody has it. The next session that asks gets it." }
        if hold.who == .you {
            return thing.line.first.map { "\($0.who.name) is next and is woken as soon as you give it back." } ?? "Nobody gets it until you give it back."
        }
        if hold.state == .offered { return "\(hold.who.name) has been woken and has not taken it yet." }
        if hold.who == .terminal { return "The command is not stopped. It may still be running there." }
        return "\(hold.who.name) is told at once. What it already started may still be running."
    }

    static func spoken(_ thing: SharedThing, at now: Date) -> String {
        var parts = [thing.name]
        if let hold = thing.hold, hold.state == .held {
            parts.append("\(hold.who == .you ? "You keep" : hold.who.name + " has") it" + (hold.purpose.isEmpty ? "" : " for \(hold.purpose)"))
        }
        parts.append(trailing(thing, at: now).text)
        parts.append(under(thing, at: now).replacingOccurrences(of: "**", with: ""))
        return parts.joined(separator: ". ")
    }

    // MARK: - Messages

    static func spoken(_ talk: AgentTalk, at now: Date) -> String {
        func who(_ session: AgentSession) -> String { session.name + (session.account.map { ", " + $0.title } ?? "") }
        guard let last = talk.last else { return "\(who(talk.a)) and \(who(talk.b))" }
        let end = last.state == .unanswered ? ". No answer" : ""
        return "\(who(talk.a)), and \(who(talk.b)). \((last.fromA ? talk.a : talk.b).name) wrote at \(time(last.at)): \(last.text)\(end)"
    }

    static func why(_ why: HeldMessage.Why) -> String {
        switch why {
        case .modesDiffer: return "One of them works without asking you, the other asks first. So you decide."
        case .modeUnknown: return "Brow cannot tell whether both of them ask you before they act. So you decide."
        }
    }

    // MARK: - The footer

    static func footer(_ reading: AgentsReading) -> String {
        guard !reading.isEmpty else {
            let open = reading.sessions.count
            return "\(open) session\(open == 1 ? "" : "s") open" + restart(reading)
        }
        let use = reading.inUse, waiting = reading.waiting
        return (use == 0 ? "Nothing shared is in use" : "\(use) shared thing\(use == 1 ? "" : "s") in use")
            + (waiting > 0 ? " · \(waiting) session\(waiting == 1 ? " waits" : "s wait")" : use > 0 ? " · nobody waits" : "") + restart(reading)
    }

    private static func restart(_ reading: AgentsReading) -> String {
        let count = reading.needRestart.count
        return count == 0 ? "" : " · \(count) need\(count == 1 ? "s" : "") a restart"
    }
}
