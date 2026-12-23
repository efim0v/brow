// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Foundation
import GroveCore

/// A message that waits for the user's word, as Notification Center shows it. With its words, in
/// quotes: he is asked to let them through, and a session may have written what sounds like Brow.
struct HeldNotice: Equatable, Sendable {
    static let prefix = "message."

    let message: String
    let from: String
    let to: String
    let text: String

    init(_ message: HeldMessage) {
        self.message = message.id
        (from, to, text) = (message.from.name, message.to.name, message.text)
    }

    var id: String { Self.prefix + message }
    var title: String { "\(from) writes to \(to)" }
    var body: String {
        let words = text.replacingOccurrences(of: "[“”]", with: "\"", options: .regularExpression).split(whereSeparator: \.isNewline).joined(separator: " ")
        return "“\(words.cut(to: Self.most))”" + (answers.isEmpty ? " Click to read all of it." : "")
    }
    /// The buttons it has. macOS shows the beginning of a long text and no more, and nobody lets
    /// through what he could not read: that is done in the tab.
    var answers: [HeldAnswer] { text.count <= Self.most ? [.deliver, .drop] : [] }
    private static let most = 120
}

/// What the user did with a notice: a click on it, or on one of its two buttons.
enum HeldAnswer: String {
    case open, deliver, drop

    var title: String {
        switch self {
        case .open: "Open"
        case .deliver: "Deliver"
        case .drop: "Don't deliver"
        }
    }
}

@MainActor
protocol HeldNoticePosting: AnyObject {
    func post(_ notice: HeldNotice)
    /// Takes back the notices of all other messages, those of an earlier launch as well.
    func keepHeld(_ messages: Set<String>)
    var onHeldAnswer: ((_ message: String, _ answer: HeldAnswer) -> Void)? { get set }
}

/// Says that a message between two sessions waits for the user, while the panel is closed. One at a
/// time for two sessions, however much they write; it goes when the message does, wherever he
/// decided about it.
@MainActor
final class HeldNotices {
    /// Whether a session asks for permission Brow learns with its next tool call. A message held
    /// until then goes on by itself as a rule, so it is told only when it still waits.
    static let after: TimeInterval = 120

    private unowned let model: AgentsModel
    private let poster: HeldNoticePosting
    private let isAllowed: () -> Bool
    /// Opens the tab, where the message is with the reason why it waits.
    private let open: () -> Void
    private let clock: () -> Date
    /// The message of each pair that was told, or seen in the open panel.
    private var told: [String: String] = [:]
    private var hasLooked = false
    /// A click that started Brow comes before the bus was read.
    private var early: (message: String, answer: HeldAnswer)?
    private var wake: DispatchWorkItem?

    init(model: AgentsModel, poster: HeldNoticePosting, isAllowed: @escaping () -> Bool, clock: @escaping () -> Date = Date.init,
         open: @escaping () -> Void) {
        self.model = model
        self.poster = poster
        self.isAllowed = isAllowed
        self.clock = clock
        self.open = open
        model.onChange = { [weak self] in self?.look() }
        poster.onHeldAnswer = { [weak self] in self?.hear($0, $1) }
        model.isFollowed = isAllowed()
    }

    /// After every reading, and when the switch in Settings may have changed.
    func look() {
        if model.isRead, let early {
            self.early = nil
            hear(early.message, early.answer)
        }
        wake?.cancel()
        wake = nil
        let isAllowed = isAllowed()
        model.isFollowed = isAllowed
        // What is shown while the bus cannot be read is not from now.
        guard model.isRead, model.problem == nil else { return }
        let now = clock()
        var waiting: [String: HeldMessage] = [:], next: Date?
        for message in model.isOn ? model.reading.held : [] {
            let pair = AgentTalk.id(message.from, message.to), due = message.why == .modeUnknown ? message.at + Self.after : .distantPast
            if due > now { next = min(next ?? .distantFuture, due) } else if waiting[pair] == nil { waiting[pair] = message }
        }
        let settled = told.keys.filter { waiting[$0]?.id != told[$0] }
        for pair in settled { told[pair] = nil }
        if !settled.isEmpty || !hasLooked { poster.keepHeld(Set(waiting.values.map(\.id))) }
        hasLooked = true
        for (pair, message) in waiting where told[pair] == nil {
            told[pair] = message.id
            if isAllowed, !model.isPanelOpen { poster.post(HeldNotice(message)) }
        }
        guard let next else { return }
        let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.look() } }
        wake = work
        DispatchQueue.main.asyncAfter(wallDeadline: .now() + max(0.05, next.timeIntervalSince(now)), execute: work)
    }

    private func hear(_ id: String, _ answer: HeldAnswer) {
        guard model.isRead else {
            early = (id, answer)
            return
        }
        let message = model.reading.held.first { $0.id == id }
        switch (answer, message) {
        case (.deliver, let message?): model.perform(.deliver(message))
        case (.drop, let message?): model.perform(.drop(message))
        case (_, let message):
            open()
            if message == nil { model.say("That message does not wait for you any more.") }
        }
    }
}
