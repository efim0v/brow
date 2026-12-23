// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import AppKit
import Combine
import GroveCore

/// How the user left the tree: what is folded, where they looked and how wide the side panel is.
/// Kept from launch to launch beside the questions themselves.
struct TreeMemory: Codable, Equatable, Sendable {
    /// nil: never looked at. Then the root and its branches are open, and all of it in sight.
    var open: Set<String>?
    var camera: TreeCamera?
    var panelWidth: CGFloat?

    static func file(in folder: HarnessFolder) -> URL { folder.root.appendingPathComponent("tree-view.json") }

    static func read(_ file: URL) -> TreeMemory {
        (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(TreeMemory.self, from: $0) } ?? TreeMemory()
    }

    func write(_ file: URL) {
        guard let data = try? JSONEncoder().encode(self) else { return }
        try? PrivateFile.write(data, to: file)
    }
}

extension QuestionTree.Parts {
    /// The same with these questions answered.
    func answering(_ ids: Set<String>) -> QuestionTree.Parts {
        guard !ids.isEmpty else { return self }
        var parts = self
        for index in parts.questions.indices where ids.contains(parts.questions[index].id) { parts.questions[index].state = .answered }
        for tree in parts.trees.indices {
            for index in parts.trees[tree].questions.indices where ids.contains(parts.trees[tree].questions[index].id) { parts.trees[tree].questions[index].state = .answered }
        }
        return parts
    }
}

/// What the canvas is told to do.
enum TreeMove {
    /// The nodes to their places. `keeps`: this node stays where it is on the screen meanwhile.
    case nodes(keeps: Int?)
    /// Another tree, or the same one with other words in it. `before`: a node's earlier index.
    case scene(before: [Int?], gone: [Int])
    case select
    /// This node in sight, with what is open under it where there is room.
    case show(Int)
    /// To where a page of the tree begins (`TreeCamera.opening`).
    case opening
    case whole
    case zoom(by: CGFloat)
}

/// The canvas as its model sees it.
@MainActor
protocol TreeCanvas: AnyObject {
    func perform(_ move: TreeMove)
    /// nil: it has not been on the screen yet.
    var camera: TreeCamera? { get }
}

/// The tree page's state: which tree, what is open, chosen, filtered and searched. The canvas
/// draws it and hands back what the pointer did; the views around it look at it.
@MainActor
final class TreeCanvasModel: ObservableObject {
    typealias Filter = QuestionTree.Filter

    @Published private(set) var tree = QuestionTree()
    @Published private(set) var layout = TreeLayout()
    @Published private(set) var filter: Filter?
    /// The node the side panel is about.
    @Published private(set) var selected: String?
    /// The answered question in the side panel whose answer is to be another one.
    @Published private(set) var changing: String?
    /// When it was chosen, in seconds of uptime: ↩ answers nothing that was not read yet.
    private(set) var chosenAt: TimeInterval = 0
    /// The filters with how many leaves each means, as the row above the canvas shows them.
    @Published private(set) var groups: [FilterGroup] = []
    @Published private(set) var isSearching = false
    /// Goes up with each ⌘F: the field takes the keys, and what is in it is selected.
    @Published private(set) var searchRequest = 0
    /// By their ids: the tree may change while they are looked at.
    @Published private(set) var found: [String] = []
    /// Which of those found is in front.
    @Published private(set) var hit = 0
    @Published private(set) var panelWidth = TreeCanvasModel.usualPanelWidth
    /// The card with what could not be read is open.
    @Published var showsProblems = false
    /// False until the first tree is there.
    @Published private(set) var isReady = false
    var words = "" { didSet { if words != oldValue { search(flies: true) } } }

    /// Which nodes are open, by their ids: those of trees that are not there now too.
    private(set) var open: Set<String> = [QuestionTree.rootID]
    /// What was open before a filter opened its own way.
    private var openBefore: Set<String>?
    private(set) var scene: TreeRenderer.Scene?
    weak var canvas: (any TreeCanvas)?
    /// Where one looked last, under a filter too: the canvas's view is made again on every way back to
    /// the page, and goes on from here.
    private(set) var camera: TreeCamera?
    /// Opens a session's page.
    var onSession: (String) -> Void = { _ in }

