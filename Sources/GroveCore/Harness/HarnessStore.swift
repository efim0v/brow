// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Darwin
import Foundation

/// An answer as it is kept.
public struct Answer: Sendable, Equatable {
    public enum Giver: String, Sendable { case user, nobody }

    public let question: String
    /// 1 for the first answer; a correction is one more.
    public let number: Int
    public let reply: Reply?
    public let words: [AnswerWords]
    public let note: String?
    public let by: Giver
    public let givenAt: Date
    /// Until then it can be taken back, and no session gets it.
    public let releaseAt: Date
    /// When the session was last told that answers wait.
    public let sentAt: Date?
    public let knocks: Int
    /// When the session really got it.
    public let readAt: Date?
}

/// An answer on its way out of `takeAnswers`.
public struct DeliveredAnswer: Sendable, Equatable {
    public let question: Question
    public let answer: Answer
    /// The session has already been given another answer to the same question.
    public let corrects: Bool
}

/// The questions sessions ask through Brow, their answers and what sessions say about their
/// progress. One value per process; the state is in the database and nowhere else.
///
/// The life of a question:
///
///     asked ──► changed by its agent (a new revision; an answer not sent yet is void)
///       │  └──► put off by the user (no answer, the agent is not told)
///       ├──► answered ──► sent off after a pause in which it can be undone ──► read by the session
///       │                 └──► corrected: one more answer, delivered as a correction
///       ├──► nobody answered by the time its agent named: it goes on with what it said it would do
///       └──► withdrawn by its agent, or not needed any more in the user's words
///
/// What is closed is deleted after 30 days.
public final class HarnessStore: @unchecked Sendable {
    public let db: HarnessDatabase

    /// How long an answer can be undone, and how long when the panel has been closed.
    public static let pause: TimeInterval = 10
    public static let pauseWhenClosed: TimeInterval = 60
    /// How long closed questions and their answers are kept.
    public static let keep: TimeInterval = 30 * 86_400
    /// How long after the first knock a second one is due, and that there are two.
    public static let knockAgain: TimeInterval = 600
    public static let knocks = 2

    let context: HarnessContext

    /// `wait`: how long another process may keep the store before a call throws.
    public init(folder: HarnessFolder = .live(), context: HarnessContext = .live(), wait: TimeInterval = HarnessDatabase.wait) throws {
        self.context = context
        db = try HarnessDatabase(folder: folder, wait: wait)
    }

    // MARK: - Which session

    /// The session that goes on from `id` today: `id` itself, or the last one Brow moved it to.
    public func currentSession(of id: String) throws -> String {
        try db.read { db in
            var current = id
            var seen: Set<String> = [id]
            while let next = try db.rows("SELECT moved_to FROM session WHERE id=?", [.text(current)]).first?.text("moved_to"),
                  seen.insert(next).inserted { current = next }
            return current
        }
    }

    /// `id` and every session that was moved into it, however many moves back.
    func family(of id: String) throws -> [String] {
        var all = [id]
        var next = [id]
        while !next.isEmpty {
            let marks = next.map { _ in "?" }.joined(separator: ",")
            next = try db.rows("SELECT id FROM session WHERE moved_to IN (\(marks))", next.map { .text($0) })
                .compactMap { $0.text("id") }.filter { !all.contains($0) }
            all += next
        }
        return all
    }

    /// The session says something: it lives. If it had been moved on and speaks again, the two
    /// are two conversations from here on: what it asked before stays with the one that was
    /// moved, and what it asks now is its own.
    func seen(_ session: Asker, _ now: Date) throws {
        if let next = try db.rows("SELECT moved_to FROM session WHERE id=?", [.text(session.id)]).first?.text("moved_to") {
            switch try way(of: session, movedTo: next) {
            case .isLeaving: return
            case .isBack: try cancelMove(from: session.id)
            case .isAnother:
                try db.run("UPDATE question SET session=? WHERE session=?", [.text(next), .text(session.id)])
                try db.run("UPDATE OR IGNORE progress SET session=? WHERE session=?", [.text(next), .text(session.id)])
                try db.run("DELETE FROM progress WHERE session=?", [.text(session.id)])
                try handOver(from: family(of: session.id), to: next)
                // The name went along, so this one gets another.
                try db.run("UPDATE session SET name=NULL, name_given=NULL WHERE id=?", [.text(session.id)])
            }
        }
        if let process = session.process {
            // `/clear` and `/resume` change the session inside one process. What sessions share
            // was taken by whoever sits there, and stays with them; questions stay with the
            // conversation that asked them.
            let others = try db.rows("SELECT id FROM session WHERE pid=? AND pid_started=? AND id!=?", process.columns + [.text(session.id)])
            for other in others.compactMap({ $0.text("id") }) {
                try handOver(from: family(of: other), to: session.id)
                try db.run("""
                    INSERT INTO session(id, name, name_given) SELECT ?, name, name_given FROM session WHERE id=?
                    ON CONFLICT(id) DO UPDATE SET name=COALESCE(excluded.name, name), name_given=COALESCE(excluded.name_given, name_given)
                    """, [.text(session.id), .text(other)])
                try db.run("UPDATE session SET pid=NULL, pid_started=NULL, name=NULL, name_given=NULL WHERE id=?", [.text(other)])
            }
        }
        let name = try name(for: session)
        try db.run("""
            INSERT INTO session(id, config_dir, cwd, seen_at, pid, pid_started, name, name_given) VALUES(?,?,?,?,?,?,?,?)
            ON CONFLICT(id) DO UPDATE SET moved_to=NULL, moved_at=NULL, seen_at=excluded.seen_at,
              config_dir=COALESCE(excluded.config_dir, config_dir), cwd=COALESCE(excluded.cwd, cwd),
              pid=COALESCE(excluded.pid, pid), pid_started=COALESCE(excluded.pid_started, pid_started),
              name=excluded.name, name_given=excluded.name_given
            """, [.text(session.id), SQLValue(session.configDir), SQLValue(session.cwd), SQLValue(now)] + session.process.columns
            + [.text(name.name), SQLValue(name.given)])
    }

