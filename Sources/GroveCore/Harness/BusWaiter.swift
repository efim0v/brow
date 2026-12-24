// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Darwin
import Foundation

/// `brow bus wait`: sits by one session and sleeps until there is something for it: the user's
/// answers, a message, its turn. Then it ends with 2, and Claude Code hands its line to the
/// session: one that rests starts a turn, one that works reads it at its next step.
///
/// Claude Code starts it as a hook, at the start of a session and after each turn, so it is
/// there again when it has woken the session. Nobody types into a session, and nothing runs that
/// outlives it.
///
/// There are two for each Claude Code process: one looks, and the other takes its place when it
/// has gone, for what comes before the turn it has begun is over. They belong to the process and
/// not to a session: `/clear` and `/resume` change that inside one.
public struct BusWaiter {
    /// The hook that starts it, for whoever puts it into an account.
    public enum Hook {
        /// Both have to be served: a session that has just been opened waits as one that has ended a turn.
        public static let events = ["SessionStart", "Stop"]
        /// Two weeks. Claude Code cannot count much further than three.
        public static let timeout = 14 * 86_400
        /// Not under `claude -p`, nor in an editor: Claude Code waits there for a hook like this
        /// one and never ends. Also in `run`; but before `brow` starts, and whatever `brow` it is.
        public static let command = #"[ "$CLAUDE_CODE_ENTRYPOINT" = cli ] || exit 0; b="$HOME/Library/Application Support/Brow/bin/brow"; "#
            + #"[ -x "$b" ] || exit 0; exec "$b" bus wait"#
        /// What stands before the line for the model, in place of Claude Code's own "Stop hook
        /// blocking error". It says who Brow is and how to get at its tools: a session that was
        /// just cleared has been told neither when it is woken, and would do nothing.
        public static let message = "From Brow, the Mac app the user has set up for their Claude sessions. If you do not see its tools, load them with ToolSearch:"
        /// What the user sees.
        public static let summary = "Brow has something for this session"

        /// As it stands in a `hooks.json`.
        public static var json: [String: Any] {
            ["type": "command", "asyncRewake": true, "timeout": timeout, "command": command, "rewakeMessage": message, "rewakeSummary": summary]
        }
    }

    /// What wakes a session. Everything else this process can end with leaves it alone.
    public static let wakes: Int32 = 2

    let folder: HarnessFolder
    let context: HarnessContext
    let configDirs: [String]
    let limits: McpContext
    let say: (String) -> Void

    /// `configDirs`: account folders besides those `Asker.configDirs` finds. `say`: gets the lines
    /// for the session.
    public init(folder: HarnessFolder = .live(), configDirs: [String] = [], limits: McpContext = McpContext(), say: @escaping (String) -> Void) {
        self.folder = folder
        self.configDirs = configDirs
        var context = HarnessContext.live(configDirs: configDirs, home: limits.home)
        context.useLimits(of: limits)
        self.context = context
        self.limits = limits
        self.say = say
    }

    /// `input`: what Claude Code gives the hook. Returns the exit code. Whatever goes wrong, the
    /// session hears nothing of it.
    public func run(input: Data) -> Int32 {
        guard limits.environment["CLAUDE_CODE_ENTRYPOINT"] == "cli", let session = findSession(), let claude = session.process,
              let me = ProcessIdentity(pid: getpid()), isWanted(session.configDir) else { return 0 }
        do {
            let bus = try patiently(claude) { try Bus.open(folder: folder, context: context) }
            try autoreleasepool { try patiently(claude) { try greet(session, (try? JSONSerialization.jsonObject(with: input)) as? [String: Any], bus) } }
            return try sit(by: claude, as: me, bus)
        } catch { return 0 }
    }

    /// The session this is a hook of. Claude Code's record of a new one may come a moment later.
    private func findSession() -> Asker? {
        for attempt in 0..<20 {
            if attempt > 0 { usleep(250_000) }
            if let asker = Asker.current(configDirs: configDirs, environment: limits.environment, home: limits.home), asker.process != nil { return asker }
        }
        return nil
    }

