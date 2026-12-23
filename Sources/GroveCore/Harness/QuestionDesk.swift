// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Foundation

/// An answer that is given and can still be taken back.
public struct LeavingAnswer: Sendable, Equatable {
    public let question: Question
    public let reply: Reply
    public let givenAt: Date
    public let releaseAt: Date
}

/// Answers of the user that have left, by the session they are for, as far as that is worth
/// saying: not read yet, or read a moment ago.
public struct SentAnswers: Sendable, Equatable {
    public let session: String
    public let count: Int
    public let releasedAt: Date
    /// When the session took the last of them; nil while it has not.
    public let readAt: Date?
}

/// Everything the question pages show, as it stood at one moment.
public struct QuestionsState: Sendable, Equatable {
    public var trees = WorkTrees.State()
    /// Open questions asked through Brow, those put off as well.
    public var asked: [Question] = []
    /// These and the answered ones, as long as the store keeps them, in the order they were asked: an
    /// answered question keeps its place in the tree.
    public var everAsked: [Question] = []
    /// What was answered to those, by their ids.
    public var answers: [String: LeafAnswer] = [:]
    public var drafts: [String: ReplyDraft] = [:]
    /// The answers that have not left, the next to go first.
    public var leaving: [LeavingAnswer] = []
    public var sent: [SentAnswers] = []
    public var decided: [DeliveredAnswer] = []
    /// Where a session can be looked for: its account's folder and its own.
    public var places: [String: Asker] = [:]
    public var progress: [HarnessStore.Progress] = []
    public var hasFolders = false
    /// When the clock has something to do next.
    public var next: Date?

    public init() {}

    /// The sessions the tree of everything names: those that asked or said how far they are, and
    /// those that keep a connected tree.
    public var inTree: Set<String> {
        Set(everAsked.compactMap(\.session) + progress.compactMap(\.session) + trees.trees.flatMap { $0.sources.compactMap(\.session) })
    }

    /// What the tree of everything is made of. `sessions`: what they are called and do now.
    public func parts(sessions: [QuestionTree.Session], projects: [QuestionTree.Project]) -> QuestionTree.Parts {
        QuestionTree.Parts(trees: trees.trees, questions: everAsked, answers: answers, progress: progress, sessions: sessions, projects: projects)
    }

    /// Every open question, whatever it was asked through.
    public var open: [Question] { asked + trees.questions }
}

/// What the user does with questions, whether a session asked them through Brow or a connected
/// tree holds them: one place, so no page has to know the difference. Every call may wait for the
/// store and reads files: never on the main thread.
public final class QuestionDesk: @unchecked Sendable {
    public let store: HarnessStore
    public let trees: WorkTrees
    /// An answer is held this long while its session's other questions are in front of the user:
    /// they travel together. It ends as soon as the user moves on (`letGo`); this is what is left
    /// of it if Brow never gets to say so.
    public static let inHand: TimeInterval = 600
    /// How long an answer that was read is still worth a line.
    static let readFor: TimeInterval = 600

    public init(store: HarnessStore) {
        self.store = store
        trees = WorkTrees(store: store)
    }

    public convenience init(folder: HarnessFolder = .live()) throws { self.init(store: try HarnessStore(folder: folder)) }

    // MARK: - Reading