    private enum Way { case isLeaving, isBack, isAnother }

    /// What it means that a session Brow has moved on to `next` speaks.
    private func way(of session: Asker, movedTo next: String) throws -> Way {
        guard let process = session.process, let to = try db.rows("SELECT * FROM session WHERE id=?", [.text(next)]).first,
              let since = to.int("moving_awake"), to.int("pid") == nil, context.process(next) == nil else { return .isAnother }
        // The next one has not been seen yet. Its old process may still have a last word.
        let old = try db.rows("SELECT pid, pid_started FROM session WHERE id=?", [.text(session.id)]).first?.process("pid", "pid_started")
        if old == process, let now = try? context.clock(), now.boot == to.text("moving_boot"),
           now.seconds - TimeInterval(since) < TimeInterval(BusRules.longestMove) { return .isLeaving }
        // It was started again, and the next one never came up: that move did not happen.
        return .isBack
    }

    /// What the sessions `old` hold and wait for, and their unread mail, is `new`'s.
    private func handOver(from old: [String], to new: String) throws {
        let marks = old.map { _ in "?" }.joined(separator: ",")
        for (table, column) in [("hold", "session"), ("queue", "session"), ("message", "receiver")] {
            try db.run("UPDATE \(table) SET \(column)=? WHERE \(column) IN (\(marks))", [.text(new)] + old.map { .text($0) })
        }
    }

    /// Brow moves `old` to another account as `new`. Written before `new` starts, so that its
    /// first call already finds what `old` had asked and what it holds. Until `new` is seen to
    /// run, for ten minutes at most, no time runs out for what it holds.
    ///
    /// Only this is followed. Claude Code's own `derived-from` list is not enough: a branch the
    /// user made by hand carries it too, and two branches must not share their questions.
    /// `Heir` reads it for a suggestion.
    public func recordMove(from old: String, to new: String, now: Date = Date()) throws {
        guard old != new else { return }
        let clock = try? context.clock()
        try db.write { db in
            guard try currentSession(of: new) != old else { throw QuestionError.refused("\(old) goes on from \(new) already.") }
            try db.run("""
                INSERT INTO session(id, seen_at, moving_awake, moving_boot) VALUES(?,?,?,?)
                ON CONFLICT(id) DO UPDATE SET moving_awake=excluded.moving_awake, moving_boot=excluded.moving_boot
                """, [.text(new), SQLValue(now), SQLValue(clock.map { Int($0.seconds) }), SQLValue(clock?.boot)])
            try db.run("""
                INSERT INTO session(id, moved_to, moved_at, seen_at) VALUES(?,?,?,?)
                ON CONFLICT(id) DO UPDATE SET moved_to=excluded.moved_to, moved_at=excluded.moved_at
                """, [.text(old), .text(new), SQLValue(now), SQLValue(now)])
            // Which process it leaves: one that comes later was started because the move failed.
            if let process = context.process(old) {
                try db.run("UPDATE session SET pid=?, pid_started=? WHERE id=?", process.columns + [.text(old)])
            }
            // The name goes along, whatever the copy says it is called: see `name(for:)`.
            try db.run("""
                UPDATE session SET name=(SELECT name FROM session WHERE id=?), name_given=? WHERE id=? AND name IS NULL
                """, [.text(old), .text(Self.nameOfAMove), .text(new)])
        }
    }

    /// The move did not happen: `old` goes on. Said before `old` is started again; its time
    /// still stands until it runs.
    public func cancelMove(from old: String) throws {
        try db.write { db in
            guard let new = try db.rows("SELECT moved_to FROM session WHERE id=?", [.text(old)]).first?.text("moved_to") else { return }
            try db.run("""
                UPDATE session SET moved_to=NULL, moved_at=NULL, moving_awake=(SELECT moving_awake FROM session WHERE id=?),
                  moving_boot=(SELECT moving_boot FROM session WHERE id=?) WHERE id=?
                """, [.text(new), .text(new), .text(old)])
            try db.run("UPDATE session SET moving_awake=NULL, moving_boot=NULL, name=NULL, name_given=NULL WHERE id=? AND pid IS NULL", [.text(new)])
        }
    }

    // MARK: - Names

    /// Stands for the name a moved session gives itself: the mover may have called it something
    /// to keep its title, and that was not the user.
    private static let nameOfAMove = "?"

