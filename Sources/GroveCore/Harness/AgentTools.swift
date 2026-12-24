// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Foundation

/// What an agent can do with questions, as plain calls with small JSON in and out. The tool
/// server registers them, the command-line tool runs the same ones. None of them gives an
/// answer: that is the user's.
public struct AgentTools {
    public enum Tool: String, CaseIterable, Sendable { case ask, answers, progress }

    public let store: HarnessStore
    public let asker: Asker
    let now: () -> Date
    let timeZone: TimeZone
    /// How the session began, which says whether the answer comes to it.
    public var afterTurn = AfterTurn.woken
    /// Told which answers a call takes, so that they can be given back (`HarnessStore.giveBack`)
    /// when its output does not arrive.
    public var onTaken: (([DeliveredAnswer]) -> Void)?

    public init(store: HarnessStore, asker: Asker, timeZone: TimeZone = .current, now: @escaping () -> Date = { Date() }) {
        self.store = store
        self.asker = asker
        self.timeZone = timeZone
        self.now = now
    }

    /// Runs `tool` with its JSON input. Throws `QuestionError.refused` with a sentence for the
    /// agent when the input is not right.
    public func call(_ tool: Tool, _ input: Data) throws -> Data {
        let object: [String: Any]
        if input.isEmpty { object = [:] } else {
            guard let parsed = (try? JSONSerialization.jsonObject(with: input)) as? [String: Any] else {
                throw QuestionError.refused("The input is not a JSON object.")
            }
            object = parsed
        }
        let output: [String: Any]
        switch tool {
        case .ask: output = try ask(object)
        case .answers: output = try answers(object)
        case .progress: output = try progress(object)
        }
        return try JSONSerialization.data(withJSONObject: output, options: [.sortedKeys, .withoutEscapingSlashes])
    }

    // MARK: - ask

    private func ask(_ input: [String: Any]) throws -> [String: Any] {
        let fields = try Fields(input, of: "ask", known: ["questions"])
        let questions = try fields.objects("questions").map(Self.question)
        let asked = try store.ask(questions, from: asker, now: now())
        let open = try store.open(for: asker.id).count
        return ["asked": asked.map { item -> [String: Any] in
            var out: [String: Any] = ["id": item.id]
            if item.alreadyAsked { out["already_asked"] = true }
            if item.changed { out["changed"] = true }
            return out
        }, "open": open,
        "next": try next()]
    }

    private func next() throws -> String {
        switch try store.afterTurn(of: asker, afterTurn) {
        case .woken: "Go on with work that does not depend on this, or end your turn. The answer arrives by itself."
        case .open:
            "Go on with work that does not depend on this. Brow cannot wake this session now: call `answers` once before you end your turn. "
                + "If there is none yet, tell the user that the question waits in Brow, and to write to you here if their answer there does not wake you."
        case .over:
            "This run ends with its turn, so the answer will not reach it. Where it can be taken back, go on with your advice; "
                + "leave the rest undone. Name the question in your report."
        }
    }

