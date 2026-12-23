// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Foundation

/// Everything agents ask and work on as one tree: a project, its directions, and on them the
/// questions and the pieces of work. It is made of the connected trees (`WorkTrees`) and of
/// what sessions said through Brow's own tools (`HarnessStore`).
///
/// Pure data, made in one go from what was read and never changed: two that are equal are
/// drawn the same.
public struct QuestionTree: Sendable, Equatable {
    /// Where a leaf stands, in the order a branch lists them. An answered question keeps its
    /// place among the open ones: it does not run away under the pointer that answered it.
    public enum State: Int, Sendable, CaseIterable {
        case ask, answered, work, todo, later, done, dropped

        var place: Int { self == .answered ? State.ask.rawValue : rawValue }
        /// Out of sight, except where one asks for what is done.
        public var isOver: Bool { self == .done || self == .dropped }
    }

    public struct Leaf: Sendable, Equatable {
        public let state: State
        /// Everything there is to say about it.
        public let item: WorkTree.Item
        /// What to answer, for a leaf that asks.
        public let question: Question?
        /// Whose it is: `Source.id`.
        public let source: String
        /// What was answered.
        public var answer: LeafAnswer?

        public var isCheck: Bool { item.kind == "phone" }
        /// Something for the user, whatever became of it. The rest is the agents' own work.
        public var isAsked: Bool { WorkTree.asking.contains(item.kind) }
    }

    public struct Node: Sendable, Equatable, Identifiable {
        public let id: String
        public let name: String
        public internal(set) var parent: Int?
        public internal(set) var depth = 0
        public internal(set) var children: [Int] = []
        /// nil: a branch.
        public let leaf: Leaf?
        /// The session that works on this branch.
        public internal(set) var session: Session?
        /// Pages and reports that belong to the branch.
        public internal(set) var artifacts: [WorkTree.Artifact] = []
        public internal(set) var tally = Tally()

        public var isBranch: Bool { leaf == nil }

        init(id: String, name: String, parent: Int?, leaf: Leaf? = nil) {
            self.id = id
            self.name = name
            self.parent = parent
            self.leaf = leaf
        }
    }

    /// What lies under a branch, counted once.
    public struct Tally: Sendable, Equatable {
        /// Open, by what they need: the most important ones are in the other two as well.
        public var important = 0
        public var questions = 0
        public var checks = 0
        public var answered = 0
        public var work = 0
        public var todo = 0
        public var later = 0
        public var over = 0
        /// The user's part: what was asked and is not put off, and how much of it is settled.
        public var asked = 0
        public var settled = 0
        /// The agents' part: how many pieces, how many done, and the sum of their percentages.
        public var pieces = 0
        public var finished = 0
        public var percents = 0

        public var open: Int { questions + checks }
        public var leaves: Int { open + answered + work + todo + later + over }
        /// 0 to 100; nil when nothing was asked, or there is no work.
        public var answersPercent: Int? { asked == 0 ? nil : Int((Double(100 * settled) / Double(asked)).rounded()) }
        public var workPercent: Int? { pieces == 0 ? nil : Int((Double(percents) / Double(pieces)).rounded()) }

        mutating func add(_ other: Tally) {
            important += other.important; questions += other.questions; checks += other.checks; answered += other.answered
            work += other.work; todo += other.todo; later += other.later; over += other.over
            asked += other.asked; settled += other.settled
            pieces += other.pieces; finished += other.finished; percents += other.percents
        }

        init() {}

        init(_ leaf: Leaf) {
            switch leaf.state {
            case .ask:
                if leaf.isCheck { checks = 1 } else { questions = 1 }
                if leaf.item.holds { important = 1 }
            case .answered: answered = 1
            case .work: work = 1
            case .todo: todo = 1
            case .later: later = 1
            case .done, .dropped: over = 1
            }
            guard leaf.state != .later, leaf.state != .dropped else { return }
            if leaf.isAsked {
                asked = 1
                settled = leaf.state == .ask ? 0 : 1
            } else if leaf.item.kind != "parked" {
                pieces = 1
                finished = leaf.state == .done ? 1 : 0
                percents = leaf.state == .done ? 100 : leaf.state == .work ? min(100, max(0, leaf.item.percent ?? 0)) : 0
            }
        }
    }

