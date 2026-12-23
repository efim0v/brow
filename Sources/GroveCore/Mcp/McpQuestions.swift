// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Foundation

// `ask`, `answers` and `progress`: `AgentTools` for the session on the other end of the pipe. What
// is in the input is checked there, with a sentence for whoever got it wrong, so the schemas
// here say only what a model needs to fill them in.

extension McpTool {
    static let ask = McpTool(
        name: "ask", group: .questions, title: "Ask the user",
        summary: "Leave questions for the user in Brow and go on working; the answer comes back by itself.",
        arguments: ["questions": [
            "type": "array",
            "items": [
                "type": "object", "required": ["title", "why"], "additionalProperties": false,
                "properties": [
                    "title": ["type": "string", "description": "The question, in one line."],
                    "why": ["type": "string", "description": "What it depends on, for someone who has not followed your work."],
                    "options": ["type": "array", "items": string] as [String: Any],
                    "advice": ["type": ["integer", "string"], "description": "Your recommendation: an option's number, or a text."] as [String: Any],
                    "parts": ["type": "array", "items": ["type": "object"], "description": "Several decisions in one: title, options, advice each."] as [String: Any],
                    "topic": ["type": ["string", "array"], "items": string, "description": "Part of the work, or the path to it from the project down."] as [String: Any],
                    "kind": ["enum": ["check", "approval"], "description": "check: to try by hand, with `steps` and `expect`. "
                        + "approval: a yes or no, always for publishing, paying and deleting."] as [String: Any],
                    "steps": ["type": "array", "items": string] as [String: Any],
                    "expect": string, "build": string, "link": string,
                    "holds_up_work": ["type": "boolean", "description": "You cannot go on without it."],
                    "minutes": ["type": "integer"],
                    "without_answer": [
                        "type": "object", "required": ["after_hours", "do", "can_be_undone"],
                        "description": "What you will do if nobody answers. Only what the user can take back afterwards.",
                        "properties": ["after_hours": ["type": "number", "description": "0.25 to 168."], "do": ["type": ["integer", "string"]], "can_be_undone": ["type": "boolean"]] as [String: Any],
                    ] as [String: Any],
                ] as [String: Any],
            ] as [String: Any],
        ]],
        required: ["questions"], readOnly: false,
        call: { run(.ask, $0, $1) })

    static let answers = McpTool(
        name: "answers", group: .questions, title: "The user's answers",
        summary: "Get the user's answers to what you asked, each one once. Also takes questions back.",
        arguments: ["all": ["type": "boolean", "description": "Again those of the last 24 hours."],
                    "withdraw": ["type": "array", "items": string, "description": "Ids of questions that no longer matter."]],
        readOnly: false,
        call: { run(.answers, $0, $1) })

    static let progress = McpTool(
        name: "progress", group: .questions, title: "Show progress",
        summary: "Show the user in Brow how far the parts of your work are.",
        arguments: ["items": [
            "type": "array",
            "items": ["type": "object", "required": ["key"], "description": "`key` stays the same for one part.", "additionalProperties": false,
                      "properties": ["key": string, "title": string, "topic": ["type": ["string", "array"], "items": string] as [String: Any],
                                     "percent": ["type": "integer"], "done": ["type": "boolean"], "note": string] as [String: Any]] as [String: Any],
        ]],
        required: ["items"], readOnly: false,
        call: { run(.progress, $0, $1) })

    private static let string = ["type": "string"]

    private static func run(_ tool: AgentTools.Tool, _ arguments: [String: Any], _ context: McpContext) -> McpOutcome {
        // The answers come back to whoever asks here, so it has to be proven who that is.
        guard let session = context.caller()?.session else {
            return .problem("Brow cannot tell which session this is, so an answer would not find it. Ask the user in the conversation.")
        }
        if tool == .answers, context.isAgent {
            return .problem("The answers go to the main conversation, which has asked. Put into your report what you need to know.")
        }
        do {
            let store = try HarnessStore(folder: .live(home: context.home, environment: context.environment))
            var tools = AgentTools(store: store, asker: Asker(session),
                                   timeZone: context.timeZone, now: context.now)
            var taken: [DeliveredAnswer] = []
            tools.onTaken = { taken = $0 }
            let output = try JSONSerialization.jsonObject(with: tools.call(tool, JSONSerialization.data(withJSONObject: arguments)))
            var answer = output as? [String: Any] ?? [:]
            if tool == .ask, !context.canBeWoken {
                answer["next"] = "This run ends with its turn, so the answer will not reach it. Where it can be taken back, go on with your advice; "
                    + "leave the rest undone. Name the question in your report."
            }
            let given = taken
            return given.isEmpty ? .answer(answer) : .delivery(answer) { try? store.giveBack(given) }
        } catch {
            return .problem(error.localizedDescription)
        }
    }
}