    private func greet(_ session: Asker, _ hook: [String: Any]?, _ bus: Bus) throws {
        switch hook?["hook_event_name"] as? String {
        case "SessionStart": try bus.store.sessionStarted(session, now: context.date())
        // Whether another one waits here already or not: this is when it is said.
        case "Stop": if let mode = hook?["permission_mode"] as? String { try bus.noteMode(of: session, in: mode) }
        default: break
        }
    }

    // MARK: - Sitting there

    private func sit(by claude: ProcessIdentity, as me: ProcessIdentity, _ bus: Bus) throws -> Int32 {
        // Made before the first look, so that nothing falls between the two.
        let sleep = BusSleep(folder: folder)
        while context.isRunning(claude) {
            // Nothing else here lets go of what a look has read, and the sleep may last for days.
            switch try autoreleasepool(invoking: { try next(by: claude, as: me, bus) }) {
            case .end(let code): return code
            case .sleep(let until, let now, let processes): sleep.sleep(until: until, now: now, watching: [claude] + processes)
            }
        }
        return 0
    }

    private enum Step {
        case end(Int32)
        case sleep(until: Int?, now: AwakeTime, watching: [ProcessIdentity])
    }

    private func next(by claude: ProcessIdentity, as me: ProcessIdentity, _ bus: Bus) throws -> Step {
        let now = try context.clock()
        guard let record = SessionRegistry.session(of: claude.pid, in: Asker.configDirs(also: configDirs, environment: limits.environment, home: limits.home)) else {
            // Being written just now.
            return .sleep(until: Int(now.seconds) + 5, now: now, watching: [])
        }
        // The next turn has one that sits by the new store.
        guard isWanted(record.configDir), !bus.store.isGone else { return .end(0) }
        switch try patiently(claude, { try bus.takePost(by: claude, as: me) }) {
        case .none: return .end(0)
        case .reserve(let active): return .sleep(until: nil, now: now, watching: [active])
        case .active:
            let seen = try patiently(claude) { try look(for: record, bus) }
            guard !seen.lines.isEmpty else { return .sleep(until: seen.next, now: seen.now, watching: seen.processes) }
            say(seen.lines.joined(separator: "\n"))
            return .end(Self.wakes)
        }
    }

    /// The user has switched it all off, or this account: then nobody sits here.
    private func isWanted(_ configDir: String?) -> Bool {
        let switches = McpSwitches(folder: folder.root.path)
        return (switches.isOn(.messages) || switches.isOn(.questions)) && configDir.map(switches.letsIn) != false
    }

    private struct Look {
        var lines: [String] = []
        /// When to look again if nothing happens.
        var next: Int?
        var now: AwakeTime
        /// Whose end would change something for the session.
        var processes: [ProcessIdentity] = []
    }

    private func look(for record: RegisteredSession, _ bus: Bus) throws -> Look {
        let session = Asker(record), switches = McpSwitches(folder: folder.root.path)
        // After `/clear`, `/resume` and `/rename` it is another one, or called differently.
        _ = try bus.names(of: [session])
        let (board, facts) = try bus.look()
        var look = Look(next: board.nextMoment(after: facts.now), now: facts.now)
        func again(at date: Date) { look.next = min(look.next ?? .max, facts.second(at: date)) }
        let places = board.line.filter { $0.run == nil && board.isOwn($0.session, board.current(session.id)) }
        look.processes = places.flatMap { board.processes(behind: $0.thing) }
        var hasAnswers = false, isFromUser = false
        if switches.isOn(.questions) {
            try bus.store.settle(now: facts.date)
            try bus.store.nextMoment(after: facts.date).map(again)
            let waiting = try bus.store.waiting(for: session.id, now: facts.date)
            hasAnswers = try waiting.all > 0 && !bus.store.hasWaitingCall(session.id)
            isFromUser = hasAnswers && waiting.own > 0
        }
        let hasNews = switches.isOn(.messages) && Bus.hasNews(for: session, isWorking: record.status == .busy, on: board, facts)
        guard hasAnswers || hasNews || !places.isEmpty else { return look }
        // What there is stays, and is told after the reset. Until then its place in line is passed
        // over. The last of a limit is the user's: their own answer waits only where a turn would fail.
        let full = context.fullUntil(record.configDir)
        if let until = isFromUser ? context.emptyUntil(record.configDir) : full {
            again(at: until)
            return look
        }
        full.map(again)
        if hasAnswers, let knock = try bus.store.claimKnock(for: session.id, now: facts.date) { look.lines.append(knock.text) }
        if hasNews, full == nil || !look.lines.isEmpty { look.lines += try bus.takeNews(for: session).map(\.line) }
        return look
    }