    /// A session as far as the tree shows it. Whoever watches the sessions fills it in.
    public struct Session: Sendable, Equatable, Identifiable {
        public let id: String
        public var name: String
        /// Where it runs: what puts it into a project.
        public var folder: String?
        /// nil: not known.
        public var state: SessionState?
        /// The account's place in Brow's colours; nil: an account Brow does not know.
        public var color: Int?
        /// What it does now, in one line.
        public var doing: String?
        /// Its account is full until then.
        public var fullUntil: Date?

        public init(id: String, name: String, folder: String? = nil, state: SessionState? = nil, color: Int? = nil,
                    doing: String? = nil, fullUntil: Date? = nil) {
            self.id = id
            self.name = name
            self.folder = folder
            self.state = state
            self.color = color
            self.doing = doing
            self.fullUntil = fullUntil
        }
    }

    public struct Project: Sendable, Equatable {
        public let name: String
        public let folder: String
        public init(name: String, folder: String) {
            self.name = name
            self.folder = folder
        }
    }

    /// Who a leaf comes from: a connected tree's source, or a session that asked through Brow.
    public struct Source: Sendable, Equatable, Identifiable {
        public let id: String
        public let name: String
        /// When it was last published, in its own words.
        public let updated: String?
        /// The build it asks to try things in.
        public var build: String?
    }

    /// The root first. Every branch before what is under it.
    public private(set) var nodes: [Node] = []
    public private(set) var sources: [Source] = []
    public private(set) var threads: [WorkTree.Thread] = []
    /// What could not be read, in words for the user.
    public private(set) var problems: [String] = []
    /// Some of it is from files that cannot be read now: it is what they said before (`WorkTree.stale`).
    public private(set) var isPartlyOld = false
    private var places: [String: Int] = [:]

    public static let rootID = "root"
    public var root: Node { nodes[0] }
    /// No leaf in it.
    public var isEmpty: Bool { nodes[0].tally.leaves == 0 }
    public func index(of id: String) -> Int? { places[id] }
    public func node(_ id: String) -> Node? { places[id].map { nodes[$0] } }

    /// From the branch under the root down to `index` itself.
    public func path(to index: Int) -> [Int] {
        var path: [Int] = []
        var next: Int? = index
        while let node = next, node != 0 {
            path.append(node)
            next = nodes[node].parent
        }
        return path.reversed()
    }

    /// Every leaf under a branch (or the leaf itself), from the top down.
    public func leaves(under index: Int) -> [Int] {
        var found: [Int] = []
        var stack = [index]
        while let next = stack.popLast() {
            if nodes[next].leaf != nil { found.append(next) } else { stack.append(contentsOf: nodes[next].children.reversed()) }
        }
        return found
    }

    // MARK: - Making it

    /// What it is made of, as it was read.
    public struct Parts: Sendable, Equatable {
        public var trees: [WorkTree]
        /// Questions asked through Brow, open and answered.
        public var questions: [Question]
        /// What the answered ones were answered, by their ids.
        public var answers: [String: LeafAnswer]
        public var progress: [HarnessStore.Progress]
        public var sessions: [Session]
        public var projects: [Project]

        public init(trees: [WorkTree] = [], questions: [Question] = [], answers: [String: LeafAnswer] = [:], progress: [HarnessStore.Progress] = [],
                    sessions: [Session] = [], projects: [Project] = []) {
            self.trees = trees
            self.questions = questions
            self.answers = answers
            self.progress = progress
            self.sessions = sessions
            self.projects = projects
        }
    }

    /// No projects, no leaves.
    public init() { self.init(Parts()) }

    public init(_ parts: Parts, now: Date = Date()) {
        var growing = Growing(parts: parts, now: now)
        growing.grow()
        nodes = growing.nodes
        sources = growing.sources
        threads = parts.trees.flatMap(\.threads)
        problems = parts.trees.flatMap(\.problems)
        isPartlyOld = parts.trees.contains { !$0.stale.isEmpty }
        settle()
    }