    /// What the others call `session`: the name the user gave it, or its folder's, and a number
    /// when another session has that. Once given it stays, until the user gives another.
    private func name(for session: Asker) throws -> (name: String, given: String?) {
        let row = try db.rows("SELECT name, name_given, cwd FROM session WHERE id=?", [.text(session.id)]).first
        let given = BusName.of(session.name)
        if let name = row?.text("name") {
            let known = row?.text("name_given")
            if given == nil || given == known || known == Self.nameOfAMove { return (name, given ?? known.flatMap { $0 == Self.nameOfAMove ? nil : $0 }) }
        }
        let folder = (session.cwd ?? row?.text("cwd")).map { ($0 as NSString).lastPathComponent }
        let wish = given ?? BusName.of(folder) ?? "session"
        var taken: Set<String> = []
        for other in try db.rows("SELECT id, name, pid, pid_started FROM session WHERE id!=? AND moved_to IS NULL AND name IS NOT NULL",
                                 [.text(session.id)]) {
            guard let id = other.text("id"), let name = other.text("name"), name.hasPrefix(String(wish.prefix(BusName.most - 4))) else { continue }
            if try isOpen(id, other.process("pid", "pid_started")) || hasTurns(id) || (name != given && hasMail(id)) { taken.insert(name) } else if name == given {
                // The same name from the user's hand: the mail of the closed one is for this one.
                try handOver(from: family(of: id), to: session.id)
            }
        }
        let name = BusName.free(wish, among: taken)
        try db.run("UPDATE session SET name=NULL, name_given=NULL WHERE name=? AND id!=? AND moved_to IS NULL", [.text(name), .text(session.id)])
        return (name, given)
    }

    private func isOpen(_ id: String, _ process: ProcessIdentity?) throws -> Bool {
        process.map(context.isRunning) == true || context.process(id) != nil
    }

    private func hasTurns(_ id: String) throws -> Bool {
        let family = try family(of: id)
        let marks = family.map { _ in "?" }.joined(separator: ",")
        return try db.rows("SELECT 1 AS n FROM hold WHERE session IN (\(marks)) UNION ALL SELECT 1 FROM queue WHERE session IN (\(marks)) LIMIT 1",
                           (family + family).map { .text($0) }).first != nil
    }

    private func hasMail(_ id: String) throws -> Bool {
        let family = try family(of: id)
        return try db.rows("SELECT 1 AS n FROM message WHERE receiver IN (\(family.map { _ in "?" }.joined(separator: ","))) AND read_at IS NULL LIMIT 1",
                           family.map { .text($0) }).first != nil
    }

    // MARK: - Asking

    public struct Asked: Sendable, Equatable {
        public let id: String
        public let alreadyAsked: Bool
        public let changed: Bool
    }

    /// Leaves all of `questions` or, when one is refused, none of them. One that is open under
    /// the same title is that question: with other content it is changed in place.
    public func ask(_ questions: [NewQuestion], from asker: Asker, now: Date = Date()) throws -> [Asked] {
        guard !questions.isEmpty else { throw QuestionError.refused("`questions` is empty.") }
        guard questions.count <= NewQuestion.Limit.atOnce else {
            throw QuestionError.refused("At most \(NewQuestion.Limit.atOnce) questions in one call. Ask what matters most.")
        }
        for question in questions { if let problem = question.problem() { throw QuestionError.refused(problem) } }
        return try db.write { db in
            try seen(asker, now)
            let family = try family(of: asker.id)
            var asked: [Asked] = []
            for new in questions {
                var question = new.question(id: "", session: asker.id, now: now)
                if let old = try load("state!='withdrawn' AND title=?", [.text(new.title)], family: family).last,
                   try old.state == .open || answers(to: old.id).last?.readAt == nil {
                    let changed = old.content != question.content
                    if old.state == .answered, changed {
                        // The user answered the old question. Before the answer has left it goes
                        // back to being a draft; after that the agent has to read it first.
                        guard try answers(to: old.id).count == 1, try undo(old.id, now: now) else {
                            throw QuestionError.refused("“\(new.title.prefix(60))” has been answered. Call `answers` before you ask it differently.")
                        }
                    }
                    asked.append(Asked(id: old.id, alreadyAsked: true, changed: changed))
                    guard changed || (old.state == .open && (old.holds != new.holds || old.minutes != new.minutes)) else { continue }
                    question = new.question(id: old.id, session: old.session ?? asker.id, now: now)
                    question.askedAt = old.askedAt
                    if !changed { question.defaultAt = old.defaultAt }
                    try save(question, isNewRevision: changed, now: now)
                    // What the user had begun to choose was about the old options. Their words stay.
                    if changed, let draft = try draft(old.id)?.wordsOnly {
                        try setDraft(draft.isEmpty ? nil : draft, for: old.id, now: now)
                    }
                } else {
                    question = new.question(id: try freshID(), session: asker.id, now: now)
                    try save(question, isNewRevision: true, now: now)
                    asked.append(Asked(id: question.id, alreadyAsked: false, changed: false))
                }
            }
            let open = try load("state='open'", family: family)
            guard open.count <= NewQuestion.Limit.open else {
                throw QuestionError.refused("This session has \(NewQuestion.Limit.open) open questions, the most there can be. "
                    + "Withdraw what is settled or no longer matters, with `answers` and `withdraw`.")
            }
            guard open.filter(\.holds).count <= NewQuestion.Limit.holding else {
                throw QuestionError.refused("\(NewQuestion.Limit.holding) open questions already hold up work, the most there can be. "
                    + "Leave out `holds_up_work` here, or ask an old one again without it.")
            }
            let all = try db.rows("SELECT COUNT(*) AS n FROM question WHERE state='open'").first?.int("n") ?? 0
            guard all <= NewQuestion.Limit.openInAll else {
                throw QuestionError.refused("Too many questions are open in Brow. Go on without asking.")
            }
            return asked
        }
    }

    private func freshID() throws -> String {
        // Without 0, 1, i, l, o: an id is read aloud and typed.
        let letters = Array("23456789abcdefghjkmnpqrstuvwxyz")
        for length in [4, 4, 4, 6, 6, 8, 12] {
            let id = "q-" + String((0..<length).map { _ in letters.randomElement()! })
            if try db.rows("SELECT id FROM question WHERE id=?", [.text(id)]).isEmpty { return id }
        }
        throw HarnessError.failed("no free id")
    }

