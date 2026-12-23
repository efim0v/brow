// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import CryptoKit
import Foundation

/// A folder in which sessions publish what they work on and ask, with a tool of their own and
/// a page to answer on (contract version 1): `sources/<source>.json`, one file per session,
/// written by their tool; and `../checklist/answers/answers.json`, one object with every
/// answer by the leaf's id, written by the page.
///
/// Brow reads the sources and never writes them. This is the reading half; `WorkTrees`
/// writes answers.
public struct WorkTree: Sendable, Equatable {
    public struct Branch: Sendable, Equatable {
        public let path: String
        public let name: String
        public let source: String
    }

    /// Something that goes through several branches: a build, a way to a release. By its id.
    public struct Thread: Sendable, Equatable, Identifiable {
        public let id: String
        public let name: String
    }

    /// A page, a drawing or a report, and the branches it belongs to.
    public struct Artifact: Sendable, Equatable, Identifiable {
        public let id: String
        public let name: String
        public let url: String
        public let branches: [String]
        public let source: String
    }

    /// A leaf with everything its session published about it.
    public struct Item: Sendable, Equatable, Identifiable {
        public let id: String
        public let source: String
        public let branch: String
        public let title: String
        /// "todo", "work", "later", "done" or "drop", and "ask" is a question instead.
        public let state: String
        public let kind: String
        public let percent: Int?
        public let who: String?
        public let due: String?
        public let note: String?
        /// The session says that everything else hangs on it.
        public var holds = false
        public var threads: [String] = []
        public var minutes: Int?
        public var build: String?
        public var about: String?
        public var steps: [String] = []
        public var expect: String?
        public var advice: String?
        /// What it asked, for a leaf that is past asking.
        public var asked: [String] = []
        public var silent: String?
        public var known: String?
        public var links: [Question.Link] = []
        /// It waits for the user, or did until they answered: `questions` has it too.
        public var asks = false
    }

    /// The build of an app the user is asked to try things in.
    public struct Build: Sendable, Equatable {
        public let number: String
        public let mode: String?
        /// In the words of whoever published it.
        public let when: String?
    }

    public struct Source: Sendable, Equatable {
        public let name: String
        public let title: String
        /// In the words of whoever published it.
        public let updated: String?
        /// The same for the same content, whenever it was published.
        public let hash: String
        /// The session that keeps it, when `WorkTrees` knows.
        public var session: String?
        public var build: Build?
    }

    public var folder: String
    public var sources: [Source] = []
    public var branches: [Branch] = []
    /// Every leaf that asks, answered ones too: `state` tells them apart.
    public var questions: [Question] = []
    /// Every leaf there is, in the order of the files.
    public var leaves: [Item] = []
    public var threads: [Thread] = []
    public var artifacts: [Artifact] = []
    /// The leaves that ask nothing now: work under way or in line, something put aside, or done.
    public var items: [Item] { leaves.filter { !$0.asks } }
    /// What the user has answered to the leaves that ask, by the question's id: on the page or
    /// here.
    public var answers: [String: LeafAnswer] = [:]
    /// Files that could not be read, in words for the user.
    public var problems: [String] = []
    /// Sources whose file cannot be read now: what is here of them is what it said when it could.
    public var stale: Set<String> = []

    static let contract = 1

    static func sourcesFolder(_ folder: String) -> String { folder + "/sources" }
    static func answersFile(_ folder: String) -> String { (folder as NSString).deletingLastPathComponent + "/checklist/answers/answers.json" }

    /// How far two kinds of leaves have got, as the page counts it: nil when there are none.
    /// What was put aside or dropped is in neither.
    public func answered(in branch: String? = nil) -> (done: Int, of: Int)? {
        let own = questions.filter { Self.isUnder($0.branch, branch) }
        let closed = items.filter { Self.asking.contains($0.kind) && !["later", "drop"].contains($0.state) && Self.isUnder($0.branch, branch) }
        let all = own.count + closed.count
        return all == 0 ? nil : (closed.count + own.filter { $0.state == .answered }.count, all)
    }

