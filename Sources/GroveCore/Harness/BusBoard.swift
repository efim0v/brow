// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Foundation

/// What sessions share on this Mac at one moment: the things, who has each of them, who
/// waits, and how the last turn ended. A value: `Bus` reads it from the database, `BusRules`
/// changes it, `Bus` writes back what changed.
///
/// Times that decide something are whole seconds awake (`AwakeTime`), dates are for people.
public struct BusBoard: Sendable, Equatable {
    /// A session as the bus knows it.
    public struct Member: Sendable, Equatable {
        public let id: String
        /// What the others call it.
        public var name: String?
        /// The Claude Code process that has it open, as far as is known.
        public var process: ProcessIdentity?
        /// Brow has been moving it to another account since then, and nobody has seen it run there yet.
        public var movingSince: AwakeTime?
        /// Its account.
        public var configDir: String?
        var cwd: String?
        /// How it asks for permission, in Claude Code's words. nil: not known yet.
        public var mode: String?
        /// Since when that is known. A prompt typed later says it anew.
        var modeAt: Date?
    }

    /// `brow bus with` and the command it runs. The thing is in use while either lives.
    public struct Run: Sendable, Equatable {
        public let brow: ProcessIdentity
        public var command: ProcessIdentity?
    }

    public struct Hold: Sendable, Equatable {
        public enum State: String, Sendable {
            /// Free, and kept for the next in line until `ends`.
            case offered
            case held
            /// The user keeps it for themselves.
            case user
        }

        public let thing: String
        /// Whose it is; nil for the user, and for a command started outside a session. As it was
        /// written down: `BusBoard.current` says which session goes on from it today.
        public let session: String?
        /// The command that uses it now.
        public internal(set) var run: Run?
        /// Taken with `reserve`: it stays when its command ends. A hold without this is the command's.
        public internal(set) var isReserved: Bool
        public internal(set) var state: State
        public internal(set) var purpose: String
        public internal(set) var minutes: Int
        /// It stays when the session is closed.
        public internal(set) var keep: Bool
        var boot: String
        public internal(set) var since: Int
        /// nil: no end. A command that runs longer is not cut off: see `isOverdue`.
        public internal(set) var ends: Int?
        public internal(set) var sinceDate: Date
        /// The session was seen to be closed.
        public internal(set) var closedSince: Int?
        /// It got more time while others waited, which happens once.
        public internal(set) var isExtended = false
        /// How often the session was told: of the offer, twice at most, or that the end is near.
        var told = 0
    }

    /// A place in line.
    public struct Place: Sendable, Equatable {
        /// In the order of asking.
        public let n: Int
        public let thing: String
        public let session: String?
        /// The `brow bus with` that waits here; nil when the session itself does.
        public let run: ProcessIdentity?
        public internal(set) var minutes: Int
        public internal(set) var purpose: String
        public internal(set) var keep: Bool
        var boot: String
        public internal(set) var since: Int
        /// When its turn was to come, by what the others had announced.
        public internal(set) var expected: Int?
        var closedSince: Int?
        /// The session was told that it takes much longer.
        var isTold = false
    }

    /// A turn that is over.
    public struct Past: Sendable, Equatable {
        public enum How: String, Sendable {
            case returned, ranOut = "ran out", closed, taken
            /// Offered, and nobody came.
            case missed
        }

        var n: Int?
        public let thing: String
        public let session: String?
        public let purpose: String
        public let from: Date
        public let to: Date
        public let how: How
        /// What its session left for the next one.
        public let note: String?
        /// The command that was still running with it.
        public let command: ProcessIdentity?
        /// The session knows.
        var isTold: Bool

        /// Nobody said that the work there is over.
        public var wasNeverGivenBack: Bool { how == .ranOut || how == .closed || how == .taken }
    }

    public internal(set) var members: [String: Member] = [:]
    /// Which session each moved one goes on as. Only moves Brow made.
    var moves: [String: String] = [:]
    /// What each thing is and how it is shared, by name.
    public internal(set) var things: [String: String] = [:]
    public internal(set) var holds: [String: Hold] = [:]
    /// First come, first served.
    public internal(set) var line: [Place] = []
    /// The last turn of each thing, and those a session does not know the end of yet; oldest first.
    public internal(set) var past: [Past] = []
    /// What sessions wrote to each other: all that is not settled, and what was sent in the last
    /// day; oldest first.
    public internal(set) var mail: [Message] = []