    private func save(_ q: Question, isNewRevision: Bool, now: Date) throws {
        try db.run("""
            INSERT INTO question(id, session, topic, kind, title, why, parts, steps, expect, build, link, holds, minutes,
              default_at, default_do, revision, state, asked_at, changed_at)
            VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,1,'open',?,NULL)
            ON CONFLICT(id) DO UPDATE SET topic=excluded.topic, kind=excluded.kind, why=excluded.why, parts=excluded.parts,
              steps=excluded.steps, expect=excluded.expect, build=excluded.build, link=excluded.link, holds=excluded.holds,
              minutes=excluded.minutes, default_at=excluded.default_at, default_do=excluded.default_do,
              revision=revision+?, changed_at=CASE WHEN ? THEN ? ELSE changed_at END
            """, [.text(q.id), SQLValue(q.session), SQLValue(q.topic), .text(q.kind.rawValue), .text(q.title), SQLValue(q.why),
                  .text(q.parts.jsonText()), .text(q.steps.jsonText()), SQLValue(q.expect), SQLValue(q.build),
                  SQLValue(q.links.first?.url), SQLValue(q.holds), SQLValue(q.minutes), SQLValue(q.defaultAt),
                  SQLValue(q.defaultDo), SQLValue(q.askedAt), SQLValue(isNewRevision), SQLValue(isNewRevision), SQLValue(now)])
    }

    // MARK: - Reading

    /// The questions of all sessions that are open, those put off as well.
    public func open() throws -> [Question] { try db.read { _ in try load("state='open'", family: nil) } }

    /// The open questions of `session`, and those of the sessions it goes on from.
    public func open(for session: String) throws -> [Question] {
        try db.read { _ in try load("state='open'", family: family(of: session)) }
    }

    public func question(_ id: String) throws -> Question? {
        try db.read { _ in try load("id=?", [.text(id)], family: nil).first }
    }

    private func load(_ condition: String, _ arguments: [SQLValue] = [], family: [String]?) throws -> [Question] {
        var sql = "SELECT question.*, draft.later_until AS later FROM question LEFT JOIN draft ON draft.ref=question.id WHERE \(condition)"
        if let family { sql += " AND session IN (\(family.map { _ in "?" }.joined(separator: ",")))" }
        sql += " ORDER BY asked_at, question.rowid"
        return try db.rows(sql, arguments + (family ?? []).map { .text($0) }).compactMap(Question.init(row:))
    }

    /// Every answer to a question, the first one first.
    public func answers(to id: String) throws -> [Answer] {
        try db.rows("SELECT * FROM answer WHERE question=? ORDER BY n", [.text(id)]).map(Answer.init(row:))
    }

    // MARK: - What the user does

    /// The user's answer. It leaves after `pause`, and until then `undo` takes it back.
    /// `revision` is the one the user had in front of them.
    @discardableResult
    public func answer(_ id: String, with reply: Reply, revision: String? = nil, pause: TimeInterval = HarnessStore.pause,
                       now: Date = Date()) throws -> Answer {
        try db.write { db in
            guard let question = try load("id=?", [.text(id)], family: nil).first else { throw QuestionError.notFound(id) }
            guard question.state != .withdrawn else { throw QuestionError.withdrawn }
            if let revision, revision != question.revision { throw QuestionError.changed }
            let words = try reply.words(for: question)
            // An answer nobody has yet is not a first answer: this one takes its place.
            try db.run("DELETE FROM answer WHERE question=? AND by='user' AND read_at IS NULL AND release_at>?", [.text(id), SQLValue(now)])
            try insert(reply: reply, words: words, note: isBlank(reply.note) ? nil : reply.note, by: .user, to: question,
                       release: now.addingTimeInterval(pause), now: now)
            try db.run("UPDATE question SET state='answered', closed_at=? WHERE id=?", [SQLValue(now), .text(id)])
            try db.run("DELETE FROM draft WHERE ref=?", [.text(id)])
            return try answers(to: id).last!
        }
    }

    private func insert(reply: Reply?, words: [AnswerWords], note: String?, by: Answer.Giver, to question: Question,
                        release: Date, now: Date) throws {
        try db.run("""
            INSERT INTO answer(question, n, revision, reply, words, note, by, given_at, release_at, knocks)
            VALUES(?, (SELECT COALESCE(MAX(n),0)+1 FROM answer WHERE question=?), ?,?,?,?,?,?,?,0)
            """, [.text(question.id), .text(question.id), .int(Int64(question.revision) ?? 0), SQLValue(reply?.jsonText()),
                  .text(words.jsonText()), SQLValue(note), .text(by.rawValue), SQLValue(now), SQLValue(release)])
    }

    /// Takes back an answer that has not left yet: the question is open again, with the
    /// answer as its draft. False when it is too late.
    @discardableResult
    public func undo(_ id: String, now: Date = Date()) throws -> Bool {
        try db.write { db in
            guard let last = try answers(to: id).last, last.by == .user, last.readAt == nil, last.releaseAt > now else { return false }
            try db.run("DELETE FROM answer WHERE question=? AND n=?", [.text(id), .int(Int64(last.number))])
            // Under a correction lies the answer it was to correct: that one stands again.
            if last.number == 1 { try db.run("UPDATE question SET state='open', closed_at=NULL WHERE id=?", [.text(id)]) }
            if let reply = last.reply { try setDraft(ReplyDraft(reply), for: id, now: now) }
            return true
        }
    }

