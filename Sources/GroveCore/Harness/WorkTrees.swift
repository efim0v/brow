// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Darwin
import Foundation

/// The connected trees (`WorkTree`): which folders, whose sources, and the user's answers to
/// them. An answer given here is in the tree's own file with the fields its page would have
/// written, so whoever reads answers there finds it there.
///
/// Brow changes one key of that file at a time and nothing else in the folder. All Brow
/// processes write it under the store's write lock, one after the other; what the page and
/// Brow do to each other is settled in `refresh`. The published files are read and understood
/// before that lock is taken: nobody waits for it while megabytes are parsed.
public final class WorkTrees: @unchecked Sendable {
    public let store: HarnessStore
    private var db: HarnessDatabase { store.db }
    /// Runs between a look at the answers and the write that follows from it: where a test lets
    /// the page save.
    var afterLook: (() -> Void)?
    /// The published files as they were when they could last be read, by folder and source.
    private let last = LastReadings()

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
    /// page has overwritten. Call it when a watched path changes and at `HarnessStore.nextMoment`;
    /// any process may, any number of times. When there is nothing to do it only reads.
    ///
    /// The page keeps all answers in memory and saves them all. One that was open since before
    /// Brow's answer therefore takes that answer out of the file when the user touches anything
    /// on it. It shows: the leaf is back at a value it had earlier, and something else has
    /// changed too, or several of Brow's answers are gone at once. Then Brow writes its answer
    /// again, for ten minutes: an old page is reloaded or closed by then, and what still goes
    /// away after that is taken away by somebody. When its answer is the only thing that went,
    /// the user may have cleared it on the page: Brow writes it once more, and leaves it alone
    /// the second time. Any other value is an answer given on the page later than Brow's, and
    /// it stands.
    ///
    /// An approval is never written again, whatever the reason seems to be: a yes the user has
    /// taken back must not come back by itself. It is a draft again, like every answer Brow
    /// gives up, and the user is told (`Question.cameBack`).
    @discardableResult
    public func refresh(now: Date = Date()) throws -> State {
        let folders = try folders()
        guard !folders.isEmpty else { return State() }
        var looks = folders.map { Look(folder: $0, last: last) }
        if let state = try db.read({ _ in try looks.allSatisfy { try isSettled($0, now) } ? try state(of: looks.map(\.tree)) : nil }) { return state }
        return try db.write { db in
            var returned: [String] = []
            for index in looks.indices {
                // Another process may have written while this one read or waited.
                try looks[index].lookAgain()
                returned += try settle(&looks[index], now: now)
                for source in looks[index].tree.sources {
                    try db.run("""
                        INSERT INTO tree(folder, source, hash, changed_at) VALUES(?,?,?,?)
                        ON CONFLICT(folder, source) DO UPDATE SET hash=excluded.hash, changed_at=excluded.changed_at
                          WHERE hash IS NOT excluded.hash
                        """, [.text(looks[index].tree.folder), .text(source.name), .text(source.hash), SQLValue(now)])
                }
            }
            var state = try state(of: looks.map(\.tree))
            state.returned = returned
            return state
        }
    }

    private final class LastReadings: @unchecked Sendable {
        private let lock = NSLock()
        private var files: [String: [String: Data]] = [:]

        func read(_ folder: String) -> WorkTree {
            lock.withLock { WorkTree.read(folder: folder, answers: [:], last: &files[folder, default: [:]]) }
        }
    }

    /// One folder as it was read: its published files, and the answers next to them.
    private struct Look {
        var tree: WorkTree
        /// nil: the file could not be read, and nothing is decided.
        var answers: [String: Any]?
        private var stamp: [String]
        private let last: LastReadings
        private var file: String { WorkTree.answersFile(tree.folder) }
        /// What can be decided about: not a source nobody can read now. Its answers wait until it says
        /// what it asks.
        var decidable: [Question] {
            tree.questions.filter { if case .tree(_, let source, _) = $0.origin { return !tree.stale.contains(source) } else { return true } }
        }
        var sources: Set<String> { Set(tree.sources.map(\.name)).subtracting(tree.stale) }

