// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Darwin
import Foundation

/// The bus between sessions: whose turn it is with what they share. The rules are in
/// `BusRules`, the state in the harness database; this carries one to the other.
///
/// Every change is one transaction with the write lock held from its first read: read the
/// board, settle what is due, apply the change, write what is different. So two callers never
/// decide on the same board, and one that is killed in the middle has done nothing.
///
/// Whatever throws means "not held". A store that is locked for two seconds, damaged or not
/// writable never lets anyone through.
public struct Bus: Sendable {
    /// How long another process may keep the store before the answer is "not held".
    public static let patience: TimeInterval = 2

    public let store: HarnessStore

    /// Give it a store opened with `Bus.patience`: `Bus.open` does.
    public init(store: HarnessStore) { self.store = store }

    public static func open(folder: HarnessFolder = .live(), context: HarnessContext = .live()) throws -> Bus {
        Bus(store: try HarnessStore(folder: folder, context: context, wait: patience))
    }

    // MARK: - For a session

    /// The calling session wants a thing for itself. Only one whose process is known: that is
    /// how it is noticed that the session was closed.
    public func reserve(_ wish: Wish, by asker: Asker) throws -> Reservation {
        guard asker.process != nil else { return .refused("Brow cannot tell which session is calling. For one command, use `brow bus with`.") }
        return try change(by: asker) { board, id, facts in board.reserve(wish, by: id, facts) }
    }

    /// Gives a thing back, or leaves its line. `note` goes to whoever has it next.
    public func release(_ thing: String, note: String? = nil, by asker: Asker) throws -> Release {
        try change(by: asker) { board, id, facts in board.release(thing, note: note, by: id, facts) }
    }

    /// What the session has to hear about its things, each once: whoever asks first tells it.
    public func takeNews(for asker: Asker) throws -> [BusNews] {
        try change(by: asker) { board, id, facts in board.takeNews(for: id, facts) }
    }

    /// The sessions of `records` with the names the others call them by. One the bus has not
    /// met yet gets its name now, so that others can write to it.
    public func names(of records: [RegisteredSession]) throws -> [String: String] {
        var names: [String: String] = [:]
        var strangers: [Asker] = []
        try store.db.read { db in
            for asker in records.map(Asker.init) {
                let row = try db.rows("SELECT name, name_given, pid, pid_started FROM session WHERE id=?", [.text(asker.id)]).first
                let given = BusName.of(asker.name)
                if let name = row?.text("name"), row?.process("pid", "pid_started") == asker.process, given == nil || given == row?.text("name_given") {
                    names[asker.id] = name
                } else { strangers.append(asker) }
            }
        }
        guard !strangers.isEmpty else { return names }
        try store.db.write { db in
            for asker in strangers {
                try store.seen(asker, store.context.date())
                names[asker.id] = try db.rows("SELECT name FROM session WHERE id=?", [.text(asker.id)]).first?.text("name")
            }
        }
        return names
    }

    // MARK: - For a command

    /// `brow` wants to run a command with the thing. Ask again after every change: the first
    /// call takes a place in line, a later one gets the turn when it has come.
    func takeTurn(_ wish: Wish, as brow: ProcessIdentity, by asker: Asker?,
                  isFirst: Bool) throws -> (answer: Reservation, board: BusBoard, now: AwakeTime) {
        // Seen once is enough: a waiting process that wrote at every look would wake all the others.
        try change(by: isFirst ? asker : nil) { board, _, facts in
            let answer = board.takeTurn(wish, as: brow, session: asker.map { board.current($0.id) }, facts)
            return (answer, board, facts.now)
        }
    }

    func began(_ command: ProcessIdentity, under brow: ProcessIdentity) throws -> Bool {
        try change { board, _ in board.began(command, under: brow) }
    }

    func finish(_ brow: ProcessIdentity) throws { try change { board, facts in board.finish(brow, facts) } }

    // MARK: - For the user

    // `seen` is what the user had before them. When the thing is not like that any more, nothing
    // is done; without it, it is done to whoever has the thing.

    /// Takes a thing from whoever has it, or stops keeping it. The next in line gets it. One that
    /// was offered it and has not come lets the next one go first.
    @discardableResult
    public func takeBack(_ thing: String, seen: Seen? = nil) throws -> UserAnswer {
        try decide(thing, seen) { board, facts in board.takeBack(thing, facts); return .done }
    }