    /// Does what the clock asks for (answers to a tree go into its file here), and reads.
    public func read(now: Date = Date()) throws -> QuestionsState {
        var state = QuestionsState()
        try store.settle(now: now)
        state.trees = try trees.refresh(now: now)
        // A tree's leaf is rewritten in its file, and an agent can be quicker than the draft.
        let begun = try store.draftRevisions()
        if !begun.isEmpty {
            let rewritten = (state.trees.questions + (try store.asked())).filter { question in
                question.state == .open && begun[question.id].map { $0 != question.revision } ?? false
            }
            for question in rewritten { try store.rewritten(question.id, now: now) }
            if !rewritten.isEmpty { state.trees = try trees.refresh(now: now) }
        }
        state.hasFolders = try !trees.folders().isEmpty
        state.everAsked = try store.asked()
        for index in state.everAsked.indices {
            if let session = state.everAsked[index].session { state.everAsked[index].session = try store.currentSession(of: session) }
        }
        state.asked = state.everAsked.filter { $0.state == .open }
        for question in state.everAsked where question.state == .answered {
            state.answers[question.id] = try store.answers(to: question.id).last.map { LeafAnswer(reply: $0.reply, words: $0.words, note: $0.note) }
        }
        state.drafts = try store.drafts()
        state.leaving = (try store.leaving(now: now) + trees.leaving(in: state.trees, now: now)).sorted { $0.releaseAt < $1.releaseAt }
        state.sent = try store.sent(since: now.addingTimeInterval(-Self.readFor), now: now) + trees.sent(in: state.trees)
        state.decided = try store.decidedWithoutYou(now: now)
        state.places = try store.places()
        state.progress = try store.progress()
        for index in state.progress.indices {
            state.progress[index].session = try state.progress[index].session.map(store.currentSession(of:))
        }
        // What is due and could not be done now is tried again in a while, not at once.
        state.next = [try store.nextMoment(after: now), try trees.nextMoment(), try store.putOff().values.filter { $0 > now }.min()]
            .compactMap { $0 }.min().map { $0 > now ? $0 : now.addingTimeInterval(300) }
        return state
    }

    // MARK: - Doing

    /// The user's answer. With `pause` it can be undone that long; `letGo` ends the wait sooner.
    public func answer(_ question: Question, with reply: Reply, pause: TimeInterval = HarnessStore.pause, now: Date = Date()) throws {
        do {
            switch question.origin {
            case .brow: try store.answer(question.id, with: reply, revision: question.revision, pause: pause, now: now)
            case .tree: try trees.answer(question.id, with: reply, revision: question.revision, pause: pause, now: now)
            }
        } catch QuestionError.changed {
            // Its card says so, also when the user has gone on to another one by now.
            try store.db.write { _ in try store.cameBack(question.id, .changed, now) }
            throw QuestionError.changed
        }
    }

    /// Takes an answer back, as a draft. False when it is too late.
    public func undo(_ question: Question, now: Date = Date()) throws -> Bool {
        switch question.origin {
        case .brow: return try store.undo(question.id, now: now)
        case .tree: return try trees.undo(question.id, now: now)
        }
    }

    /// The answers that have not left go at `time`: those to `session`, or all.
    public func letGo(_ session: String? = nil, at time: Date, now: Date = Date()) throws {
        if let session { try store.release(session, at: time, now: now) } else { try store.release(at: time, now: now) }
        let leaving = try trees.leaving(in: trees.refresh(now: now), now: now)
        for source in Set(leaving.filter { session == nil || $0.question.group == session }.compactMap(\.question.source)) {
            try trees.release(source, at: time)
        }
        // What goes into a file goes now, not when somebody looks again.
        if time <= now { try trees.refresh(now: now) }
    }

    public func keep(_ draft: ReplyDraft?, for question: Question, now: Date = Date()) throws {
        try store.setDraft(draft.flatMap { $0.isEmpty ? nil : $0 }, for: question.id, revision: question.revision, now: now)
        // They have begun again, with the question as it is now.
        if question.cameBack != nil { try store.noticed(question.id) }
    }
}

extension Question {
    /// The tree's source it stands in.
    var source: String? {
        if case .tree(_, let source, _) = origin { return source }
        return nil
    }

    /// What it is shown under: its session, or its tree while nobody knows the session.
    public var groupID: String { group }
}

// MARK: - What the store says to it

extension HarnessStore {
    func drafts() throws -> [String: ReplyDraft] {
        Dictionary(uniqueKeysWithValues: try db.rows("SELECT ref, value FROM draft WHERE value IS NOT NULL").compactMap { row in
            row.text("ref").flatMap { ref in fromJSON(ReplyDraft.self, row.text("value")).map { (ref, $0) } }
        })
    }

