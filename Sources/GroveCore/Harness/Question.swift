// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Foundation

/// Something a session asks the user, while it goes on with what it can.
public struct Question: Sendable, Equatable, Identifiable {
    public enum Kind: String, Sendable, Codable {
        /// One of the options, or the user's own words.
        case choice
        /// Something to try by hand: it works, or it does not.
        case check
        /// Leave to do something. Never answered by anyone but the user, and never by time.
        case approval
        /// Something to read: no changes, or some. Only in a connected tree.
        case reading
    }

    public struct Option: Sendable, Equatable, Codable {
        public let key: String
        public let text: String
        public init(key: String, text: String) {
            self.key = key
            self.text = text
        }
    }

    /// What the agent would do: one of the options, or its own words.
    public enum Advice: Sendable, Equatable, Codable {
        case option(String)
        case text(String)
    }

    /// One thing to decide. Most questions have one, without a title of its own.
    public struct Part: Sendable, Equatable, Codable {
        public var title: String?
        public var options: [Option]
        public var advice: Advice?

        public init(title: String? = nil, options: [Option] = [], advice: Advice? = nil) {
            self.title = title
            self.options = options
            self.advice = advice
        }

        /// The recommendation in words.
        public var adviceText: String? {
            switch advice {
            case .option(let key)?: return options.first { $0.key == key }?.text
            case .text(let text)?: return text
            case nil: return nil
            }
        }
    }

    public struct Link: Sendable, Equatable, Codable {
        public let name: String
        public let url: String
        public init(name: String, url: String) {
            self.name = name
            self.url = url
        }
    }

    /// Where the question lives, and where its answer goes.
    public enum Origin: Sendable, Equatable {
        case brow
        case tree(folder: String, source: String, leaf: String)
    }

    public enum State: String, Sendable, Codable { case open, answered, withdrawn }

    /// Unique over both origins: `q-7k2m`, or `tree/` and the leaf's id.
    public let id: String
    public var origin: Origin = .brow
    /// The session that asked it (`HarnessStore.currentSession(of:)` says who that is now).
    /// nil for a tree nobody has named the session of yet.
    public var session: String?
    public var topic: String?
    /// The branch of its tree.
    public var branch: String?
    public var kind: Kind
    public var title: String
    public var why: String?
    public var parts: [Part] = []
    /// A recommendation for all parts together, where the parts have none.
    public var advice: String?
    /// A tree's recommendation for the whole where some parts have one of their own: to read, not
    /// to accept.
    public var adviceBeside: String?
    public var steps: [String] = []
    public var expect: String?
    public var build: String?
    public var links: [Link] = []
    /// The agent says it cannot go on without this.
    public var holds = false
    /// The agent's own estimate.
    public var minutes: Int?
    /// When the agent goes on by itself, and with what.
    public var defaultAt: Date?
    public var defaultDo: String?
    /// What a tree says happens without an answer: words only, with no clock behind them.
    public var silent: String?
    public var known: String?
    /// What has come of it so far, in the words of a tree. Not a part of the question.
    public var note: String?
    /// Changes with the content: an answer to an older one is not an answer to this one.
    public var revision: String
    public var state: State = .open
    public var askedAt: Date?
    public var changedAt: Date?
    /// Why an answer of the user is back in their hands. nil: none is, or they have seen it.
    public enum CameBack: String, Sendable {
        /// The agent changed the question before the answer had left.
        case changed
        /// The agent changed the question while an answer was only begun.
        case rewritten
        /// It is not in the tree's file any more. The user may have taken it back on the page.
        case page
    }
    public var cameBack: CameBack?
    /// The user put it off until then. Not an answer, and the agent is not told.
    public var laterUntil: Date?

    /// `topic` as levels, from the project down.
    public var path: [String] { Self.path(topic) }

    static let pathSeparator = " › "
    static func path(_ topic: String?) -> [String] {
        topic?.components(separatedBy: pathSeparator).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } ?? []
    }

    /// The minutes it takes: the agent's word, or a guess from its kind.
    public var estimate: Int {
        if let minutes { return minutes }
        switch kind {
        case .choice: return max(1, parts.count)
        case .check: return 2
        case .approval: return 1
        case .reading: return 5
        }
    }

    /// It asks for leave, whatever its agent called it: to publish, to pay or to delete. Nothing is
    /// chosen for the user here, and nothing accepted together with others.
    public var needsOwnYes: Bool {
        // What would be done is what is recommended. Without that, all that is written counts.
        kind == .approval || (parts.isEmpty ? [""] : parts.map { $0.adviceText ?? advice ?? "" }).contains { NeedsAYes.isNamed(in: self, action: $0) }
    }

    /// Every part has a recommendation, and nothing in it needs the user's own yes, hands or
    /// eyes: it can be accepted together with others.
    public var canBeAcceptedAsAdvised: Bool {
        kind == .choice && !holds && !parts.isEmpty && (advice != nil || parts.allSatisfy { $0.adviceText != nil }) && !needsOwnYes
    }
}

/// What the user says to a question.
public struct Reply: Sendable, Equatable, Codable {
    /// The answer to one part.
    public enum Pick: Sendable, Equatable, Codable {
        case option(String)
        case text(String)
        case advised
    }

    public enum Verdict: Sendable, Equatable, Codable {
        case picks([Pick])
        case works, doesNotWork
        case yes, no
        case noChanges, hasChanges
        /// The question is not needed any more.
        case notNeeded

        /// In a word or two; empty for picks, which have words of their own.
        public var plain: String {
            switch self {
            case .picks: return ""
            case .works: return "Works"
            case .doesNotWork: return "Doesn't work"
            case .yes: return "Yes"
            case .no: return "No"
            case .noChanges: return "No changes"
            case .hasChanges: return "Has changes"
            case .notNeeded: return "Not needed"
            }
        }
    }

