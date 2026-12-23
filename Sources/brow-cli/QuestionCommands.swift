// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Foundation
import GroveCore

// `brow ask` and `brow questions`: the questions sessions leave for the user, for scripts and
// tests. The same calls as the tool server's.

private func questionsUsage() -> String {
    """
    leave a question for the user (from a Claude Code session, or with --session):
      \(toolName) ask "<question>" --why <text> [--option <text>]... [--advice <n>|<text>] [--holds] [--minutes <n>]
               [--topic <text>[ › <text>]...] [--link <url>] [--session <id>] [--wait <seconds>]
               [--after-hours <h> --do <n>|<text> --can-be-undone]
      \(toolName) ask "<question>" --why <text> --check --step <text>... [--expect <text>] [--build <text>]
      \(toolName) ask "<question>" --why <text> --approval
      \(toolName) ask --json <file>|-            The same as the `ask` tool: {"questions":[…]}

    what the session does with them:
      \(toolName) questions answers [--all] [--wait <seconds>] [--session <id>]     Take the answers. Each is given out once.
      \(toolName) questions withdraw <id>... [--session <id>]
      \(toolName) questions progress <key> [--title <text>] [--percent <n>] [--done] [--note <text>] [--topic <text>] [--session <id>]

    what the user does with them:
      \(toolName) questions [--json]             All that are open, in the order Brow asks them.
      \(toolName) questions show <id> [--json]
      \(toolName) questions answer <id> [--option <n> | --text <text> | --part <n>|<text>|advised]... [--advised]
               [--works | --broken | --yes | --no | --no-changes | --changes | --not-needed] [--note <text>] [--now]
      \(toolName) questions undo <id>
      \(toolName) questions later <id>... --hours <h>

    a folder of published work trees:
      \(toolName) questions connect <folder> | disconnect <folder>
      \(toolName) questions trees [--json]
      \(toolName) questions keeper <source>             Which session it seems to be, by the transcripts.
      \(toolName) questions keeper <source> <session id>|none
    """
}

/// Takes the options that may be given several times out of `args`, in their order.
private func takeRepeated(_ args: [String], _ names: Set<String>) -> (rest: [String], values: [(name: String, value: String)])? {
    var rest: [String] = []
    var values: [(String, String)] = []
    var index = 0
    while index < args.count {
        guard names.contains(args[index]) else {
            rest.append(args[index])
            index += 1
            continue
        }
        guard index + 1 < args.count else {
            eprint("missing value for \(args[index])")
            return nil
        }
        values.append((args[index], args[index + 1]))
        index += 2
    }
    return (rest, values)
}

/// The session this runs in. nil: the user's own terminal.
private func callingSession() -> Asker? {
    Asker.current(configDirs: GroveConfig.defaultConfig.accounts.flatMap(\.allConfigDirs))
}

/// The session this runs in, when it uses the user's own questions: it sees and does what is its
/// own and no more. nil: a person, or a store of a test's own.
func agent(_ folder: HarnessFolder = .live()) -> Asker? { folder.isStandard ? callingSession() : nil }

private func agent(_ store: HarnessStore) -> Asker? { agent(store.db.folder) }

private func currentAsker(_ parsed: ParsedArgs, _ store: HarnessStore) throws -> Asker {
    guard let id = parsed.options["--session"] else {
        guard let asker = callingSession() else {
            throw QuestionError.refused("This is not a Claude Code session. Name one with --session <id>.")
        }
        return asker
    }
    if let agent = agent(store) {
        guard agent.id == id else { throw QuestionError.refused("A session asks and gets answers only for itself. Leave out --session.") }
        return agent
    }
    return Asker(id: id, cwd: FileManager.default.currentDirectoryPath)
}

private func printObject(_ data: Data) throws {
    let object = try JSONSerialization.jsonObject(with: data)
    let pretty = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    print(String(decoding: pretty, as: UTF8.self))
}

/// What went wrong, for a person; 1 for a refusal, 2 for a call that is not one.
private func reporting(_ body: () throws -> Int32) -> Int32 {
    do { return try body() } catch {
        eprint(error.localizedDescription)
        return 1
    }
}

private func numberOrText(_ value: String) -> Any { Int(value).map { $0 as Any } ?? value }

