// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Foundation

// What sessions write to each other: its own part of the board, and the rules for it. Pure, as
// `BusRules` is. The text of a message is another session's words: it leaves here through
// `takeMail` alone, as data, and is in no line that wakes anybody.

extension BusRules {
    public static let mostText = 1200
    /// How long a question waits for its answer, in minutes: when nothing is said, and at most.
    static let answerMinutes = 30
    static let mostAnswerMinutes = 12 * 60
    /// Questions beyond these wait until their receiver looks by itself: between two sessions in
    /// an hour, and for one session in an hour and in a day.
    static let wakesOfAPair = 6
    static let wakesInAnHour = 10
    static let wakesInADay = 30
    /// The same words to the same session go once in this time.
    static let sameText: TimeInterval = 3600
    /// A session that was woken for something and did not look is woken once more, this much later.
    static let tellAgain = Int(HarnessStore.knockAgain)
    static let tells = HarnessStore.knocks
}

/// What a session wants to write to another one.
public struct Letter: Sendable, Equatable {
    /// The name of one session. May be left out in an answer.
    public var to: String?
    public var text: String
    /// It wants an answer, within `minutes`.
    public var asks: Bool
    public var minutes: Int?
    /// The question this answers. nil: the one of that session that is read and still open, if there is one.
    public var answers: String?

    public init(to: String?, _ text: String, asks: Bool = false, minutes: Int? = nil, answers: String? = nil) {
        self.to = to
        self.text = text
        self.asks = asks
        self.minutes = minutes
        self.answers = answers
    }
}

public enum Sent: Sendable, Equatable {
    case sent(BusBoard.Message)
    /// One sentence that says why, and what to do.
    case refused(String)
}

/// What a session gets when it looks for its messages.
public struct BusMail: Sendable, Equatable {
    /// To it. A question it has read and not answered is among them again.
    public var messages: [BusBoard.Message] = []
    /// Its own questions that will not be answered.
    public var unanswered: [BusBoard.Message] = []

    public init() {}
    public var isEmpty: Bool { messages.isEmpty && unanswered.isEmpty }
}

extension BusBoard {
    public struct Message: Sendable, Equatable, Identifiable {
        public enum State: String, Sendable {
            /// Kept until the user lets it through.
            case held
            case sent
            /// The user did not let it through.
            case dropped
        }

        /// Why the user has to let it through. Still there when they have.
        public enum Why: String, Sendable {
            /// One of the two asks before it does something, the other does not.
            case modesDiffer = "modes differ"
            /// Of one of them it is not known.
            case modeUnknown = "mode unknown"
            /// The receiver's settings hold what other sessions write (`crossSessionInbound`).
            case receiverHolds = "receiver holds"
        }

        /// How a question ended.
        public enum Outcome: String, Sendable {
            case answered
            /// Nobody answered in time.
            case late = "no answer"
            case dropped
        }

        public let id: String
        /// Both as they were written down: `BusBoard.current` says who goes on from them today.
        public let from: String
        public let to: String
        public internal(set) var text: String
        public let asks: Bool
        public let answers: String?
        public let sentAt: Date
        public internal(set) var state: State
        public internal(set) var why: Why?
        public internal(set) var readAt: Date?
        public internal(set) var outcome: Outcome?
        /// It was not one too many.
        public let wakes: Bool
        let minutes: Int
        var boot: String
        /// When a question has waited long enough.
        public internal(set) var due: Int?
        /// How often its receiver was woken for it, and when last.
        var told = 0
        var toldAt: Int?
        /// How far the sender of a question knows its outcome.
        var sendersKnowledge = Knowledge.nothing

        enum Knowledge: Int { case nothing, wasTold, hasRead }

        /// A question that still waits for its answer.
        public var isOpen: Bool { asks && outcome == nil }
        /// It is worth a turn of a session that rests: a question that is open, or an answer that
        /// came in time. Everything else is read when the session looks for another reason.
        public var startsATurn: Bool { wakes && (isOpen || answers != nil) }
    }

