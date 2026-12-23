// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Foundation
import GroveCore
import Synchronization

// `brow move` and `brow queue`: the engine that moves sessions between
// accounts, for scripts and for trying it out. The app uses the same types.

/// An agent can run this tool too. Where a conversation goes on, and on whose limits, is the
/// user's to say: below a Claude Code session none of the user's own sessions is moved, opened
/// or given a queue. State of a script's own (`BROW_STATE_DIR`) is free.
private func isTheUser() -> Bool {
    guard agent() != nil else { return true }
    eprint("Only the user moves sessions and sets their accounts, in Brow or in a terminal of their own.")
    return false
}

// MARK: - accounts and sessions

/// Workspaces' accounts, then the account folders it does not list, under their own names.
/// Read only.
func knownAccounts() -> [AccountConfig] {
    let folders = WorkspacesFolders.live()
    let config = FileManager.default.contents(atPath: folders.configFile.path)
        .flatMap { try? JSONDecoder().decode(GroveConfig.self, from: $0) } ?? .defaultConfig
    var accounts = config.accounts
    var known = Set(accounts.flatMap(\.allConfigDirs).map(AccountQueue.key))
    let names = (try? FileManager.default.contentsOfDirectory(atPath: folders.accountsRoot)) ?? []
    for name in names.sorted() where access("\(folders.accountsRoot)/\(name)/.claude.json", R_OK) == 0 {
        let dir = "\(folders.accountsRoot)/\(name)"
        if known.insert(AccountQueue.key(dir)).inserted { accounts.append(AccountConfig(name: name, configDir: dir)) }
    }
    return accounts
}

/// By its name, its folder, or its folder's last component.
func account(_ text: String, in accounts: [AccountConfig]) -> AccountConfig? {
    let key = AccountQueue.key(text)
    return accounts.first { $0.name.caseInsensitiveCompare(text) == .orderedSame }
        ?? accounts.first { $0.allConfigDirs.contains { AccountQueue.key($0) == key } }
        ?? accounts.first { ($0.configDir as NSString).lastPathComponent == text }
}

func accountName(_ dir: String, in accounts: [AccountConfig]) -> String {
    account(dir, in: accounts)?.name ?? dir
}

/// The running sessions `text` names: by id, by the beginning of one, or by pid.
func liveSessions(_ text: String, in accounts: [AccountConfig]) -> [RegisteredSession] {
    let all = accounts.flatMap(\.allConfigDirs).flatMap { SessionRegistry.sessions(configDir: $0) }
    if let pid = Int32(text) { return all.filter { $0.pid == pid } }
    guard text.count >= 4 else { return [] }
    return all.filter { $0.sessionId.hasPrefix(text.lowercased()) }
}

func transcript(_ id: String, in accounts: [AccountConfig]) -> String? {
    guard id.count >= 4, !id.contains("/") else { return nil }
    var found: Set<String> = []
    var path: String?
    for dir in accounts.flatMap(\.allConfigDirs) {
        let projects = expandTilde(dir) + "/projects"
        for folder in (try? FileManager.default.contentsOfDirectory(atPath: projects)) ?? [] {
            for file in (try? FileManager.default.contentsOfDirectory(atPath: "\(projects)/\(folder)")) ?? []
            where file.hasPrefix(id.lowercased()) && ClaudeService.sessionID(ofFile: file) != nil {
                found.insert(file)
                path = "\(projects)/\(folder)/\(file)"
            }
        }
    }
    return found.count == 1 ? path : nil
}

// MARK: - move

struct MoveJSON: Encodable {
    let result: String
    let from: String
    let to: String
    let oldSession: String
    let newSession: String
    let secondsWithoutSession: Double?
    let problem: String?
    let notes: [String]?
    let resume: String?
}

/// Which sessions are one conversation; a session is one by itself when nothing says.
private func conversations() -> Conversations { Conversations.reader()() }