    public func work(in branch: String? = nil) -> (percent: Int, done: Int, of: Int)? {
        let own = items.filter {
            !Self.asking.contains($0.kind) && $0.kind != "parked" && !["later", "drop"].contains($0.state) && Self.isUnder($0.branch, branch)
        }
        guard !own.isEmpty else { return nil }
        let sum = own.reduce(0) { $0 + ($1.state == "done" ? 100 : $1.state == "work" ? $1.percent ?? 0 : 0) }
        return (Int((Double(sum) / Double(own.count)).rounded()), own.filter { $0.state == "done" }.count, own.count)
    }

    static let asking: Set<String> = ["decide", "phone", "go", "read"]

    private static func isUnder(_ path: String?, _ branch: String?) -> Bool {
        guard let branch, let path else { return branch == nil }
        return path == branch || path.hasPrefix(branch + "/")
    }

    // MARK: - Reading

    /// Reads the folder as it is now. A file that does not follow the contract is left out and
    /// named; the others are read.
    static func read(folder: String, answers: [String: Any]) -> WorkTree {
        var none: [String: Data] = [:]
        return read(folder: folder, answers: answers, last: &none)
    }

    /// The same for somebody who reads it again and again. `last`: each file as it was when it could
    /// be read; that stands in for one that cannot, until it is whole again or gone.
    static func read(folder: String, answers: [String: Any], last: inout [String: Data]) -> WorkTree {
        var tree = WorkTree(folder: folder)
        let dir = sourcesFolder(folder)
        guard let listed = try? FileManager.default.contentsOfDirectory(atPath: dir) else {
            tree.problems = ["\(dir) cannot be read."]
            return tree
        }
        var files: [(name: String, object: [String: Any])] = []
        let known = last
        last = [:]
        for file in listed.sorted() where file.hasSuffix(".json") && !file.hasPrefix(".") {
            let name = String(file.dropLast(".json".count))
            let data = FileManager.default.contents(atPath: dir + "/" + file)
            let object = data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            let problem: String
            if let object, let data {
                if object["contract"] as? Int != contract { problem = "\(file) follows another contract than \(contract)." }
                else if object["source"] as? String != name { problem = "\(file) names another source than its own." }
                else {
                    files.append((name, object))
                    last[name] = data
                    continue
                }
            } else { problem = "\(file) is not JSON." }
            tree.problems.append(problem)
            if let before = known[name], let object = (try? JSONSerialization.jsonObject(with: before)) as? [String: Any] {
                files.append((name, object))
                last[name] = before
                tree.stale.insert(name)
            }
        }
        var names: [String: String] = [:]
        for (source, object) in files {
            var content = object
            content["updated"] = nil
            var entry = Source(name: source, title: object["title"] as? String ?? source, updated: object["updated"] as? String,
                               hash: digest(canonical(content) ?? ""))
            if let build = object["build"] as? [String: Any], let number = text(build["n"]) {
                entry.build = Build(number: number, mode: text(build["mode"]), when: text(build["when"]))
            }
            tree.sources.append(entry)
            for branch in object["branches"] as? [[String: Any]] ?? [] {
                guard let path = branch["path"] as? String, names[path] == nil else { continue }
                names[path] = branch["name"] as? String ?? path
                tree.branches.append(Branch(path: path, name: names[path]!, source: source))
            }
            for thread in object["threads"] as? [[String: Any]] ?? [] {
                guard let id = thread["id"] as? String else { continue }
                tree.threads.append(Thread(id: id, name: thread["name"] as? String ?? id))
            }
            for artifact in object["artifacts"] as? [[String: Any]] ?? [] {
                guard let id = artifact["id"] as? String, let url = artifact["url"] as? String, isPage(url) else { continue }
                tree.artifacts.append(Artifact(id: id, name: artifact["name"] as? String ?? url, url: url,
                                               branches: artifact["on"] as? [String] ?? [], source: source))
            }
        }
        var ids: Set<String> = []
        for (source, object) in files {
            // Said once: an agent that leaves a field out leaves it out everywhere.
            var unread = 0
            for leaf in object["leaves"] as? [[String: Any]] ?? [] {
                guard let id = leaf["id"] as? String, let title = leaf["title"] as? String, let kind = leaf["kind"] as? String,
                      let state = leaf["state"] as? String, let path = leaf["path"] as? String else {
                    unread += 1
                    continue
                }
                guard ids.insert(id).inserted else {
                    tree.problems.append("\(source).json repeats the id \(id).")
                    continue
                }
                var item = item(leaf, id: id, source: source, branch: path, title: title, state: state, kind: kind)
                if state == "ask", var question = question(leaf, id: id, title: title, kind: kind, folder: folder, source: source) {
                    question.branch = path
                    let steps = path.split(separator: "/")
                    question.topic = (1...max(1, steps.count)).map { count in
                        let path = steps.prefix(count).joined(separator: "/")
                        return names[path] ?? path
                    }.joined(separator: Question.pathSeparator)
                    tree.questions.append(question)
                    item.asks = true
                }
                tree.leaves.append(item)
            }
            if unread > 0 {
                let what = unread == 1 ? "a leaf" : "\(unread) leaves"
                tree.problems.append("\(source).json has \(what) without an id, a path, a title, a kind or a state.")
            }
        }
        tree.take(answers)
        return tree
    }