    public var verdict: Verdict
    public var note: String?

    public init(_ verdict: Verdict, note: String? = nil) {
        self.verdict = verdict
        self.note = note
    }

    public static func advised(for question: Question, note: String? = nil) -> Reply {
        Reply(.picks(question.parts.map { _ in .advised }), note: note)
    }
}

/// An answer begun and not given: it never leaves Brow.
public struct ReplyDraft: Sendable, Equatable, Codable {
    /// The answers to parts so far, by the part's index.
    public var picks: [Int: Reply.Pick]
    public var verdict: Reply.Verdict?
    public var note: String

    public init(picks: [Int: Reply.Pick] = [:], verdict: Reply.Verdict? = nil, note: String = "") {
        self.picks = picks
        self.verdict = verdict
        self.note = note
    }

    public init(_ reply: Reply) {
        note = reply.note ?? ""
        picks = [:]
        if case .picks(let given) = reply.verdict {
            for (index, pick) in given.enumerated() { picks[index] = pick }
        } else { verdict = reply.verdict }
    }

    /// What is left when the question has changed: the choice was about something else, the
    /// user's own words are still theirs.
    public var wordsOnly: ReplyDraft {
        let own = picks.sorted { $0.key < $1.key }.compactMap { _, pick -> String? in
            if case .text(let text) = pick { return text }
            return nil
        }
        return ReplyDraft(note: (own + [note]).filter { !isBlank($0) }.joined(separator: "\n"))
    }

    public var isEmpty: Bool { picks.isEmpty && verdict == nil && note.isEmpty }
}

/// Why something was not done, in one sentence that says what to do.
public enum QuestionError: Error, Equatable, LocalizedError {
    /// The tool call was refused; the text is for the agent.
    case refused(String)
    case notFound(String)
    /// The agent changed it meanwhile: look again before answering.
    case changed
    case withdrawn
    /// Parts without an answer.
    case partsLeft(Int)
    case notAnAnswer(String)

    public var errorDescription: String? {
        switch self {
        case .refused(let why): return why
        case .notFound(let id): return "There is no question \(id)."
        case .changed: return "This question has changed. Read it again before you answer."
        case .withdrawn: return "This question is not asked any more."
        case .partsLeft(let count): return count == 1 ? "1 part has no answer yet." : "\(count) parts have no answer yet."
        case .notAnAnswer(let why): return why
        }
    }
}

/// One part's answer in words, for an agent and for a list. The words are kept, never a
/// position, so a new order of the options changes nothing about an old answer.
public struct AnswerWords: Sendable, Equatable, Codable {
    public var question: String?
    public var answer: String
    /// The answer is what the agent had recommended.
    public var advised: Bool
}

extension Reply {
    static let noteLimit = 4_000

    /// The answer in words, or why it is not one.
    func words(for question: Question) throws -> [AnswerWords] {
        guard (note?.count ?? 0) <= Self.noteLimit else {
            throw QuestionError.notAnAnswer("A note can have \(Self.noteLimit) characters.")
        }
        let plain = [AnswerWords(question: nil, answer: verdict.plain, advised: false)]
        func only(_ kind: Question.Kind) throws -> [AnswerWords] {
            guard question.kind == kind else { throw QuestionError.notAnAnswer("“\(verdict.plain)” does not answer this kind of question.") }
            return plain
        }
        switch verdict {
        case .notNeeded: return plain
        case .works: return try only(.check)
        case .doesNotWork:
            guard !isBlank(note) else { throw QuestionError.notAnAnswer("Say what does not work.") }
            return try only(.check)
        case .noChanges: return try only(.reading)
        case .hasChanges:
            guard !isBlank(note) else { throw QuestionError.notAnAnswer("Say what to change.") }
            return try only(.reading)
        case .yes, .no:
            guard question.parts.allSatisfy(\.options.isEmpty) else { throw QuestionError.notAnAnswer("Choose one of the options.") }
            return try only(.approval)
        case .picks(let picks):
            let asksForPicks = question.kind == .choice || (question.kind == .approval && question.parts.contains { !$0.options.isEmpty })
            guard asksForPicks else { throw QuestionError.notAnAnswer("This question is answered with a yes or a no.") }
            guard picks.count == question.parts.count else {
                throw picks.count < question.parts.count ? QuestionError.partsLeft(question.parts.count - picks.count) : .changed
            }
            return try zip(question.parts, picks).map { part, pick in
                let title = question.parts.count > 1 ? part.title : nil
                switch pick {
                case .option(let key):
                    guard let option = part.options.first(where: { $0.key == key }) else { throw QuestionError.changed }
                    return AnswerWords(question: title, answer: option.text, advised: part.advice == .option(key))
                case .text(let text):
                    guard !isBlank(text), text.count <= Self.noteLimit else {
                        throw QuestionError.notAnAnswer("An answer has between 1 and \(Self.noteLimit) characters.")
                    }
                    return AnswerWords(question: title, answer: text, advised: false)
                case .advised:
                    guard let advice = part.adviceText ?? question.advice else {
                        throw QuestionError.notAnAnswer("There is no recommendation to accept.")
                    }
                    return AnswerWords(question: title, answer: advice, advised: true)
                }
            }
        }
    }
}

func isBlank(_ text: String?) -> Bool {
    text?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true
}

extension Encodable {
    /// Compact JSON with its keys in order: the same value is always the same text.
    func jsonText() -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return (try? encoder.encode(self)).map { String(decoding: $0, as: UTF8.self) } ?? "null"
    }
}

func fromJSON<T: Decodable>(_ type: T.Type, _ text: String?) -> T? {
    text.flatMap { try? JSONDecoder().decode(type, from: Data($0.utf8)) }
}