    /// Offers a thing to `session` before everyone else.
    @discardableResult
    public func give(_ thing: String, to session: String, seen: Seen? = nil) throws -> UserAnswer {
        try decide(thing, seen) { board, facts in board.give(thing, to: session, facts) ? .done : .notOpen }
    }

    /// Nobody gets the thing until `takeBack`.
    @discardableResult
    public func keepForUser(_ thing: String, seen: Seen? = nil) throws -> UserAnswer {
        try decide(thing, seen) { board, facts in board.keepForUser(thing, facts); return .done }
    }

    private func decide(_ thing: String, _ seen: Seen?, _ body: (inout BusBoard, BusFacts) -> UserAnswer) throws -> UserAnswer {
        try change { board, facts in
            if let seen, !board.isStill(thing, seen) { return .changed(holder: board.holder(of: thing)) }
            return body(&board, facts)
        }
    }

    // MARK: - Looking

    /// The board as it is now, and the facts to read its times with. Writes only when something
    /// was due, so it may be called at every `harness.changed`.
    public func look() throws -> (board: BusBoard, facts: BusFacts) {
        let read = try store.db.read { try Self.load($0) }
        let facts = try facts()
        var settled = read
        settled.settle(facts)
        if settled != read, let written = try? change({ board, facts in (board, facts) }) { return written }
        return (settled, facts)
    }

    // MARK: - The one way to change something

    private func facts() throws -> BusFacts {
        let context = store.context
        return BusFacts(now: try context.clock(), date: context.date(), isRunning: context.isRunning, process: context.process, isInside: context.isInside)
    }

    private func change<T>(by asker: Asker? = nil, _ body: (inout BusBoard, _ session: String, BusFacts) throws -> T) throws -> T {
        try store.db.write { db in
            if let asker { try store.seen(asker, store.context.date()) }
            // After the lock: the wait for it may have been long.
            let facts = try facts()
            let before = try Self.load(db)
            var board = before
            board.settle(facts)
            let result = try body(&board, asker.map { board.current($0.id) } ?? "", facts)
            try Self.save(board, over: before, db)
            return result
        }
    }

    private func change<T>(_ body: (inout BusBoard, BusFacts) throws -> T) throws -> T {
        try change(by: nil) { board, _, facts in try body(&board, facts) }
    }

    // MARK: - Rows

    private static func load(_ db: HarnessDatabase) throws -> BusBoard {
        var board = BusBoard()
        for row in try db.rows("SELECT id, moved_to, name, pid, pid_started, moving_awake, moving_boot FROM session") {
            guard let id = row.text("id") else { continue }
            board.moves[id] = row.text("moved_to")
            let moving = row.int("moving_awake").flatMap { since in row.text("moving_boot").map { AwakeTime(boot: $0, seconds: TimeInterval(since)) } }
            board.members[id] = .init(id: id, name: row.text("name"), process: row.process("pid", "pid_started"), movingSince: moving)
        }
        for row in try db.rows("SELECT name, about FROM thing") { row.text("name").map { board.things[$0] = row.text("about") ?? "" } }
        for hold in try db.rows("SELECT * FROM hold").compactMap(BusBoard.Hold.init(row:)) { board.holds[hold.thing] = hold }
        board.line = try db.rows("SELECT * FROM queue ORDER BY n").compactMap(BusBoard.Place.init(row:))
        board.past = try db.rows("""
            SELECT * FROM past WHERE told=0 OR n IN (SELECT MAX(n) FROM past WHERE how!=? GROUP BY thing) ORDER BY n
            """, [.text(BusBoard.Past.How.missed.rawValue)]).compactMap(BusBoard.Past.init(row:))
        return board
    }