    /// The order of the children, depths and counts, once everything hangs in its place.
    private mutating func settle() {
        // One project needs no level of its own: the root is that project.
        if nodes[0].children.count == 1 {
            let only = nodes[0].children[0]
            var root = Node(id: Self.rootID, name: nodes[only].name, parent: nil)
            root.children = nodes[only].children
            root.artifacts = nodes[only].artifacts
            root.session = nodes[only].session
            nodes[0] = root
            for child in root.children { nodes[child].parent = 0 }
            nodes[only].children = []
            nodes[only].parent = nil
        }
        // Again in the order it is read in, without what no longer hangs on it.
        var ordered: [Node] = []
        var stack: [(old: Int, parent: Int?)] = [(0, nil)]
        while let (old, parent) = stack.popLast() {
            var node = nodes[old]
            let children = node.children.enumerated().sorted { a, b in
                (rank(a.element), a.offset) < (rank(b.element), b.offset)
            }.map(\.element)
            node.parent = parent
            node.depth = parent.map { ordered[$0].depth + 1 } ?? 0
            node.children = []
            node.tally = node.leaf.map(Tally.init) ?? Tally()
            let index = ordered.count
            places[node.id] = index
            ordered.append(node)
            if let parent { ordered[parent].children.append(index) }
            for child in children.reversed() { stack.append((child, index)) }
        }
        for index in ordered.indices.reversed() {
            if let parent = ordered[index].parent { ordered[parent].tally.add(ordered[index].tally) }
        }
        nodes = ordered
    }

    /// Branches first, as they were named; then the leaves by their state.
    private func rank(_ index: Int) -> Int { nodes[index].leaf.map { 1 + $0.state.place } ?? 0 }

    private struct Growing {
        let parts: Parts
        let now: Date
        var nodes = [Node(id: rootID, name: "All projects", parent: nil)]
        var sources: [Source] = []
        private var branches: [String: Int] = [:]
        private var sessions: [String: Session]
        private let projects: [Project]

        init(parts: Parts, now: Date) {
            self.parts = parts
            self.now = now
            sessions = Dictionary(parts.sessions.map { ($0.id, $0) }) { first, _ in first }
            // The longest folder first: a project inside another one is itself.
            projects = parts.projects.map { Project(name: $0.name, folder: Self.plain($0.folder)) }.sorted { $0.folder.count > $1.folder.count }
        }

        mutating func grow() {
            for tree in parts.trees { grow(tree) }
            var given: Set<String> = []
            for question in parts.questions where question.state != .withdrawn {
                let state: State = question.state == .answered ? .answered : (question.laterUntil ?? .distantPast) > now ? .later : .ask
                let item = WorkTree.Item(question)
                hang(question.id, item, state, question, session: question.session, topic: question.topic, &given)
            }
            for piece in parts.progress {
                let state: State = piece.done ? .done : piece.percent == 0 ? .todo : .work
                hang("say/\(piece.session ?? "")/\(piece.key)", WorkTree.Item(piece), state, nil, session: piece.session, topic: piece.topic, &given)
            }
        }

        // MARK: Connected trees

        private mutating func grow(_ tree: WorkTree) {
            let keepers = Dictionary(tree.sources.compactMap { source in source.session.map { (source.name, $0) } }) { first, _ in first }
            let home = project(of: tree.folder, orOf: tree.sources.lazy.compactMap(\.session).first)
            for source in tree.sources { sources.append(Source(id: id(of: source.name, in: tree), name: source.title, updated: source.updated, build: source.build?.number)) }
            var own: [String: Int] = [:]
            var keeps: [Int: String] = [:]
            for branch in tree.branches {
                let parent = own[(branch.path as NSString).deletingLastPathComponent]
                let index = add(Node(id: Self.branchID(branch.path, in: tree.folder), name: branch.name, parent: parent ?? home))
                own[branch.path] = index
                keeps[index] = branch.source
                // On the source's own topmost branches only: under them it says nothing new.
                if parent.flatMap({ keeps[$0] }) != branch.source, let keeper = keepers[branch.source] { nodes[index].session = session(keeper) }
            }
            for artifact in tree.artifacts {
                for path in artifact.branches { if let index = own[path] { nodes[index].artifacts.append(artifact) } }
            }
            let asked = Dictionary(tree.questions.map { ($0.id, $0) }) { first, _ in first }
            for item in tree.leaves {
                let id = WorkTree.idPrefix + item.id
                let question = asked[id]
                let state: State
                switch item.state {
                case "ask": state = question?.state == .answered ? .answered : (question?.laterUntil ?? .distantPast) > now ? .later : .ask
                case "work": state = .work
                case "todo": state = .todo
                case "later": state = .later
                case "drop": state = .dropped
                default: state = .done
                }
                add(Node(id: id, name: item.title, parent: own[item.branch] ?? home,
                         leaf: Leaf(state: state, item: item, question: question, source: self.id(of: item.source, in: tree), answer: tree.answers[id])))
            }
        }

