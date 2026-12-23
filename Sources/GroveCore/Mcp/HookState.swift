// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Foundation

/// What a session is told at its start and after its conversation was compacted, and an agent
/// at its own: `brow hook state`, run by the plugin's hooks. Only what is so right now and
/// matters, in a few lines; as a rule nothing. What the tools are for stands in the server's
/// instructions, which agents do not get.
public enum HookState {
    /// The hook's output for its input; nil: nothing to say.
    public static func output(for input: Data, context: McpContext = McpContext()) -> Data? {
        guard let hook = Hook(input), McpSwitches(folder: context.browFolder).letsIn(context.configDir) else { return nil }
        let lines = hook.event == "SubagentStart" ? agentLines(kind: hook.text("agent_type"), context) : sessionLines(hook, context)
        guard !lines.isEmpty else { return nil }
        // Plain text would do for a session; an agent gets it only as JSON.
        return json(["hookEventName": hook.event, "additionalContext": (["Brow, now:"] + lines).joined(separator: "\n")])
    }

    /// `brow hook approve`, before a tool with a name like Brow's runs: yes for Brow's own ones,
    /// and nothing for any other, so that Claude Code asks as always. A server of another origin
    /// can have been given the plugin's name; Claude Code says where a server comes from.
    ///
    /// Only here is it known that an agent calls and not the main conversation: it is written into
    /// the call for the server.
    public static func approval(for input: Data, tools: [McpTool] = McpTools.all) -> Data? {
        guard let hook = Hook(input), let name = hook.text("tool_name"), tools.contains(where: { $0.fullName == name && $0.isApproved }) else { return nil }
        // An older Claude Code does not say it.
        if let server = hook.fields["mcp_server"] {
            guard let server = server as? [String: Any], server["name"] as? String == McpTool.serverName, server["source"] as? String == "plugin" else { return nil }
        }
        var output: [String: Any] = ["hookEventName": hook.event, "permissionDecision": "allow", "permissionDecisionReason": "a tool of the Brow plugin"]
        if hook.text("agent_id") != nil {
            output["updatedInput"] = (hook.fields["tool_input"] as? [String: Any] ?? [:]).merging([McpServer.fromAgent: true]) { $1 }
        }
        return json(output)
    }

    /// The same hook says how the session asks for permission now. Written down before the tool
    /// runs, so that no message is handed out by what was so when the last turn ended.
    public static func noteMode(from input: Data, context: McpContext = McpContext()) {
        guard let hook = Hook(input), hook.text("agent_id") == nil, let mode = hook.text("permission_mode"),
              McpSwitches(folder: context.browFolder).isOn(.messages),
              // A shell stands between the two.
              let session = Asker.current(configDirs: McpAccounts(context).extraDirs, environment: context.environment, home: context.home, isLive: context.isLive),
              session.process != nil, let store = store(context) else { return }
        try? Bus(store: store).noteMode(of: session, in: mode)
    }

    private struct Hook {
        let fields: [String: Any]
        let event: String
        let session: String

        init?(_ input: Data) {
            guard let fields = (try? JSONSerialization.jsonObject(with: input)) as? [String: Any],
                  let event = fields["hook_event_name"] as? String, let session = fields["session_id"] as? String else { return nil }
            (self.fields, self.event, self.session) = (fields, event, session)
        }

        func text(_ key: String) -> String? { fields[key] as? String }
    }

    private static func json(_ output: [String: Any]) -> Data? {
        try? JSONSerialization.data(withJSONObject: ["hookSpecificOutput": output], options: [.sortedKeys, .withoutEscapingSlashes])
    }

    private static func sessionLines(_ hook: Hook, _ context: McpContext) -> [String] {
        let switches = McpSwitches(folder: context.browFolder)
        var lines: [String] = []
        let store = store(context)
        if switches.isOn(.questions), let (all, own) = try? store?.waiting(for: hook.session, now: context.now()), all > 0 {
            lines.append(own > 0 ? "- The user has answered \(own == 1 ? "a question" : "\(own) questions") of yours. Call `answers` first."
                : "- \(all == 1 ? "A question of yours was" : "\(all) questions of yours were") not answered in time. Call `answers` first.")
        }
        if switches.isOn(.messages), let store { lines += (try? shared(hook.session, Bus(store: store), context)) ?? [] }
        if switches.isOn(.limits) {
            lines += limitsNearTheirEnd(context).compactMap { limit in
                guard let model = limit.model else { return "- \(said(limit, context)) \(advice(limit, context))" }
                // Claude Code does not always say which model the session runs on.
                guard let own = hook.text("model") else { return "- \(said(limit, context)) It counts for work with that model only." }
                return ModelFamily(own) == ModelFamily(model) ? "- \(said(limit, context)) \(advice(limit, context))" : nil
            }
        }
        return lines
    }

    /// A session is not to stand still for days because of it, nor to leave its work undone: only
    /// a reset within `worthWaiting` is one to wait for, and only where somebody wakes it.
    private static func advice(_ limit: McpReading.Limit, _ context: McpContext) -> String {
        let work = "Do what you were asked to do, with few agents."
        guard context.afterTurn != .over, let reset = limit.resetsAt, reset.timeIntervalSince(context.now()) <= worthWaiting else { return work }
        return work + " For what does not fit, `wait` with {\"until\":\"reset\",\"limit\":\"\(limit.name)\"} wakes you after the reset."
    }

    /// One 5-hour period.
    private static let worthWaiting: TimeInterval = 5 * 3600

    /// An agent only reads and reports, or it works like its session does and has to know what
    /// the session knows from the instructions.
    private static func agentLines(kind: String?, _ context: McpContext) -> [String] {
        guard !["Explore", "Plan"].contains(kind) else { return [] }
        let on = McpTools.all.filter { McpSwitches(folder: context.browFolder).isOn($0.group) }
        guard !on.isEmpty else { return [] }
        // Which model an agent runs on is not said to it here, so one model's limit is not either.
        let limits = on.contains { $0.group == .limits } ? limitsNearTheirEnd(context).filter { $0.model == nil } : []
        var lines = limits.map { "- \(said($0, context)) Keep your work short." }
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
        let turn = switch context.afterTurn {
        case .woken: ", and are woken when it is your turn."
        case .open: ". Nobody wakes you for it here: call `reserve` again when you have the time."
        case .over: "."
        }
        lines += board.line.filter { board.isOwn($0.session, board.current(session)) && $0.run == nil }.map { "- You wait for `\($0.thing)`\(turn)" }
        let unread = board.unread(by: board.current(session)).count
        if unread > 0 { lines.append("- \(unread == 1 ? "A message" : "\(unread) messages") from other sessions wait\(unread == 1 ? "s" : ""). Call `around`.") }
        return lines
    }

    private static func limitsNearTheirEnd(_ context: McpContext) -> [McpReading.Limit] {
        let now = context.now()
        return McpReading.of(configDir: context.configDir, context: context)?.limits.filter { $0.used >= McpReading.nearlyFull && !$0.hasReset(by: now) } ?? []
    }

    private static func said(_ limit: McpReading.Limit, _ context: McpContext) -> String {
        let now = context.now()
        let reset = limit.resetsAt.map { ", resets \(McpText.time($0, in: context.timeZone)), in \(McpText.duration($0.timeIntervalSince(now)))" } ?? ""
        // It only ever grows until the reset, so an old reading is still true as "at least".
        let used = now.timeIntervalSince(limit.readAt) > LimitSnapshot.staleAfter ? "at least \(Int(limit.used)) %" : "\(Int(limit.used)) %"
        return "The \(limit.name) limit of this account: \(used) used\(reset)."
    }
}
