// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Foundation
import GroveCore

/// What the session page knows of one session, as data. Every part comes on its own: what is
/// not known yet is nil, and the page leaves it out or says that it is being counted.
public struct SessionPage: Sendable, Equatable {
    public enum Count: Sendable, Equatable {
        /// Nobody has counted yet, or it takes no time worth a word.
        case waiting
        /// The first count of a long session: how much of it is read, 0…1.
        case counting(Double)
        case done(SessionUsage)
        /// Claude Code wrote the session in a way this version cannot count: only its subagents
        /// are known, and no number of tokens is.
        case unreadable(SessionUsage)
    }

    public let id: String
    public var messages: SessionMessages
    /// Whether the session has a transcript; nil until it was looked for. One that has just
    /// started has none before its first message.
    public var hasTranscript: Bool?
    public var count: Count
    /// What was known before the first count was over.
    public var outline: SessionOutline?
    /// Its open questions, the ones that hold up work first.
    public var questions: [Question]
    /// Answers the user gave that the session has not had yet.
    public var answersWaiting: Int

    public init(id: String, messages: SessionMessages = SessionMessages(), hasTranscript: Bool? = nil,
                count: Count = .waiting, outline: SessionOutline? = nil, questions: [Question] = [], answersWaiting: Int = 0) {
        self.id = id
        self.messages = messages
        self.hasTranscript = hasTranscript
        self.count = count
        self.outline = outline
        self.questions = questions
        self.answersWaiting = answersWaiting
    }

    /// The count to show numbers from.
    public var usage: SessionUsage? { if case .done(let usage) = count { usage } else { nil } }

    /// The context, the start and the subagents: from the count, trusted or not, else from what
    /// was found before it.
    var known: SessionOutline? {
        switch count {
        case .done(let usage), .unreadable(let usage): usage.outline
        case .waiting, .counting: outline
        }
    }