func cmdAsk(_ rest: [String]) -> Int32 {
    guard let (args, repeated) = takeRepeated(rest, ["--option", "--step"]),
          let parsed = parseArgs(args, flagNames: ["--holds", "--check", "--approval", "--can-be-undone", "--help"],
                                 optionNames: ["--why", "--advice", "--minutes", "--topic", "--link", "--expect", "--build", "--after-hours",
                                               "--do", "--session", "--wait", "--json"]) else { return 2 }
    guard !parsed.flags.contains("--help"), parsed.positionals.count == (parsed.options["--json"] == nil ? 1 : 0) else {
        eprint(questionsUsage())
        return 2
    }
    return reporting {
        let input: Data
        if let file = parsed.options["--json"] {
            input = file == "-" ? FileHandle.standardInput.readDataToEndOfFile() : try Data(contentsOf: URL(fileURLWithPath: file))
        } else {
            var question: [String: Any] = ["title": parsed.positionals[0]]
            question["why"] = parsed.options["--why"]
            let options = repeated.filter { $0.name == "--option" }.map(\.value)
            let steps = repeated.filter { $0.name == "--step" }.map(\.value)
            if !options.isEmpty { question["options"] = options }
            if !steps.isEmpty { question["steps"] = steps }
            if parsed.flags.contains("--check") { question["kind"] = "check" }
            if parsed.flags.contains("--approval") { question["kind"] = "approval" }
            if parsed.flags.contains("--holds") { question["holds_up_work"] = true }
            for name in ["topic", "link", "expect", "build"] { question[name] = parsed.options["--" + name] }
            question["advice"] = parsed.options["--advice"].map(numberOrText)
            question["minutes"] = parsed.options["--minutes"].map(numberOrText)
            if let hours = parsed.options["--after-hours"] {
                question["without_answer"] = ["after_hours": Double(hours) as Any? ?? hours, "do": numberOrText(parsed.options["--do"] ?? ""),
                                              "can_be_undone": parsed.flags.contains("--can-be-undone")]
            }
            input = try JSONSerialization.data(withJSONObject: ["questions": [question]])
        }
        let store = try HarnessStore()
        let asker = try currentAsker(parsed, store)
        var tools = AgentTools(store: store, asker: asker)
        tools.afterTurn = McpContext().afterTurn
        try printObject(tools.call(.ask, input))
        if let seconds = parsed.options["--wait"].flatMap(Double.init) { return try waitAndPrint(store, asker, seconds) }
        return 0
    }
}

/// Prints the answers as soon as there are some; 3 when the time passes without one. Ended by
/// a signal it takes none: whatever has not been printed still waits.
private func waitAndPrint(_ store: HarnessStore, _ asker: Asker, _ seconds: Double) throws -> Int32 {
    let answers = try store.waitForAnswers(for: asker, until: Date().addingTimeInterval(seconds))
    try printObject(JSONSerialization.data(withJSONObject: ["answers": AgentTools.json(answers)]))
    return answers.isEmpty ? 3 : 0
}