        init(folder: String, last: LastReadings) {
            self.last = last
            // Before the reading: a change that comes in between shows as one.
            stamp = Self.stamp(of: folder)
            tree = last.read(folder)
            readAnswers()
        }

        /// The answers always, for they are small; the published files when they have changed.
        mutating func lookAgain() throws {
            if Self.stamp(of: tree.folder) == stamp { readAnswers() } else { self = Look(folder: tree.folder, last: last) }
        }

        private mutating func readAnswers() {
            if let old = unreadable { tree.problems.removeAll { $0 == old } }
            unreadable = nil
            do {
                answers = try AnswersFile.read(file)
            } catch {
                answers = nil
                unreadable = error.localizedDescription
                tree.problems.append(error.localizedDescription)
            }
            tree.take(answers ?? [:])
        }
        private var unreadable: String?

        private static func stamp(of folder: String) -> [String] {
            let sources = WorkTree.sourcesFolder(folder)
            return ((try? FileManager.default.contentsOfDirectory(atPath: sources)) ?? []).filter { $0.hasSuffix(".json") }.sorted().map { name in
                var info = stat()
                guard stat(sources + "/" + name, &info) == 0 else { return name }
                return "\(name) \(info.st_ino) \(info.st_size) \(info.st_mtimespec.tv_sec).\(info.st_mtimespec.tv_nsec)"
            }
        }
    }

    /// What Brow knows about an answer to a leaf besides the answer itself.
    private struct Given {
        let row: SQLRow
        /// Brow's own answers this one corrects, the first one first.
        var earlier: [Earlier]

        struct Earlier: Codable {
            let value: String
            let reply: String
        }

        init(_ row: SQLRow) {
            self.row = row
            earlier = fromJSON([Earlier].self, row.text("earlier")) ?? []
        }

        var leaf: String { row.text("leaf") ?? "" }
        var value: String? { row.text("value") }
        /// What the file had before Brow's first answer.
        var before: String? { row.text("before") }
        /// What is in the file when undone.
        var previous: String? { earlier.last?.value ?? before }
        var isWritten: Bool { row.date("written_at") != nil }
        var reply: Reply? { fromJSON(Reply.self, row.text("reply")) }

        /// A page that was opened before this answer puts such a value back.
        func isOld(_ value: String?) -> Bool { value != self.value && (value == before || earlier.contains { $0.value == value }) }
    }

    private func given(in folder: String) throws -> [Given] {
        try db.rows("SELECT * FROM tree_answer WHERE folder=?", [.text(folder)]).map(Given.init)
    }

    private static func digests(_ answers: [String: Any]) -> [String: String] {
        // Hashes only: what others answered is not copied into Brow's file.
        answers.compactMapValues { WorkTree.value($0).map(WorkTree.digest) }
    }

    private func seen(_ folder: String) throws -> [String: String]? {
        fromJSON([String: String].self, try db.rows("SELECT seen FROM tree_folder WHERE path=?", [.text(folder)]).first?.text("seen"))
    }

    private func setSeen(_ seen: [String: String], _ folder: String) throws {
        try db.run("UPDATE tree_folder SET seen=? WHERE path=?", [.text(seen.jsonText()), .text(folder)])
    }

    /// Whether `settle` would find nothing to do.
    private func isSettled(_ look: Look, _ now: Date) throws -> Bool {
        let folder = look.tree.folder
        let hashes = Dictionary(uniqueKeysWithValues: try db.rows("SELECT source, hash FROM tree WHERE folder=?", [.text(folder)])
            .map { ($0.text("source") ?? "", $0.text("hash")) })
        guard look.tree.sources.allSatisfy({ hashes[$0.name] == $0.hash }) else { return false }
        guard let answers = look.answers else { return true }
        let asking = Set(look.decidable.map(\.id))
        let sources = look.sources
        return try seen(folder) == Self.digests(answers) && given(in: folder).allSatisfy { given in
            guard asking.contains(WorkTree.idPrefix + given.leaf) else { return !sources.contains(given.row.text("source") ?? "") }
            return given.isWritten ? WorkTree.value(answers[given.leaf]) == given.value : (given.row.date("release_at") ?? .distantPast) > now
        }
    }

