// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Foundation

/// The connected trees (`WorkTree`): which folders, whose sources, and the user's answers to
/// them. An answer given here is in the tree's own file with the fields its page would have
/// written, so whoever reads answers there finds it there.
///
/// Brow changes one key of that file at a time and nothing else in the folder. All Brow
/// processes write it under the store's write lock, one after the other; what the page and
/// Brow do to each other is settled in `refresh`.
public final class WorkTrees: @unchecked Sendable {
    public let store: HarnessStore
    private var db: HarnessDatabase { store.db }
    /// Runs between a look at the answers and the write that follows from it: where a test lets
    /// the page save.
    var afterLook: (() -> Void)?

    public init(store: HarnessStore) { self.store = store }

    // MARK: - Connecting

    /// Remembers the folder. It may also be the one the tree's folder lies in.
    @discardableResult
    public func connect(_ path: String, now: Date = Date()) throws -> String {
        let given = URL(fileURLWithPath: expandTilde(path)).resolvingSymlinksInPath().path
        guard let folder = [given, given + "/tree"].first(where: { FileManager.default.fileExists(atPath: WorkTree.sourcesFolder($0)) }) else {
            throw QuestionError.refused("\(given) has no folder `sources` with published trees in it.")
        }
        let tree = WorkTree.read(folder: folder, answers: [:])
        guard !tree.sources.isEmpty else {
            throw QuestionError.refused("\(folder) has no tree Brow can read. " + (tree.problems.first ?? "Publish one first."))
        }
        _ = try AnswersFile.read(WorkTree.answersFile(folder))
        try db.write { try $0.run("INSERT OR IGNORE INTO tree_folder(path, connected_at) VALUES(?,?)", [.text(folder), SQLValue(now)]) }
        return folder
    }

    /// Forgets the folder and what Brow kept about it. Answers already in its file stay; one
    /// that had not left yet is dropped, and stays a draft nowhere.
    public func disconnect(_ path: String) throws {
        let given = URL(fileURLWithPath: expandTilde(path)).resolvingSymlinksInPath().path
        guard let folder = try folders().first(where: { $0 == given || $0 == given + "/tree" }) else {
            throw QuestionError.refused("\(given) is not connected.")
        }
        try db.write { db in
            for table in ["tree", "tree_answer"] { try db.run("DELETE FROM \(table) WHERE folder=?", [.text(folder)]) }
            try db.run("DELETE FROM tree_folder WHERE path=?", [.text(folder)])
        }
    }

    public func folders() throws -> [String] {
        try db.rows("SELECT path FROM tree_folder ORDER BY connected_at").compactMap { $0.text("path") }
    }

    /// What to watch so that nothing has to be polled.
    public func watchedPaths() throws -> [String] {
        try folders().flatMap { [WorkTree.sourcesFolder($0), (WorkTree.answersFile($0) as NSString).deletingLastPathComponent] }
    }

    /// Says which session keeps a source; nil when it is not known.
    public func assign(_ source: String, in folder: String, to session: String?) throws {
        try db.write { db in
            try db.run("INSERT INTO tree(folder, source, session) VALUES(?,?,?) ON CONFLICT(folder, source) DO UPDATE SET session=excluded.session",
                       [.text(folder), .text(source), SQLValue(session)])
        }
    }

    /// The transcripts written to last, for `keeper`: of every account, a shared one once.
    public static func recentTranscripts(configDirs: [String], limit: Int = 60) -> [String] {
        var found: [String: Date] = [:]
        for projects in Set(configDirs.map { expandTilde($0) + "/projects" }) {
            for project in (try? FileManager.default.contentsOfDirectory(atPath: projects)) ?? [] {
                let folder = URL(fileURLWithPath: projects + "/" + project).resolvingSymlinksInPath()
                let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
                for file in files where file.pathExtension == "jsonl" {
                    found[file.path] = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
                }
            }
        }
        return found.sorted { $0.value > $1.value }.prefix(limit).map(\.key)
    }

