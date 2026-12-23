// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Foundation
import GroveCore

// `brow move` and `brow queue`: the engine that moves sessions between
// accounts, for scripts and for trying it out. The app uses the same types.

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
            where file.hasSuffix(".jsonl") && file.hasPrefix(id.lowercased()) {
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
    let resume: String?
}

func cmdMove(_ rest: [String]) async -> Int32 {
    guard let parsed = parseArgs(rest, flagNames: ["--json", "--new-tab", "--recover", "--dry-run"],
                                 optionNames: ["--to", "--continue"]) else { return 2 }
    let folders = SessionFolders.live()
    let accounts = knownAccounts()
    let asJSON = parsed.flags.contains("--json")
    func report(_ journal: MoveJournal, resume: String? = nil) {
        let line = MoveJSON(result: journal.step.rawValue, from: accountName(journal.from, in: accounts),
                            to: accountName(journal.to, in: accounts), oldSession: journal.oldSession,
                            newSession: journal.newSession, secondsWithoutSession: journal.gap,
                            problem: journal.problem, resume: resume)
        if asJSON { return printJSON(line) }
        let gap = journal.gap.map { String(format: " in %.1f s", $0) } ?? ""
        switch journal.step {
        case .moved: print("moved to \(line.to)\(gap): \(journal.newSession)")
        case .returned: print("back under \(line.from)\(gap): \(journal.oldSession)")
        case .kept: print("not moved: \(journal.oldSession) still runs as \(line.from)")
        default: print("not running: \(journal.oldSession)")
        }
        if let problem = journal.problem { print("  \(problem)") }
        if let resume { print("  \(resume)") }
    }

    let tool: URL
    do {
        guard let shipped = SupervisorTool.shipped() else {
            eprint("cannot find the brow tool itself")
            return 1
        }
        tool = try SupervisorTool.install(shipped, in: folders)
    } catch {
        eprint("\(error)")
        return 1
    }
    let mover = SessionMover(.init(folders: folders, tool: tool))
    // What an earlier move left unfinished comes first, whether it is asked for or not.
    let settled = await mover.recover()
    if parsed.flags.contains("--recover") {
        for journal in settled { report(journal, resume: journal.step == .lost ? mover.resume(journal) : nil) }
        return 0
    }

    let ways: [String: SessionMover.Continuing] = ["if-working": .ifWorking, "always": .always, "never": .never]
    guard parsed.positionals.count == 1, let to = parsed.options["--to"],
          let continuing = ways[parsed.options["--continue"] ?? "if-working"] else {
        eprint("usage: \(toolName) move <session> --to <account> [--new-tab] [--continue if-working|always|never] [--dry-run] [--json]")
        eprint("       \(toolName) move --recover [--json]")
        return 2
    }
    guard let target = account(to, in: accounts) else {
        eprint("no account called \(to). There are: \(accounts.map(\.name).joined(separator: ", "))")
        return 2
    }
    let sessions = liveSessions(parsed.positionals[0], in: accounts)
    guard let session = sessions.first, Set(sessions.map(\.sessionId)).count == 1 else {
        eprint(sessions.isEmpty ? "no running session \(parsed.positionals[0])" : "more than one session starts with \(parsed.positionals[0])")
        return 1
    }
    do {
        let plan = try await mover.plan(session, to: target, accounts: accounts, newTab: parsed.flags.contains("--new-tab"))
        if parsed.flags.contains("--dry-run") {
            print("can be moved to \(target.name)\(plan.staysInPlace ? "" : ", in a new tab")")
            return 0
        }
        let journal = try await mover.move(plan, continuing: continuing) { step in
            if !asJSON { eprint("  \(step.rawValue)") }
        }
        report(journal)
        return journal.step == .moved ? 0 : 1
    } catch {
        eprint("\(error)")
        return 1
    }
}

// MARK: - queue

struct QueueJSON: Encodable {
    let conversation: String
    let accounts: [String]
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

