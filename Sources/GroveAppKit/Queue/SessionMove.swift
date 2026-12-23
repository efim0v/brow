// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Foundation
import GroveCore

/// A session on its way to another account, as its card shows it.
public struct SessionMove: Equatable, Sendable {
    /// What the user is shown of the engine's steps.
    public enum Step: Int, CaseIterable, Sendable {
        case checking, ending, starting, going
    }

    public enum Phase: Equatable, Sendable {
        /// It is in the middle of something: what stops, in a sentence.
        case asking(String)
        case running(Step)
        /// It did not work out; the session is being started again where it was.
        case returning
        /// The copy is up: the light is there, and the names are about to change places.
        case arrived
        /// `pause`: how long it stood still. `note`: what did not come along, all of it.
        case moved(at: Date, pause: TimeInterval?, note: String?)
        /// Where it was: what happened, in a sentence. `inNewTab`: there it could be done.
        case failed(String, inNewTab: Bool)
        /// Running nowhere.
        case lost(String)
    }

    /// The session's id when it was asked for: its card keeps it (`ProjectSessionRow.card`).
    public let card: String
    /// The session it runs as while the move is under way.
    public let session: String
    /// The id it goes on under, once that is known.
    public var newSession: String?
    /// Accounts, by their names in Grove's config.
    public let from: String
    public let to: String
    public let title: String
    public let cwd: String
    /// It was not running: there is nothing to end.
    public var wasClosed = false
    public var phase: Phase
    /// What the session was doing when the move began: what its card goes on saying.
    var state: SessionState = .closed

    /// The steps there are.
    var steps: [Step] { wasClosed ? Step.allCases.filter { $0 != .ending } : Step.allCases }

    public var isUnderWay: Bool {
        switch phase {
        case .running, .returning, .arrived: return true
        case .asking, .moved, .failed, .lost: return false
        }
    }

    /// The step it is at; nil: all of them are behind it.
    var step: Step? { if case .running(let step) = phase { step } else { nil } }
    public var isMoved: Bool { if case .moved = phase { true } else { false } }

    /// How much of the way the light on the line has gone.
    var progress: Double {
        switch phase {
        case .asking, .failed, .lost: return 0
        case .running(let step): return [0.12, 0.38, 0.68, 0.94][step.rawValue]
        case .returning: return 0.2
        case .arrived, .moved: return 1
        }
    }

    // MARK: - In words

    /// The four steps, as the card lists them. `from`, `to`: what the accounts are called.
    static func words(_ step: Step, from: String, to: String) -> String {
        switch step {
        case .checking: return "Check"
        case .ending: return "End on \(from)"
        case .starting: return "Start on \(to)"
        case .going: return "Go on"
        }
    }

    /// Whether a session has to be asked about before it is ended, and in what words. nil: it
    /// waits for its user, and nothing of it is lost. `work`: what runs behind its turn, and is
    /// taken up again. `losses`: what only its user can bring back, each in a sentence. `full`:
    /// "Team is full until Thu 07:00", when the account it is to go to has no room. `alarm`: what
    /// Claude Code would leave out of any copy.
    static func question(state: SessionState, preview: SessionPreview?, work: StoppedWork = StoppedWork(), losses: [String] = [],
                         hasBackgroundCommand: Bool, full: String? = nil, alarm: String? = nil, to account: String) -> String? {
        let all = [stops(state: state, preview: preview, work: work, hasBackgroundCommand: hasBackgroundCommand, to: account)].compactMap { $0 } + losses
        let stops = all.isEmpty ? nil : all.joined(separator: " ")
        let reasons = [alarm, full.map { "\($0): the session would soon stand still there." }].compactMap { $0 }
        return reasons.isEmpty ? stops : (reasons + [stops ?? "Move it all the same?"]).joined(separator: " ")
    }