    /// The session that goes on from `id` today.
    public func current(_ id: String) -> String {
        var current = id
        var seen: Set<String> = [id]
        while let next = moves[current], seen.insert(next).inserted { current = next }
        return current
    }

    /// What to call a session. nil is a command that was started outside every session.
    public func name(of session: String?) -> String {
        guard let session else { return "a terminal" }
        return members[current(session)]?.name ?? "a session"
    }

    public func holder(of thing: String) -> String? {
        holds[thing].map { $0.state == .user ? "the user" : name(of: $0.session) }
    }

    public func line(for thing: String) -> [Place] { line.filter { $0.thing == thing } }

    /// Since when Brow has been moving the session that has this. Until that is over the clock of
    /// the hold stands still; a command goes on by itself.
    public func movingSince(_ hold: Hold) -> AwakeTime? {
        hold.run == nil && hold.state != .user ? hold.session.flatMap { members[current($0)]?.movingSince } : nil
    }

    /// The turn before the one that is on now.
    public func last(of thing: String) -> Past? { past.last { $0.thing == thing && $0.how != .missed } }

    /// The same in the words for the session `id`, or for whoever is at the terminal. A note is
    /// a message, and one that would wait for the user is not handed on.
    func before(_ thing: String, for id: String?, _ facts: BusFacts) -> Grant.Before? {
        last(of: thing).map { past in
            let isHeld = past.note != nil && !reaches(id, from: past.session, facts)
            return .init(name: name(of: past.session), how: past.how, note: isHeld ? nil : past.note, isNoteHeld: isHeld, wasNeverGivenBack: past.wasNeverGivenBack)
        }
    }

    /// What it is held for. Not said when its session belongs to an account the user has left out.
    func purpose(_ hold: Hold, _ facts: BusFacts) -> String? { hold.purpose.isEmpty || !letsIn(hold.session, facts) ? nil : hold.purpose }

    /// The announced time is over, and the command still runs.
    public func isOverdue(_ hold: Hold, at now: AwakeTime) -> Bool {
        hold.state == .held && hold.run != nil && hold.ends.map { TimeInterval($0) <= now.seconds } ?? false
    }

    func isOwn(_ session: String?, _ id: String?) -> Bool { session != nil && id != nil && current(session!) == id }
}

/// What the rules have to know about this Mac. Handed to them: they ask nothing themselves.
public struct BusFacts {
    public let now: AwakeTime
    public let date: Date
    let isRunning: (ProcessIdentity) -> Bool
    /// The process that has a session open, by Claude Code's own records.
    let process: (_ session: String) -> ProcessIdentity?
    /// Whether the first was started by the second, over however many others.
    let isInside: (ProcessIdentity, ProcessIdentity) -> Bool
    /// The user lets sessions that ask for permission and those that do not write to each other.
    let crossesModes: Bool
    /// Whether a session takes messages.
    let inbound: (BusBoard.Member) -> Inbound
    /// How the session asked for permission when the user last typed something.
    let prompted: (BusBoard.Member) -> HarnessContext.Prompted?
    /// The user has let Brow into the session's account.
    let letsIn: (BusBoard.Member) -> Bool
    /// The session's account has nothing left: a turn would fail.
    let isFull: (BusBoard.Member) -> Bool

    /// The wall clock's time at that second, if the Mac does not sleep until then. A whole second,
    /// so that it is the same at the next look.
    public func date(at seconds: Int) -> Date {
        Date(timeIntervalSince1970: (date.timeIntervalSince1970 - now.seconds).rounded() + TimeInterval(seconds))
    }
    /// The second awake at which the wall clock shows `date`.
    func second(at date: Date) -> Int { second(after: date.timeIntervalSince(self.date)) }

    var second: Int { Int(now.seconds.rounded(.down)) }
    /// Rounded up, so that nobody gets less than what was said.
    func second(after wait: TimeInterval) -> Int { Int((now.seconds + wait).rounded(.up)) }

    func isRunning(_ run: BusBoard.Run) -> Bool { isRunning(run.brow) || run.command.map(isRunning) ?? false }
    func isInside(_ process: ProcessIdentity, _ run: BusBoard.Run) -> Bool {
        isInside(process, run.brow) || run.command.map { isInside(process, $0) } ?? false
    }
}