    private let file: URL?
    private(set) var memory: TreeMemory
    private var parts = QuestionTree.Parts()
    private var answered: Set<String> = []
    private var loading = 0
    private var asked: String?
    private var saving: Task<Void, Never>?

    static let usualPanelWidth: CGFloat = 460
    static let panelWidths: ClosedRange<CGFloat> = 320...820

    /// `file`: where the way it was left is kept; nil: nowhere.
    init(file: URL? = nil) {
        self.file = file
        memory = file.map(TreeMemory.read) ?? TreeMemory()
        if let open = memory.open { self.open = open }
        camera = memory.camera
        panelWidth = memory.panelWidth ?? Self.usualPanelWidth
        TreeRenderer.prepare()
    }

    // MARK: - The tree

    /// Takes what was read from the store. The tree, its text and its letters are made on a queue of their
    /// own; when it says the same as before nothing happens at all. `closing`: questions whose answers
    /// are on their way to the store, and which it still calls open.
    func load(_ parts: QuestionTree.Parts, closing: Set<String> = [], now: Date = Date()) {
        self.parts = parts
        answered.formIntersection(closing)
        let parts = parts.answering(answered)
        loading += 1
        let number = loading
        let (current, scene, scale) = (tree, scene, pageScale)
        let isFirst = !isReady
        TreeRenderer.workshop.async {
            let tree = QuestionTree(parts, now: now)
            guard isFirst || tree != current else { return }
            let next = TreeRenderer.shared?.scene(of: tree, after: scene, scale: scale, now: now)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard number == self.loading else { return }
                    self.take(tree, next)
                }
            }
        }
    }

    /// The same at once: for a render, and a test.
    func loadNow(_ parts: QuestionTree.Parts, now: Date) { loadNow(QuestionTree(parts, now: now), now: now) }

    func loadNow(_ tree: QuestionTree, now: Date = Date()) {
        loading += 1
        let (scene, scale) = (scene, pageScale)
        take(tree, TreeRenderer.workshop.sync { TreeRenderer.shared?.scene(of: tree, after: scene, scale: scale, now: now) })
    }

    private var pageScale: CGFloat { scene?.page.scale ?? 2 }

    /// The question was answered on this page: its node says so now, and the next one opens once
    /// that was seen. `closing` as for `load`.
    func answered(_ id: String, closing: Set<String>) {
        answered.insert(id)
        load(parts, closing: closing.union([id]))
        // A correction leads nowhere: he came to this one.
        if changing == id { changing = nil } else { leave(id) }
    }

    /// The user is done with a question: the next open one, or the whole tree when there is none.
    func leave(_ id: String) {
        Task { [weak self] in
            try? await Task.sleep(for: Self.moment)
            // Gone somewhere else meanwhile: there it stays.
            guard let self, self.selected == id, !self.goToNext(after: id) else { return }
            self.choose(nil)
            self.canvas?.perform(.opening)
        }
    }

    /// The question in the side panel, while it waits for an answer, or for another one.
    var question: Question? { selected.flatMap(tree.node)?.leaf.flatMap(question(of:)) }

    /// The question of a leaf, when its form is what there is to show.
    func question(of leaf: QuestionTree.Leaf) -> Question? { leaf.state == .ask || leaf.question.map { $0.id == changing } == true ? leaf.question : nil }

    /// Opens the form of an answered question once more.
    func change(_ id: String) {
        guard selected == id else { return }
        changing = id
        chosenAt = ProcessInfo.processInfo.systemUptime
    }

    /// How long an answered question stays in front.
    private static let moment = Duration.milliseconds(550)

    private func take(_ next: QuestionTree, _ scene: TreeRenderer.Scene?) {
        let before = tree
        let isFirst = !isReady
        // A leaf that is new shows itself only where its branch is open; a project or a source
        // seen for the first time is.
        if isFirst, memory.open == nil {
            open.formUnion(next.root.children.filter { next.nodes[$0].isBranch }.map { next.nodes[$0].id })
        }
        tree = next
        self.scene = scene
        isReady = true
        // A filter without anything left in it is over, and so is a node that is gone.
        let isOver = filter.map { next.count($0) == 0 } ?? false
        if isOver { endFilter() }
        if let selected, next.index(of: selected) == nil { self.selected = nil }
        if next.problems.isEmpty { showsProblems = false }
        layout = TreeLayout(next, open: open, filter: filter)
        groups = Self.groups(of: next)
        if isSearching { search(flies: false) }
        let earlier = next.nodes.map { isFirst ? nil : before.index(of: $0.id) }
        canvas?.perform(.scene(before: earlier, gone: scene?.gone ?? []))
        if isOver { canvas?.perform(.opening) }
        if let asked { self.asked = nil; go(to: asked) }
    }

    /// Letters for another zoom are ready.
    func take(_ page: TreeGlyphs.Page) { scene = scene.map { $0.with(page) } }

    // MARK: - Folding

    /// The first click chooses a node and opens it, a second one folds it.
    func click(_ index: Int) {
        let node = tree.nodes[index]
        if layout.places[index].opens {
            if layout.places[index].isOpen, selected == node.id { open.remove(node.id) } else { open.insert(node.id) }
            settle(keeps: index)
        }
        choose(index)
    }

    func toggle(_ index: Int) {
        guard layout.places[index].opens else { return }
        if layout.places[index].isOpen { open.remove(tree.nodes[index].id) } else { open.insert(tree.nodes[index].id) }
        settle(keeps: index)
    }

    /// Only the root and its branches stay open.
    func foldAll() {
        open = Set([QuestionTree.rootID] + tree.root.children.map { tree.nodes[$0].id })
        if let index = selected.flatMap(tree.index(of:)), !tree.path(to: index).dropLast().allSatisfy({ open.contains(tree.nodes[$0].id) }) { choose(nil) }
        settle(keeps: nil)
        canvas?.perform(.opening)
    }

    func unfoldAll() {
        open.formUnion(tree.nodes.lazy.filter(\.isBranch).map(\.id))
        settle(keeps: nil)
        canvas?.perform(.opening)
    }

    private func settle(keeps: Int?) {
        layout = TreeLayout(tree, open: open, filter: filter)
        canvas?.perform(.nodes(keeps: keeps))
        remember()
    }

    // MARK: - Choosing

    func choose(_ index: Int?) {
        let id = index.map { tree.nodes[$0].id }
        guard id != selected else { return }
        selected = id
        changing = nil
        chosenAt = ProcessInfo.processInfo.systemUptime
        canvas?.perform(.select)
        if let index { canvas?.perform(.show(index)) }
    }

    /// Opens the way to a node, chooses it and flies there. A tree that is still being read is waited for.
    func go(to id: String) {
        guard isReady else { asked = id; return }
        guard let index = index(naming: id) else { return }
        if let leaf = tree.nodes[index].leaf, !Filter.shows(leaf, under: filter) { set(.done) }
        let way = tree.path(to: index).dropLast().map { tree.nodes[$0].id }
        if !open.isSuperset(of: way) || !layout.places[index].isShown {
            open.formUnion(way)
            open.insert(QuestionTree.rootID)
            settle(keeps: nil)
        }
        if selected == tree.nodes[index].id { canvas?.perform(.show(index)) } else { choose(index) }
    }

    /// A question by its own id, a node by its.
    private func index(naming id: String) -> Int? {
        tree.index(of: id) ?? tree.nodes.firstIndex { $0.session?.id == id && $0.leaf == nil }
    }

    /// The question after the one just answered. False when none is left.
    @discardableResult
    func goToNext(after id: String?) -> Bool {
        let own = filter.flatMap { [.important, .forYou, .checks, .questions].contains($0) ? $0 : nil }
        guard let next = tree.nextOpen(after: id, under: own) ?? tree.nextOpen(after: id) else { return false }
        go(to: next)
        return true
    }

    func step(_ step: TreeLayout.Step) {
        guard isReady else { return }
        let index = selected.flatMap(tree.index(of:)) ?? 0
        if selected == nil { choose(0); return }
        if step == .right, layout.places[index].opens, !layout.places[index].isOpen { toggle(index); return }
        if let next = layout.step(step, from: index, in: tree) { choose(next) }
    }

    /// Space: folds or opens what is chosen.
    func foldSelected() {
        guard let index = selected.flatMap(tree.index(of:)) else { return }
        toggle(index)
    }

    // MARK: - Filters

    struct FilterGroup: Equatable, Identifiable {
        struct Item: Equatable, Identifiable {
            let filter: Filter
            let name: String
            let count: Int
            var id: Filter { filter }
        }

        let name: String
        let items: [Item]
        var id: String { name }
    }

    private static func groups(of tree: QuestionTree) -> [FilterGroup] {
        func item(_ filter: Filter, _ name: String) -> FilterGroup.Item { .init(filter: filter, name: name, count: tree.count(filter)) }
        var groups = [
            FilterGroup(name: "For you", items: [item(.important, "Most important"), item(.forYou, "Open"), item(.checks, "Checks"), item(.questions, "Questions")]),
            FilterGroup(name: "Progress", items: [item(.inWork, "In work"), item(.queued, "Queued"), item(.later, "Later"), item(.answered, "Answered"), item(.done, "Done")]),
        ]
        if !tree.threads.isEmpty { groups.append(FilterGroup(name: "Threads", items: tree.threads.map { item(.thread($0.id), $0.name) })) }
        if tree.sources.count > 1 { groups.append(FilterGroup(name: "Whose", items: tree.sources.map { item(.source($0.id), $0.name) })) }
        if tree.count(.artifacts) > 0 { groups.append(FilterGroup(name: "", items: [item(.artifacts, "Artifacts")])) }
        return groups
    }

    /// Shows the way to the leaves a filter means and folds the rest; the same one again, or nil, puts
    /// everything back as it was.
    func set(_ next: Filter?) {
        let next = next == filter ? nil : next
        if let next {
            if filter == nil { openBefore = open }
            filter = next
            let lit = tree.sight(under: next).lit
            open = Set(tree.nodes.indices.filter { lit[$0] && tree.nodes[$0].isBranch }.map { tree.nodes[$0].id }).union([QuestionTree.rootID])
        } else { endFilter() }
        settle(keeps: nil)
        canvas?.perform(.opening)
    }

    private func endFilter() {
        filter = nil
        if let before = openBefore { open = before }
        openBefore = nil
    }

    /// The nodes in sight a filter means, or all of them.
    var meant: [CGRect] { layout.places.filter { $0.isShown && $0.isLit }.map(\.frame) }

    /// What the page is to begin with: the first leaf a filter means; without one, the first thing that is
    /// most important, or the top.
    var first: CGRect {
        let index = tree.nodes.indices.first { index in
            guard layout.places[index].isShown, layout.places[index].isLit else { return false }
            let node = tree.nodes[index]
            if filter != nil { return node.leaf != nil }
            return node.tally.important > 0 && !layout.places[index].isOpen
        }
        return index.map { layout.places[$0].frame } ?? .zero
    }

    // MARK: - Search

    func beginSearch() {
        guard !tree.isEmpty else { return }
        isSearching = true
        searchRequest += 1
    }

    func endSearch() {
        isSearching = false
        words = ""
        found = []
    }

    private var looking: Task<Void, Never>?

    /// `flies`: to the first hit. Not when only the tree has changed: then the hit in front stays there.
    private func search(flies: Bool) {
        looking?.cancel()
        let (tree, words) = (tree, words)
        looking = Task { [weak self] in
            // A letter at a time costs nothing: only the last one is looked for.
            try? await Task.sleep(for: .milliseconds(90))
            guard !Task.isCancelled else { return }
            let found = await Task.detached { tree.search(words).map { tree.nodes[$0].id } }.value
            guard !Task.isCancelled, let self else { return }
            let inFront = self.found.indices.contains(self.hit) ? self.found[self.hit] : nil
            self.found = found
            self.hit = flies ? 0 : inFront.flatMap(found.firstIndex(of:)) ?? 0
            if flies, let first = found.first { self.go(to: first) }
        }
    }

    /// The hit after this one, or before it.
    func nextHit(backwards: Bool = false) {
        guard !found.isEmpty else { return }
        hit = (hit + (backwards ? -1 : 1) + found.count) % found.count
        go(to: found[hit])
    }

    // MARK: - Keys

    /// The keys the panel hands to its page. `form`: of the question in the side panel. It has the
    /// numbers of its answers, ↩, and the note any letter begins; the arrows go on walking the tree.
    func press(_ key: NotchKey, form: AnswerFormModel? = nil) -> Bool {
        if isSearching {
            switch key {
            case .down, .open: nextHit()
            case .up: nextHit(backwards: true)
            case .find: beginSearch()
            default: return false
            }
            return true
        }
        if let form {
            switch key {
            case .digit(let number): return form.press(.digit(number))
            case .open, .openWithOptions: return form.press(.answer)
            case .text(let text) where form.isTyping || (text != " " && text != "0"): return form.press(.text(text))
            default: break
            }
        }
        switch key {
        case .text(" "): foldSelected()
        case .up: step(.up)
        case .down: step(.down)
        case .left: step(.left)
        case .right: step(.right)
        case .find: beginSearch()
        case .zoomIn, .text("+"), .text("="): canvas?.perform(.zoom(by: 1.25))
        case .zoomOut, .text("-"): canvas?.perform(.zoom(by: 0.8))
        case .zoomToFit, .text("0"): canvas?.perform(.whole)
        case .open:
            guard let index = selected.flatMap(tree.index(of:)), layout.places[index].opens else { return false }
            toggle(index)
        default: return false
        }
        return true
    }

    /// Esc: what lies over the canvas, the search, then the side panel. False when neither is there: the page closes.
    func escape() -> Bool {
        if showsProblems { showsProblems = false; return true }
        if isSearching { endSearch(); return true }
        if changing != nil { changing = nil; return true }
        guard selected != nil else { return false }
        choose(nil)
        return true
    }

    // MARK: - The side panel, and what is remembered

    /// What the side panel takes of a page `room` wide: the tree keeps 260 pt of it.
    private func fits(_ width: CGFloat, in room: CGFloat) -> CGFloat {
        let widths = Self.panelWidths
        return min(max(width.rounded(), widths.lowerBound), min(widths.upperBound, max(widths.lowerBound, room - 260)))
    }

    func panelWidth(in room: CGFloat) -> CGFloat { fits(panelWidth, in: room) }

    /// How much of the canvas lies under the panel.
    func covered(in room: CGFloat) -> CGFloat { selected == nil ? 0 : panelWidth(in: room) }

    func setPanelWidth(_ width: CGFloat, room: CGFloat) {
        let next = fits(width, in: room)
        guard next != panelWidth else { return }
        panelWidth = next
        canvas?.perform(.select)
        remember()
    }

    /// The camera stands still, something was folded, the panel is wider: kept a little later, once.
    func remember() {
        keepCamera()
        guard let file else { return }
        saving?.cancel()
        saving = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            self?.save(to: file)
        }
    }

    /// Now: the page is closing.
    func rememberNow() {
        keepCamera()
        guard let file else { return }
        saving?.cancel()
        save(to: file)
    }

    func keepCamera() { camera = canvas?.camera ?? camera }

    private func save(to file: URL) {
        var next = memory
        // Not the folds of a filter: it is not there the next time.
        next.open = openBefore ?? open
        if filter == nil { next.camera = camera }
        next.panelWidth = panelWidth
        guard next != memory else { return }
        memory = next
        TreeRenderer.workshop.async(qos: .utility) { next.write(file) }
    }
}