    /// The session that keeps a source, by the transcripts: the one with the newest call of the
    /// tree's tool that names the source. A guess, so it is shown and can be changed.
    /// `transcripts`: files of recent sessions, each named after its session.
    public static func keeper(of source: String, transcripts: [String]) -> String? {
        guard let call = try? NSRegularExpression(pattern: #"tree\.py["']?\s+(?:set|answers|get)\s+["']?"#
            + NSRegularExpression.escapedPattern(for: source) + #"(?![A-Za-z0-9_.-])"#) else { return nil }
        let mark = Array("tree.py".utf8)
        var newest: (at: Date, session: String)?
        for path in transcripts {
            guard let tail = TranscriptTail.read(path: path, bytes: 4 << 20) else { continue }
            TranscriptTail.forEachLineFromTheEnd(of: tail.data, startsMidFile: tail.offset > 0) { line in
                guard memmem(line.baseAddress!, line.count, mark, mark.count) != nil,
                      let object = (try? JSONSerialization.jsonObject(with: Data(buffer: line))) as? [String: Any],
                      object["type"] as? String == "assistant", object["isSidechain"] as? Bool != true,
                      let at = (object["timestamp"] as? String).flatMap(parseISODate) else { return true }
                if let newest, at <= newest.at { return false }
                let blocks = (object["message"] as? [String: Any])?["content"] as? [[String: Any]] ?? []
                let commands = blocks.filter { $0["type"] as? String == "tool_use" }
                    .compactMap { ($0["input"] as? [String: Any])?["command"] as? String }
                guard commands.contains(where: { call.firstMatch(in: $0, range: NSRange($0.startIndex..., in: $0)) != nil }) else { return true }
                newest = (at, String((path as NSString).lastPathComponent.dropLast(".jsonl".count)))
                return false
            }
        }
        return newest?.session
    }

    // MARK: - Reading

    public struct State: Sendable, Equatable {
        public var trees: [WorkTree] = []
        /// Since when a source has had the same content, by folder and name: however often it
        /// is published again, that is how long nobody has worked on it.
        public var unchangedSince: [String: Date] = [:]
        /// Answers of the user that did not leave because the question changed. They are drafts
        /// again.
        public var returned: [String] = []

        public var questions: [Question] { trees.flatMap(\.questions).filter { $0.state == .open } }
    }

    /// Reads every connected tree, lets answers go whose time has come, and puts back those a
    /// page has overwritten. Call it when a watched path changes and at `nextMoment`; any
    /// process may, any number of times.
    ///
    /// The page keeps all answers in memory and saves them all. One that was open since before
    /// Brow's answer therefore takes that answer out of the file when the user touches anything
    /// on it. It shows: the leaf is back at the very value it had before, and something else has
    /// changed too, or several of Brow's answers are gone at once. Then Brow writes its answer
    /// again, every time. When its answer is the only thing that went, the user may have cleared
    /// it on the page: Brow writes it once more, and leaves it alone the second time. Any other
    /// value is an answer given on the page later than Brow's, and it stands.
    @discardableResult
    public func refresh(now: Date = Date()) throws -> State {
        let folders = try folders()
        guard !folders.isEmpty else { return State() }
        return try db.write { db in
            var state = State()
            let putOff = try store.putOff()
            for folder in folders {
                let file = WorkTree.answersFile(folder)
                var answers: [String: Any] = [:]
                var broken: String?
                do { answers = try AnswersFile.read(file) } catch { broken = error.localizedDescription }
                var tree = WorkTree.read(folder: folder, answers: answers)
                if let broken { tree.problems.append(broken) } else {
                    state.returned += try settle(tree, answers: &answers, file: file, now: now)
                    for index in tree.questions.indices {
                        let leaf = String(tree.questions[index].id.dropFirst(WorkTree.idPrefix.count))
                        tree.questions[index].state = WorkTree.value(answers[leaf]) == nil ? .open : .answered
                    }
                }
                let pending = Set(try db.rows("SELECT leaf FROM tree_answer WHERE folder=? AND written_at IS NULL", [.text(folder)]).compactMap { $0.text("leaf") })
                var sessions: [String: String] = [:]
                for source in tree.sources {
                    let row = try db.rows("SELECT * FROM tree WHERE folder=? AND source=?", [.text(folder), .text(source.name)]).first
                    if let session = row?.text("session") { sessions[source.name] = try store.currentSession(of: session) }
                    if row?.text("hash") != source.hash {
                        try db.run("""
                            INSERT INTO tree(folder, source, hash, changed_at) VALUES(?,?,?,?)
                            ON CONFLICT(folder, source) DO UPDATE SET hash=excluded.hash, changed_at=excluded.changed_at
                            """, [.text(folder), .text(source.name), .text(source.hash), SQLValue(now)])
                        state.unchangedSince[folder + "/" + source.name] = now
                    } else { state.unchangedSince[folder + "/" + source.name] = row?.date("changed_at") }
                }
                for index in tree.sources.indices { tree.sources[index].session = sessions[tree.sources[index].name] }
                for index in tree.questions.indices {
                    let id = tree.questions[index].id
                    if pending.contains(String(id.dropFirst(WorkTree.idPrefix.count))) { tree.questions[index].state = .answered }
                    if case .tree(_, let source, _) = tree.questions[index].origin { tree.questions[index].session = sessions[source] }
                    tree.questions[index].laterUntil = putOff[id]
                }
                state.trees.append(tree)
            }
            return state
        }
    }

    /// Repairs, then lets go what is due. Changes `answers` to what the file holds afterwards.
    /// Returns the questions whose answer came back.
    private func settle(_ tree: WorkTree, answers: inout [String: Any], file: String, now: Date) throws -> [String] {
        let questions = Dictionary(tree.questions.map { ($0.id, $0) }) { first, _ in first }
        let rows = try db.rows("SELECT * FROM tree_answer WHERE folder=?", [.text(tree.folder)])
        // Hashes only: what others answered is not copied into Brow's file.
        let seen = fromJSON([String: String].self,
                            try db.rows("SELECT seen FROM tree_folder WHERE path=?", [.text(tree.folder)]).first?.text("seen"))
        let before = answers.compactMapValues { WorkTree.value($0).map(WorkTree.digest) }
        var write: [(leaf: String, value: String, expected: String?)] = []
        var returned: [String] = []

        // A leaf that asks no more has been dealt with; the file may have been unreadable, too.
        let sources = Set(tree.sources.map(\.name))
        let current = rows.filter { row in
            guard let leaf = row.text("leaf"), questions[WorkTree.idPrefix + leaf] == nil else { return true }
            if row.text("source").map(sources.contains) ?? false {
                try? db.run("DELETE FROM tree_answer WHERE folder=? AND leaf=?", [.text(tree.folder), .text(leaf)])
            }
            return false
        }

        let written = current.filter { $0.date("written_at") != nil }
        let ours = Set(written.compactMap { $0.text("leaf") })
        let reverted = written.filter { row in
            let value = WorkTree.value(answers[row.text("leaf")!])
            return value == row.text("before") && value != row.text("value")
        }
        let othersChanged = seen.map { seen in
            Set(seen.keys).union(before.keys).contains { !ours.contains($0) && seen[$0] != before[$0] }
        } ?? false
        for row in written {
            let leaf = row.text("leaf")!
            let value = WorkTree.value(answers[leaf])
            if value == row.text("value") { continue }
            let repairs = row.int("repairs") ?? 0
            let isStalePage = othersChanged || reverted.count > 1
            if value == row.text("before"), isStalePage || repairs == 0 {
                write.append((leaf, row.text("value")!, value))
                // Only the doubtful case is counted.
                if !isStalePage { try db.run("UPDATE tree_answer SET repairs=1 WHERE folder=? AND leaf=?", [.text(tree.folder), .text(leaf)]) }
            } else {
                try db.run("DELETE FROM tree_answer WHERE folder=? AND leaf=?", [.text(tree.folder), .text(leaf)])
            }
        }

        for row in current where row.date("written_at") == nil && (row.date("release_at") ?? .distantPast) <= now {
            let leaf = row.text("leaf")!
            let question = questions[WorkTree.idPrefix + leaf]!
            let value = WorkTree.value(answers[leaf])
            // The agent rewrote the question, or the page has another answer since: this one was
            // to something else. It goes back to the user as a draft.
            guard question.revision == row.text("revision"), value == row.text("before") else {
                try db.run("DELETE FROM tree_answer WHERE folder=? AND leaf=?", [.text(tree.folder), .text(leaf)])
                if value == row.text("before"), let reply = fromJSON(Reply.self, row.text("reply")) {
                    try store.setDraft(ReplyDraft(reply).wordsOnly, for: question.id, now: now)
                    returned.append(question.id)
                }
                continue
            }
            write.append((leaf, row.text("value")!, value))
        }

        // What this look goes by, for the next one to compare with.
        var looked = before
        if !write.isEmpty {
            afterLook?()
            var after = answers
            var done: Set<String> = []
            try AnswersFile.update(file) { object in
                done = []
                for item in write {
                    // Another answer has come while this was being decided: it is the newer one.
                    guard WorkTree.value(object[item.leaf]) == item.expected else { continue }
                    object[item.leaf] = try JSONSerialization.jsonObject(with: Data(item.value.utf8))
                    done.insert(item.leaf)
                }
                after = object
                return !done.isEmpty
            }
            answers = after
            for item in write where done.contains(item.leaf) {
                looked[item.leaf] = WorkTree.digest(item.value)
                try db.run("UPDATE tree_answer SET written_at=COALESCE(written_at,?) WHERE folder=? AND leaf=?",
                           [SQLValue(now), .text(tree.folder), .text(item.leaf)])
            }
        }
        // Not what the write found: a save of the page that came in between is news for the next
        // look. Taken as seen, the answers it wiped would look cleared by the user.
        if looked != seen { try db.run("UPDATE tree_folder SET seen=? WHERE path=?", [.text(looked.jsonText()), .text(tree.folder)]) }
        return returned
    }

    /// What the tree of everything is made of: these trees and the store's own questions and
    /// progress. `sessions` are the ones somebody watches; the others keep the folder the store
    /// has seen them in.
    public func parts(sessions: [QuestionTree.Session] = [], projects: [QuestionTree.Project] = [],
                      now: Date = Date()) throws -> QuestionTree.Parts {
        let trees = try refresh(now: now).trees
        return try db.read { _ in
            var questions = try store.asked()
            var progress = try store.progress()
            // Asked by a session that has moved on: its successor's now.
            for index in questions.indices { questions[index].session = try questions[index].session.map(store.currentSession(of:)) }
            for index in progress.indices { progress[index].session = try progress[index].session.map(store.currentSession(of:)) }
            var known = Dictionary(sessions.map { ($0.id, $0) }) { first, _ in first }
            let named = Set(questions.compactMap(\.session) + progress.compactMap(\.session) + trees.flatMap { $0.sources.compactMap(\.session) })
            for (seen, folder) in try store.folders() {
                let id = try store.currentSession(of: seen)
                guard named.contains(id) else { continue }
                var session = known[id] ?? QuestionTree.Session(id: id, name: (folder as NSString).lastPathComponent)
                if session.folder == nil { session.folder = folder }
                known[id] = session
            }
            return QuestionTree.Parts(trees: trees, questions: questions, progress: progress,
                                      sessions: known.values.filter { named.contains($0.id) }.sorted { $0.id < $1.id }, projects: projects)
        }
    }

    // MARK: - Answering

    /// The user's answer to a leaf. It goes into the tree's file after `pause`, by the next
    /// `refresh`; at once when `pause` is zero.
    public func answer(_ id: String, with reply: Reply, revision: String? = nil, pause: TimeInterval = HarnessStore.pause,
                       now: Date = Date()) throws {
        try db.write { db in
            let (question, folder, source, leaf) = try find(id)
            if let revision, revision != question.revision { throw QuestionError.changed }
            guard let value = WorkTree.value(try WorkTree.fields(for: reply, to: question)) else {
                throw QuestionError.notAnAnswer("The answer is empty.")
            }
            let file = try AnswersFile.read(WorkTree.answersFile(folder))
            try db.run("""
                INSERT OR REPLACE INTO tree_answer(folder, leaf, source, revision, reply, before, value, written_at, release_at, at, repairs)
                VALUES(?,?,?,?,?,?,?,NULL,?,?,0)
                """, [.text(folder), .text(leaf), .text(source), .text(question.revision), .text(reply.jsonText()),
                      SQLValue(WorkTree.value(file[leaf])), .text(value), SQLValue(now.addingTimeInterval(pause)), SQLValue(now)])
            try db.run("DELETE FROM draft WHERE ref=?", [.text(id)])
            if pause <= 0 { try refresh(now: now) }
        }
    }

    /// Takes an answer back. While it waits it never was in the file; after that the file gets
    /// the value it had before, as long as the leaf still asks and holds Brow's answer.
    @discardableResult
    public func undo(_ id: String, now: Date = Date()) throws -> Bool {
        try db.write { db in
            let (_, folder, _, leaf) = try find(id)
            guard let row = try db.rows("SELECT * FROM tree_answer WHERE folder=? AND leaf=?", [.text(folder), .text(leaf)]).first else { return false }
            if row.date("written_at") != nil {
                var undone = false
                try AnswersFile.update(WorkTree.answersFile(folder)) { object in
                    undone = WorkTree.value(object[leaf]) == row.text("value")
                    guard undone else { return false }
                    object[leaf] = try row.text("before").map { try JSONSerialization.jsonObject(with: Data($0.utf8)) }
                    return true
                }
                guard undone else { return false }
            }
            try db.run("DELETE FROM tree_answer WHERE folder=? AND leaf=?", [.text(folder), .text(leaf)])
            if let reply = fromJSON(Reply.self, row.text("reply")) { try store.setDraft(ReplyDraft(reply), for: id, now: now) }
            // The file changed by Brow's hand: that is no sign of a page.
            let answers = try AnswersFile.read(WorkTree.answersFile(folder))
            let seen = answers.compactMapValues { WorkTree.value($0).map(WorkTree.digest) }
            try db.run("UPDATE tree_folder SET seen=? WHERE path=?", [.text(seen.jsonText()), .text(folder)])
            return true
        }
    }

    /// Lets the answers that wait go at `time`; nil means every source's.
    public func release(_ source: String? = nil, at time: Date) throws {
        try db.write { db in
            try db.run("UPDATE tree_answer SET release_at=? WHERE written_at IS NULL AND (? IS NULL OR source=?)",
                       [SQLValue(time), SQLValue(source), SQLValue(source)])
        }
    }

    /// When the next answer is due to go.
    public func nextMoment() throws -> Date? {
        try db.rows("SELECT MIN(release_at) AS t FROM tree_answer WHERE written_at IS NULL").first?.date("t")
    }

    /// The leaf as its file has it at this moment.
    private func find(_ id: String) throws -> (question: Question, folder: String, source: String, leaf: String) {
        let id = id.hasPrefix(WorkTree.idPrefix) ? id : WorkTree.idPrefix + id
        for folder in try folders() {
            guard let question = WorkTree.read(folder: folder, answers: [:]).questions.first(where: { $0.id == id }),
                  case .tree(_, let source, let leaf) = question.origin else { continue }
            return (question, folder, source, leaf)
        }
        throw QuestionError.notFound(id)
    }

    /// The prompt for a session that keeps a source and has none of Brow's tools: where its
    /// answers are, in the words of the tool it knows.
    public static func startPrompt(source: String, folder: String, answers: Int) -> String {
        "The user has answered \(answers == 1 ? "1 question" : "\(answers) questions") in the work tree. "
            + "Read \(answers == 1 ? "it" : "them") with: python3 '\(folder.replacingOccurrences(of: "'", with: "'\\''"))/tool/tree.py' answers \(source)\n"
            + "Then go on with the work."
    }
}