    private static func save(_ board: BusBoard, over old: BusBoard, _ db: HarnessDatabase) throws {
        for (id, member) in board.members where member != old.members[id] {
            try db.run("UPDATE session SET pid=?, pid_started=?, moving_awake=?, moving_boot=? WHERE id=?",
                       member.process.columns + [SQLValue(member.movingSince.map { Int($0.seconds) }), SQLValue(member.movingSince?.boot), .text(id)])
        }
        for (name, about) in board.things where old.things[name] == nil {
            try db.run("INSERT INTO thing(name, about) VALUES(?,?)", [.text(name), .text(about)])
        }
        for thing in old.holds.keys where board.holds[thing] == nil { try db.run("DELETE FROM hold WHERE thing=?", [.text(thing)]) }
        for (thing, hold) in board.holds where hold != old.holds[thing] {
            try db.run("""
                INSERT INTO hold(thing, session, pid, pid_started, command_pid, command_started, reserved, state, purpose, minutes, keep, boot,
                  since_awake, ends_awake, since_at, closed_awake, extended, told) VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)
                ON CONFLICT(thing) DO UPDATE SET session=excluded.session, pid=excluded.pid, pid_started=excluded.pid_started,
                  command_pid=excluded.command_pid, command_started=excluded.command_started, reserved=excluded.reserved, state=excluded.state,
                  purpose=excluded.purpose, minutes=excluded.minutes, keep=excluded.keep, boot=excluded.boot, since_awake=excluded.since_awake,
                  ends_awake=excluded.ends_awake, since_at=excluded.since_at, closed_awake=excluded.closed_awake, extended=excluded.extended,
                  told=excluded.told
                """, [.text(thing), SQLValue(hold.session)] + (hold.run?.brow).columns + (hold.run?.command).columns
                + [SQLValue(hold.isReserved), .text(hold.state.rawValue), .text(hold.purpose), .int(Int64(hold.minutes)), SQLValue(hold.keep),
                   .text(hold.boot), .int(Int64(hold.since)), SQLValue(hold.ends), SQLValue(hold.sinceDate), SQLValue(hold.closedSince),
                   SQLValue(hold.isExtended), SQLValue(hold.isTold)])
        }
        let places = Dictionary(uniqueKeysWithValues: old.line.map { ($0.n, $0) })
        for n in Set(places.keys).subtracting(board.line.map(\.n)) { try db.run("DELETE FROM queue WHERE n=?", [.int(Int64(n))]) }
        for place in board.line where place != places[place.n] {
            try db.run("""
                INSERT INTO queue(n, thing, session, pid, pid_started, minutes, purpose, keep, boot, since_awake, expected_awake, closed_awake, told)
                VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?)
                ON CONFLICT(n) DO UPDATE SET minutes=excluded.minutes, purpose=excluded.purpose, keep=excluded.keep, boot=excluded.boot,
                  since_awake=excluded.since_awake, expected_awake=excluded.expected_awake, closed_awake=excluded.closed_awake, told=excluded.told
                """, [.int(Int64(place.n)), .text(place.thing), SQLValue(place.session)] + place.run.columns
                + [.int(Int64(place.minutes)), .text(place.purpose), SQLValue(place.keep), .text(place.boot), .int(Int64(place.since)),
                   SQLValue(place.expected), SQLValue(place.closedSince), SQLValue(place.isTold)])
        }
        let known = Dictionary(uniqueKeysWithValues: old.past.compactMap { past in past.n.map { ($0, past) } })
        for past in board.past where past.n.map({ known[$0] != past }) ?? true {
            try db.run("""
                INSERT INTO past(n, thing, session, purpose, from_at, to_at, how, note, command_pid, command_started, told) VALUES(?,?,?,?,?,?,?,?,?,?,?)
                ON CONFLICT(n) DO UPDATE SET told=excluded.told
                """, [SQLValue(past.n), .text(past.thing), SQLValue(past.session), .text(past.purpose), SQLValue(past.from), SQLValue(past.to),
                      .text(past.how.rawValue), SQLValue(past.note)] + past.command.columns + [SQLValue(past.isTold)])
        }
    }

    /// The turns of a thing that are over, the last one first.
    public func past(of thing: String, most: Int = 20) throws -> [BusBoard.Past] {
        try store.db.rows("SELECT * FROM past WHERE thing=? AND how!=? ORDER BY n DESC LIMIT ?",
                          [.text(thing), .text(BusBoard.Past.How.missed.rawValue), .int(Int64(most))]).compactMap(BusBoard.Past.init(row:))
    }
}

