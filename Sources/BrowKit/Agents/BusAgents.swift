// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Foundation
import GroveCore

/// The one place where the Agents section meets the bus: turns its board into what the section
/// shows, and what the user asks for into the bus's own calls.
final class BusAgents: AgentsSource, @unchecked Sendable {
    struct Refused: LocalizedError {
        let errorDescription: String?
        init(_ words: String) { errorDescription = words }
    }

    private let folder: HarnessFolder
    private let context: HarnessContext?
    private let records: @Sendable (_ configDirs: [String]) -> [RegisteredSession]
    private let lock = NSLock()
    private var accounts: [String: AgentSession.Account] = [:]
    /// Which account a session ran on when it was last seen open. The bus does not say.
    private var lastAccounts: [String: AgentSession.Account] = [:]
    private var opened: Bus?

    /// `context` nil: this Mac, with the accounts Brow knows.
    init(folder: HarnessFolder = .live(), context: HarnessContext? = nil,
         records: @escaping @Sendable (_ configDirs: [String]) -> [RegisteredSession] = { $0.flatMap { SessionRegistry.sessions(configDir: $0) } }) {
        self.folder = folder
        self.context = context
        self.records = records
    }

    /// Brow's accounts by config folder. False: they are the ones it had.
    @discardableResult
    func setAccounts(_ new: [String: AgentSession.Account]) -> Bool {
        lock.withLock {
            guard new != accounts else { return false }
            // The folders decide where the bus looks for a session's process.
            if Set(new.keys) != Set(accounts.keys) { opened = nil }
            accounts = new
            return true
        }
    }

    /// The bus, opened once. After an error it is opened anew: the file may have been put right.
    private func ask<T>(_ body: (Bus) throws -> T) throws -> T {
        let (kept, dirs) = lock.withLock { (opened, accounts.keys.sorted()) }
        let bus = try kept ?? Bus.open(folder: folder, context: context ?? .live(configDirs: dirs))
        do {
            let answer = try body(bus)
            if kept == nil { lock.withLock { if accounts.keys.sorted() == dirs { opened = bus } } }
            return answer
        } catch {
            lock.withLock { opened = nil }
            throw error
        }
    }

    // MARK: - Looking

    /// How many turns that are over a thing's page lists.
    static let mostPast = 20

    func read() throws -> AgentsReading {
        try ask { bus in
            let (board, facts) = try bus.look()
            let names = Names(board: board, accounts: accountsOfSessions())
            var things: [SharedThing] = []
            for (name, about) in board.things.sorted(by: { $0.key < $1.key }) {
                things.append(SharedThing(name: name, about: about, hold: board.holds[name].map { Self.hold($0, names, facts) },
                                          line: board.line(for: name).map { Self.turn($0, names) },
                                          past: try bus.past(of: name, most: Self.mostPast).map { Self.past($0, names) }))
            }
            // `talks`, `held` and `needRestart` are filled here when the bus has messages.
            return AgentsReading(things: things, sessions: names.open)
        }
    }

    /// The accounts of the sessions that are open now, and of those seen open before.
    private func accountsOfSessions() -> (open: Set<String>, of: [String: AgentSession.Account]) {
        let known = lock.withLock { accounts }
        var open = Set<String>()
        var now: [String: AgentSession.Account] = [:]
        for record in records(known.keys.sorted()) {
            open.insert(record.sessionId)
            now[record.sessionId] = known[NotchBadges.key(record.configDir)]
        }
        return lock.withLock {
            lastAccounts.merge(now) { $1 }
            return (open, lastAccounts)
        }
    }

    /// Who the ids on the board are. A session Brow has moved on is the one it became.
    private struct Names {
        let board: BusBoard
        let accounts: (open: Set<String>, of: [String: AgentSession.Account])

        func session(_ id: String) -> AgentSession {
            let id = board.current(id)
            return AgentSession(id: id, name: board.name(of: id), account: accounts.of[id])
        }

        func party(_ session: String?) -> AgentParty { session.map { .session(self.session($0)) } ?? .terminal }

