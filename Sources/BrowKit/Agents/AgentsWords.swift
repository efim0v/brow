// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Foundation
import GroveCore

/// The sentences of the Agents section, for the eye and for VoiceOver.
enum AgentsWords {
    /// "19:34": as every page of Brow writes a time, whatever the Mac's language and region.
    static func time(_ date: Date) -> String { text(date, "HH:mm") }

    /// "19:34" today, "20 Dec 19:34" on another day.
    static func moment(_ date: Date, at now: Date) -> String { text(date, Calendar.current.isDate(date, inSameDayAs: now) ? "HH:mm" : "d MMM HH:mm") }

    /// In a sentence: "at 19:34", "on 20 Dec 19:34".
    static func spokenMoment(_ date: Date, at now: Date) -> String {
        (Calendar.current.isDate(date, inSameDayAs: now) ? "at " : "on ") + moment(date, at: now)
    }

    /// Its day too, once that is not today.
    static func range(_ from: Date, _ to: Date?, at now: Date) -> String {
        guard let to, !Calendar.current.isDate(to, inSameDayAs: now) else { return range(from, to) }
        return Calendar.current.isDate(from, inSameDayAs: to) ? "\(text(from, "d MMM")) \(range(from, to))" : "\(moment(from, at: now)) – \(moment(to, at: now))"
    }

    private static func text(_ date: Date, _ format: String) -> String {
        DateFormats.text(date, format)
    }

    static func range(_ from: Date, _ to: Date?) -> String {
        "\(time(from)) – \(to.map(time) ?? "until you give it back")"
    }

    /// "24 min", "1 h 5 min".
    static func minutes(_ count: Int) -> String {
        guard count >= 60 else { return "\(count) min" }
        return count % 60 == 0 ? "\(count / 60) h" : "\(count / 60) h \(count % 60) min"
    }

