// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Foundation

/// The line a session is sent when answers wait for it. It never holds an answer: those come
/// out of the `answers` tool, which hands each one out once.
public struct Knock: Sendable, Equatable {
    public let answers: Int
    public let number: Int
    public let at: Date
    /// It was told before and has not read them.
    public let again: Bool

    /// One line, different every time.
    public func text(timeZone: TimeZone = .current) -> String {
        let time = DateFormatter()
        time.locale = Locale(identifier: "en_US_POSIX")
        time.timeZone = timeZone
        time.dateFormat = "HH:mm"
        let count = answers == 1 ? "1 answer" : "\(answers) answers"
        let when = "(\(time.string(from: at)), no. \(number))"
        return again
            ? "Brow: \(count) from the user still wait\(answers == 1 ? "s" : "") for you \(when). Please call the \"answers\" tool now and continue."
            : "Brow: \(count) from the user \(answers == 1 ? "is" : "are") waiting \(when). Call the \"answers\" tool, then go on."
    }
}

/// The one way into a running session. Brow's own tool server has one, a terminal is another;
/// tests have their own. What it is, and whether it can be used now, is for it to know.
public protocol SessionTerminal: Sendable {
    /// Whether a line put into this session now reaches Claude as a message: the prompt is
    /// free, or Claude reads it between two steps. False for a dialog, where a line would be an
    /// answer to something else.
    func canTakeLine(session: String) -> Bool
    func put(line: String, session: String) throws
}

/// The session answers are for, as it stands now.
public struct Recipient: Sendable, Equatable {
    public var id: String
    public var state: SessionState
    /// One of its tool calls waits for answers right now.
    public var hasWaitingCall: Bool
    /// Its account has reached a limit, until then.
    public var fullUntil: Date?

    public init(id: String, state: SessionState, hasWaitingCall: Bool = false, fullUntil: Date? = nil) {
        self.id = id
        self.state = state
        self.hasWaitingCall = hasWaitingCall
        self.fullUntil = fullUntil
    }
}

/// How an answer reaches its session.
public enum AnswerRoute: Sendable, Equatable {
    /// A tool call waits for it and returns with it. Nothing to send.
    case waitingCall
    /// A line that says how many answers wait. An idle session starts by itself, a working one
    /// reads it at its next step.
    case message
    /// It works and cannot be told: it finds the answer at its next call of `answers`.
    case nextCall
    /// It is idle and cannot be told: `Wake it`, which is the user's click and never Brow's.
    case wake
    /// It stopped on a dialog. A line now would answer that.
    case afterDialog
    /// Its account is full. A turn would fail, so it is told at the reset.
    case atReset(Date)
    /// It is closed. The next start carries the answers.
    case nextStart

    /// Which way, from what is seen of the session and what its terminal says. Only decides.
    public static func decide(for recipient: Recipient, terminal: SessionTerminal?, now: Date = Date()) -> AnswerRoute {
        guard recipient.state.isLive else { return .nextStart }
        // A call that waits costs no turn of its own, so not even a full account matters.
        if recipient.hasWaitingCall { return .waitingCall }
        if recipient.state.needsYou { return .afterDialog }
        if let until = recipient.fullUntil, until > now { return .atReset(until) }
        if let terminal, terminal.canTakeLine(session: recipient.id) { return .message }
        return recipient.state == .working ? .nextCall : .wake
    }
}

extension HarnessStore {
    /// Lets the session know that answers wait, in the way `decide` says. Two processes may try
    /// at once: one of them sends. Returns the way; nil when nothing had to be told.
    @discardableResult
    public func tell(_ recipient: Recipient, through terminal: SessionTerminal?, now: Date = Date()) throws -> AnswerRoute? {
        guard try waitingAnswers(for: recipient.id, now: now) > 0 else { return nil }
        let route = AnswerRoute.decide(for: recipient, terminal: terminal, now: now)
        guard route == .message, let terminal else { return route }
        guard let knock = try claimKnock(for: recipient.id, now: now) else { return nil }
        do { try terminal.put(line: knock.text(), session: recipient.id) } catch {
            try returnKnock(for: recipient.id, knock)
            throw error
        }
        return .message
    }

    /// The prompt a session is started with, so that its answers come along: after `Wake it`,
    /// `Resume and send`, or a move. nil when none wait. It takes nothing: a start can fail, and
    /// then the answers wait as before. Once the session has it, say so (`started`).
    public func startPrompt(for asker: Asker, hasTools: Bool, now: Date = Date()) throws -> StartPrompt? {
        let waiting = try waitingAnswers(for: asker.id, now: now)
        guard waiting > 0 else { return nil }
        let intro = waiting == 1 ? "The user has answered 1 question you left in Brow." : "The user has answered \(waiting) questions you left in Brow."
        if hasTools { return StartPrompt(text: intro + " Call the \"answers\" tool, then go on with the work.", answers: []) }
        let answers = try unreadAnswers(for: asker.id, now: now)
        return StartPrompt(text: intro + " Go on with the work.\n\n" + answers.map(\.sentence).joined(separator: "\n"), answers: answers)
    }

    /// The session was started with `prompt`: the answers in it are read.
    public func started(_ asker: Asker, with prompt: StartPrompt, now: Date = Date()) throws {
        try handedOver(prompt.answers, to: asker, now: now)
    }
}

/// The first words of a session that is started with the user's answers.
public struct StartPrompt: Sendable, Equatable {
    public let text: String
    /// The answers the text holds. None for a session that has Brow's tools: it fetches them.
    let answers: [DeliveredAnswer]
}

extension DeliveredAnswer {
    /// The question and its answer in one paragraph, for a prompt.
    var sentence: String {
        let words = answer.words.map { word in (word.question.map { "“\($0)”: " } ?? "") + word.answer }.joined(separator: "; ")
        var text = "- “\(question.title)” "
        text += answer.by == .nobody ? "Nobody answered in time, and the user has not seen it. Do as you said: \(words)." : "Answer: \(words)."
        if let note = answer.note { text += " Note: \(note)" }
        if corrects { text += " (This replaces the earlier answer.)" }
        return text
    }
}