    /// The session others know by `name` today.
    func session(named name: String) -> String? {
        guard let name = BusName.of(name) else { return nil }
        return members.values.first { $0.name == name && moves[$0.id] == nil }?.id
    }

    // MARK: - What time and the user's settings have decided

    /// Part of `settle`.
    mutating func settleMail(_ facts: BusFacts) {
        for index in mail.indices where mail[index].boot != facts.now.boot {
            mail[index].boot = facts.now.boot
            if mail[index].due != nil { mail[index].due = facts.second(after: TimeInterval(mail[index].minutes * 60)) }
            if mail[index].toldAt != nil { mail[index].toldAt = facts.second }
        }
        for index in mail.indices where mail[index].readAt == nil && mail[index].state != .dropped {
            // The user has left out the account of one of them: what is under way goes no further.
            guard letsIn(mail[index].from, facts), letsIn(mail[index].to, facts) else {
                drop(index)
                continue
            }
            // Modes change, and the one of a session that has just begun is not known at once. What
            // the user has let through stays so.
            switch (mail[index].state, mail[index].why) {
            case (.sent, nil):
                if gap(mail[index].from, mail[index].to, facts) == .modesDiffer { (mail[index].state, mail[index].why) = (.held, .modesDiffer) }
            case (.held, .modesDiffer), (.held, .modeUnknown):
                mail[index].why = obstacle(mail[index].from, mail[index].to, facts)
                if mail[index].why == nil { pass(index, facts) }
            default: break
            }
        }
        for index in mail.indices where mail[index].isOpen {
            if let due = mail[index].due, TimeInterval(due) <= facts.now.seconds { mail[index].outcome = .late }
        }
    }

    func letsIn(_ session: String?, _ facts: BusFacts) -> Bool { session.flatMap { members[current($0)] }.map(facts.letsIn) ?? true }

    /// What the user has typed since says anew how a session asks for permission.
    private mutating func freshen(_ ids: [String], _ facts: BusFacts) {
        for id in ids {
            guard let member = members[id], let prompt = facts.prompted(member), member.mode == nil || prompt.at > member.modeAt ?? .distantPast else { continue }
            members[id]?.mode = prompt.mode
            members[id]?.modeAt = prompt.at
        }
    }

    /// Whether what `from` left for whoever comes next may be shown to `id` without the user.
    func reaches(_ id: String?, from: String?, _ facts: BusFacts) -> Bool {
        guard let id, let from, !isOwn(from, id) else { return true }
        return letsIn(from, facts) && gap(from, id, facts) == nil && (members[id].map(facts.inbound) ?? .accept) == .accept
    }

    /// Whether the two may write to each other without the user: nil, or why not.
    private func gap(_ from: String, _ to: String, _ facts: BusFacts) -> Message.Why? {
        if facts.crossesModes { return nil }
        guard let from = members[current(from)]?.mode, let to = members[current(to)]?.mode else { return .modeUnknown }
        return (from == ClaudeLaunchFlags.bypass) == (to == ClaudeLaunchFlags.bypass) ? nil : .modesDiffer
    }

    /// The same, with what the receiver's own settings say.
    private func obstacle(_ from: String, _ to: String, _ facts: BusFacts) -> Message.Why? {
        gap(from, to, facts) ?? (members[current(to)].map(facts.inbound) == .hold ? .receiverHolds : nil)
    }

    private mutating func pass(_ index: Int, _ facts: BusFacts) {
        mail[index].state = .sent
        mail[index].answers.map { answered($0) }
        guard mail[index].asks else { return }
        // A question waits for its answer from when it can be read. So one that has waited too long
        // for the user is open again, although its sender was told that nobody has answered.
        (mail[index].outcome, mail[index].sendersKnowledge) = (nil, .nothing)
        mail[index].due = facts.second(after: TimeInterval(mail[index].minutes * 60))
    }