    /// The trees with what the store knows about them.
    private func state(of trees: [WorkTree]) throws -> State {
        var state = State()
        let putOff = try store.putOff()
        let cameBack = try store.cameBack()
        for var tree in trees {
            var sessions: [String: String] = [:]
            for row in try db.rows("SELECT * FROM tree WHERE folder=?", [.text(tree.folder)]) {
                guard let source = row.text("source") else { continue }
                sessions[source] = try row.text("session").map(store.currentSession(of:))
                if tree.sources.contains(where: { $0.name == source }) { state.unchangedSince[tree.folder + "/" + source] = row.date("changed_at") }
            }
            for index in tree.sources.indices { tree.sources[index].session = sessions[tree.sources[index].name] }
            // For the user it is answered as soon as they have said it.
            let pending = Dictionary(uniqueKeysWithValues: try given(in: tree.folder).filter { !$0.isWritten }.map { ($0.leaf, $0) })
            for index in tree.questions.indices {
                let id = tree.questions[index].id
                if let given = pending[WorkTree.leaf(of: id)] {
                    tree.questions[index].state = .answered
                    tree.answers[id] = given.reply.flatMap { LeafAnswer($0, to: tree.questions[index]) }
                }
                if case .tree(_, let source, _) = tree.questions[index].origin { tree.questions[index].session = sessions[source] }
                tree.questions[index].laterUntil = putOff[id]
                tree.questions[index].cameBack = cameBack[id]
            }
            state.trees.append(tree)
        }
        return state
    }