/// Who had a thing when the user looked at it and decided something.
public enum Seen: Sendable, Equatable {
    case free
    /// `since` nil: it was not known yet, the user had only just handed the thing on.
    case turn(session: String?, state: BusBoard.Hold.State, since: Date?)
}

/// What became of something the user wanted done with a thing.
public enum UserAnswer: Sendable, Equatable {
    case done
    /// Nothing was done: the thing is not as the user saw it. `holder`: whose it is now, by
    /// `BusBoard.holder`.
    case changed(holder: String?)
    /// Nothing was done: that session is closed.
    case notOpen
}

/// What a session or a command asks for.
public struct Wish: Sendable, Equatable {
    public var thing: String
    public var minutes: Int
    public var purpose: String
    /// What the thing is and how it is shared. Needed the first time, and kept from then on.
    public var about: String?
    /// Hold it although the session is closed.
    public var keep: Bool
    /// `minutes` more for what the session has already.
    public var extend: Bool

    public init(_ thing: String, minutes: Int, for purpose: String, about: String? = nil, keep: Bool = false, extend: Bool = false) {
        self.thing = thing
        self.minutes = minutes
        self.purpose = purpose
        self.about = about
        self.keep = keep
        self.extend = extend
    }
}

public enum Reservation: Sendable, Equatable {
    /// Go ahead.
    case held(Grant)
    /// The session has it already. This is NOT a turn for whoever asks now: another of its
    /// agents may be at work there.
    case yours(Grant)
    case waiting(Waiting)
    /// One sentence that says why, and what to do.
    case refused(String)
}

/// A turn: what a session may use, and until when.
public struct Grant: Sendable, Equatable {
    public let thing: String
    public let about: String
    public let purpose: String
    public let since: Date
    /// By the wall clock, if the Mac does not sleep until then. nil: no end.
    public let until: Date?
    /// A command has it now; it is free when that ends, or goes back to its session.
    public let hasCommand: Bool
    /// The caller was itself started by the command that has the thing: nothing was written.
    public let isInside: Bool
    /// Who had it before; nil when nobody did.
    public let before: Before?

    public struct Before: Sendable, Equatable {
        public let name: String
        public let how: BusBoard.Past.How
        public let note: String?
        /// It left a note that only the user may pass on.
        public var isNoteHeld = false
        /// Its work may still be going on there: say so to whoever comes next.
        public let wasNeverGivenBack: Bool
    }
}

public struct Waiting: Sendable, Equatable {
    public let thing: String
    public let about: String
    /// 1 is next.
    public let place: Int
    /// nil in the moment nobody has it.
    public let holder: String?
    public let purpose: String?
    /// When the holder's time is over. nil: no end, the user keeps it.
    public let until: Date?
    /// When this place's turn should come, by what everyone has announced.
    public let expected: Date?
}

public enum Release: Sendable, Equatable {
    /// `next`: whose turn it is now.
    case released(next: String?)
    /// A command of the session still uses it: it is free when that ends.
    case whenItsCommandEnds
    case leftTheLine
    case notYours
}

/// Something a session has to hear about its things and its messages. It names things and
/// sessions and nothing else, so none of another session's words reach this one through it.
public enum BusNews: Sendable, Equatable {
    /// `areUrgent`: one of them asks, or answers a question of the session.
    case messages(Int, from: [String], areUrgent: Bool)
    /// To questions of the session, and none will come.
    case noAnswer(from: [String])
    /// `minutes`: how long it is kept for the session.
    case yourTurn(thing: String, minutes: Int)
    case endsSoon(thing: String, minutes: Int)
    case takenBack(thing: String)
    /// The time ran out, or the session had been closed. `next`: who has it now.
    case ended(thing: String, next: String?)
    case missed(thing: String)
    case waitsLong(thing: String)

    /// Worth waking an idle session for. The rest is told when it calls the next time.
    public var wakes: Bool {
        switch self {
        case .messages(_, _, let areUrgent): return areUrgent
        case .yourTurn, .endsSoon, .takenBack, .waitsLong, .noAnswer: return true
        case .ended(_, let next): return next != nil
        case .missed: return false
        }
    }
}