func cmdMove(_ rest: [String]) async -> Int32 {
    guard let parsed = parseArgs(rest, flagNames: ["--json", "--new-tab", "--recover", "--dry-run"],
                                 optionNames: ["--to", "--continue"]) else { return 2 }
    guard parsed.flags.contains("--dry-run") || isTheUser() else { return 1 }
    let folders = SessionFolders.live()
    let accounts = knownAccounts()
    let asJSON = parsed.flags.contains("--json")
    func report(_ journal: MoveJournal, resume: String? = nil) {
        let notes = (journal.notes ?? []) + [journal.news].compactMap { $0 }
        let line = MoveJSON(result: journal.step.rawValue, from: accountName(journal.from, in: accounts),
                            to: accountName(journal.to, in: accounts), oldSession: journal.oldSession,
                            newSession: journal.newSession, secondsWithoutSession: journal.gap,
                            problem: journal.problem, notes: notes.isEmpty ? nil : notes, resume: resume)
        if asJSON { return printJSON(line) }
        let gap = journal.gap.map { String(format: " in %.1f s", $0) } ?? ""
        switch journal.step {
        case .moved: print("moved to \(line.to)\(gap): \(journal.newSession)")
        case .returned: print("back on \(line.from)\(gap): \(journal.oldSession)")
        case .kept: print("not moved: \(journal.oldSession) \(journal.wasClosed ? "is closed, as before" : "still runs on \(line.from)")")
        default: print("not running: \(journal.oldSession)")
        }
        for line in [journal.problem].compactMap({ $0 }) + notes { print("  \(line)") }
        if let resume { print("  \(resume)") }
    }

    let mover: SessionMover
    do {
        guard let shipped = SupervisorTool.shipped() else {
            eprint("cannot find the brow tool itself")
            return 1
        }
        mover = SessionMover(.init(folders: folders, store: try HarnessStore(), tool: try SupervisorTool.install(shipped, in: folders)))
    } catch {
        eprint(error.inWords)
        return 1
    }
    // What an earlier move left unfinished comes first, whether it is asked for or not. A look
    // changes nothing.
    let settled = parsed.flags.contains("--dry-run") ? [] : await mover.recover()
    if parsed.flags.contains("--recover") {
        for journal in settled { report(journal, resume: journal.step == .lost ? mover.resume(journal) : nil) }
        return 0
    }

    let ways: [String: SessionMover.Continuing] = ["if-working": .ifWorking, "always": .always, "never": .never]
    let way = parsed.options["--continue"]
    guard parsed.positionals.count == 1, case let name = parsed.positionals[0], way == nil || ways[way!] != nil else {
        eprint("usage: \(toolName) move <session> [--to <account>] [--new-tab] [--continue if-working|always|never] [--dry-run] [--json]")
        eprint("       \(toolName) move --recover [--json]")
        return 2
    }
    let to = parsed.options["--to"]
    let target = to.flatMap { account($0, in: accounts) }
    if let to, target == nil {
        eprint("no account called \(to). There are: \(accounts.map(\.name).joined(separator: ", "))")
        return 2
    }
    let sessions = liveSessions(name, in: accounts)
    if sessions.isEmpty, let closed = transcript(name, in: accounts) {
        do {
            return try await resumeClosed(id(of: closed), as: target, accounts: accounts, mover: mover, folders: folders,
                                          continuing: way.flatMap { ways[$0] } ?? .never, flags: parsed.flags, report: { report($0) })
        } catch {
            eprint("\(error)")
            return 1
        }
    }
    guard let session = sessions.first, Set(sessions.map(\.sessionId)).count == 1 else {
        eprint(sessions.isEmpty ? "no session \(name), or more than one that starts so" : "more than one session starts with \(name)")
        return 1
    }
    guard let target else {
        eprint("\(name) is running: say where it is to go, with --to <account>")
        return 2
    }
    do {
        let plan = try await mover.plan(session, to: target, accounts: accounts, newTab: parsed.flags.contains("--new-tab"))
        // Before it is ended: afterwards nobody can get it back.
        for loss in plan.losses { eprint("note: \(loss)") }
        if parsed.flags.contains("--dry-run") {
            print("can be moved to \(target.name)\(plan.staysInPlace ? "" : ", in a new tab")")
            return 0
        }
        let journal = try await mover.move(plan, continuing: way.flatMap { ways[$0] } ?? .ifWorking) { step in
            if !asJSON { eprint("  \(step.rawValue)") }
        }
        report(journal)
        return journal.step == .moved ? 0 : 1
    } catch {
        eprint("\(error)")
        return 1
    }
}