    func mailMoments() -> [Int] {
        mail.flatMap { message -> [Int] in
            var moments = message.isOpen ? [message.due].compactMap { $0 } : []
            if message.state == .sent, message.readAt == nil, message.startsATurn, (1..<BusRules.tells).contains(message.told), let at = message.toldAt {
                moments.append(at + BusRules.tellAgain)
            }
            return moments
        }
    }

    // MARK: - What a session does

    /// `id`: what the message will be called.
    mutating func send(_ letter: Letter, as id: String, by from: String, _ facts: BusFacts) -> Sent {
        guard let text = Self.readable(letter.text) else { return .refused("`text` is empty.") }
        guard text.count <= BusRules.mostText else {
            return .refused("`text` has \(text.count) characters, and at most \(BusRules.mostText) go through. Say what matters and name the file for the rest.")
        }
        let minutes = letter.minutes ?? BusRules.answerMinutes
        guard (1...BusRules.mostAnswerMinutes).contains(minutes) else {
            return .refused("`answer_within` is 1 to \(BusRules.mostAnswerMinutes) minutes.")
        }
        var question = letter.answers.flatMap { asked in mail.firstIndex { $0.id == asked && $0.asks && $0.state == .sent && isOwn($0.to, from) } }
        if let asked = letter.answers, question == nil { return .refused("“\(asked.prefix(20))” is not a question to this session. `around` lists those that are.") }
        let to: String
        if let name = letter.to {
            guard let id = session(named: name) else { return .refused("No session is called “\(name.prefix(40))”. `around` lists them. A message goes to one session.") }
            to = id
        } else if let question { to = current(mail[question].from) } else { return .refused("Say in `to` which session it is for: `around` lists them.") }
        guard to != from else { return .refused("That is this session itself.") }
        // Often said without `answers`. As a note it would wake nobody, and the one that asked waits on.
        if question == nil, !letter.asks {
            let open = mail.indices.filter { mail[$0].isOpen && mail[$0].readAt != nil && mail[$0].state == .sent && isOwn(mail[$0].to, from) && current(mail[$0].from) == to }
            guard open.count < 2 else {
                return .refused("\(name(of: to)) waits for \(open.count) answers. Say in `answers` which one this is: "
                    + open.map { "\(mail[$0].id) (“\(mail[$0].text.prefix(60))”)" }.joined(separator: ", ") + ".")
            }
            question = open.first
        }
        if let question, current(mail[question].from) != to { return .refused("\(mail[question].id) is from \(name(of: mail[question].from)), not from \(name(of: to)).") }
        guard members[to].map(facts.inbound) != .refuse else {
            return .refused("The user has set that \(name(of: to)) takes nothing from other sessions. Tell the user what it should know.")
        }
        guard !mail.contains(where: { $0.text == text && $0.state != .dropped && isOwn($0.from, from) && isOwn($0.to, to)
            && facts.date.timeIntervalSince($0.sentAt) < BusRules.sameText }) else {
            return .refused("\(name(of: to)) got the same text from you less than an hour ago, so it was not sent again.")
        }
        guard letsIn(to, facts) else {
            return .refused("The user has left the account of \(name(of: to)) out of Brow, so nothing goes to it. Tell the user what it should know.")
        }
        freshen([from, to], facts)
        // The one answer a question gets. Whatever comes after it, or asks something back, is a
        // message like any other: two that go on answering each other would need nobody's leave,
        // and keep each other awake.
        let isTheAnswer = question.map { mail[$0].isOpen } ?? false && !letter.asks
        // Who lets a question through wants its answer.
        let letThrough = isTheAnswer ? question.flatMap { mail[$0].why } : nil
        let why = letThrough ?? obstacle(from, to, facts)
        let wakes = isTheAnswer || (letter.asks && !isOftenWoken(to, from: from, facts))
        if let question, mail[question].isOpen, letter.asks, !wakes || why != nil {
            // Its sender would not hear of the answer, and wait on.
            return .refused("\(name(of: to)) waits for this answer, and a question back would \(why == nil ? "not wake it: it was asked too often this hour" : "have to wait for the user"). "
                + "Answer without `asks`.")
        }
        let message = Message(id: id, from: from, to: to, text: text, asks: letter.asks, answers: question.map { mail[$0].id }, sentAt: facts.date,
                              state: why == nil || letThrough != nil ? .sent : .held, why: why,
                              wakes: wakes, minutes: minutes, boot: facts.now.boot, due: letter.asks ? facts.second(after: TimeInterval(minutes * 60)) : nil)
        mail.append(message)
        // One that waits for the user may never come: the question goes on until it does.
        if message.state == .sent { message.answers.map { answered($0) } }
        return .sent(message)
    }