        /// Open now and known to the bus: it can be told that it has something.
        var open: [AgentSession] {
            board.members.keys.filter { accounts.open.contains($0) && board.current($0) == $0 }.map(session)
                .sorted { ($0.name, $0.id) < ($1.name, $1.id) }
        }
    }

    private static func hold(_ hold: BusBoard.Hold, _ names: Names, _ facts: BusFacts) -> SharedThing.Hold {
        // While Brow moves a session its clock stands: as much is left as when the move began.
        let stood = names.board.movingSince(hold).map { facts.now.since($0) }
        let until = hold.ends.map { facts.date(at: $0).addingTimeInterval(stood ?? 0) }
        // `keep` outlives the session, a command goes on by itself. What comes first ends it.
        let closed = hold.keep || hold.run != nil || stood != nil ? nil : hold.closedSince.map { since in
            let end = facts.date(at: since).addingTimeInterval(TimeInterval(BusRules.grace))
            return until.map { min($0, end) } ?? end
        }
        return SharedThing.Hold(who: hold.state == .user ? .you : names.party(hold.session), purpose: hold.purpose,
                                state: hold.state == .offered ? .offered : .held, from: hold.sinceDate, until: until, minutes: hold.minutes,
                                endsBecauseClosed: closed, isCommand: hold.run != nil, isMoving: stood != nil)
    }

    private static func turn(_ place: BusBoard.Place, _ names: Names) -> SharedThing.Turn {
        SharedThing.Turn(id: place.n, who: names.party(place.session), purpose: place.purpose, minutes: place.minutes)
    }

    private static func past(_ past: BusBoard.Past, _ names: Names) -> SharedThing.Past {
        let how: SharedThing.Past.How
        switch past.how {
        case .returned, .missed: how = .returned
        case .ranOut: how = .ranOut
        case .closed: how = .closed
        case .taken: how = .taken
        }
        return SharedThing.Past(who: names.party(past.session), purpose: past.purpose, from: past.from, to: past.to, how: how,
                                // Of a command it is known; of what a session started it is not.
                                mayStillRun: past.wasNeverGivenBack && (past.command?.isRunning ?? true))
    }

    /// The bus touches one file after every change, from whatever process.
    func watch(_ onChange: @escaping @Sendable () -> Void) -> AnyObject? {
        // The file is there once the store has been opened.
        _ = try? ask { _ in }
        return HarnessWatch(paths: [folder.signal.path], queue: .global(qos: .userInitiated), onChange: onChange)
    }

    // MARK: - Doing

    func takeBack(_ thing: String, from hold: SharedThing.Hold) throws {
        try hear(try ask { try $0.takeBack(thing, seen: Self.seen(hold)) })
    }

    func give(_ thing: String, from hold: SharedThing.Hold?, to session: String) throws {
        try hear(try ask { try $0.give(thing, to: session, seen: Self.seen(hold)) })
    }

    func keepForUser(_ thing: String, from hold: SharedThing.Hold?) throws {
        try hear(try ask { try $0.keepForUser(thing, seen: Self.seen(hold)) })
    }

    private static func seen(_ hold: SharedThing.Hold?) -> Seen {
        guard let hold else { return .free }
        return .turn(session: hold.who.session?.id, state: hold.who == .you ? .user : hold.state == .offered ? .offered : .held,
                     since: hold.isGuess ? nil : hold.from)
    }

    private func hear(_ answer: UserAnswer) throws {
        switch answer {
        case .done: return
        case .notOpen: throw Refused("That session is not open any more, so nothing was changed.")
        case .changed(nil): throw Refused("It was given back meanwhile, so nothing was changed.")
        case .changed(let holder?): throw Refused("Meanwhile \(holder == "the user" ? "you have" : holder + " has") it, so nothing was changed.")
        }
    }

    // The bus has no messages yet, so `read` shows none that could be let on or dropped.
    func deliver(_ message: String) throws { throw Refused("This version of Brow cannot deliver messages yet.") }
    func drop(_ message: String) throws { throw Refused("This version of Brow cannot drop messages yet.") }
}