extension BusBoard.Hold {
    init?(row: SQLRow) {
        // A state this version does not know is somebody's all the same.
        guard let thing = row.text("thing") else { return nil }
        self.init(thing: thing, session: row.text("session"),
                  run: row.process("pid", "pid_started").map { .init(brow: $0, command: row.process("command_pid", "command_started")) },
                  isReserved: row.bool("reserved"), state: row.text("state").flatMap(State.init(rawValue:)) ?? .held,
                  purpose: row.text("purpose") ?? "", minutes: row.int("minutes") ?? 0, keep: row.bool("keep"), boot: row.text("boot") ?? "",
                  since: row.int("since_awake") ?? 0, ends: row.int("ends_awake"), sinceDate: row.date("since_at") ?? .distantPast,
                  closedSince: row.int("closed_awake"), isExtended: row.bool("extended"), isTold: row.bool("told"))
    }
}

extension BusBoard.Place {
    init?(row: SQLRow) {
        guard let n = row.int("n"), let thing = row.text("thing") else { return nil }
        self.init(n: n, thing: thing, session: row.text("session"), run: row.process("pid", "pid_started"), minutes: row.int("minutes") ?? 0,
                  purpose: row.text("purpose") ?? "", keep: row.bool("keep"), boot: row.text("boot") ?? "", since: row.int("since_awake") ?? 0,
                  expected: row.int("expected_awake"), closedSince: row.int("closed_awake"), isTold: row.bool("told"))
    }
}

extension BusBoard.Past {
    init?(row: SQLRow) {
        guard let thing = row.text("thing") else { return nil }
        self.init(n: row.int("n"), thing: thing, session: row.text("session"), purpose: row.text("purpose") ?? "",
                  from: row.date("from_at") ?? .distantPast, to: row.date("to_at") ?? .distantPast,
                  how: row.text("how").flatMap(How.init(rawValue:)) ?? .returned, note: row.text("note"),
                  command: row.process("command_pid", "command_started"), isTold: row.bool("told"))
    }
}

/// Sleeps until there may be something new for whoever waits on the bus. From the kernel, not
/// by asking again and again: the store's signal file, the end of a process, and one timer
/// that stands while the Mac sleeps.
///
/// Make it before the first look at the board, so that nothing falls between the two.
public final class BusSleep {
    /// The longest sleep: a look now and then, in case a signal was lost.
    static let longest: TimeInterval = 300

    private let wake = DispatchSemaphore(value: 0)
    private let watch: HarnessWatch
    private let queue = DispatchQueue(label: "dev.artemefimov.brow.bus")
    private var ends: [ProcessIdentity: DispatchSourceProcess] = [:]

    public init(folder: HarnessFolder) {
        watch = HarnessWatch(paths: [folder.signal.path], queue: queue) { [wake] in wake.signal() }
    }

    deinit { ends.values.forEach { $0.cancel() } }

    /// Returns after a change, when one of `processes` ends, or when the clock reaches `moment`.
    /// At once when a process is new here: it may have ended before it was watched, and the
    /// board has to be looked at once more to know.
    public func sleep(until moment: Int?, now: AwakeTime, watching processes: [ProcessIdentity]) {
        for (process, source) in ends where !processes.contains(process) {
            source.cancel()
            ends[process] = nil
        }
        let new = processes.filter { ends[$0] == nil }
        for process in new {
            let source = DispatchSource.makeProcessSource(identifier: process.pid, eventMask: .exit, queue: queue)
            source.setEventHandler { [wake] in wake.signal() }
            source.resume()
            ends[process] = source
        }
        guard new.isEmpty else { return }
        let seconds = moment.map { min(max(TimeInterval($0) - now.seconds, 0), Self.longest) } ?? Self.longest
        // `DispatchTime` stands while the Mac sleeps, like the times on the board.
        _ = wake.wait(timeout: .now() + seconds + 0.01)
        // The one look that follows sees everything that has come meanwhile.
        while wake.wait(timeout: .now()) == .success {}
    }
}

extension BusBoard {
    /// The processes whose end would change something for those who wait for `thing`.
    public func processes(behind thing: String) -> [ProcessIdentity] {
        let ahead = line(for: thing).map { ($0.run, $0.session) } + (holds[thing].map { [($0.run?.brow, $0.session), ($0.run?.command, $0.session)] } ?? [])
        return ahead.compactMap { run, session in run ?? session.flatMap { members[current($0)]?.process } }
            .reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
    }
}