    private mutating func answered(_ question: String) {
        guard let index = mail.firstIndex(where: { $0.id == question }) else { return }
        (mail[index].outcome, mail[index].sendersKnowledge) = (.answered, .hasRead)
    }

    private func isOftenWoken(_ to: String, from: String, _ facts: BusFacts) -> Bool {
        func waking(_ within: TimeInterval) -> [Message] {
            mail.filter { $0.wakes && $0.state != .dropped && facts.date.timeIntervalSince($0.sentAt) < within }
        }
        let hour = waking(3600)
        return hour.filter { (isOwn($0.to, to) && isOwn($0.from, from)) || (isOwn($0.to, from) && isOwn($0.from, to)) }.count >= BusRules.wakesOfAPair
            || hour.filter { isOwn($0.to, to) }.count >= BusRules.wakesInAnHour
            || waking(86_400).filter { isOwn($0.to, to) }.count >= BusRules.wakesInADay
    }

    /// Without what cannot be seen: such characters only serve to hide something.
    private static func readable(_ text: String) -> String? {
        let seen = text.withoutHidden.trimmingCharacters(in: .whitespacesAndNewlines)
        return seen.isEmpty ? nil : seen
    }

    /// Hands the session its messages. From now on it has read them.
    mutating func takeMail(for id: String, _ facts: BusFacts) -> BusMail {
        var taken = BusMail()
        for index in mail.indices {
            if mail[index].state == .sent, isOwn(mail[index].to, id), mail[index].readAt == nil || mail[index].isOpen {
                taken.messages.append(mail[index])
                if mail[index].readAt == nil { mail[index].readAt = facts.date }
            }
            if isOwn(mail[index].from, id), let outcome = mail[index].outcome, outcome != .answered, mail[index].sendersKnowledge != .hasRead {
                taken.unanswered.append(mail[index])
                mail[index].sendersKnowledge = .hasRead
            }
        }
        return taken
    }

    /// It did not reach the session after all.
    mutating func giveBack(_ taken: BusMail) {
        for message in taken.messages where message.readAt == nil {
            guard let index = mail.firstIndex(where: { $0.id == message.id }) else { continue }
            (mail[index].readAt, mail[index].told, mail[index].toldAt) = (nil, 0, nil)
        }
        for message in taken.unanswered {
            guard let index = mail.firstIndex(where: { $0.id == message.id }) else { continue }
            mail[index].sendersKnowledge = .nothing
        }
    }

    // MARK: - What the user does

    /// False: it does not wait for the user any more.
    mutating func deliver(_ id: String, _ facts: BusFacts) -> Bool {
        guard let index = mail.firstIndex(where: { $0.id == id && $0.state == .held }) else { return false }
        pass(index, facts)
        return true
    }

    mutating func drop(_ id: String) -> Bool {
        guard let index = mail.firstIndex(where: { $0.id == id && $0.state == .held }) else { return false }
        drop(index)
        return true
    }

    private mutating func drop(_ index: Int) {
        mail[index].state = .dropped
        if mail[index].isOpen { mail[index].outcome = .dropped }
    }

    // MARK: - What a session has to hear

    /// The places on the board of what `id` could read now and has not.
    func unread(by id: String) -> [Int] { mail.indices.filter { mail[$0].state == .sent && mail[$0].readAt == nil && isOwn(mail[$0].to, id) } }

