// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Foundation

/// That answers wait for a session, for whoever sits by it (`BusWaiter`). It never holds an
/// answer: those come out of the `answers` tool, which hands each one out once.
public struct Knock: Sendable, Equatable {
    /// The user's.
    public let answers: Int
    /// Questions nobody answered in time: the session does what it said it would, and that is not
    /// the user's word.
    public var unanswered = 0
    public let at: Date
    /// It was told before and has not read them.
    public let again: Bool

    /// The line that wakes the session.
    public var text: String {
        guard answers > 0 else { return "Brow: \(unanswered == 1 ? "1 question of yours was" : "\(unanswered) questions of yours were") not answered in time. Call \"answers\"." }
        let (count, verb) = answers == 1 ? ("1 answer", "waits") : ("\(answers) answers", "wait")
        return "Brow: \(count) from the user \(again ? "still " : "")\(verb). Call \"answers\"."
    }
}

/// The session answers are for, as it stands now.
public struct Recipient: Sendable, Equatable {
    public var id: String
    public var state: SessionState
    /// One of its tool calls waits for answers right now.
    public var hasWaitingCall: Bool
    /// Somebody sits by it who can wake it: `HarnessStore.hearing`.
    public var hears: Bool
    /// Its account has reached a limit, until then.
    public var fullUntil: Date?

    public init(id: String, state: SessionState, hasWaitingCall: Bool = false, hears: Bool = false, fullUntil: Date? = nil) {
        self.id = id
        self.state = state
        self.hasWaitingCall = hasWaitingCall
        self.hears = hears
        self.fullUntil = fullUntil
    }
}

/// How an answer reaches its session. Nobody has to send it: the store says that it is there, and
/// whoever sits by the session or waits in it is told by the kernel.
public enum AnswerRoute: Sendable, Equatable {
    /// A tool call waits for it and returns with it. Nothing to send.
    case waitingCall
    /// It is told how many answers wait. An idle session starts by itself, a working one reads it at
    /// its next step.
    case message
    /// It works and cannot be told: it finds the answer at its next call of `answers`.
    case nextCall
    /// It is idle and cannot be told. It finds the answer when its user goes on with it there, or
    /// closes it and resumes it from Brow.
    case wake
    /// It stopped on a dialog, and hears of the answer when that is over.
    case afterDialog
    /// Its account is full. A turn would fail, so it is told at the reset.
    case atReset(Date)
    /// It is closed. The next start carries the answers.
    case nextStart

    /// Which way, from what is seen of the session.
    public static func decide(for recipient: Recipient, now: Date = Date()) -> AnswerRoute {
        guard recipient.state.isLive else { return .nextStart }
        // A call that waits costs no turn of its own, so not even a full account matters.
        if recipient.hasWaitingCall { return .waitingCall }
        if recipient.state.needsYou { return .afterDialog }
        if let until = recipient.fullUntil, until > now { return .atReset(until) }
        if recipient.hears { return .message }
        return recipient.state == .working ? .nextCall : .wake
    }
}

extension HarnessStore {
    /// The prompt a closed session is started with, so that its answers come along. nil when none
    /// wait. It takes nothing: a start can fail, and then the answers wait as before. Once the
    /// session has it, say so (`started`).
    public func startPrompt(for asker: Asker, hasTools: Bool, now: Date = Date()) throws -> StartPrompt? {
        let (all, own) = try waiting(for: asker.id, now: now)
        guard all > 0 else { return nil }
        let count = own > 0 ? own : all, questions = "\(count) question\(count == 1 ? "" : "s") you left in Brow"
        let intro = own > 0 ? "The user has answered \(questions)." : "\(questions) \(count == 1 ? "was" : "were") not answered in time."
        if hasTools { return StartPrompt(text: intro + " Call the \"answers\" tool, then go on with the work.", answers: []) }
        let answers = try unreadAnswers(for: asker.id, now: now)
        return StartPrompt(text: intro + " Go on with the work.\n\n" + answers.map(\.sentence).joined(separator: "\n"), answers: answers)
    }

    /// The session was started with `prompt`: the answers in it are read.
    public func started(with prompt: StartPrompt, now: Date = Date()) throws {
        try handedOver(prompt.answers, now: now)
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