        private func id(of source: String, in tree: WorkTree) -> String { tree.folder + "/" + source }

        // MARK: Brow's own

        /// Under its direction; without one, under its session.
        private mutating func hang(_ id: String, _ item: WorkTree.Item, _ state: State, _ question: Question?, session name: String?,
                                   topic: String?, _ given: inout Set<String>) {
            let session = name.map { self.session($0) }
            let home = project(of: session?.folder, orOf: nil)
            let branch: Int
            if let topic, !isBlank(topic) {
                branch = self.branch("topic/\(nodes[home].id)/\(topic.lowercased())", name: topic, under: home)
            } else if let session {
                branch = self.branch("session/\(session.id)", name: session.name, under: home)
            } else { branch = home }
            if branch != home, let session, comesBefore(session, nodes[branch].session) { nodes[branch].session = session }
            let source = "session/" + (name ?? "")
            if let session, given.insert(source).inserted { sources.append(Source(id: source, name: session.name, updated: nil)) }
            add(Node(id: id, name: item.title, parent: branch, leaf: Leaf(state: state, item: item, question: question, source: source, answer: parts.answers[id])))
        }

        /// Of several sessions on one branch the one that matters now is named.
        private func comesBefore(_ session: Session, _ other: Session?) -> Bool {
            guard let other else { return true }
            return (session.state?.rank ?? 9) < (other.state?.rank ?? 9)
        }

        private func session(_ id: String) -> Session { sessions[id] ?? Session(id: id, name: String(id.prefix(8))) }

        // MARK: Places

        private mutating func project(of folder: String?, orOf keeper: String?) -> Int {
            if let known = known(folder) ?? known(keeper.flatMap { sessions[$0]?.folder }) {
                return branch("project/" + known.folder, name: known.name, under: 0)
            }
            guard let folder = folder.map(Self.plain) else { return branch("project/", name: "Elsewhere", under: 0) }
            // Nobody named this one. A tree lies in a folder inside of what it is about.
            var path = folder
            while ["tree", "artifacts", "docs", "pages"].contains((path as NSString).lastPathComponent.lowercased()) {
                path = (path as NSString).deletingLastPathComponent
            }
            return branch("project/" + path, name: (path as NSString).lastPathComponent, under: 0)
        }

        private func known(_ folder: String?) -> Project? {
            guard let folder = folder.map(Self.plain) else { return nil }
            return projects.first { folder == $0.folder || folder.hasPrefix($0.folder + "/") }
        }

        private mutating func branch(_ id: String, name: String, under parent: Int) -> Int {
            branches[id] ?? add(Node(id: id, name: name, parent: parent))
        }

        @discardableResult
        private mutating func add(_ node: Node) -> Int {
            let index = nodes.count
            nodes.append(node)
            if let parent = node.parent { nodes[parent].children.append(index) }
            if node.isBranch { branches[node.id] = index }
            return index
        }

        private static func plain(_ folder: String) -> String {
            var path = expandTilde(folder)
            while path.count > 1, path.hasSuffix("/") { path.removeLast() }
            return path
        }

        private static func branchID(_ path: String, in folder: String) -> String { "branch/\(folder)#\(path)" }
    }
}

extension WorkTree.Item {
    /// A question asked through Brow, in the words of a connected tree.
    init(_ question: Question) {
        let kind: String
        switch question.kind {
        case .choice: kind = "decide"
        case .check: kind = "phone"
        case .approval: kind = "go"
        case .reading: kind = "read"
        }
        self.init(id: question.id, source: "", branch: "", title: question.title, state: "ask", kind: kind, percent: nil, who: nil, due: nil,
                  note: nil)
        holds = question.holds
        minutes = question.minutes
        build = question.build
        about = question.why
        steps = question.steps
        expect = question.expect
        advice = question.advice ?? (question.parts.count == 1 ? question.parts[0].adviceText : nil)
        silent = question.silent ?? question.defaultDo
        known = question.known
        links = question.links
        asks = true
    }