    static func question(_ object: [String: Any]) throws -> NewQuestion {
        let fields = try Fields(object, of: "question", known: [
            "title", "why", "kind", "options", "advice", "parts", "topic", "steps", "expect", "build", "link",
            "holds_up_work", "minutes", "without_answer"])
        let kind: Question.Kind
        switch try fields.text("kind") {
        case nil, "choice"?: kind = .choice
        case "check"?: kind = .check
        case "approval"?: kind = .approval
        default: throw QuestionError.refused("`kind` is \"check\" or \"approval\", or left out for a choice.")
        }
        var parts: [Question.Part] = []
        if object["parts"] != nil {
            guard object["options"] == nil, object["advice"] == nil else {
                throw QuestionError.refused("Give `parts`, or `options` and `advice`, not both.")
            }
            parts = try fields.objects("parts").map { part in
                let fields = try Fields(part, of: "part", known: ["title", "options", "advice"])
                return try Self.part(title: fields.text("title"), fields)
            }
        } else if kind == .choice || object["options"] != nil || object["advice"] != nil {
            let part = try Self.part(title: nil, fields)
            if !part.options.isEmpty || part.advice != nil { parts = [part] }
        }
        var question = NewQuestion(title: try fields.text("title") ?? "", why: try fields.text("why") ?? "", kind: kind, parts: parts)
        question.topic = try fields.path("topic")
        question.steps = try fields.texts("steps") ?? []
        question.expect = try fields.text("expect")
        question.build = try fields.text("build")
        question.link = try fields.text("link")
        question.holds = try fields.bool("holds_up_work") ?? false
        question.minutes = try fields.int("minutes")
        if let object = object["without_answer"], !(object is NSNull) {
            guard let object = object as? [String: Any] else {
                throw QuestionError.refused("`without_answer` is an object: {\"after_hours\":8,\"do\":1,\"can_be_undone\":true}.")
            }
            let fields = try Fields(object, of: "without_answer", known: ["after_hours", "do", "can_be_undone"])
            guard let hours = try fields.number("after_hours") else { throw QuestionError.refused("`without_answer` needs `after_hours`.") }
            question.withoutAnswer = .init(after: hours * 3600, action: try Self.advice(fields, "do", parts.first?.options ?? []).flatMap {
                Question.Part(options: parts.first?.options ?? [], advice: $0).adviceText
            } ?? "", canBeUndone: try fields.bool("can_be_undone") ?? false)
        }
        return question
    }

    private static func part(title: String?, _ fields: Fields) throws -> Question.Part {
        let options = (try fields.texts("options") ?? []).enumerated().map { Question.Option(key: String($0.offset + 1), text: $0.element) }
        return Question.Part(title: title, options: options, advice: try advice(fields, "advice", options))
    }

    /// The number of an option, or a text. A text that repeats an option is that option.
    private static func advice(_ fields: Fields, _ name: String, _ options: [Question.Option]) throws -> Question.Advice? {
        if let number = try? fields.int(name) {
            guard options.contains(where: { $0.key == String(number) }) else {
                throw QuestionError.refused("`\(name)` is \(number), and there is no option \(number).")
            }
            return .option(String(number))
        }
        guard let text = try fields.text(name), !isBlank(text) else { return nil }
        return options.first { $0.text == text }.map { .option($0.key) } ?? .text(text)
    }

    // MARK: - answers

    private func answers(_ input: [String: Any]) throws -> [String: Any] {
        let fields = try Fields(input, of: "answers", known: ["all", "withdraw"])
        let now = now()
        let again = try fields.bool("all") ?? false
        var output: [String: Any] = [:]
        if let ids = try fields.texts("withdraw"), !ids.isEmpty {
            let withdrawn = try store.withdraw(ids, from: asker, now: now)
            output["withdrawn"] = withdrawn
            // Too late for these: the user was quicker, and what they said is in `answers`.
            let answered = ids.filter { !withdrawn.contains($0) }
            if !answered.isEmpty { output["already_answered"] = answered }
        }
        try store.settle(now: now)
        let taken = try store.takeAnswers(for: asker, again: again, now: now)
        onTaken?(taken)
        output["answers"] = Self.json(taken, timeZone: timeZone)
        output["open"] = try store.open(for: asker.id).map { ["id": $0.id, "title": $0.title] }
        return output
    }