    /// Repairs, then lets go what is due. Changes `look` to what the file holds afterwards.
    /// Returns the questions whose answer came back to the user.
    private func settle(_ look: inout Look, now: Date) throws -> [String] {
        guard let answers = look.answers else { return [] }
        let folder = look.tree.folder
        let questions = Dictionary(look.decidable.map { ($0.id, $0) }) { first, _ in first }
        let seen = try self.seen(folder)
        let before = Self.digests(answers)
        /// `mark`: what is noted about a repair, once it is in the file.
        var write: [(given: Given, expected: String?, mark: String?)] = []
        var returned: [String] = []

        func forget(_ given: Given) throws {
            try db.run("DELETE FROM tree_answer WHERE folder=? AND leaf=?", [.text(folder), .text(given.leaf)])
        }
        func giveBack(_ given: Given, _ why: Question.CameBack) throws {
            try forget(given)
            let id = WorkTree.idPrefix + given.leaf
            guard let reply = given.reply else { return }
            // To another text the choice means nothing any more; the user's words are still theirs.
            try store.setDraft(why == .changed ? ReplyDraft(reply).wordsOnly : ReplyDraft(reply), for: id, now: now)
            try store.cameBack(id, why, now)
            returned.append(id)
        }

        // A leaf that asks no more has been dealt with; the file may have been unreadable, too.
        let sources = look.sources
        let current = try self.given(in: folder).filter { given in
            if questions[WorkTree.idPrefix + given.leaf] != nil { return true }
            if given.row.text("source").map(sources.contains) ?? false { try forget(given) }
            return false
        }

        let written = current.filter(\.isWritten)
        let ours = Set(written.map(\.leaf))
        let reverted = written.filter { $0.isOld(WorkTree.value(answers[$0.leaf])) }
        let othersChanged = seen.map { seen in
            Set(seen.keys).union(before.keys).contains { !ours.contains($0) && seen[$0] != before[$0] }
        } ?? false
        let isStalePage = othersChanged || reverted.count > 1
        for given in written {
            let value = WorkTree.value(answers[given.leaf])
            if value == given.value { continue }
            guard given.isOld(value) else {
                // Cleared, after all; or answered on the page, and that answer is the newer one.
                if value == nil { try giveBack(given, .page) } else { try forget(given) }
                continue
            }
            let since = given.row.date("repaired_at")
            if questions[WorkTree.idPrefix + given.leaf]?.kind == .approval {
                try giveBack(given, .page)
            } else if isStalePage, since.map({ now.timeIntervalSince($0) < Self.repairFor }) ?? true {
                write.append((given, value, "repaired_at=COALESCE(repaired_at,\(Int64(now.timeIntervalSince1970 * 1000)))"))
            } else if !isStalePage, given.row.int("repairs") ?? 0 == 0 {
                // Only the doubtful case is counted.
                write.append((given, value, "repairs=1"))
            } else {
                try giveBack(given, .page)
            }
        }

        for given in current where !given.isWritten && (given.row.date("release_at") ?? .distantPast) <= now {
            let question = questions[WorkTree.idPrefix + given.leaf]!
            let value = WorkTree.value(answers[given.leaf])
            if value == given.value {
                // It is there already: whoever put it in did not get to say so.
                try markWritten(given, folder, now, nil)
                continue
            }
            // An approval is for what the user had in front of them, and for nothing older.
            guard question.kind == .approval ? value == given.previous : given.isOld(value) else {
                if value == nil || given.isOld(value) { try giveBack(given, .page) } else { try forget(given) }
                continue
            }
            // The agent rewrote the question: this answer was to something else.
            guard question.revision == given.row.text("revision") else {
                try giveBack(given, .changed)
                continue
            }
            write.append((given, value, nil))
        }

        // What this look goes by, for the next one to compare with.
        var looked = before
        if !write.isEmpty {
            afterLook?()
            var after = answers
            var done: Set<String> = []
            do {
                try AnswersFile.update(WorkTree.answersFile(folder)) { object in
                    done = []
                    for item in write {
                        // Another answer has come while this was being decided: it is the newer one.
                        guard WorkTree.value(object[item.given.leaf]) == item.expected, let value = item.given.value else { continue }
                        object[item.given.leaf] = try JSONSerialization.jsonObject(with: Data(value.utf8))
                        done.insert(item.given.leaf)
                    }
                    after = object
                    return !done.isEmpty
                }
            } catch {
                // This folder cannot be written to. Its answers wait, and the other trees go on;
                // `seen` stays as it was, so that the next look decides the same.
                look.tree.problems.append(error.localizedDescription)
                return returned
            }
            look.answers = after
            look.tree.take(after)
            for item in write where done.contains(item.given.leaf) {
                looked[item.given.leaf] = item.given.value.map(WorkTree.digest)
                try markWritten(item.given, folder, now, item.mark)
            }
        }
        // Not what the write found: a save of the page that came in between is news for the next
        // look. Taken as seen, the answers it wiped would look cleared by the user.
        if looked != seen { try setSeen(looked, folder) }
        return returned
    }

    /// How long Brow writes an answer again that an old page keeps taking away.
    static let repairFor: TimeInterval = 600

    private func markWritten(_ given: Given, _ folder: String, _ now: Date, _ mark: String?) throws {
        try db.run("UPDATE tree_answer SET written_at=COALESCE(written_at,?)\(mark.map { ", " + $0 } ?? "") WHERE folder=? AND leaf=?",
                   [SQLValue(now), .text(folder), .text(given.leaf)])
    }

    // MARK: - Answering