    /// What a session says about its work.
    init(_ piece: HarnessStore.Progress) {
        self.init(id: piece.key, source: "", branch: "", title: piece.title, state: piece.done ? "done" : "work", kind: "task",
                  percent: piece.percent, who: nil, due: nil, note: piece.note)
    }
}

// MARK: - Filters

extension QuestionTree {
    /// Which leaves are meant. The others stay where they are, pale.
    public enum Filter: Hashable, Sendable, Codable {
        case important, forYou, checks, questions
        case inWork, queued, later, answered, done
        case thread(String)
        case source(String)
        case artifacts

        public func matches(_ leaf: Leaf) -> Bool {
            switch self {
            case .important: return leaf.state == .ask && leaf.item.holds
            case .forYou: return leaf.state == .ask
            case .checks: return leaf.state == .ask && leaf.isCheck
            case .questions: return leaf.state == .ask && !leaf.isCheck
            case .inWork: return leaf.state == .work
            case .queued: return leaf.state == .todo
            case .later: return leaf.state == .later
            case .answered: return leaf.state == .answered
            case .done: return leaf.state.isOver
            case .thread(let id): return !leaf.state.isOver && leaf.item.threads.contains(id)
            case .source(let id): return !leaf.state.isOver && leaf.source == id
            case .artifacts: return !leaf.state.isOver && !leaf.item.links.isEmpty
            }
        }

        /// What is done is in sight only when it is asked for.
        public static func shows(_ leaf: Leaf, under filter: Filter?) -> Bool { filter == .done || !leaf.state.isOver }
    }

    /// How much there is to see under it: leaves, and for artifacts those of the branches too. 0: a filter
    /// that shows nothing.
    public func count(_ filter: Filter) -> Int {
        nodes.reduce(0) { $0 + ($1.leaf.map(filter.matches) == true ? 1 : 0) + (filter == .artifacts ? $1.artifacts.count : 0) }
    }

    /// The nodes in sight under `filter`, and those it means: a branch with all that leads to them.
    public func sight(under filter: Filter?) -> (shown: [Bool], lit: [Bool]) {
        var shown = [Bool](repeating: false, count: nodes.count)
        var lit = [Bool](repeating: filter == nil, count: nodes.count)
        for index in nodes.indices.reversed() {
            let node = nodes[index]
            if let leaf = node.leaf {
                shown[index] = Filter.shows(leaf, under: filter)
                if let filter { lit[index] = shown[index] && filter.matches(leaf) }
            } else if filter == .artifacts, !node.artifacts.isEmpty { (shown[index], lit[index]) = (true, true) }
            if let parent = node.parent {
                if shown[index] { shown[parent] = true }
                if lit[index] { lit[parent] = true }
            }
        }
        shown[0] = true
        return (shown, lit)
    }

    /// The question to go on with after `id`: the next one down the tree, then from the top.
    public func nextOpen(after id: String?, under filter: Filter? = nil) -> String? {
        let open = nodes.indices.filter { index in
            guard let leaf = nodes[index].leaf, leaf.state == .ask else { return false }
            return filter?.matches(leaf) ?? true
        }
        let start = id.flatMap(index(of:)) ?? -1
        return (open.first { $0 > start } ?? open.first { $0 != start }).map { nodes[$0].id }
    }

    /// Nodes with `words` in their name, and after them those with it anywhere in their text.
    public func search(_ words: String) -> [Int] {
        let words = words.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty else { return [] }
        func has(_ text: String?) -> Bool {
            text?.range(of: words, options: [.caseInsensitive, .diacriticInsensitive]) != nil
        }
        var named: [Int] = []
        var told: [Int] = []
        for index in nodes.indices.dropFirst() {
            let node = nodes[index]
            if has(node.name) { named.append(index); continue }
            guard let leaf = node.leaf else {
                if has(node.session?.name) || node.artifacts.contains(where: { has($0.name) }) { told.append(index) }
                continue
            }
            let item = leaf.item
            let isTold = [item.about, item.expect, item.advice, item.silent, item.known, item.note, item.who].contains(where: has)
                || item.steps.contains(where: has) || item.asked.contains(where: has) || item.links.contains { has($0.name) }
                || leaf.question?.parts.contains { has($0.title) || has($0.adviceText) || $0.options.contains { has($0.text) } } == true
            if isTold { told.append(index) }
        }
        return named + told
    }
}