    /// Minutes until `date` as one counts them on a clock that shows no seconds: until 19:34 it
    /// is 24 at 19:10, whatever the second.
    static func left(until date: Date, at now: Date) -> Int {
        func minute(_ date: Date) -> Int { Int((date.timeIntervalSinceReferenceDate / 60).rounded(.down)) }
        return max(0, minute(date) - minute(now))
    }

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
        guard let hold = thing.hold else { return ("Free", .free) }
        if hold.isMoving { return ("moves to another account", .plain) }
        if hold.state == .offered {
            if hold.isCommand || hold.who == .terminal { return ("starts now", .plain) }
            return ("kept" + (hold.until.map { " \(minutes(max(1, left(until: $0, at: now))))" } ?? ""), .plain)
        }
        if let end = hold.endsBecauseClosed { return ("session closed, ends \(time(end))", .soon) }
        guard let until = hold.until else { return ("until you give it back", .plain) }
        if hold.isOver(at: now) { return ("still running", .soon) }
        // For a moment: the bus takes it back at the next look.
        if until <= now { return ("time is up", .soon) }
        let left = left(until: until, at: now)
        return (left == 0 ? "less than 1 min left" : "\(minutes(left)) left", until.timeIntervalSince(now) <= TimeScale.soon ? .soon : .plain)
    }

    /// The line under a strip. What is in `**` stands out.
    static func under(_ thing: SharedThing, at now: Date) -> String {
        let isOffered = thing.hold?.state == .offered
        guard let first = thing.line.first else {
            return thing.hold == nil ? "the next session that asks gets it" : isOffered ? "not started yet" : "nobody waits"
        }
        var words = isOffered ? "not started yet · then **\(first.who.name)**" : "**\(first.who.name)** is next"
        if !isOffered, let start = thing.turns(at: now)?.first, thing.hold?.isOver(at: now) != true { words += ", about \(time(start))" }
        let more = thing.line.count - 1
        if more > 0 { words += isOffered ? " and \(more) more" : more == 1 ? " · then **\(thing.line[1].who.name)**" : " · then \(more) more" }
        return words
    }

    /// What may still be going on there although its turn is over.
    static func warning(_ thing: SharedThing, at now: Date) -> String? {
        leftover(thing, at: now).map { $0.who == .terminal ? "a command may still be running there" : "\($0.who.name)'s run may still be going" }
    }

    /// When a place in line gets its turn.
    static func start(_ date: Date?, isNext: Bool, in thing: SharedThing, at now: Date) -> String {
        guard let date else { return isNext ? "waits for you" : "after that" }
        guard thing.hold?.isOver(at: now) == true else { return "about \(time(date))" }
        return isNext ? "when it ends" : "after that"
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
            return thing.line.first.map { "\($0.who.name) is next, as soon as you give it back." } ?? "Nobody gets it until you give it back."
        }
        if hold.state == .offered {
            let who = hold.isCommand || hold.who == .terminal ? "The command" : hold.who.name
            if let first = thing.line.first { return "\(who) has not started yet. Skip it, and \(first.who.name) goes first." }
            return "\(who) has not started yet. If it does not, the next session that asks gets it."
        }
        if hold.isCommand || hold.who == .terminal { return "Free it, and its command goes on: Brow does not stop it." }
        return "Free it, and \(hold.who.name) is told. What it already started may still run."
    }

    static func spoken(_ thing: SharedThing, at now: Date) -> String {
        var parts = [thing.name]
        if let hold = thing.hold {
            parts.append("\(hold.who == .you ? "You keep it" : hold.state == .offered ? "It is kept for \(hold.who.name)" : hold.who.name + " has it")" + (hold.purpose.isEmpty ? "" : " for \(hold.purpose)"))
        }
        parts.append(trailing(thing, at: now).text)
        if let warning = warning(thing, at: now) { parts.append(warning) }
        parts.append(under(thing, at: now).replacingOccurrences(of: "**", with: ""))
        return parts.joined(separator: ". ")
    }

    // MARK: - Messages

    /// Beside the name of a session nobody can wake.
    static func word(_ reach: AgentReach) -> String {
        switch reach {
        case .noPlugin: return "no plugin"
        case .editor: return "editor"
        case .desktopApp: return "desktop"
        case .script: return "script"
        case .restart: return "restart"
        }
    }

    static func why(_ reach: AgentReach) -> String {
        let looks = "so Brow cannot wake it. It sees a message when it next calls Brow."
        switch reach {
        case .noPlugin: return "Brow is not in its account, so it sees no messages. Turn it on in Settings, under Claude."
        case .editor: return "It runs in an editor, " + looks
        case .desktopApp: return "It runs in the desktop app, " + looks
        case .script: return "A script runs it, " + looks
        case .restart: return "It has been open since before Brow was let in. Restart it, or type /reload-plugins in it, and Brow can wake it."
        }
    }

    static func spoken(_ talk: AgentTalk, at now: Date, unreachable: [String: AgentReach] = [:]) -> String {
        func who(_ session: AgentSession) -> String {
            [session.name, session.account?.title, unreachable[session.id].map(word)].compactMap { $0 }.joined(separator: ", ")
        }
        guard let last = talk.last else { return "\(who(talk.a)) and \(who(talk.b))" }
        let end = last.state == .unanswered ? ". No answer" : ""
        return "\(who(talk.a)), and \(who(talk.b)). \((last.fromA ? talk.a : talk.b).name) wrote \(spokenMoment(last.at, at: now)): \(last.text)\(end)"
    }

    /// When a message was written that waits, and for how long it has waited once that is an hour.
    static func sent(_ date: Date, at now: Date) -> String {
        let hours = Int(now.timeIntervalSince(date) / 3600)
        guard hours > 0 else { return moment(date, at: now) }
        return moment(date, at: now) + (hours < 24 ? ", \(hours) h ago" : hours < 48 ? ", a day ago" : ", \(hours / 24) days ago")
    }

    static func why(_ why: HeldMessage.Why) -> String {
        switch why {
        case .modesDiffer: return "One of them works without asking you, the other asks first. So you decide."
        case .modeUnknown: return "Brow cannot tell whether both of them ask you before they act. So you decide."
        case .receiverHolds: return "Your Claude Code settings keep messages from other sessions back. So you decide."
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
