// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Foundation

/// A session as the Agents section names it.
public struct AgentSession: Sendable, Hashable, Identifiable {
    public struct Account: Sendable, Hashable {
        public let name: String
        /// The calendar's colour of it.
        public let colorIndex: Int

        public init(name: String, colorIndex: Int) {
            self.name = name
            self.colorIndex = colorIndex
        }

        /// "Work account"; a name that says so itself stays as it is.
        var title: String { name.lowercased().hasSuffix("account") ? name : name + " account" }
    }

    public let id: String
    /// What the other sessions call it.
    public let name: String
    /// nil: an account Brow does not know.
    public let account: Account?

    public init(id: String, name: String, account: Account? = nil) {
        self.id = id
        self.name = name
        self.account = account
    }
}

/// Why nobody can wake a session: what is written to it waits until it looks by itself.
public enum AgentReach: Sendable, Hashable, CaseIterable {
    /// Brow's plugin is not in its account.
    case noPlugin
    case editor, desktopApp
    /// `claude -p`, or a program that uses Claude Code.
    case script
    /// Open since before Brow was let in.
    case restart
}

/// Who has a thing, had it or waits for it.
public enum AgentParty: Sendable, Hashable {
    case session(AgentSession)
    /// The user keeps it for themselves.
    case you
    /// A command that was started outside every session.
    case terminal

    var session: AgentSession? {
        if case .session(let session) = self { return session }
        return nil
    }

    /// In a sentence: "you", "a terminal".
    var name: String {
        switch self {
        case .session(let session): return session.name
        case .you: return "you"
        case .terminal: return "a terminal"
        }
    }

    var key: String {
        switch self {
        case .session(let session): return session.id
        case .you: return "you"
        case .terminal: return "terminal"
        }
    }
}

/// Something sessions share: who has it, who waits, and who had it before.
public struct SharedThing: Sendable, Equatable, Identifiable {
    public struct Hold: Sendable, Equatable {
        public enum State: Sendable {
            /// Kept until `until` for the one whose turn it is; it has not started yet.
            case offered
            case held
        }

        public let who: AgentParty
        public let purpose: String
        public let state: State
        public let from: Date
        /// nil: no end.
        public fileprivate(set) var until: Date?
        /// How long it is wanted for.
        public let minutes: Int
        /// Its session is closed: when it goes on to the next one.
        public fileprivate(set) var endsBecauseClosed: Date?
        /// A command uses it, which is not cut off when its time is over.
        public let isCommand: Bool
        /// Brow is moving its session to another account, and its clock stands still.
        public let isMoving: Bool
        /// The bus has not said so yet: what the user's click is about to bring.
        let isGuess: Bool
        var block: String

        public init(who: AgentParty, purpose: String, state: State = .held, from: Date, until: Date?, minutes: Int? = nil,
                    endsBecauseClosed: Date? = nil, isCommand: Bool = false, isMoving: Bool = false) {
            self.init(who: who, purpose: purpose, state: state, from: from, until: until, minutes: minutes, endsBecauseClosed: endsBecauseClosed,
                      isCommand: isCommand, isMoving: isMoving, isGuess: false)
        }

        init(who: AgentParty, purpose: String, state: State = .held, from: Date, until: Date?, minutes: Int? = nil,
             endsBecauseClosed: Date? = nil, isCommand: Bool = false, isMoving: Bool = false, isGuess: Bool) {
            self.who = who
            self.purpose = purpose
            self.state = state
            self.from = from
            self.until = until
            self.minutes = minutes ?? until.map { Int(($0.timeIntervalSince(from) / 60).rounded()) } ?? 0
            self.endsBecauseClosed = endsBecauseClosed
            self.isCommand = isCommand
            self.isMoving = isMoving
            self.isGuess = isGuess
            block = SharedThing.block(who, from)
        }

        /// The same turn, as far as is known: of a guess the moment it began is not.
        func isSame(as other: Hold) -> Bool {
            who == other.who && state == other.state && (isGuess || other.isGuess || from == other.from)
        }

        var id: String { SharedThing.block(who, from) }

        /// The announced time is over, and its command still runs.
        func isOver(at now: Date) -> Bool { state == .held && isCommand && until.map { $0 <= now } ?? false }
    }