func cmdQuestions(_ rest: [String]) -> Int32 {
    let verb = rest.first.flatMap { $0.hasPrefix("--") ? nil : $0 } ?? "list"
    let args = rest.first == verb ? Array(rest.dropFirst()) : rest
    guard let (single, repeated) = takeRepeated(args, ["--option", "--text", "--part"]),
          let parsed = parseArgs(single, flagNames: ["--json", "--all", "--now", "--advised", "--works", "--broken", "--yes", "--no", "--no-changes",
                                                   "--changes", "--not-needed", "--done", "--help"],
                                 optionNames: ["--session", "--wait", "--note", "--hours", "--title", "--percent", "--topic"]) else { return 2 }
    if parsed.flags.contains("--help") {
        print(questionsUsage())
        return 0
    }
    let ids = parsed.positionals
    return reporting {
        let store = try HarnessStore()
        let trees = WorkTrees(store: store)
        switch (verb, ids.count) {
        case ("list", 0):
            try listQuestions(store, trees, json: parsed.flags.contains("--json"))
        case ("show", 1):
            guard let question = try find(ids[0], store, trees), try isOpen(question, to: agent(store), store) else { throw QuestionError.notFound(ids[0]) }
            if parsed.flags.contains("--json") { printJSON(QuestionJSON(question)) } else { print(describe(question)) }
        case ("answer", 1):
            try onlyTheUser(store)
            guard let question = try find(ids[0], store, trees) else { throw QuestionError.notFound(ids[0]) }
            let reply = try reply(to: question, repeated, parsed)
            let pause = parsed.flags.contains("--now") ? 0 : HarnessStore.pause
            if question.origin == .brow { try store.answer(question.id, with: reply, revision: question.revision, pause: pause) } else {
                try trees.answer(question.id, with: reply, revision: question.revision, pause: pause)
                // A tree's answer leaves by someone's hand, and Brow may not be running.
                if pause > 0 {
                    Thread.sleep(forTimeInterval: pause + 0.05)
                    try trees.refresh()
                }
            }
            print("answered \(question.id)")
        case ("undo", 1):
            try onlyTheUser(store)
            let undone = ids[0].hasPrefix("q-") ? try store.undo(ids[0]) : try trees.undo(ids[0])
            guard undone else { throw QuestionError.notAnAnswer("It is too late to take this answer back. Answer again to correct it.") }
            print("open again: \(ids[0])")
        case ("later", 1...):
            try onlyTheUser(store)
            guard let hours = parsed.options["--hours"].flatMap(Double.init), hours >= 0 else { throw QuestionError.notAnAnswer("--hours <h> is missing.") }
            let refs = try ids.map { id -> String in
                guard let question = try find(id, store, trees) else { throw QuestionError.notFound(id) }
                return question.id
            }
            try store.putOff(refs, until: hours == 0 ? nil : Date().addingTimeInterval(hours * 3600))
        case ("answers", 0):
            let asker = try currentAsker(parsed, store)
            if let seconds = parsed.options["--wait"].flatMap(Double.init) { return try waitAndPrint(store, asker, seconds) }
            let input = parsed.flags.contains("--all") ? #"{"all":true}"# : "{}"
            try printObject(AgentTools(store: store, asker: asker).call(.answers, Data(input.utf8)))
        case ("withdraw", 1...):
            let input = try JSONSerialization.data(withJSONObject: ["withdraw": ids])
            try printObject(AgentTools(store: store, asker: currentAsker(parsed, store)).call(.answers, input))
        case ("progress", 1):
            var item: [String: Any] = ["key": ids[0]]
            for name in ["title", "topic", "note"] { item[name] = parsed.options["--" + name] }
            item["percent"] = parsed.options["--percent"].map(numberOrText)
            if parsed.flags.contains("--done") { item["done"] = true }
            let input = try JSONSerialization.data(withJSONObject: ["items": [item]])
            try printObject(AgentTools(store: store, asker: currentAsker(parsed, store)).call(.progress, input))
        case ("connect", 1):
            print("connected \(try trees.connect(ids[0]))")
        case ("disconnect", 1):
            try trees.disconnect(ids[0])
        case ("trees", 0):
            try listTrees(trees, json: parsed.flags.contains("--json"))
        case ("keeper", 1):
            let dirs = Asker.configDirs(also: GroveConfig.defaultConfig.accounts.flatMap(\.allConfigDirs))
            guard let session = WorkTrees.keeper(of: ids[0], transcripts: WorkTrees.recentTranscripts(configDirs: dirs)) else {
                throw QuestionError.refused("No recent session has used the tree's tool for \(ids[0]).")
            }
            print(session)
        case ("keeper", 2):
            let matches = try trees.refresh().trees.filter { tree in tree.sources.contains { $0.name == ids[0] } }
            guard let tree = matches.first else { throw QuestionError.refused("No connected folder has a source \(ids[0]).") }
            try trees.assign(ids[0], in: tree.folder, to: ids[1] == "none" ? nil : ids[1])
        default:
            eprint(questionsUsage())
            return 2
        }
        return 0
    }
}

/// Whether `agent` may read a question: its own, or that of the sessions it goes on from.
private func isOpen(_ question: Question, to agent: Asker?, _ store: HarnessStore) throws -> Bool {
    guard let agent else { return true }
    return try question.session.map(store.currentSession(of:)) == store.currentSession(of: agent.id)
}

/// An agent can run this tool too, and must not answer itself: below a Claude Code session the
/// user's own questions are answered nowhere but in Brow. A store of a test's own is free.
private func onlyTheUser(_ store: HarnessStore) throws {
    guard agent(store) == nil else {
        throw QuestionError.refused("Only the user answers questions, in Brow or in a terminal of their own.")
    }
}