    /// Part of `takeNews`: that something waits, and not what it says.
    mutating func takeMailNews(for id: String, _ facts: BusFacts) -> [BusNews] {
        var news: [BusNews] = []
        let unread = unread(by: id)
        let due = unread.filter { index in
            let message = mail[index]
            return message.told == 0 || (message.startsATurn && message.told < BusRules.tells && facts.second >= (message.toldAt ?? 0) + BusRules.tellAgain)
        }
        if !due.isEmpty {
            var names: [String] = []
            for index in unread {
                let name = name(of: mail[index].from)
                if !names.contains(name) { names.append(name) }
                mail[index].told += 1
                mail[index].toldAt = facts.second
            }
            news.append(.messages(unread.count, from: names, areUrgent: due.contains { mail[$0].startsATurn }))
        }
        var silent: [String] = []
        for index in mail.indices where mail[index].sendersKnowledge == .nothing && isOwn(mail[index].from, id) {
            guard let outcome = mail[index].outcome, outcome != .answered else { continue }
            mail[index].sendersKnowledge = .wasTold
            let name = name(of: mail[index].to)
            if !silent.contains(name) { silent.append(name) }
        }
        return silent.isEmpty ? news : news + [.noAnswer(from: silent)]
    }
}

/// Whether a session takes messages from other sessions: Claude Code's `crossSessionInbound`.
public enum Inbound: String, Sendable, Comparable {
    case accept, hold, refuse

    private var strictness: Int { self == .accept ? 0 : self == .hold ? 1 : 2 }
    public static func < (one: Inbound, other: Inbound) -> Bool { one.strictness < other.strictness }

    /// Of several files the strictest counts: nothing gets in that one of them keeps out.
    static func of(configDir: String?, cwd: String?, managed: String = "/Library/Application Support/ClaudeCode/managed-settings.json") -> Inbound {
        let files = [managed] + (configDir.map { [expandTilde($0) + "/settings.json"] } ?? [])
            + (cwd.map { [$0 + "/.claude/settings.json", $0 + "/.claude/settings.local.json"] } ?? [])
        return files.compactMap { (McpFiles.object($0)["crossSessionInbound"] as? String).flatMap(Inbound.init(rawValue:)) }.max() ?? .accept
    }
}

extension BusNews {
    /// The line that wakes a session. Brow's own words and checked names, nothing else. Each names
    /// a tool: a session that is woken time and again and calls none is not woken any more.
    public var line: String {
        switch self {
        case .messages(let count, let names, _):
            return "Brow: \(count == 1 ? "1 message" : "\(count) messages") from \(Self.some(names)) wait\(count == 1 ? "s" : ""). Call \"around\"."
        case .noAnswer(let names): return "Brow: no answer from \(Self.some(names)). Call \"around\"."
        case .yourTurn(let thing, let minutes): return "Brow: \(thing) is free and kept for you for \(Self.time(minutes)). Call \"reserve\"."
        case .endsSoon(let thing, let minutes):
            return "Brow: your time with \(thing) ends in \(Self.time(minutes)), and others wait. Call \"release\", or \"reserve\" with extend."
        case .takenBack(let thing): return "Brow: the user has taken \(thing) back. Stop using it. Call \"around\"."
        case .ended(let thing, let next?): return "Brow: your time with \(thing) is over, and \(next) has it now. Stop using it. Call \"around\"."
        case .ended(let thing, nil): return "Brow: your time with \(thing) is over. Call \"reserve\" if you still need it."
        case .missed(let thing): return "Brow: \(thing) was kept for you, and nobody came. Call \"reserve\" if you still need it."
        case .waitsLong(let thing): return "Brow: \(thing) takes much longer than announced. Do something else. Call \"around\"."
        }
    }

    private static func some(_ names: [String]) -> String { names.count > 2 ? "\(names.count) sessions" : names.joined(separator: " and ") }

    private static func time(_ minutes: Int) -> String { minutes == 1 ? "1 minute" : "\(minutes) minutes" }
}
