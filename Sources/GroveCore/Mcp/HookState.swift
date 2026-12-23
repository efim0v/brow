// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Foundation

/// What a session is told at its start and after its conversation was compacted, and an agent
/// at its own: `brow hook state`, run by the plugin's hooks. Only what is so right now and
/// matters, in a few lines; as a rule nothing. What the tools are for stands in the server's
/// instructions, which agents do not get.
public enum HookState {
    /// A limit is worth a line from here on.
    static let nearlyFull: Double = 85

    /// The hook's output for its input; nil: nothing to say.
    public static func output(for input: Data, context: McpContext = McpContext()) -> Data? {
        guard let input = (try? JSONSerialization.jsonObject(with: input)) as? [String: Any],
              let event = input["hook_event_name"] as? String, let session = input["session_id"] as? String else { return nil }
        let lines = event == "SubagentStart"
            ? agentLines(kind: input["agent_type"] as? String, context)
            : sessionLines(session, context)
        guard !lines.isEmpty else { return nil }
        // Plain text would do for a session; an agent gets it only as JSON.
        return try? JSONSerialization.data(withJSONObject: ["hookSpecificOutput": [
            "hookEventName": event, "additionalContext": (["Brow, now:"] + lines).joined(separator: "\n")]], options: [.sortedKeys, .withoutEscapingSlashes])
    }

    private static func sessionLines(_ session: String, _ context: McpContext) -> [String] {
        let switches = McpSwitches(folder: context.browFolder)
        var lines: [String] = []
        let store = store(context)
        if switches.isOn(.questions), let count = try? store?.waitingAnswers(for: session, now: context.now()), count > 0 {
            lines.append("- The user has answered \(count == 1 ? "a question" : "\(count) questions") of yours. Call `answers` first.")
        }
        if switches.isOn(.messages), let store { lines += (try? shared(session, Bus(store: store), context)) ?? [] }
        if switches.isOn(.limits) {
            lines += limits(context).map { "- \($0) Start nothing big. Finish and commit what is open, then use `wait`." }
        }
        return lines
    }

    /// An agent only reads and reports, or it works like its session does and has to know what
    /// the session knows from the instructions.
    private static func agentLines(kind: String?, _ context: McpContext) -> [String] {
        guard !["Explore", "Plan"].contains(kind) else { return [] }
        let on = McpTools.all.filter { McpSwitches(folder: context.browFolder).isOn($0.group) }
        guard !on.isEmpty else { return [] }
        var lines = on.contains { $0.group == .limits } ? limits(context).map { "- \($0) Keep your work short." } : []
        // One conversation speaks for the session: the user gets each question once, and the
        // answer comes to where it can be used.
        let ofTheSession = ["ask", "send", "progress"].filter { name in on.contains { $0.name == name } }
        if !ofTheSession.isEmpty {
            lines.append("- Leave \(ofTheSession.map { "`\($0)`" }.joined(separator: ", ")) to the main conversation: put what the user has to decide into your report.")
        }
        return lines
    }

    /// Never makes the store: a Mac where nobody has asked anything has none.
    private static func store(_ context: McpContext) -> HarnessStore? {
        let folder = HarnessFolder(root: URL(fileURLWithPath: context.browFolder, isDirectory: true))
        guard FileManager.default.fileExists(atPath: folder.database.path) else { return nil }
        return try? HarnessStore(folder: folder, context: .live(configDirs: McpAccounts(context).extraDirs, home: context.home))
    }

    /// What the session has, waits for and has not read. After `/clear` and after compacting it
    /// has it still and does not know.
    private static func shared(_ session: String, _ bus: Bus, _ context: McpContext) throws -> [String] {
        let (board, facts) = try bus.look()
        func until(_ hold: BusBoard.Hold) -> String { hold.ends.map { " until " + BusCommand.clock(facts.date(at: $0), in: context.timeZone) } ?? "" }
        var lines = board.holds.values.filter { board.isOwn($0.session, board.current(session)) && $0.run == nil }.sorted { $0.thing < $1.thing }.map { hold in
            hold.state == .offered ? "- `\(hold.thing)` is free and kept for you\(until(hold)). Call `reserve`."
                : "- You have `\(hold.thing)`\(until(hold)), for: \(hold.purpose). Call `release` when you are done with it."
        }
        lines += board.line.filter { board.isOwn($0.session, board.current(session)) && $0.run == nil }
            .map { "- You wait for `\($0.thing)`, and are woken when it is your turn." }
        let unread = board.unread(by: board.current(session)).count
        if unread > 0 { lines.append("- \(unread == 1 ? "A message" : "\(unread) messages") from other sessions wait\(unread == 1 ? "s" : ""). Call `around`.") }
        return lines
    }

    private static func limits(_ context: McpContext) -> [String] {
        guard let reading = McpReading.of(configDir: context.configDir, context: context) else { return [] }
        let now = context.now()
        return reading.limits.filter { $0.used >= nearlyFull && !$0.hasReset(by: now) }.map { limit in
            let reset = limit.resetsAt.map { ", resets \(McpText.time($0, in: context.timeZone)), in \(McpText.duration($0.timeIntervalSince(now)))" } ?? ""
            // It only ever grows until the reset, so an old reading is still true as "at least".
            let used = now.timeIntervalSince(limit.readAt) > LimitSnapshot.staleAfter ? "at least \(Int(limit.used)) %" : "\(Int(limit.used)) %"
            return "The \(limit.name) limit of this account: \(used) used\(reset)."
        }
    }
}