    /// Lets the answers to `session` go at `time`: now, or a minute after the panel closed.
    /// Only those that wait; nil means every session's.
    public func release(_ session: String? = nil, at time: Date, now: Date = Date()) throws {
        try db.write { db in
            var sql = "UPDATE answer SET release_at=? WHERE read_at IS NULL AND release_at>?"
            var arguments = [SQLValue(time), SQLValue(now)]
            if let session {
                let family = try family(of: session)
                sql += " AND question IN (SELECT id FROM question WHERE session IN (\(family.map { _ in "?" }.joined(separator: ","))))"
                arguments += family.map { .text($0) }
            }
            try db.run(sql, arguments)
        }
    }

    public func draft(_ ref: String) throws -> ReplyDraft? {
        fromJSON(ReplyDraft.self, try db.rows("SELECT value FROM draft WHERE ref=?", [.text(ref)]).first?.text("value"))
    }

    /// Keeps an answer that is only begun. nil forgets it.
    public func setDraft(_ draft: ReplyDraft?, for ref: String, now: Date = Date()) throws {
        try db.write { db in
            try db.run("""
                INSERT INTO draft(ref, value, at) VALUES(?,?,?) ON CONFLICT(ref) DO UPDATE SET value=excluded.value, at=excluded.at
                """, [.text(ref), SQLValue(draft?.jsonText()), SQLValue(now)])
            try db.run("DELETE FROM draft WHERE ref=? AND value IS NULL AND later_until IS NULL", [.text(ref)])
        }
    }

    /// Puts questions off. No answer, and their agents are not told. nil brings them back.
    public func putOff(_ refs: [String], until: Date?, now: Date = Date()) throws {
        try db.write { db in
            for ref in refs {
                try db.run("""
                    INSERT INTO draft(ref, later_until, at) VALUES(?,?,?)
                    ON CONFLICT(ref) DO UPDATE SET later_until=excluded.later_until, at=excluded.at
                    """, [.text(ref), SQLValue(until), SQLValue(now)])
                try db.run("DELETE FROM draft WHERE ref=? AND value IS NULL AND later_until IS NULL", [.text(ref)])
            }
        }
    }

    /// Until when questions are put off, by their id: those of a tree as well.
    public func putOff() throws -> [String: Date] {
        Dictionary(uniqueKeysWithValues: try db.rows("SELECT ref, later_until FROM draft WHERE later_until IS NOT NULL")
            .compactMap { row in row.text("ref").flatMap { ref in row.date("later_until").map { (ref, $0) } } })
    }

    /// Everything a session asked and nobody answered, gone: the user cleared it.
    public func clear(session: String) throws {
        try db.write { db in
            for id in try load("state='open'", family: family(of: session)).map(\.id) { try delete(id) }
        }
    }

    // MARK: - Time

    /// What the clock decides: questions whose agents named what they do without an answer,
    /// and a time that has come. Any process may call it, any number of times.
    /// Returns the questions settled by this call.
    @discardableResult
    public func settle(now: Date = Date()) throws -> [String] {
        // Most calls find nothing, and need no lock to see it.
        guard try db.rows("SELECT 1 AS n FROM question WHERE state='open' AND default_at<=? LIMIT 1", [SQLValue(now)]).first != nil
            || cleaningIsDue(now) else { return [] }
        return try db.write { db in
            var settled: [String] = []
            for question in try load("state='open' AND default_at<=?", [SQLValue(now)], family: nil) {
                guard let action = question.defaultDo else { continue }
                // Asked by another version, or written into the file by something else: the rule
                // holds here too. The question goes on waiting for the user.
                guard question.kind == .choice, !NeedsAYes.isNamed(in: [question.title, action] + question.parts.compactMap(\.title)) else {
                    try db.run("UPDATE question SET default_at=NULL, default_do=NULL WHERE id=?", [.text(question.id)])
                    continue
                }
                let words = [AnswerWords(question: nil, answer: action, advised: question.parts.first?.adviceText == action)]
                try insert(reply: nil, words: words, note: nil, by: .nobody, to: question, release: now, now: now)
                try db.run("UPDATE question SET state='answered', closed_at=? WHERE id=?", [SQLValue(now), .text(question.id)])
                settled.append(question.id)
            }
            if try cleaningIsDue(now) { try clean(now) }
            return settled
        }
    }

    /// When the clock has something to do next: an answer to let go, a question to settle.
    public func nextMoment(after now: Date = Date()) throws -> Date? {
        try db.rows("""
            SELECT MIN(t) AS t FROM (SELECT default_at AS t FROM question WHERE state='open' AND default_at IS NOT NULL
              UNION ALL SELECT release_at FROM answer WHERE read_at IS NULL AND release_at>?)
            """, [SQLValue(now)]).first?.date("t")
    }

    private func cleaningIsDue(_ now: Date) throws -> Bool {
        (try db.rows("SELECT value FROM meta WHERE key='cleaned_at'").first?.date("value") ?? .distantPast) < now.addingTimeInterval(-86_400)
    }