private func find(_ id: String, _ store: HarnessStore, _ trees: WorkTrees) throws -> Question? {
    if let question = try store.question(id) { return question }
    let full = id.hasPrefix("tree/") ? id : "tree/" + id
    return try trees.refresh().trees.flatMap(\.questions).first { $0.id == full }
}

private func reply(to question: Question, _ repeated: [(name: String, value: String)], _ parsed: ParsedArgs) throws -> Reply {
    let note = parsed.options["--note"]
    let words: [(String, Reply.Verdict)] = [("--works", .works), ("--broken", .doesNotWork), ("--yes", .yes), ("--no", .no),
                                            ("--no-changes", .noChanges), ("--changes", .hasChanges), ("--not-needed", .notNeeded)]
    let given = words.filter { parsed.flags.contains($0.0) }
    let advised = parsed.flags.contains("--advised")
    guard given.count + (advised ? 1 : 0) + (repeated.isEmpty ? 0 : 1) == 1 else {
        throw QuestionError.notAnAnswer("Give one answer: --option, --text, --part, --advised, or one of the words.")
    }
    if let verdict = given.first?.1 { return Reply(verdict, note: note) }
    if advised { return .advised(for: question, note: note) }
    return Reply(.picks(repeated.enumerated().map { index, item in
        let options = index < question.parts.count ? question.parts[index].options : []
        switch item.name {
        case "--option": return .option(item.value)
        case "--part" where item.value == "advised": return .advised
        case "--part" where options.contains { $0.key == item.value }: return .option(item.value)
        default: return .text(item.value)
        }
    }), note: note)
}

// MARK: - Output

private struct QuestionJSON: Encodable {
    let id, kind, title: String
    let session, topic, why, advice, expect, build, withoutAnswer: String?
    let parts: [Question.Part]
    let steps: [String]
    let links: [Question.Link]
    let holds: Bool
    let minutes: Int
    let state: String
    let revision: String
    let askedAt, withoutAnswerAt, laterUntil: Date?

    init(_ q: Question) {
        (id, kind, title, session, topic, why, advice) = (q.id, q.kind.rawValue, q.title, q.session, q.topic, q.why, q.advice)
        (expect, build, withoutAnswer, parts, steps, links) = (q.expect, q.build, q.defaultDo ?? q.silent, q.parts, q.steps, q.links)
        (holds, minutes, state, revision) = (q.holds, q.estimate, q.state.rawValue, q.revision)
        (askedAt, withoutAnswerAt, laterUntil) = (q.askedAt, q.defaultAt, q.laterUntil)
    }
}

private struct GroupJSON: Encodable {
    let session: String
    let standing: String
    let state: String?
    let minutes: Int
    let questions: [QuestionJSON]
}

/// What Brow sees of the sessions that run, from their own records.
private func runningSessions() -> [RegisteredSession] {
    Set(GroveConfig.defaultConfig.accounts.flatMap(\.allConfigDirs)).flatMap { SessionRegistry.sessions(configDir: $0) }
}

private func asking(_ running: [RegisteredSession]) -> [AskingSession] {
    running.map { record in
        let state: SessionState
        switch record.status {
        case .busy?: state = .working
        case .waiting?: state = .asksYou
        default: state = .yourTurn
        }
        return AskingSession(id: record.sessionId, state: state, worksInBackground: record.status == .shell)
    }
}

