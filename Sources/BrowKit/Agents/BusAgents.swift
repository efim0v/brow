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
    private var opened: Bus?
    private weak var listener: Listener?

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
        let (kept, dirs) = lock.withLock {
            if opened?.store.isGone == true { opened = nil }
            return (opened, accounts.keys.sorted())
        }
        let bus = try kept ?? Bus.open(folder: folder, context: context ?? .live(configDirs: dirs))
        do {
            let answer = try body(bus)
            if kept == nil {
                lock.withLock {
                    if accounts.keys.sorted() == dirs { opened = bus }
                    listener?.follow(folder.signal.path)
                }
            }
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
            let known = lock.withLock { accounts }
            let records = records(known.keys.sorted())
            let reading = try bus.read(records, most: Self.mostPast)
            let board = reading.board
            let names = Names(board: board, accounts: known, records: Dictionary(records.map { ($0.sessionId, $0) }) { first, _ in first })
            // The clock of a session on its way to another account stands.
            let isMoving = board.holds.values.contains { board.movingSince($0) != nil }
            let now = isMoving ? try bus.look().facts.now : nil
            return AgentsReading(
                things: board.things.sorted { $0.key < $1.key }.map { name, about in
                    SharedThing(name: name, about: about, hold: board.holds[name].map { Self.hold($0, names, reading, now) },
                                line: board.line(for: name).map { Self.turn($0, names) }, past: (reading.past[name] ?? []).map { Self.past($0, names) })
                },
                talks: reading.talks.map { talk in
                    AgentTalk(names.session(talk.a), names.session(talk.b), talk.lines.map {
                        .init(id: $0.id, fromA: $0.isFromA, text: $0.text, at: $0.at, state: Self.state($0.state))
                    })
                },
                held: reading.held.map { message in
                    HeldMessage(id: message.id, from: names.session(message.from), to: names.session(message.to), text: message.text,
                                at: message.sentAt, why: Self.why(message.why))
                },
                sessions: names.open, needRestart: reading.unreachable.filter { $0.value == .restart }.keys.sorted().map(names.session),
                unreachable: reading.unreachable.mapValues(Self.reach))
        }
    }

    /// Who the ids on the board are. A session Brow has moved on is the one it became.
    private struct Names {
        let board: BusBoard
        let accounts: [String: AgentSession.Account]
        /// The sessions that are open now.
        let records: [String: RegisteredSession]

        func session(_ id: String) -> AgentSession {
            let id = board.current(id), record = records[id]
            // One the bus has not met has no name there yet.
            let name = board.members[id] == nil ? record.flatMap { BusName.of($0.isNamedByUser ? $0.name : ($0.cwd as NSString).lastPathComponent) } : nil
            let dir = record?.configDir ?? board.members[id]?.configDir
            return AgentSession(id: id, name: name ?? board.name(of: id), account: dir.flatMap { accounts[AccountQueue.key($0)] })
        }

        func party(_ session: String?) -> AgentParty { session.map { .session(self.session($0)) } ?? .terminal }

        /// Open now and known to the bus: it can be told that it has something.
        var open: [AgentSession] {
            board.members.keys.filter { records[$0] != nil && board.current($0) == $0 }.map(session)
                .sorted { ($0.name, $0.id) < ($1.name, $1.id) }
        }
    }

    private static func hold(_ hold: BusBoard.Hold, _ names: Names, _ reading: BusReading, _ now: AwakeTime?) -> SharedThing.Hold {
        // While Brow moves a session its clock stands: as much is left as when the move began.
        let stood = names.board.movingSince(hold).flatMap { now?.since($0) }
        let until = hold.ends.map { reading.date(at: $0).addingTimeInterval(stood ?? 0) }
        // `keep` outlives the session, a command goes on by itself. What comes first ends it.
        let closed = hold.keep || hold.run != nil || stood != nil ? nil : hold.closedSince.map { since in
            let end = reading.date(at: since).addingTimeInterval(TimeInterval(BusRules.grace))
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
                                mayStillRun: past.wasNeverGivenBack && (past.command?.isRunning ?? true), note: past.note)
    }

    private static func state(_ state: BusTalk.Line.State) -> AgentTalk.Message.State {
        switch state {
        case .read: return .read
        case .delivered: return .unread
        case .unanswered: return .unanswered
        }
    }

    private static func reach(_ why: BusReading.Unreachable) -> AgentReach {
        switch why {
        case .noPlugin: return .noPlugin
        case .editor: return .editor
        case .desktopApp: return .desktopApp
        case .script: return .script
        case .restart: return .restart
        }
    }

    private static func why(_ why: BusBoard.Message.Why?) -> HeldMessage.Why {
        switch why {
        case .modesDiffer: return .modesDiffer
        case .receiverHolds: return .receiverHolds
        case .modeUnknown, nil: return .modeUnknown
        }
    }

    /// The bus touches one file after every change, from whatever process.
    func watch(_ onChange: @escaping @Sendable () -> Void) -> AnyObject? {
        // The file is there once the store has been opened.
        _ = try? ask { _ in }
        let new = Listener(onChange)
        lock.withLock {
            listener = new
            new.follow(folder.signal.path)
        }
        return new
    }

    /// Listens to the store that is there now: one that was deleted took its file with it.
    private final class Listener {
        private let onChange: @Sendable () -> Void
        private var mark: String?
        private var watch: HarnessWatch?

        init(_ onChange: @escaping @Sendable () -> Void) { self.onChange = onChange }

        func follow(_ path: String) {
            let now = HarnessWatch.mark(path)
            guard now != mark else { return }
            mark = now
            watch = HarnessWatch(paths: [path], queue: .global(qos: .userInitiated), onChange: onChange)
        }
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

    func forget(_ thing: String) throws { try hear(try ask { try $0.forget(thing) }) }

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

    func deliver(_ message: String) throws { try hear(try ask { try $0.deliver(message) }) }
    func drop(_ message: String) throws { try hear(try ask { try $0.drop(message) }) }

    private func hear(_ wasWaiting: Bool) throws {
        guard wasWaiting else { throw Refused("This message does not wait for you any more, so nothing was changed.") }
    }
}