    /// Deletes what is closed for 30 days, progress that is done as long, and what hangs in the
    /// air. A question that is open is never deleted by time.
    private func clean(_ now: Date) throws {
        let old = SQLValue(now.addingTimeInterval(-Self.keep))
        // An answer its session never read stays longer: it was closed, and may come back.
        let veryOld = SQLValue(now.addingTimeInterval(-3 * Self.keep))
        for id in try db.rows("""
            SELECT id FROM question WHERE state!='open' AND (closed_at<? OR (closed_at<?
              AND id NOT IN (SELECT question FROM answer WHERE by='user' AND read_at IS NULL)))
            """, [veryOld, old]).compactMap({ $0.text("id") }) {
            try delete(id)
        }
        try db.run("DELETE FROM progress WHERE said_at<? AND (done=1 OR said_at<?)",
                   [old, veryOld])
        try db.run("DELETE FROM past WHERE to_at<?", [old])
        try db.run("DELETE FROM draft WHERE at<? AND (later_until IS NULL OR later_until<?) AND ref NOT IN (SELECT id FROM question)", [old, old])
        try db.run("""
            DELETE FROM session WHERE seen_at<? AND id NOT IN (SELECT session FROM question WHERE session IS NOT NULL)
              AND id NOT IN (SELECT session FROM progress WHERE session IS NOT NULL)
              AND id NOT IN (SELECT session FROM hold WHERE session IS NOT NULL)
              AND id NOT IN (SELECT session FROM queue WHERE session IS NOT NULL)
              AND id NOT IN (SELECT sender FROM message WHERE sender IS NOT NULL)
              AND id NOT IN (SELECT receiver FROM message WHERE receiver IS NOT NULL)
              AND (moved_to IS NULL OR moved_at<?)
              AND id NOT IN (SELECT moved_to FROM session WHERE moved_to IS NOT NULL)
            """, [old, old])
        try db.run("INSERT INTO meta(key, value) VALUES('cleaned_at',?) ON CONFLICT(key) DO UPDATE SET value=excluded.value", [SQLValue(now)])
    }

    private func delete(_ id: String) throws {
        try db.run("DELETE FROM answer WHERE question=?", [.text(id)])
        try db.run("DELETE FROM draft WHERE ref=?", [.text(id)])
        try db.run("DELETE FROM question WHERE id=?", [.text(id)])
    }

    /// What agents went on with because nobody answered, for a week or until the user has said
    /// it is fine.
    public func decidedWithoutYou(now: Date = Date()) throws -> [DeliveredAnswer] {
        try db.read { db in
            try db.rows("""
                SELECT a.* FROM answer a WHERE a.by='nobody' AND a.seen_at IS NULL AND a.given_at>?
                  AND a.n=(SELECT MAX(n) FROM answer WHERE question=a.question) ORDER BY a.given_at DESC
                """, [SQLValue(now.addingTimeInterval(-7 * 86_400))]).compactMap { row in
                let answer = Answer(row: row)
                guard let question = try load("id=?", [.text(answer.question)], family: nil).first else { return nil }
                return DeliveredAnswer(question: question, answer: answer, corrects: false)
            }
        }
    }

    /// The user is content with what was decided without them.
    public func fine(_ id: String, now: Date = Date()) throws {
        try db.write { try $0.run("UPDATE answer SET seen_at=? WHERE question=? AND by='nobody'", [SQLValue(now), .text(id)]) }
    }

    // MARK: - The session gets its answers

    /// Hands the session its answers, each one once: of two callers at the same moment one gets
    /// them. With `again`, also what it got in the last 24 hours, for a session that lost it.
    public func takeAnswers(for asker: Asker, again: Bool = false, now: Date = Date()) throws -> [DeliveredAnswer] {
        try db.write { db in
            try seen(asker, now)
            let family = try family(of: asker.id)
            let ids = family.map { SQLValue.text($0) }
            let mine = "question IN (SELECT id FROM question WHERE session IN (\(family.map { _ in "?" }.joined(separator: ","))))"
            var result: [DeliveredAnswer] = []
            let since = now.addingTimeInterval(-86_400)
            let rows = try db.rows("""
                SELECT * FROM answer WHERE \(mine) AND release_at<=? AND (read_at IS NULL OR (?=1 AND read_at>?)) ORDER BY given_at, question, n
                """, ids + [SQLValue(now), SQLValue(again), SQLValue(since)])
            let released = rows.map(Answer.init(row:))
            for answer in released where !released.contains(where: { $0.question == answer.question && $0.number > answer.number }) {
                guard let question = try load("id=?", [.text(answer.question)], family: nil).first else { continue }
                let corrects = try answers(to: answer.question).contains { $0.number < answer.number && $0.readAt != nil }
                result.append(DeliveredAnswer(question: question, answer: answer, corrects: corrects))
            }
            try db.run("UPDATE answer SET read_at=? WHERE \(mine) AND release_at<=? AND read_at IS NULL", [SQLValue(now)] + ids + [SQLValue(now)])
            return result
        }
    }

    /// How many answers wait for the session to read them.
    public func waitingAnswers(for session: String, now: Date = Date()) throws -> Int {
        try db.read { db in
            let family = try family(of: session)
            return try db.rows("""
                SELECT COUNT(DISTINCT question) AS n FROM answer WHERE read_at IS NULL AND release_at<=?
                  AND question IN (SELECT id FROM question WHERE session IN (\(family.map { _ in "?" }.joined(separator: ","))))
                """, [SQLValue(now)] + family.map { .text($0) }).first?.int("n") ?? 0
        }
    }