    /// Which of its questions have been answered, and how, by what the answers file holds.
    mutating func take(_ answers: [String: Any]) {
        self.answers = [:]
        for index in questions.indices {
            let given = LeafAnswer(answers[Self.leaf(of: questions[index].id)], to: questions[index])
            questions[index].state = given == nil ? .open : .answered
            self.answers[questions[index].id] = given
        }
    }

    /// The leaf's own id, out of its question's.
    static func leaf(of id: String) -> String { id.hasPrefix(idPrefix) ? String(id.dropFirst(idPrefix.count)) : id }

    private static func item(_ leaf: [String: Any], id: String, source: String, branch: String, title: String, state: String,
                             kind: String) -> Item {
        var item = Item(id: id, source: source, branch: branch, title: title, state: state, kind: kind, percent: leaf["progress"] as? Int,
                        who: leaf["agent"] as? String, due: leaf["eta"] as? String, note: text(leaf["note"]))
        item.holds = leaf["top"] as? Bool ?? false
        item.threads = leaf["threads"] as? [String] ?? []
        item.minutes = leaf["minutes"] as? Int
        item.build = text(leaf["build"])
        item.about = text(leaf["summary"])
        item.steps = lines(leaf["steps"])
        item.expect = text(leaf["expect"])
        item.advice = text(leaf["recommend"])
        item.asked = several(leaf["questions"]).map(\.title)
        item.silent = text(leaf["silent"])
        item.known = text(leaf["known"])
        item.links = links(leaf["links"])
        return item
    }

    private static func lines(_ value: Any?) -> [String] { (value as? [String]) ?? text(value).map { [$0] } ?? [] }

    private static func links(_ value: Any?) -> [Question.Link] {
        (value as? [[String]] ?? []).filter { $0.count == 2 && isPage($0[1]) }.map { Question.Link(name: $0[0], url: $0[1]) }
    }

    /// The contract knows only pages: an address that opens something else is not offered.
    private static func isPage(_ url: String) -> Bool {
        URL(string: url).map { ["http", "https"].contains($0.scheme?.lowercased()) && $0.host != nil } ?? false
    }

    /// Several questions in one leaf: plain words, or with a recommendation each.
    private static func several(_ value: Any?) -> [(title: String, advice: String?)] {
        (value as? [Any] ?? []).compactMap { item in
            if let text = item as? String { return (text, nil) }
            guard let object = item as? [String: Any], let text = object["q"] as? String else { return nil }
            return (text, Self.text(object["rec"]))
        }
    }