    /// The store may be busy for a while. Nobody waits for this process, so it waits, as long as
    /// there is a session to wait for.
    private func patiently<T>(_ claude: ProcessIdentity, _ body: () throws -> T) throws -> T {
        while true {
            do { return try body() } catch HarnessError.busy where context.isRunning(claude) { Thread.sleep(forTimeInterval: 2) }
        }
    }
}

extension Bus {
    enum Post: Equatable {
        case active
        /// Behind this one.
        case reserve(ProcessIdentity)
        /// Two are there.
        case none
    }

    /// The place of the waiter `me` by the Claude Code process `claude`. Asked again, it is the
    /// first one's when that has gone, and the second place is free again.
    func takePost(by claude: ProcessIdentity, as me: ProcessIdentity) throws -> Post {
        let context = store.context
        func others(_ db: HarnessDatabase) throws -> [Int: ProcessIdentity] {
            let rows = try db.rows("SELECT slot, waiter_pid, waiter_started FROM waiter WHERE pid=? AND pid_started=?", claude.columns)
            return Dictionary(rows.compactMap { row in
                row.process("waiter_pid", "waiter_started").flatMap { $0 != me && context.isRunning($0) ? (row.int("slot") ?? 0, $0) : nil }
            }) { first, _ in first }
        }
        func isMine(_ slot: Int, _ db: HarnessDatabase) throws -> Bool {
            try db.rows("SELECT waiter_pid, waiter_started FROM waiter WHERE pid=? AND pid_started=? AND slot=?", claude.columns + [.int(Int64(slot))])
                .first?.process("waiter_pid", "waiter_started") == me
        }
        func post(_ db: HarnessDatabase) throws -> Post? {
            let others = try others(db)
            if let active = others[0] {
                if others[1] != nil { return Post.none }
                return try isMine(1, db) ? .reserve(active) : nil
            }
            return try isMine(0, db) ? .active : nil
        }
        // As a rule there is nothing to write: after most turns the two are there.
        if let post = try store.db.read(post) { return post }
        return try store.db.write { db in
            if let post = try post(db) { return post }
            let active = try others(db)[0]
            for row in try db.rows("SELECT pid, slot, waiter_pid, waiter_started FROM waiter") {
                guard let waiter = row.process("waiter_pid", "waiter_started"), waiter != me, context.isRunning(waiter) else {
                    try db.run("DELETE FROM waiter WHERE pid=? AND slot=?", [SQLValue(row.int("pid")), SQLValue(row.int("slot"))])
                    continue
                }
            }
            try db.run("INSERT INTO waiter(pid, pid_started, slot, waiter_pid, waiter_started) VALUES(?,?,?,?,?)",
                       claude.columns + [.int(active == nil ? 0 : 1)] + me.columns)
            return active.map(Post.reserve) ?? .active
        }
    }
}

extension HarnessStore {
    /// The Claude Code processes somebody sits by, who can wake their sessions. It means that
    /// process runs now, and no more: that a session hears is never known.
    public func hearing() throws -> Set<ProcessIdentity> {
        Set(try db.rows("SELECT * FROM waiter").compactMap { row in
            row.process("waiter_pid", "waiter_started").map(context.isRunning) == true ? row.process("pid", "pid_started") : nil
        })
    }

    /// The same as the sessions those processes have open, as far as the store knows them.
    public func hearingSessions() throws -> Set<String> {
        let hearing = try hearing()
        guard !hearing.isEmpty else { return [] }
        return Set(try db.rows("SELECT id, pid, pid_started FROM session WHERE pid IS NOT NULL").compactMap { row in
            row.process("pid", "pid_started").map(hearing.contains) == true ? row.text("id") : nil
        })
    }
}