    /// Asks for the right to tell the session that answers wait: one process gets it, once, and
    /// once more after ten minutes when it has not read them. nil when there is nothing to tell.
    public func claimKnock(for session: String, now: Date = Date()) throws -> Knock? {
        try db.write { db in
            let family = try family(of: session)
            let due = """
                read_at IS NULL AND release_at<=? AND (sent_at IS NULL OR (sent_at<=? AND knocks<\(Self.knocks)))
                  AND question IN (SELECT id FROM question WHERE session IN (\(family.map { _ in "?" }.joined(separator: ","))))
                """
            let arguments = [SQLValue(now), SQLValue(now.addingTimeInterval(-Self.knockAgain))] + family.map { .text($0) }
            let rows = try db.rows("SELECT * FROM answer WHERE \(due)", arguments)
            guard !rows.isEmpty else { return nil }
            try db.run("UPDATE answer SET sent_at=?, knocks=COALESCE(knocks,0)+1 WHERE \(due)", [SQLValue(now)] + arguments)
            // A number of its own for every knock: Claude Code drops a message that repeats another.
            try db.run("INSERT INTO meta(key, value) VALUES('knock',1) ON CONFLICT(key) DO UPDATE SET value=value+1")
            let number = try db.rows("SELECT value FROM meta WHERE key='knock'").first?.int("value") ?? 0
            return Knock(answers: Set(rows.compactMap { $0.text("question") }).count, number: number, at: now,
                         again: rows.contains { ($0.int("knocks") ?? 0) > 0 })
        }
    }

    /// The knock could not be handed over: the next try is a first one again.
    public func returnKnock(for session: String, _ knock: Knock) throws {
        try db.write { db in
            let family = try family(of: session)
            try db.run("""
                UPDATE answer SET sent_at=NULL, knocks=knocks-1 WHERE read_at IS NULL AND sent_at=?
                  AND question IN (SELECT id FROM question WHERE session IN (\(family.map { _ in "?" }.joined(separator: ","))))
                """, [SQLValue(knock.at)] + family.map { .text($0) })
        }
    }

    /// Its agent takes questions back: settled in chat, or not needed any more. Only its own.
    /// An answer that has not left yet goes with them.
    @discardableResult
    public func withdraw(_ ids: [String], from asker: Asker, now: Date = Date()) throws -> [String] {
        try db.write { db in
            try seen(asker, now)
            let mine = Set(try load("state='open'", family: family(of: asker.id)).map(\.id))
            if let foreign = ids.first(where: { !mine.contains($0) }) {
                throw QuestionError.refused("\(foreign) is not an open question of this session.")
            }
            for id in ids {
                try db.run("UPDATE question SET state='withdrawn', closed_at=? WHERE id=?", [SQLValue(now), .text(id)])
                try db.run("DELETE FROM draft WHERE ref=?", [.text(id)])
            }
            return ids
        }
    }

    // MARK: - A call that waits

    /// A tool call that holds on until answers come (`route` prefers it: it costs nothing).
    func setWaiting(_ session: String, pid: Int32, _ waits: Bool, now: Date = Date()) throws {
        try db.write { db in
            if waits {
                try db.run("INSERT OR REPLACE INTO waiting(session, pid, since) VALUES(?,?,?)", [.text(session), .int(Int64(pid)), SQLValue(now)])
            } else {
                try db.run("DELETE FROM waiting WHERE session=? AND pid=?", [.text(session), .int(Int64(pid))])
            }
        }
    }

    /// Whether a call of this session waits right now. One whose process is gone does not.
    public func hasWaitingCall(_ session: String) throws -> Bool {
        try family(of: session).contains { id in
            try db.rows("SELECT pid FROM waiting WHERE session=?", [.text(id)])
                .contains { row in row.int("pid").map { kill(pid_t($0), 0) == 0 || errno == EPERM } ?? false }
        }
    }

    /// Takes the session's answers as soon as there are some, without polling; empty when
    /// `deadline` passes first.
    public func waitForAnswers(for asker: Asker, until deadline: Date) throws -> [DeliveredAnswer] {
        let wake = DispatchSemaphore(value: 0)
        // Watched before the first look, so that nothing falls between the two.
        let watch = HarnessWatch(paths: [db.folder.signal.path], queue: .global()) { wake.signal() }
        defer { withExtendedLifetime(watch) {} }
        try setWaiting(asker.id, pid: getpid(), true)
        defer { try? setWaiting(asker.id, pid: getpid(), false) }
        while true {
            try settle()
            if try waitingAnswers(for: asker.id) > 0 {
                let answers = try takeAnswers(for: asker)
                if !answers.isEmpty { return answers }
            }
            let now = Date()
            guard now < deadline else { return [] }
            let next = min(deadline, try nextMoment(after: now) ?? deadline)
            // Wall time, so that a Mac that slept wakes up to what is due.
            _ = wake.wait(wallTimeout: .now() + max(0.01, next.timeIntervalSince(now)))
        }
    }

    // MARK: - Progress

    public struct Progress: Sendable, Equatable {
        public var key: String
        public var topic: String?
        public var title: String
        public var percent: Int?
        public var done: Bool
        public var note: String?
        public var saidAt: Date?
        /// Filled in when read.
        public var session: String?

        public init(key: String, title: String, topic: String? = nil, percent: Int? = nil, done: Bool = false, note: String? = nil) {
            self.key = key
            self.title = title
            self.topic = topic
            self.percent = percent
            self.done = done
            self.note = note
        }
    }