/// Opens a closed session: as `target`, or, when nobody says, where Brow's own Resume would.
/// In this terminal when there is one; the exit code is then the session's.
private func resumeClosed(_ id: String, as target: AccountConfig?, accounts: [AccountConfig], mover: SessionMover, folders: SessionFolders,
                          continuing: SessionMover.Continuing, flags: Set<String>, report: (MoveJournal) -> Void) async throws -> Int32 {
    guard let session = try mover.closedSession(id, accounts: accounts) else { throw MoveProblem.nothingToOpen }
    let target = target ?? accountToResume(session, accounts: accounts, folders: folders)
    let plan = try await mover.plan(resuming: session, as: target, accounts: accounts)
    for loss in plan.losses { eprint("note: \(loss)") }
    if flags.contains("--dry-run") {
        print("opens on \(target.name)\(plan.isOwn ? "" : ", in a copy of the conversation")")
        return 0
    }
    let isHere = !flags.contains("--new-tab") && !flags.contains("--json") && isatty(STDIN_FILENO) == 1 && isatty(STDOUT_FILENO) == 1
    let ended = AsyncStream.makeStream(of: Int32.self), hasOpened = Mutex(false)
    let opening: SessionMover.Opening = { line, title, cwd in
        guard isHere else {
            let app: TerminalPlace.App = ProcessInfo.processInfo.environment["CMUX_SURFACE_ID"] == nil ? .terminal : .cmux
            return try await TerminalApps().openTab(running: line, title: title, cwd: cwd, app: app)
        }
        // This process stays between the shell and the session, as `brow run` does.
        let run = String(line.split(separator: " ").last ?? "")
        hasOpened.withLock { $0 = true }
        Thread.detachNewThread { ended.continuation.yield(SessionSupervisor(runs: SupervisorRuns(folders: folders), id: run).run(nil)) }
    }
    func waitForTheEnd() async -> Int32 {
        for await code in ended.stream { return code }
        return 1
    }
    /// It did not open. Said first, on a line of its own: the session's end may be this process's.
    /// Then the supervisor puts the terminal back as it was.
    func leave(_ say: () -> Void) async -> Int32 {
        let isSeated = hasOpened.withLock { $0 }
        if isSeated { FileHandle.standardError.write(Data("\r\u{1B}[2K".utf8)) }
        say()
        if isSeated { _ = await waitForTheEnd() }
        return 1
    }
    if plan.isOwn {
        if let problem = await mover.reopen(plan, opening: opening) { return await leave { eprint(problem) } }
        return isHere ? await waitForTheEnd() : 0
    }
    let journal = try await mover.resume(plan, continuing: continuing, opening: opening) { step in
        // The screen is the session's once it starts.
        if !flags.contains("--json"), !step.isOver { eprint("  \(step.rawValue)") }
    }
    guard journal.step == .moved else { return await leave { report(journal) } }
    let code = isHere ? await waitForTheEnd() : 0
    report(journal)
    return code
}

/// The account Brow's own Resume button would open the session as (`AccountQueue.toResume`), by the
/// limits Brow read last. One the user has hidden in Brow counts too: only the app knows of it.
private func accountToResume(_ session: ClosedSession, accounts: [AccountConfig], folders: SessionFolders) -> AccountConfig {
    let readings = accounts.reduce(into: [String: AccountQueue.Reading]()) {
        // No login there: nothing to open it as.
        $0[$1.configDir] = AccountQueue.Reading.last(configDir: $1.configDir) ?? AccountQueue.Reading(isSignedIn: false, windows: [])
    }
    let models = Set([TranscriptTail.preview(path: session.transcript)?.model.flatMap(ModelFamily.init)].compactMap { $0 })
    func dirs(where isMeant: (AccountReadiness.Obstacle) -> Bool) -> Set<String> {
        Set(accounts.map(\.configDir).filter { AccountReadiness.of(configDir: $0, folder: session.cwd, skipsPermissions: false).obstacles.contains(where: isMeant) })
    }
    let dir = AccountQueue.toResume(own: session.configDir, queue: AccountQueueStore(folders: folders).queue(for: session.id),
                                    offered: accounts.map(\.configDir), readings: readings, models: models, blocked: dirs { !$0.isAsked },
                                    asking: dirs(where: \.isAsked), now: Date())
    return account(dir, in: accounts) ?? AccountConfig(name: (dir as NSString).lastPathComponent, configDir: dir)
}

// MARK: - queue

struct QueueJSON: Encodable {
    let session: String
    let accounts: [String]
    let usageCredits: Bool
}

struct DecisionJSON: Encodable {
    let decision: String
    var account: String?
    var until: Date?
    var reason: String?
}

/// What `--readings` holds: the limits of each account, as the caller knows them.
struct ReadingJSON: Decodable {
    struct Window: Decodable {
        /// "week", "five-hour", or "model" with `model`.
        let kind: String
        let model: String?
        let used: Double
        let resetsAt: Date?
    }
    let account: String
    let signedIn: Bool?
    let windows: [Window]
    /// "on", "off" or "spent"; left out when it is not known.
    let credits: String?
    let creditsResetAt: Date?

    var reading: AccountQueue.Reading {
        let paid: AccountQueue.Reading.Credits?
        switch credits {
        case "on": paid = .on
        case "off": paid = .off
        case "spent": paid = .spent(until: creditsResetAt)
        default: paid = nil
        }
        return AccountQueue.Reading(isSignedIn: signedIn ?? true, windows: windows.compactMap { window in
            let kind: AccountQueue.Reading.Window.Kind
            switch window.kind {
            case "week": kind = .week
            case "five-hour": kind = .fiveHour
            default:
                guard let family = window.model.flatMap(ModelFamily.init) else { return nil }
                kind = .model(family)
            }
            return .init(kind, used: window.used, resetsAt: window.resetsAt)
        }, credits: paid)
    }
}