    /// A place in line.
    public struct Turn: Sendable, Equatable, Identifiable {
        /// The store's number: the order of asking.
        public let id: Int
        public let who: AgentParty
        public let purpose: String
        public let minutes: Int
        var block: String

        public init(id: Int, who: AgentParty, purpose: String, minutes: Int) {
            self.id = id
            self.who = who
            self.purpose = purpose
            self.minutes = minutes
            block = "turn \(id)"
        }
    }

    /// A turn that is over.
    public struct Past: Sendable, Equatable, Identifiable {
        public enum How: Sendable { case returned, ranOut, closed, taken }

        public let who: AgentParty
        public let purpose: String
        public let from: Date
        public let to: Date
        public let how: How
        /// What it started may still be going on there.
        public let mayStillRun: Bool
        /// What its session left for the next one. Between some it is not handed on, but the user sees it.
        public let note: String?
        var block: String

        public init(who: AgentParty, purpose: String, from: Date, to: Date, how: How, mayStillRun: Bool = false, note: String? = nil) {
            self.who = who
            self.purpose = purpose
            self.from = from
            self.to = to
            self.how = how
            self.mayStillRun = mayStillRun
            self.note = note
            block = SharedThing.block(who, from)
        }

        public var id: String { SharedThing.block(who, from) }
    }

    public let name: String
    /// What it is and how it is shared.
    public let about: String
    /// nil: free.
    public var hold: Hold?
    /// First come, first served.
    public var line: [Turn]
    /// The newest first.
    public var past: [Past]

    public var id: String { name }

    public init(name: String, about: String, hold: Hold? = nil, line: [Turn] = [], past: [Past] = []) {
        self.name = name
        self.about = about
        self.hold = hold
        self.line = line
        self.past = past
    }

    /// Somebody has it, or it is kept for them.
    var isInUse: Bool { hold != nil }
    /// Whose turn it is can be skipped: somebody waits who could go first.
    var canSkip: Bool { hold?.state == .offered && !line.isEmpty }

    /// Nobody would miss it.
    var canForget: Bool { hold == nil && line.isEmpty }

    /// When each place in line gets its turn, if everyone takes as long as they said; nil while
    /// the user keeps it, who said nothing.
    func turns(at now: Date) -> [Date]? {
        var start = now
        if let hold {
            if hold.state == .offered { start = now.addingTimeInterval(TimeInterval(hold.minutes * 60)) }
            else if let end = hold.endsBecauseClosed ?? hold.until { start = max(end, now) }
            else { return nil }
        }
        return line.map { turn in
            defer { start = start.addingTimeInterval(TimeInterval(turn.minutes * 60)) }
            return start
        }
    }

    private static func block(_ who: AgentParty, _ from: Date) -> String { "\(who.key) \(Int(from.timeIntervalSince1970.rounded(.down)))" }

    /// The blocks on the strip stay the same ones: the next in line slides to "now" and becomes
    /// the one that has it, and that one becomes past.
    ///
    /// So do its times: they are reckoned anew from two clocks at every look, and a few
    /// milliseconds more or less are no news.
    mutating func goOn(from old: SharedThing) {
        func same(_ new: Date?, _ old: Date?) -> Date? {
            guard let new, let old, abs(new.timeIntervalSince(old)) < 2 else { return new }
            return old
        }
        if let before = old.hold, let hold, hold.isSame(as: before) {
            self.hold?.until = same(hold.until, before.until)
            self.hold?.endsBecauseClosed = same(hold.endsBecauseClosed, before.endsBecauseClosed)
        }
        // Who stands in line stands there still, whatever number it has now; one that was offered
        // the thing and did not get it stands there again.
        var before = old.line.map { (who: $0.who, id: Optional($0.id), block: $0.block) }
        if let offer = old.hold, offer.state == .offered, hold?.who != offer.who { before.append((offer.who, nil, offer.block)) }
        for byNumber in [true, false] {
            for index in line.indices where byNumber || !old.line.contains(where: { $0.id == line[index].id }) {
                guard let same = before.firstIndex(where: { byNumber ? $0.id == line[index].id : $0.who == line[index].who }) else { continue }
                line[index].block = before.remove(at: same).block
            }
        }
        for index in past.indices {
            if let same = old.past.first(where: { $0.id == past[index].id }) { past[index].block = same.block }
            else if let hold = old.hold, hold.id == past[index].id { past[index].block = hold.block }
        }
        guard let who = hold?.who, let id = hold?.id else { return }
        let inLine = Set(line.map(\.block))
        if let before = old.hold, !inLine.contains(before.block), before.id == id || (before.who == who && !past.contains { $0.id == before.id }) {
            hold?.block = before.block
        } else if let turn = old.line.first(where: { turn in turn.who == who && !inLine.contains(turn.block) }) {
            hold?.block = turn.block
        }
    }
}