    /// What the session says about its work; an item it named before is that item. A title or
    /// topic it leaves out (an empty title) stays as it was.
    public func say(_ items: [Progress], from asker: Asker, now: Date = Date()) throws {
        for item in items {
            func refuse(_ why: String) -> QuestionError { .refused("“\(item.key.prefix(40))”: \(why)") }
            if isBlank(item.key) || item.key.count > 60 { throw refuse("`key` has 1 to 60 characters and stays the same for this item.") }
            if item.title.count > NewQuestion.Limit.title { throw refuse("`title` has at most \(NewQuestion.Limit.title) characters.") }
            if let percent = item.percent, !(0...100).contains(percent) { throw refuse("`percent` is 0 to 100.") }
            if (item.topic?.count ?? 0) > NewQuestion.Limit.topic { throw refuse("`topic` has at most \(NewQuestion.Limit.topic) characters.") }
            if (item.note?.count ?? 0) > NewQuestion.Limit.option { throw refuse("`note` has at most \(NewQuestion.Limit.option) characters.") }
        }
        try db.write { db in
            try seen(asker, now)
            for item in items {
                let old = try db.rows("SELECT title FROM progress WHERE session=? AND key=?", [.text(asker.id), .text(item.key)]).first
                if isBlank(item.title), old == nil { throw QuestionError.refused("“\(item.key)” is new and needs a `title`.") }
                try db.run("""
                    INSERT INTO progress(session, key, topic, title, percent, done, note, said_at) VALUES(?,?,?,?,?,?,?,?)
                    ON CONFLICT(session, key) DO UPDATE SET topic=COALESCE(excluded.topic, topic), title=COALESCE(excluded.title, title),
                      percent=COALESCE(excluded.percent, percent), done=excluded.done, note=excluded.note, said_at=excluded.said_at
                    """, [.text(asker.id), .text(item.key), SQLValue(item.topic), SQLValue(isBlank(item.title) ? nil : item.title),
                          SQLValue(item.done ? 100 : item.percent), SQLValue(item.done), SQLValue(item.note), SQLValue(now)])
            }
            let count = try db.rows("SELECT COUNT(*) AS n FROM progress WHERE session=?", [.text(asker.id)]).first?.int("n") ?? 0
            guard count <= NewQuestion.Limit.progressItems else {
                throw QuestionError.refused("At most \(NewQuestion.Limit.progressItems) items in one session. Report bigger parts of the work.")
            }
        }
    }

    /// The items of `session` and those of the sessions it goes on from; nil for all. An item
    /// both have named is the newer one's.
    public func progress(of session: String? = nil) throws -> [Progress] {
        try db.read { db in
            let family = try session.map(family(of:))
            let filter = family.map { "WHERE session IN (\($0.map { _ in "?" }.joined(separator: ",")))" } ?? ""
            var named: Set<String> = []
            return try db.rows("SELECT * FROM progress \(filter) ORDER BY said_at DESC, rowid DESC", (family ?? []).map { .text($0) }).compactMap { row in
                guard let key = row.text("key"), let owner = row.text("session") else { return nil }
                guard named.insert(try currentSession(of: owner) + "\n" + key).inserted else { return nil }
                var item = Progress(key: key, title: row.text("title") ?? key, topic: row.text("topic"), percent: row.int("percent"),
                                    done: row.bool("done"), note: row.text("note"))
                item.saidAt = row.date("said_at")
                item.session = owner
                return item
            }
        }
    }
}

// MARK: - Rows

extension NewQuestion {
    func question(id: String, session: String, now: Date) -> Question {
        var question = Question(id: id, session: session, kind: kind, title: title, parts: parts, revision: "")
        question.topic = isBlank(topic) ? nil : topic
        question.why = why
        question.steps = steps
        question.expect = expect
        question.build = build
        question.links = link.map { [Question.Link(name: "Open", url: $0)] } ?? []
        question.holds = holds
        question.minutes = minutes
        question.defaultAt = withoutAnswer.map { now.addingTimeInterval($0.after) }
        question.defaultDo = withoutAnswer?.action
        question.askedAt = now
        return question
    }
}

extension Question {
    /// What the user reads and answers, as one text: two that differ are two revisions. When
    /// the default comes is not a part of it, or asking twice would change a question.
    var content: String {
        [kind.rawValue, title, why ?? "", parts.jsonText(), advice ?? "", steps.jsonText(), expect ?? "", build ?? "", links.jsonText(),
         defaultDo ?? "", silent ?? ""].jsonText()
    }

    init?(row: SQLRow) {
        guard let id = row.text("id"), let title = row.text("title"),
              let kind = row.text("kind").flatMap(Kind.init(rawValue:)) else { return nil }
        self.init(id: id, session: row.text("session"), kind: kind, title: title,
                  parts: fromJSON([Part].self, row.text("parts")) ?? [], revision: String(row.int("revision") ?? 0))
        topic = row.text("topic")
        why = row.text("why")
        steps = fromJSON([String].self, row.text("steps")) ?? []
        expect = row.text("expect")
        build = row.text("build")
        links = row.text("link").map { [Link(name: "Open", url: $0)] } ?? []
        holds = row.bool("holds")
        minutes = row.int("minutes")
        defaultAt = row.date("default_at")
        defaultDo = row.text("default_do")
        state = row.text("state").flatMap(State.init(rawValue:)) ?? .open
        askedAt = row.date("asked_at")
        changedAt = row.date("changed_at")
        laterUntil = row.date("later")
    }
}

extension Answer {
    init(row: SQLRow) {
        question = row.text("question") ?? ""
        number = row.int("n") ?? 1
        reply = fromJSON(Reply.self, row.text("reply"))
        words = fromJSON([AnswerWords].self, row.text("words")) ?? []
        note = row.text("note")
        by = row.text("by").flatMap(Giver.init(rawValue:)) ?? .user
        givenAt = row.date("given_at") ?? .distantPast
        releaseAt = row.date("release_at") ?? .distantPast
        sentAt = row.date("sent_at")
        knocks = row.int("knocks") ?? 0
        readAt = row.date("read_at")
    }
}
