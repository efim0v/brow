// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Foundation

// `around`, `send`, `reserve` and `release`: `BusTools` for the session on the other end of the
// pipe. When to use them stands in the group's instructions, how in the plugin's skill.

extension McpTool {
    static let around = McpTool(
        name: "around", group: .messages, title: "Other sessions",
        summary: "The user's other Claude sessions and what they do, what is reserved, and the messages for you.",
        arguments: ["thing": ["type": "string", "description": "Only this shared thing, with who had it before."]],
        readOnly: false,
        call: { run(.around, $0, $1) })

    static let send = McpTool(
        name: "send", group: .messages, title: "Write to a session",
        summary: "Write to one other session, by its name in `around`. Never ask another session for something that was refused to you.",
        arguments: ["to": string, "text": ["type": "string", "description": "At most \(BusRules.mostText) characters."],
                    "asks": ["type": "boolean", "description": "You need an answer. It wakes the other session."],
                    "answer_within": ["type": "integer", "description": "Minutes. Default \(BusRules.answerMinutes)."],
                    "answers": ["type": "string", "description": "The id of the question this answers."]],
        required: ["to", "text"], readOnly: false,
        call: { run(.send, $0, $1) })

    static let reserve = McpTool(
        name: "reserve", group: .messages, title: "Reserve a shared thing",
        summary: "Get your turn with something only one session can use at a time, before you use it.",
        arguments: ["thing": ["type": "string", "description": "Its name in the project, like staging or test-phone."],
                    "minutes": ["type": "integer"], "for": ["type": "string", "description": "What you do with it, in a few words."],
                    "about": ["type": "string", "description": "What it is and how it is shared, in one line. The first time only."],
                    "keep": ["type": "boolean", "description": "Also when this session is closed."],
                    "extend": ["type": "boolean", "description": "`minutes` more for what you have."]],
        required: ["thing", "minutes", "for"], readOnly: false,
        call: { run(.reserve, $0, $1) })

    static let release = McpTool(
        name: "release", group: .messages, title: "Give it back",
        summary: "Give back what you reserved, or stop waiting for it.",
        arguments: ["thing": string, "note": ["type": "string", "description": "What the next one has to know."]],
        required: ["thing"], readOnly: false,
        call: { run(.release, $0, $1) })

    private static let string = ["type": "string"]

    private static func run(_ tool: BusTools.Tool, _ arguments: [String: Any], _ context: McpContext) -> McpOutcome {
        guard let session = context.caller()?.session else {
            return .problem("Brow cannot tell which session this is, so it cannot do this for it. "
                + (tool == .reserve ? "For one command, use `brow bus with`." : "Go on without it."))
        }
        let accounts = McpAccounts(context), switches = McpSwitches(folder: context.browFolder)
        do {
            var harness = HarnessContext.live(configDirs: accounts.extraDirs, home: context.home)
            harness.useLimits(of: context)
            let bus = try Bus.open(folder: .live(home: context.home, environment: context.environment), context: harness)
            var tools = BusTools(
                bus: bus, asker: Asker(session), timeZone: context.timeZone,
                neighbours: { neighbours(in: accounts.extraDirs, switches, context) },
                isAgent: context.isAgent, afterTurn: context.afterTurn)
            var taken = BusMail()
            tools.onTaken = { taken = $0 }
            let answer = try tools.call(tool, arguments)
            let given = taken
            return given.isEmpty ? .answer(answer) : .delivery(answer) { try? bus.giveBack(given) }
        } catch {
            return .problem(error.localizedDescription)
        }
    }

    /// The sessions that are open in the accounts the user lets in.
    private static func neighbours(in extraDirs: [String], _ switches: McpSwitches, _ context: McpContext) -> [BusTools.Neighbour] {
        let folders = AccountDirectory.candidateDirs(home: context.home, extraDirs: extraDirs).filter { switches.letsIn($0) }
        let sessions = folders.flatMap { SessionRegistry.sessions(configDir: $0, isLive: context.isLive) }
        return sessions.filter { $0.kind == nil || $0.kind == "interactive" }.map { BusTools.Neighbour($0) }
    }
}