/// What two sessions wrote to each other.
public struct AgentTalk: Sendable, Equatable, Identifiable {
    public struct Message: Sendable, Equatable, Identifiable {
        public enum State: Sendable {
            case read
            /// Its receiver has not looked yet.
            case unread
            /// A question, and its time is over.
            case unanswered
        }

        public let id: String
        /// Written by `a`; otherwise by `b`.
        public let fromA: Bool
        public let text: String
        public let at: Date
        public let state: State

        public init(id: String, fromA: Bool, text: String, at: Date, state: State = .read) {
            self.id = id
            self.fromA = fromA
            self.text = text
            self.at = at
            self.state = state
        }
    }

    /// Whoever wrote first stands on the left.
    public let a: AgentSession
    public let b: AgentSession
    /// The oldest first.
    public var messages: [Message]

    public init(_ a: AgentSession, _ b: AgentSession, _ messages: [Message]) {
        self.a = a
        self.b = b
        self.messages = messages
    }

    public var id: String { Self.id(a, b) }
    static func id(_ a: AgentSession, _ b: AgentSession) -> String { [a.id, b.id].sorted().joined(separator: " ") }
    var last: Message? { messages.last }
    /// How many of its messages stay folded at first.
    var earlier: Int { messages.count > Self.most + 1 ? messages.count - Self.most : 0 }
    private static let most = 8
}

/// A message that goes on only when the user says so.
public struct HeldMessage: Sendable, Equatable, Identifiable {
    public enum Why: Sendable {
        /// One of the two skips permission prompts, the other does not.
        case modesDiffer
        /// Brow cannot tell whether they do.
        case modeUnknown
        /// The settings of the receiver's account hold what other sessions write.
        case receiverHolds
    }

    public let id: String
    public let from: AgentSession
    public let to: AgentSession
    public let text: String
    public let at: Date
    public let why: Why
    /// More than this and it is cut, with a word that shows the rest.
    var isLong: Bool { text.count > 280 }

    public init(id: String, from: AgentSession, to: AgentSession, text: String, at: Date, why: Why = .modesDiffer) {
        self.id = id
        self.from = from
        self.to = to
        self.text = text
        self.at = at
        self.why = why
    }
}

/// Everything the Agents section shows, as it was at one moment.
public struct AgentsReading: Sendable, Equatable {
    /// By name.
    public var things: [SharedThing]
    /// The newest message first.
    public var talks: [AgentTalk]
    /// The oldest first.
    public var held: [HeldMessage]
    /// The sessions open now that a thing can be given to.
    public var sessions: [AgentSession]
    /// Open since before Brow was let in: they neither hear nor take turns until they are restarted.
    public var needRestart: [AgentSession]
    /// All open sessions nobody can wake, by id.
    public var unreachable: [String: AgentReach]

    public init(things: [SharedThing] = [], talks: [AgentTalk] = [], held: [HeldMessage] = [], sessions: [AgentSession] = [],
                needRestart: [AgentSession] = [], unreachable: [String: AgentReach] = [:]) {
        self.things = things
        self.talks = talks
        self.held = held
        self.sessions = sessions
        self.needRestart = needRestart
        self.unreachable = unreachable
    }

    var inUse: Int { things.filter(\.isInUse).count }
    /// How many sessions wait for a thing.
    var waiting: Int { Set(things.flatMap { $0.line.map(\.who.key) }).count }
    /// Nothing was ever shared or written.
    var isEmpty: Bool { things.isEmpty && talks.isEmpty && held.isEmpty }

    func thing(_ name: String) -> SharedThing? { things.first { $0.name == name } }

    /// This reading after `old`: the strips' blocks go on as the ones they were.
    func following(_ old: AgentsReading) -> AgentsReading {
        var next = self
        for index in next.things.indices {
            if let before = old.thing(next.things[index].name) { next.things[index].goOn(from: before) }
        }
        return next
    }
}