    var reading: AccountQueue.Reading {
        AccountQueue.Reading(isSignedIn: signedIn ?? true, windows: windows.compactMap { window in
            let kind: AccountQueue.Reading.Window.Kind
            switch window.kind {
            case "week": kind = .week
            case "five-hour": kind = .fiveHour
            default:
                guard let family = window.model.flatMap(ModelFamily.init) else { return nil }
                kind = .model(family)
            }
            return .init(kind, used: window.used, resetsAt: window.resetsAt)
        })
    }
}

func cmdQueue(_ rest: [String]) async -> Int32 {
    guard let parsed = parseArgs(rest, flagNames: ["--json", "--clear", "--next"],
                                 optionNames: ["--set", "--readings"]), parsed.positionals.count <= 1 else {
        eprint("usage: \(toolName) queue [<session> [--set <account>,<account>… | --clear | --next --readings <file>|-]] [--json]")
        return 2
    }
    let store = AccountQueueStore(folders: .live())
    let accounts = knownAccounts()
    let asJSON = parsed.flags.contains("--json")
    func show(_ queues: [(String, AccountQueue)]) {
        let lines = queues.map { QueueJSON(conversation: $0.0, accounts: $0.1.accounts.map { accountName($0, in: accounts) }) }
        if asJSON { return printJSON(lines) }
        for line in lines { print("\(line.conversation)  \(line.accounts.joined(separator: " → "))") }
    }
    guard let name = parsed.positionals.first else {
        show(store.all().sorted { $0.key < $1.key }.map { ($0.key, $0.value) })
        return 0
    }
    guard let path = transcript(name, in: accounts), let lineage = SessionLineage.read(transcript: path) else {
        eprint("no conversation \(name), or more than one that starts so")
        return 1
    }
    if parsed.flags.contains("--clear") || parsed.options["--set"] != nil {
        var chosen: [String] = []
        for text in (parsed.options["--set"] ?? "").split(separator: ",").map(String.init) where !parsed.flags.contains("--clear") {
            guard let found = account(text, in: accounts) else {
                eprint("no account called \(text). There are: \(accounts.map(\.name).joined(separator: ", "))")
                return 2
            }
            chosen.append(found.configDir)
        }
        do { try store.set(AccountQueue(chosen), for: lineage) } catch {
            eprint("\(error)")
            return 1
        }
    }
    let queue = store.queue(for: lineage) ?? AccountQueue([])
    guard parsed.flags.contains("--next") else {
        show([(lineage.root, queue)])
        return 0
    }

    guard let file = parsed.options["--readings"] else {
        eprint("--next needs --readings: the limits of the accounts, as JSON")
        return 2
    }
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    let data = file == "-" ? FileHandle.standardInput.readDataToEndOfFile() : FileManager.default.contents(atPath: expandTilde(file)) ?? Data()
    let readings: [ReadingJSON]
    do { readings = try decoder.decode([ReadingJSON].self, from: data) } catch {
        eprint("cannot read the limits: \(error)")
        return 2
    }
    let known = Dictionary(readings.compactMap { entry in
        account(entry.account, in: accounts).map { ($0.configDir, entry.reading) }
    }) { first, _ in first }
    // Where it runs, or, not running, whose folder its transcript is in.
    let current = liveSessions(lineage.sessionId, in: accounts).first?.configDir
        ?? (path.range(of: "/projects/").map { String(path[..<$0.lowerBound]) } ?? "")
    let models = Set([TranscriptTail.preview(path: path)?.model.flatMap(ModelFamily.init)].compactMap { $0 })
    let decision = AccountQueue.next(for: queue, current: current, readings: known, models: models, now: Date())
    let line: DecisionJSON
    switch decision {
    case .move(let dir): line = DecisionJSON(decision: "move", account: accountName(dir, in: accounts))
    case .wait(let until, let dir): line = DecisionJSON(decision: "wait", account: accountName(dir, in: accounts), until: until)
    case .nobody(let reason): line = DecisionJSON(decision: "nobody", reason: String(describing: reason))
    }
    if asJSON { printJSON(line) } else {
        let until = line.until.map { "until " + ISO8601DateFormatter().string(from: $0) }
        print([line.decision, line.account.map { "to \($0)" }, until, line.reason].compactMap { $0 }.joined(separator: " "))
    }
    return 0
}