    /// The user's answer to a leaf. It goes into the tree's file after `pause`, by the next
    /// `refresh`; at once when `pause` is zero.
    public func answer(_ id: String, with reply: Reply, revision: String? = nil, pause: TimeInterval = HarnessStore.pause,
                       now: Date = Date()) throws {
        let (question, folder, source, leaf) = try find(id)
        if let revision, revision != question.revision { throw QuestionError.changed }
        guard let value = WorkTree.value(try WorkTree.fields(for: reply, to: question)) else {
            throw QuestionError.notAnAnswer("The answer is empty.")
        }
        try db.write { db in
            let inFile = WorkTree.value(try AnswersFile.read(WorkTree.answersFile(folder))[leaf])
            // A correction remembers what the file had before the first of Brow's answers, and
            // the ones in between: an old page may put back any of them. Unless the page has an
            // answer of its own by now, or an approval was taken back there: that is a new start.
            var before = inFile
            var earlier: [Given.Earlier] = []
            if let old = try given(in: folder).first(where: { $0.leaf == leaf }),
               old.isWritten && inFile == old.value || (question.kind == .approval ? !old.isWritten && inFile == old.previous : old.isOld(inFile)) {
                before = old.before
                earlier = old.earlier
                if old.isWritten, let value = old.value, let reply = old.row.text("reply") { earlier.append(.init(value: value, reply: reply)) }
            }
            try db.run("""
                INSERT OR REPLACE INTO tree_answer(folder, leaf, source, revision, reply, before, value, written_at, release_at, at, repairs, earlier)
                VALUES(?,?,?,?,?,?,?,NULL,?,?,0,?)
                """, [.text(folder), .text(leaf), .text(source), .text(question.revision), .text(reply.jsonText()),
                      SQLValue(before), .text(value), SQLValue(now.addingTimeInterval(pause)), SQLValue(now),
                      SQLValue(earlier.isEmpty ? nil : earlier.jsonText())])
            try db.run("DELETE FROM draft WHERE ref=?", [.text(question.id)])
        }
        guard pause <= 0 else { return }
        let state = try refresh(now: now)
        // It waits, but whoever asked for "now" has to know that now it did not happen.
        if try given(in: folder).contains(where: { $0.leaf == leaf && !$0.isWritten }),
           let problem = state.trees.first(where: { $0.folder == folder })?.problems.last { throw QuestionError.refused("The answer waits in Brow. " + problem) }
    }

    /// Takes an answer back. While it waits it never was in the file; after that the file gets
    /// the value it had before, as long as the leaf still asks and holds Brow's answer. Under a
    /// correction lies the answer it was to correct: that one stands again.
    @discardableResult
    public func undo(_ id: String, now: Date = Date()) throws -> Bool {
        let (question, folder, _, leaf) = try find(id)
        return try db.write { db in
            guard var given = try self.given(in: folder).first(where: { $0.leaf == leaf }) else { return false }
            if given.isWritten {
                var undone = false
                try AnswersFile.update(WorkTree.answersFile(folder)) { object in
                    undone = WorkTree.value(object[leaf]) == given.value
                    guard undone else { return false }
                    object[leaf] = try given.previous.map { try JSONSerialization.jsonObject(with: Data($0.utf8)) }
                    return true
                }
                guard undone else { return false }
                // The file changed by Brow's hand: that is no sign of a page.
                if var seen = try self.seen(folder) {
                    seen[leaf] = given.previous.map(WorkTree.digest)
                    try setSeen(seen, folder)
                }
            }
            if let last = given.earlier.popLast() {
                try db.run("""
                    UPDATE tree_answer SET value=?, reply=?, earlier=?, written_at=?, repairs=0, repaired_at=NULL WHERE folder=? AND leaf=?
                    """, [.text(last.value), .text(last.reply), SQLValue(given.earlier.isEmpty ? nil : given.earlier.jsonText()), SQLValue(now),
                          .text(folder), .text(leaf)])
            } else {
                try db.run("DELETE FROM tree_answer WHERE folder=? AND leaf=?", [.text(folder), .text(leaf)])
            }
            if let reply = given.reply { try store.setDraft(ReplyDraft(reply), for: question.id, now: now) }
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

    /// When the next answer to a tree is due to go. `HarnessStore.nextMoment` has it as well,
    /// with everything else that needs a clock.
    public func nextMoment() throws -> Date? {
        try db.rows("SELECT MIN(release_at) AS t FROM tree_answer WHERE written_at IS NULL").first?.date("t")
    }

    /// The leaf as its file has it at this moment. One whose file cannot be read now can be answered all
    /// the same; the answer waits until it can.
    private func find(_ id: String) throws -> (question: Question, folder: String, source: String, leaf: String) {
        let id = id.hasPrefix(WorkTree.idPrefix) ? id : WorkTree.idPrefix + id
        for folder in try folders() {
            guard let question = last.read(folder).questions.first(where: { $0.id == id }),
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