    static func text(_ value: Any?) -> String? {
        if let text = value as? String { return text.isEmpty ? nil : text }
        if let texts = value as? [String] { return texts.isEmpty ? nil : texts.joined(separator: "\n") }
        return nil
    }

    static func question(_ leaf: [String: Any], id: String, title: String, kind: String, folder: String, source: String) -> Question? {
        let ours: Question.Kind
        switch kind {
        case "phone": ours = .check
        case "go": ours = .approval
        case "read": ours = .reading
        case "decide": ours = .choice
        default: return nil
        }
        let advice = text(leaf["recommend"])
        let several = several(leaf["questions"])
        let options = (leaf["options"] as? [String] ?? []).enumerated().map { Question.Option(key: String($0.offset + 1), text: $0.element) }
        var parts: [Question.Part] = []
        // The page's own order: a check is a check whatever else it has, then several
        // questions, then options.
        if ours != .check {
            if !several.isEmpty {
                parts = several.map { Question.Part(title: $0.title, advice: $0.advice.map(Question.Advice.text)) }
            } else if !options.isEmpty || ours == .choice {
                parts = [Question.Part(options: options, advice: advice.map(Question.Advice.text))]
            }
        }
        var question = Question(id: idPrefix + id, origin: .tree(folder: folder, source: source, leaf: id), kind: ours, title: title,
                                parts: parts, revision: "")
        question.why = text(leaf["summary"])
        if several.contains(where: { $0.advice != nil }) { question.adviceBeside = advice } else { question.advice = advice }
        question.steps = lines(leaf["steps"])
        question.expect = text(leaf["expect"])
        question.build = text(leaf["build"])
        question.links = links(leaf["links"])
        question.holds = leaf["top"] as? Bool ?? false
        question.minutes = leaf["minutes"] as? Int
        question.silent = text(leaf["silent"])
        question.known = text(leaf["known"])
        question.note = text(leaf["note"])
        question.revision = digest(question.content)
        return question
    }

    static let idPrefix = "tree/"

    static func digest(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - Answers as the file holds them

    /// One leaf's answer as one text, the same for the same answer; nil when there is none. An
    /// entry whose fields are all empty is none: the page and the tool read it so too.
    static func value(_ answer: Any?) -> String? {
        guard let answer = answer as? [String: Any] else { return nil }
        let filled = answer.filter { _, value in
            if value is NSNull { return false }
            if let text = value as? String { return !text.isEmpty }
            if let number = value as? NSNumber { return number.doubleValue != 0 }
            return true
        }
        return filled.isEmpty ? nil : canonical(filled)
    }

    static func canonical(_ value: Any) -> String? {
        (try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .withoutEscapingSlashes])).map { String(decoding: $0, as: UTF8.self) }
    }

    /// The fields the page would have written for the same answer.
    static func fields(for reply: Reply, to question: Question) throws -> [String: Any] {
        _ = try reply.words(for: question)
        var out: [String: Any] = [:]
        var texts: [String] = []
        switch reply.verdict {
        case .works: out["status"] = "ok"
        case .doesNotWork: out["status"] = "bad"
        case .yes: out["opt"] = "yes"
        case .no: out["opt"] = "no"
        case .noChanges: out["opt"] = "ok"
        case .hasChanges: out["opt"] = "edits"
        case .notNeeded: texts.append(Reply.Verdict.notNeeded.plain)
        case .picks(let picks):
            // Several questions, or one of them: the page numbers them as soon as they are
            // `questions`, and then each has a title.
            let numbered = question.parts.contains { $0.title != nil }
            for (index, pick) in picks.enumerated() {
                switch pick {
                case .option(let key): out["opt"] = key
                case .text(let text):
                    if numbered { out["q\(index + 1)"] = text } else { texts.append(text) }
                case .advised:
                    if numbered, question.parts[index].advice != nil { out["r\(index + 1)"] = true } else { out["rec"] = true }
                }
            }
        }
        if let note = reply.note, !isBlank(note) { texts.append(note) }
        if !texts.isEmpty { out["text"] = texts.joined(separator: "\n") }
        return out
    }
}