    /// Answers as an agent reads them.
    public static func json(_ taken: [DeliveredAnswer], timeZone: TimeZone = .current) -> [[String: Any]] {
        let time = ISO8601DateFormatter()
        time.timeZone = timeZone
        return taken.map { item in
            var out: [String: Any] = ["id": item.question.id, "question": item.question.title, "by": item.answer.by.rawValue,
                                      "at": time.string(from: item.answer.givenAt)]
            if item.answer.by == .nobody {
                out["do"] = item.answer.words.first?.answer ?? ""
                out["note"] = "The user has not seen this. Do what you said you would do."
                return out
            }
            if let note = item.answer.note { out["note"] = note }
            if item.corrects { out["corrects_earlier_answer"] = true }
            if item.answer.reply?.verdict == .notNeeded { out["not_needed"] = true }
            if item.answer.words.count == 1, let words = item.answer.words.first {
                out["answer"] = words.answer
                if words.advised { out["as_advised"] = true }
            } else {
                out["parts"] = item.answer.words.map { words -> [String: Any] in
                    var part: [String: Any] = ["question": words.question ?? "", "answer": words.answer]
                    if words.advised { part["as_advised"] = true }
                    return part
                }
            }
            return out
        }
    }

    // MARK: - progress

    private func progress(_ input: [String: Any]) throws -> [String: Any] {
        let fields = try Fields(input, of: "progress", known: ["items"])
        let items = try fields.objects("items").map { object -> HarnessStore.Progress in
            let fields = try Fields(object, of: "item", known: ["key", "title", "topic", "percent", "done", "note"])
            return HarnessStore.Progress(key: try fields.text("key") ?? "", title: try fields.text("title") ?? "", topic: try fields.path("topic"),
                                         percent: try fields.int("percent"), done: try fields.bool("done") ?? false, note: try fields.text("note"))
        }
        try store.say(items, from: asker, now: now())
        return ["ok": true]
    }
}

/// The fields of one JSON object, each read as what it has to be. A field nobody knows is
/// refused: it is a misspelled one, and what it meant would be lost without a word.
struct Fields {
    let values: [String: Any]
    let name: String

    init(_ values: [String: Any], of name: String, known: Set<String>) throws {
        if let unknown = values.keys.filter({ !known.contains($0) }).sorted().first {
            throw QuestionError.refused("`\(name)` has no field `\(unknown.prefix(40))`. It has: \(known.sorted().joined(separator: ", ")).")
        }
        self.values = values.filter { !($0.value is NSNull) }
        self.name = name
    }

    private func isBool(_ value: Any) -> Bool { (value as? NSNumber).map { CFGetTypeID($0) == CFBooleanGetTypeID() } ?? false }

    /// Without what the user would not see: they must read what the agent wrote, all of it.
    func text(_ key: String) throws -> String? {
        guard let value = values[key] else { return nil }
        guard let text = value as? String else { throw QuestionError.refused("`\(key)` is a text.") }
        return text.withoutHidden
    }

    func texts(_ key: String) throws -> [String]? {
        guard let value = values[key] else { return nil }
        guard let texts = value as? [String] else { throw QuestionError.refused("`\(key)` is a list of texts.") }
        return texts.map(\.withoutHidden)
    }

    /// One text, or the levels of a path.
    func path(_ key: String) throws -> String? {
        guard let value = values[key], !(value is String) else { return try text(key) }
        guard let texts = value as? [String] else { throw QuestionError.refused("`\(key)` is a text or a list of texts.") }
        return texts.map(\.withoutHidden).joined(separator: Question.pathSeparator)
    }

    func bool(_ key: String) throws -> Bool? {
        guard let value = values[key] else { return nil }
        guard isBool(value), let flag = value as? Bool else { throw QuestionError.refused("`\(key)` is true or false.") }
        return flag
    }

    func number(_ key: String) throws -> Double? {
        guard let value = values[key] else { return nil }
        guard !isBool(value), let number = value as? Double else { throw QuestionError.refused("`\(key)` is a number.") }
        return number
    }

    func int(_ key: String) throws -> Int? {
        guard let number = try number(key) else { return nil }
        guard let whole = Int(exactly: number) else { throw QuestionError.refused("`\(key)` is a whole number.") }
        return whole
    }

    func objects(_ key: String) throws -> [[String: Any]] {
        guard let value = values[key] else { throw QuestionError.refused("`\(name)` needs `\(key)`.") }
        guard let objects = value as? [[String: Any]] else { throw QuestionError.refused("`\(key)` is a list of objects.") }
        return objects
    }
}