    private static func stops(state: SessionState, preview: SessionPreview?, work: StoppedWork, hasBackgroundCommand: Bool,
                              to account: String) -> String? {
        let goesOn = "Claude takes this up again on \(account)."
        switch state {
        case .working:
            if preview?.turn == .tool, preview?.tool == "Bash", let command = preview?.pendingInput {
                guard !work.isEmpty, let words = work.words(first: ["“\(command)”"]) else {
                    return "This stops “\(command)”, and Claude continues on \(account)."
                }
                return "This stops \(words). \(goesOn)"
            }
            guard !work.isEmpty, let words = work.words(first: ["its turn"]) else {
                return "Claude is working: this stops its turn, and it continues on \(account)."
            }
            return "Claude is working: this stops \(words). \(goesOn)"
        case .needsPermission:
            return "Claude waits for your permission: this closes the question, and it asks again on \(account)."
                + (work.words().map { " It also stops \($0)." } ?? "")
        case .asksYou:
            return "Claude has asked you something: this closes the question, and it continues on \(account)."
                + (work.words().map { " It also stops \($0)." } ?? "")
        case .yourTurn, .closed:
            if let words = work.words() { return "Its turn is over, but this stops \(words). \(goesOn)" }
            return hasBackgroundCommand ? "A command still runs in the background: this stops it, and Claude continues on \(account)." : nil
        }
    }

    /// "Moved from Work just now", "Moved from Work at 02:14 · 3 s pause", "Moved from Work on Thu 02:14".
    static func movedText(from account: String, at date: Date, pause: TimeInterval?, now: Date, timeZone: TimeZone = .current) -> String {
        guard now.timeIntervalSince(date) >= 60 else { return "Moved from \(account) just now" }
        return "Moved from \(account) \(QueueClock.when(date, now: now, timeZone: timeZone))"
            + (pause.map { " · \(QueueClock.pause($0)) pause" } ?? "")
    }
}

// MARK: - What the screens need of the engine

/// Where the queues are kept (`AccountQueueStore`), by the session each conversation goes on as.
public protocol QueueStoring: Sendable {
    func all() -> [String: AccountQueue]
    /// Changes the queue as it is there at this moment, and answers with what it is now.
    func change(_ session: String, _ body: @Sendable (AccountQueue?) -> AccountQueue?) throws -> AccountQueue?
}

/// What a move tells while it goes on.
public enum MoveNews: Sendable, Equatable {
    case step(SessionMove.Step)
    /// The id the copy has.
    case session(String)
    case returning
}

/// How a move ended.
public enum MoveEnd: Sendable, Equatable {
    case moved(session: String, pause: TimeInterval?, note: String?)
    /// It was never ended. The sentence is the engine's own reason.
    case kept(String)
    /// The same; and it could be done if the session opened in a new tab.
    case keptUnlessInNewTab(String)
    /// It was ended, and started again where it was. `note`: what that has cost.
    case returned(String, note: String? = nil)
    case lost(String)
}

/// The engine that moves sessions (`SessionMover`).
public protocol SessionMoving: Sendable {
    /// `accounts`: all there are, to find the session under.
    func move(_ session: String, to account: AccountConfig, accounts: [AccountConfig], newTab: Bool,
              news: @escaping @Sendable (MoveNews) -> Void) async -> MoveEnd
    /// What a move would take from the session's user that nobody but them can bring back, each in
    /// a sentence.
    func losses(_ session: String, to account: AccountConfig, accounts: [AccountConfig]) async -> [String]
    /// Opens a closed session as `account`: a copy of it, unless it is that account's own.
    /// `opening`: runs a line in a new place of a terminal.
    func resume(_ session: String, cwd: String, on account: AccountConfig, accounts: [AccountConfig], options: ResumeOptions, saying: SessionMover.Saying?,
                opening: @escaping SessionMover.Opening, news: @escaping @Sendable (MoveNews) -> Void) async -> MoveEnd
    /// Whether it can work at all: it needs `claude`, and a tool of its own in place.
    func isReady() async -> Bool
    /// Settles what a quit in the middle of a move left behind: the session it was, and the end.
    func recover() async -> [(session: String, from: String, to: String, cwd: String, end: MoveEnd)]
    /// What the user has to know of the installed Claude Code before a session is moved
    /// (`CopyRehearsal`). At once, but for a version nobody has tried yet.
    func alarm() async -> String?
}

public extension SessionMoving {
    func losses(_ session: String, to account: AccountConfig, accounts: [AccountConfig]) async -> [String] { [] }
    func alarm() async -> String? { nil }
}