    /// "context 412K · started 14 Nov": the footer's line; nil while neither is known.
    public func footer(now: Date, calendar: Calendar = .current) -> String? {
        guard let known else { return nil }
        var parts: [String] = []
        if let context = known.contextTokens { parts.append("context \(SessionPageText.tokens(context))") }
        if let start = known.startedAt { parts.append("started \(SessionPageText.day(start, now: now, calendar: calendar))") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

/// A prompt and what Claude made of it: one entry of the page's last messages.
public struct SessionExchange: Sendable, Equatable, Identifiable {
    public let id: String
    /// nil when nobody asked: a reply older than every prompt that is known.
    public let prompt: SessionMessage?
    /// nil while Claude has said nothing yet, or never did.
    public let reply: SessionMessage?

    /// The user's own words, and not another session's.
    public var isOwn: Bool { prompt?.author == .you }

    /// What the page shows folded, and after "Earlier".
    public static let few = 3
    public static let more = 5

    /// Every exchange of `messages`, the newest first. The reply to a prompt is the last thing
    /// Claude said before the next one.
    public static func all(in messages: SessionMessages) -> [SessionExchange] {
        var found: [SessionExchange] = []
        var reply: SessionMessage?
        var names: [String: Int] = [:]
        // By its prompt, so that an entry that is open stays open while its reply is written.
        func name(_ message: SessionMessage) -> String {
            let name = message.at.map { "\(Int($0.timeIntervalSince1970 * 1000))" } ?? String(message.text.prefix(40))
            names[name, default: 0] += 1
            return names[name] == 1 ? name : "\(name)#\(names[name]!)"
        }
        for message in messages.all {
            if message.author == .claude {
                reply = message
            } else {
                found.append(SessionExchange(id: name(message), prompt: message, reply: reply))
                reply = nil
            }
        }
        if let reply { found.append(SessionExchange(id: name(reply), prompt: nil, reply: reply)) }
        return found
    }

    /// The newest `count`. When other sessions wrote all of them, the last one makes room for
    /// the user's own newest prompt: it is what they know the session by.
    public static func newest(_ count: Int, of all: [SessionExchange]) -> [SessionExchange] {
        let first = Array(all.prefix(count))
        guard first.count == count, !first.contains(where: \.isOwn),
              let own = all.dropFirst(count).first(where: \.isOwn) else { return first }
        return first.dropLast() + [own]
    }
}

/// How the page writes numbers, times and models.
public enum SessionPageText {
    /// "938", "3K", "41K", "1.2M", "270M", "88B": three figures at most.
    public static func tokens(_ count: Int) -> String {
        for (unit, name) in [(1e9, "B"), (1e6, "M"), (1e3, "K")] {
            let value = Double(count) / unit
            // 999.6K is 1M, not 1000K.
            guard value >= 0.9995 else { continue }
            let text = String(format: value < 9.95 ? "%.1f" : "%.0f", value)
            return (text.hasSuffix(".0") ? String(text.dropLast(2)) : text) + name
        }
        return String(count)
    }

    /// "11,444".
    static func whole(_ count: Int) -> String { count.formatted(.number.locale(Locale(identifier: "en_US"))) }

    /// "14 Nov", and the year when it is another one.
    public static func day(_ date: Date, now: Date, calendar: Calendar = .current) -> String {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.calendar = calendar
        format.timeZone = calendar.timeZone
        format.dateFormat = calendar.isDate(date, equalTo: now, toGranularity: .year) ? "d MMM" : "d MMM yyyy"
        return format.string(from: date)
    }

    /// "now", "6 min", "2 h 10 min", "3 d": how long a subagent has worked.
    public static func duration(_ seconds: TimeInterval) -> String {
        let minutes = Int(max(0, seconds) / 60)
        if minutes < 1 { return "now" }
        if minutes < 60 { return "\(minutes) min" }
        if minutes < 24 * 60 { return minutes % 60 == 0 ? "\(minutes / 60) h" : "\(minutes / 60) h \(minutes % 60) min" }
        return "\(minutes / (24 * 60)) d"
    }

    /// The model's family, "Opus": which version it was is in the tooltip.
    public static func family(_ id: String) -> String {
        guard id.hasPrefix("claude-") else { return id.isEmpty ? "Unknown model" : id }
        // `claude-opus-5-5`, and `claude-3-5-haiku` as they were called once.
        let word = id.split(separator: "-").dropFirst().first { Int($0) == nil }
        return word.map { $0.prefix(1).uppercased() + $0.dropFirst() } ?? id
    }

    /// "Opus 96%, Haiku 4%": every family with a share worth naming. nil when nothing was written.
    public static func mix(_ models: [SessionUsage.Span.Model]) -> String? {
        var shares: [(name: String, share: Double)] = []
        for model in models {
            let name = family(model.id)
            if let index = shares.firstIndex(where: { $0.name == name }) { shares[index].share += model.share }
            else { shares.append((name, model.share)) }
        }
        let named = shares.filter { $0.share >= 0.005 }.sorted { $0.share > $1.share }
        guard !named.isEmpty else { return nil }
        // 99.7 % is not all of it.
        func percent(_ share: Double) -> Int { named.count > 1 ? min(99, Int((share * 100).rounded())) : 100 }
        return named.map { "\($0.name) \(percent($0.share))%" }.joined(separator: ", ")
    }

    /// "Opus 5.5 90%, Opus 5.6 6%": each model by its own name.
    public static func models(_ models: [SessionUsage.Span.Model]) -> String {
        models.filter { $0.share >= 0.005 }.map {
            "\(ModelCatalog.builtIn.label($0.id)) \(Int(($0.share * 100).rounded()))%"
        }.joined(separator: ", ")
    }

    /// "3 working · 140 started"; nil when none ever was.
    public static func subagents(_ subagents: SessionUsage.Subagents) -> String? {
        guard subagents.started > 0 || !subagents.working.isEmpty else { return nil }
        let started = "\(whole(max(subagents.started, subagents.working.count))) started"
        return subagents.working.isEmpty ? started : "\(subagents.working.count) working · \(started)"
    }

    /// "44 by the session · 96 in 4 workflows"; nil when no workflow started any: then the
    /// number above says it all.
    public static func starters(_ subagents: SessionUsage.Subagents) -> String? {
        guard subagents.startedByWorkflows > 0 else { return nil }
        let runs = "\(whole(subagents.startedByWorkflows)) in \(whole(subagents.workflows)) workflow\(subagents.workflows == 1 ? "" : "s")"
        return subagents.startedBySession == 0 ? runs : "\(whole(subagents.startedBySession)) by the session · \(runs)"
    }
}