private func listQuestions(_ store: HarnessStore, _ trees: WorkTrees, json: Bool) throws {
    try store.settle()
    let own = try store.open().map { question -> Question in
        var question = question
        question.session = try question.session.map(store.currentSession(of:))
        return question
    }
    let state = try trees.refresh()
    let agent = agent(store)
    let questions = try (own + state.questions).filter { try isOpen($0, to: agent, store) }
    let running = runningSessions()
    // A source nobody has worked on for days is as good as closed; its folder names the row then.
    let lastSeen = try store.lastSeen().merging(state.unchangedSince.map { ("tree " + $0.key, $0.value) }) { first, _ in first }
    let groups = QuestionOrder.groups(questions, sessions: asking(running), lastSeen: lastSeen)
    func word(_ standing: QuestionGroup.Standing) -> String {
        switch standing {
        case .standsStill: return "stands still"
        case .canWait: return "can wait"
        case .fromClosed: return "closed"
        }
    }
    if json {
        return printJSON(groups.map {
            GroupJSON(session: $0.session.id, standing: word($0.standing), state: $0.session.state?.word, minutes: $0.minutes,
                      questions: $0.questions.map(QuestionJSON.init))
        })
    }
    // What sessions wrote goes into the user's own terminal, which obeys some characters. A
    // connected folder is written by a tool Brow does not know.
    func say(_ line: String) { print(line.withoutHidden) }
    guard !groups.isEmpty else { return print("Nothing waits for you.") }
    let still = QuestionOrder.standingStill(groups)
    let count = groups.reduce(0) { $0 + $1.questions.count }
    print("\(still) \(still == 1 ? "session stands" : "sessions stand") still · \(count) question\(count == 1 ? "" : "s")")
    let names = SessionNames(running, folders: try store.folders())
    for group in groups {
        say("● \(names.name(of: group.session.id)) — \(word(group.standing)), \(group.questions.count), \(group.minutes) min")
        for question in group.questions { say("    \(question.id)\(question.holds ? " !" : "")  \(question.title)") }
    }
    for problem in state.trees.flatMap(\.problems) { eprint("⚠ \(problem.withoutHidden)") }
}

/// How a session is shown to a person: its folder, its account, and the beginning of its id to
/// tell two in one folder apart.
private struct SessionNames {
    private var folders: [String: String]
    private var accounts: [String: String] = [:]

    init(_ running: [RegisteredSession], folders: [String: String]) {
        self.folders = folders
        let names = Dictionary(GroveConfig.defaultConfig.accounts.flatMap { account in account.allConfigDirs.map { ($0, account.name) } }) { first, _ in first }
        for record in running {
            self.folders[record.sessionId] = record.cwd
            accounts[record.sessionId] = names[record.configDir]
        }
    }

    /// `id`: a session's, or the name of a tree nobody keeps.
    func name(of id: String) -> String {
        guard !id.hasPrefix("tree ") else { return id }
        return [folders[id].map { ($0 as NSString).lastPathComponent }, accounts[id], String(id.prefix(8))].compactMap { $0 }.joined(separator: " · ")
    }
}

private func describe(_ q: Question) -> String {
    var lines = ["\(q.title)  [\(q.id), \(q.state.rawValue)]"]
    if let why = q.why { lines.append(why) }
    for (index, step) in q.steps.enumerated() { lines.append("  \(index + 1). \(step)") }
    if let expect = q.expect { lines.append("  → \(expect)") }
    for part in q.parts {
        if let title = part.title { lines.append("- \(title)") }
        for option in part.options { lines.append("  \(option.key)  \(option.text)") }
        if let advice = part.adviceText { lines.append("  advice: \(advice)") }
    }
    if let advice = q.advice ?? q.adviceBeside { lines.append("  advice: \(advice)") }
    if let action = q.defaultDo ?? q.silent { lines.append("without an answer: \(action)") }
    for link in q.links { lines.append("\(link.name): \(link.url)") }
    return lines.joined(separator: "\n").withoutHidden
}

private struct TreeJSON: Encodable {
    struct Source: Encodable {
        let source, title: String
        let session: String?
        let open, answered, items: Int
        let unchangedSince: Date?
    }
    let folder: String
    let sources: [Source]
    let problems: [String]
}

private func listTrees(_ trees: WorkTrees, json: Bool) throws {
    let state = try trees.refresh()
    let out = state.trees.map { tree in
        TreeJSON(folder: tree.folder, sources: tree.sources.map { source in
            let own = tree.questions.filter { if case .tree(_, source.name, _) = $0.origin { return true } else { return false } }
            return .init(source: source.name, title: source.title, session: own.first?.session,
                         open: own.filter { $0.state == .open }.count, answered: own.filter { $0.state == .answered }.count,
                         items: tree.items.filter { $0.source == source.name }.count,
                         unchangedSince: state.unchangedSince[tree.folder + "/" + source.name])
        }, problems: tree.problems)
    }
    if json { return printJSON(out) }
    for tree in out {
        print(tree.folder)
        for source in tree.sources { print("  \(source.source)  \(source.open) open, \(source.answered) answered, \(source.items) other".withoutHidden) }
        for problem in tree.problems { print("  ⚠ \(problem)".withoutHidden) }
    }
}
