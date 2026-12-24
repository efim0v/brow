// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Foundation
import GroveCore

/// A session that stands still, as Notification Center shows it: whose, and how much to answer.
/// Never the question: a banner is read by whoever looks at the screen.
struct StandstillNotice: Equatable, Sendable {
    static let prefix = "question."

    let session: String
    let name: String
    let questions: Int
    let minutes: Int
    /// The card a click opens.
    let first: String

    /// One per session: a later one takes the place of the earlier.
    var id: String { Self.prefix + session }
    var title: String { "\(name) stands still" }
    var body: String { "\(QuestionWords.questions(questions)), about \(minutes) min" }
}

@MainActor
protocol QuestionNoticePosting: AnyObject {
    func post(_ notice: StandstillNotice)
    /// Takes back the notices of all other sessions, those of an earlier launch as well: there is
    /// nothing to answer any more.
    func keepStanding(_ sessions: Set<String>)
    /// A click on one, with the question to open.
    var onOpen: ((String) -> Void)? { get set }
}

/// Says once per stop that a session waits: when it has been idle for two minutes with a question
/// that holds it up, and the panel is closed.
@MainActor
final class StandstillNotices {
    static let after: TimeInterval = 120

    private unowned let model: QuestionsModel
    private let poster: QuestionNoticePosting
    private let isAllowed: () -> Bool
    private let clock: () -> Date
    /// The stops that were told, or seen in the open panel: a session and since when it is idle.
    private var told: [String: Date] = [:]
    /// Those of an earlier launch have been looked through.
    private var hasLooked = false
    private var wake: DispatchWorkItem?
    private let started: Date

    init(model: QuestionsModel, poster: QuestionNoticePosting, isAllowed: @escaping () -> Bool, clock: @escaping () -> Date = Date.init) {
        self.model = model
        self.poster = poster
        self.isAllowed = isAllowed
        self.clock = clock
        started = clock()
        model.onChange = { [weak self] in self?.look() }
    }

    func stop() {
        wake?.cancel()
        wake = nil
        model.onChange = nil
    }

    func look() {
        wake?.cancel()
        wake = nil
        let rows = model.home.standing
        let gone = told.keys.filter { id in !rows.contains { $0.id == id } }
        for id in gone { told[id] = nil }
        let isFirst = !hasLooked && model.isRead && model.problem == nil
        if isFirst { hasLooked = true }
        if isFirst || !gone.isEmpty { poster.keepStanding(Set(rows.map(\.id))) }
        let now = clock()
        var next: Date?
        for row in rows {
            // Idle at its prompt. A dialog in the terminal speaks for itself, and a closed session
            // or a full account does not go on however quickly it is answered.
            guard row.state == .yourTurn, row.fullUntil == nil, let since = row.since, told[row.id] != since else { continue }
            if model.isPanelOpen || since.addingTimeInterval(Self.after) < started {
                // He sees the number, or it was so before Brow started.
                told[row.id] = since
            } else if since.addingTimeInterval(Self.after) <= now {
                told[row.id] = since
                if isAllowed(), let first = row.questions.first {
                    poster.post(StandstillNotice(session: row.id, name: row.name, questions: row.questions.count, minutes: row.minutes, first: first))
                }
            } else {
                next = min(next ?? .distantFuture, since.addingTimeInterval(Self.after))
            }
        }
        guard let next else { return }
        let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.look() } }
        wake = work
        DispatchQueue.main.asyncAfter(wallDeadline: .now() + max(0.05, next.timeIntervalSince(now)), execute: work)
    }
}