    func leaving(now: Date) throws -> [LeavingAnswer] {
        try db.rows("SELECT * FROM answer WHERE by='user' AND read_at IS NULL AND release_at>? ORDER BY release_at", [SQLValue(now)]).compactMap { row in
            let answer = Answer(row: row)
            guard let reply = answer.reply, var question = try question(answer.question) else { return nil }
            question.session = try question.session.map(currentSession(of:))
            return LeavingAnswer(question: question, reply: reply, givenAt: answer.givenAt, releaseAt: answer.releaseAt)
        }
    }

    /// Answers that have left: those nobody has read, and those read after `since`.
    func sent(since: Date, now: Date) throws -> [SentAnswers] {
        let rows = try db.rows("""
            SELECT q.session AS session, a.question AS question, a.release_at AS release_at, a.read_at AS read_at
              FROM answer a JOIN question q ON q.id=a.question
              WHERE a.by='user' AND q.session IS NOT NULL AND a.release_at<=? AND (a.read_at IS NULL OR a.read_at>?)
              ORDER BY a.release_at
            """, [SQLValue(now), SQLValue(since)])
        var order: [String] = []
        var bySession: [String: [SQLRow]] = [:]
        for row in rows {
            let session = try currentSession(of: row.text("session")!)
            if bySession[session] == nil { order.append(session) }
            bySession[session, default: []].append(row)
        }
        return order.map { session in
            let own = bySession[session]!
            // While one waits, those already read are no news.
            let unread = own.filter { $0.date("read_at") == nil }
            let shown = unread.isEmpty ? own : unread
            return SentAnswers(session: session, count: Set(shown.compactMap { $0.text("question") }).count,
                               releasedAt: shown.compactMap { $0.date("release_at") }.min() ?? now,
                               readAt: unread.isEmpty ? own.compactMap { $0.date("read_at") }.max() : nil)
        }
    }

    func places() throws -> [String: Asker] {
        Dictionary(uniqueKeysWithValues: try db.rows("SELECT id, config_dir, cwd FROM session").compactMap { row in
            row.text("id").map { ($0, Asker(id: $0, configDir: row.text("config_dir"), cwd: row.text("cwd"))) }
        })
    }
}

extension WorkTrees {
    /// The answers that are not in their files yet. `state`: the trees as last read.
    func leaving(in state: State, now: Date) throws -> [LeavingAnswer] {
        let questions = Dictionary(state.trees.flatMap(\.questions).map { ($0.id, $0) }) { first, _ in first }
        return try store.db.rows("SELECT * FROM tree_answer WHERE written_at IS NULL ORDER BY release_at").compactMap { row in
            guard let leaf = row.text("leaf"), let question = questions[WorkTree.idPrefix + leaf],
                  let reply = fromJSON(Reply.self, row.text("reply")) else { return nil }
            return LeavingAnswer(question: question, reply: reply, givenAt: row.date("at") ?? now, releaseAt: row.date("release_at") ?? now)
        }
    }

    /// The answers in the files whose leaves still ask: nobody has dealt with them yet. The tree
    /// does not say who has read what, so none of them ever counts as read.
    func sent(in state: State) throws -> [SentAnswers] {
        let questions = Dictionary(state.trees.flatMap(\.questions).map { ($0.id, $0) }) { first, _ in first }
        var found: [String: (count: Int, at: Date)] = [:]
        for row in try store.db.rows("SELECT leaf, written_at FROM tree_answer WHERE written_at IS NOT NULL") {
            guard let leaf = row.text("leaf"), let session = questions[WorkTree.idPrefix + leaf]?.session, let at = row.date("written_at") else { continue }
            let old = found[session]
            found[session] = ((old?.count ?? 0) + 1, max(old?.at ?? at, at))
        }
        return found.keys.sorted().map { SentAnswers(session: $0, count: found[$0]!.count, releasedAt: found[$0]!.at, readAt: nil) }
    }
}
