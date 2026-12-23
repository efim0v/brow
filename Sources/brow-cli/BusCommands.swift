// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Foundation
import GroveCore

// `brow bus`: what sessions share, `brow bus with`: a command that waits for its turn, and
// `brow bus wait`: the hook that sits by a session and wakes it. `brow bus become` is a part of
// `with`: see `ForegroundCommand`.

private func busUsage() -> String {
    """
    usage:
      \(toolName) bus [--json]             What is shared, who has it, and who waits.
      \(toolName) bus with <thing> --minutes <n> --for <text> [--about <text>] -- <command> [arguments]
               Waits in line, runs the command when its turn has come, and gives the thing back
               when the command is over. Without a turn in 60 minutes, or when Brow's store
               cannot be reached, the command does not run and the exit code is \(BusCommand.notRun).
               --about says what the thing is and how it is shared, in at most 200 characters.
               Needed the first time.
    """
}

/// The things sessions share, for people and scripts, and one command with one of them.
func cmdBus(_ rest: [String]) -> Int32 {
    if rest.first == "with" { return busWith(Array(rest.dropFirst())) }
    if rest == ["wait"] { return busWait() }
    if rest.starts(with: ForegroundCommand.become.dropFirst()) { ForegroundCommand.become(Array(rest.dropFirst())) }
    guard let parsed = parseArgs(rest, flagNames: ["--json", "--help"], optionNames: []), parsed.positionals.isEmpty else {
        eprint(busUsage())
        return 1                            // a hook's 2 would wake the session, see `main.swift`
    }
    if parsed.flags.contains("--help") {
        print(busUsage())
        return 0
    }
    do {
        let (board, facts) = try Bus.open(context: busContext()).look()
        let things = board.things.keys.sorted().map { ThingJSON($0, board, facts) }
        if parsed.flags.contains("--json") { printJSON(BusJSON(things: things)) } else { print(describe(things)) }
        return 0
    } catch {
        eprint(error.localizedDescription)
        return 1
    }
}

private func busAccounts() -> [String] { GroveConfig.defaultConfig.accounts.flatMap(\.allConfigDirs) }
private func busContext() -> HarnessContext { .live(configDirs: busAccounts()) }

private func busWith(_ rest: [String]) -> Int32 {
    // What follows `--` is the command's, whatever it looks like.
    guard let end = rest.firstIndex(of: "--"), end + 1 < rest.count,
          let parsed = parseArgs(Array(rest[..<end]), flagNames: [], optionNames: ["--minutes", "--for", "--about"]),
          parsed.positionals.count == 1, let minutes = parsed.options["--minutes"].flatMap(Int.init), let purpose = parsed.options["--for"] else {
        eprint(busUsage())
        return 2
    }
    let wish = Wish(parsed.positionals[0], minutes: minutes, for: purpose, about: parsed.options["--about"])
    BusCommand(wish, run: Array(rest[(end + 1)...]), by: Asker.current(configDirs: busAccounts()), context: busContext(),
               say: { eprint("\(toolName) bus: \($0)") }).run()
}

/// Claude Code runs it, nobody else. What it ends with is all it has to say: see `BusWaiter`.
private func busWait() -> Int32 {
    let input = isatty(STDIN_FILENO) == 0 ? FileHandle.standardInput.readDataToEndOfFile() : Data()
    return BusWaiter(configDirs: busAccounts(), say: { eprint($0) }).run(input: input)
}

// MARK: - Output

private struct BusJSON: Encodable { let things: [ThingJSON] }

private struct ThingJSON: Encodable {
    struct Next: Encodable {
        let session: String
        let purpose: String
        let minutes: Int
    }
    let name: String
    let about: String
    /// "free", "held", "offered" to the next in line, or "user": the user keeps it.
    let state: String
    let session: String?
    let purpose: String?
    let since: Date?
    let until: Date?
    /// A command uses it now; `overdue`: for longer than it said.
    let running: Bool
    let overdue: Bool
    let line: [Next]

    init(_ name: String, _ board: BusBoard, _ facts: BusFacts) {
        let hold = board.holds[name]
        self.name = name
        about = board.things[name] ?? ""
        state = hold?.state.rawValue ?? "free"
        session = hold.flatMap { $0.state == .user ? nil : board.name(of: $0.session) }
        purpose = hold.flatMap { $0.purpose.isEmpty ? nil : $0.purpose }
        since = hold?.sinceDate
        until = hold?.ends.map(facts.date(at:))
        running = hold.map { $0.state == .held && $0.run != nil } ?? false
        overdue = hold.map { board.isOverdue($0, at: facts.now) } ?? false
        line = board.line(for: name).map { Next(session: board.name(of: $0.session), purpose: $0.purpose, minutes: $0.minutes) }
    }
}

private func describe(_ things: [ThingJSON]) -> String {
    guard !things.isEmpty else { return "Nothing is shared yet." }
    return things.map { thing in
        let until = thing.until.map { " until \(BusCommand.clock($0))" } ?? ""
        let purpose = thing.purpose.map { ", \($0)" } ?? ""
        let state = switch thing.state {
        case "free": "free"
        case "user": "kept by you"
        case "offered": "free, kept for \(thing.session ?? "")\(until)"
        default: "\(thing.session ?? "")\(purpose),\(thing.overdue ? " was to end\(until.replacingOccurrences(of: " until", with: " at")), still running" : until)"
        }
        let next = thing.line.enumerated().map { "\n    \($0.offset + 1). \($0.element.session), \($0.element.purpose), \($0.element.minutes) min" }
        return "● \(thing.name) — \(state)\n    \(thing.about)" + next.joined()
    }.joined(separator: "\n")
}