/// The last word of a queue that goes on with its last account's usage credits.
private let creditsStep = "credits"

private func id(of transcript: String) -> String { String((transcript as NSString).lastPathComponent.dropLast(".jsonl".count)) }

func cmdQueue(_ rest: [String]) async -> Int32 {
    guard let parsed = parseArgs(rest, flagNames: ["--json", "--clear", "--next"],
                                 optionNames: ["--set", "--readings"]), parsed.positionals.count <= 1 else {
        eprint("usage: \(toolName) queue [<session> [--set <account>,<account>…[,\(creditsStep)] | --clear | --next [--readings <file>|-]]] [--json]")
        return 2
    }
    let store = AccountQueueStore(folders: .live())
    let accounts = knownAccounts()
    let asJSON = parsed.flags.contains("--json")
    func show(_ queues: [(String, AccountQueue)]) {
        let lines = queues.map { QueueJSON(session: $0.0, accounts: $0.1.accounts.map { accountName($0, in: accounts) }, usageCredits: $0.1.endsOnCredits) }
        if asJSON { return printJSON(lines) }
        for line in lines {
            let steps = line.accounts + (line.usageCredits ? ["usage credits"] : [])
            print("\(line.session)  \(steps.isEmpty ? "no queue" : steps.joined(separator: " → "))")
        }
    }
    guard let name = parsed.positionals.first else {
        show(store.all().sorted { $0.key < $1.key }.map { ($0.key, $0.value) })
        return 0
    }
    // The session it goes on as now, when it has been moved since.
    guard let named = transcript(name, in: accounts), case let session = conversations().current(of: id(of: named)),
          let path = id(of: named) == session ? named : transcript(session, in: accounts) else {
        eprint("no conversation \(name), or more than one that starts so")
        return 1
    }
    if parsed.flags.contains("--clear") || parsed.options["--set"] != nil {
        guard isTheUser() else { return 1 }
        var chosen: [String] = []
        var steps = parsed.flags.contains("--clear") ? [] : (parsed.options["--set"] ?? "").split(separator: ",").map(String.init)
        let endsOnCredits = steps.last == creditsStep
        if endsOnCredits { steps.removeLast() }
        for text in steps {
            guard let found = account(text, in: accounts) else {
                eprint("no account called \(text). There are: \(accounts.map(\.name).joined(separator: ", "))")
                return 2
            }
            chosen.append(found.configDir)
        }
        do { try store.set(AccountQueue(chosen, endsOnCredits: endsOnCredits), for: session) } catch {
            eprint("\(error)")
            return 1
        }
    }
    let queue = store.queue(for: session) ?? AccountQueue([])
    guard parsed.flags.contains("--next") else {
        show([(session, queue)])
        return 0
    }

    // The limits the caller has, or else the ones Brow read last.
    var known = store.readings(for: queue)
    if let file = parsed.options["--readings"] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let data = file == "-" ? FileHandle.standardInput.readDataToEndOfFile() : FileManager.default.contents(atPath: expandTilde(file)) ?? Data()
        do {
            known = Dictionary(try decoder.decode([ReadingJSON].self, from: data).compactMap { entry in
                account(entry.account, in: accounts).map { ($0.configDir, entry.reading) }
            }) { first, _ in first }
        } catch {
            eprint("cannot read the limits: \(error)")
            return 2
        }
    }
    for early in queue.spendsCreditsEarly(known) {
        eprint("note: \(accountName(early, in: accounts)) has usage credits switched on, and spends them before the queue goes on")
    }
    // Where it runs, or, not running, whose folder its transcript is in.
    let current = liveSessions(session, in: accounts).first?.configDir
        ?? (path.range(of: "/projects/").map { String(path[..<$0.lowerBound]) } ?? "")
    let decision = store.decision(for: session, current: current, transcript: path, readings: known) ?? .nobody(.noQueue)
    let line: DecisionJSON
    switch decision {
    case .move(let dir): line = DecisionJSON(decision: "move", account: accountName(dir, in: accounts))
    case .spendCredits: line = DecisionJSON(decision: "stay", reason: "usage credits")
    case .wait(let until, let dir): line = DecisionJSON(decision: "wait", account: accountName(dir, in: accounts), until: until)
    case .nobody(let reason): line = DecisionJSON(decision: "nobody", reason: String(describing: reason))
    }
    if asJSON { printJSON(line) } else {
        let until = line.until.map { "until " + ISO8601DateFormatter().string(from: $0) }
        print([line.decision, line.account.map { "to \($0)" }, until, line.reason].compactMap { $0 }.joined(separator: " "))
    }
    return 0
}
