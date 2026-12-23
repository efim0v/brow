// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Combine
import GroveAppKit
import GroveCore
import SwiftUI

/// The pages of the Questions section.
enum QuestionsPage: Hashable {
    /// What waits for the user, by session.
    case home
    /// One question's card.
    case question(String)
    /// The suggestions of one session or tree that can be taken together.
    case review(String)
    /// What Claude went on with because nobody answered.
    case decided
    /// Questions of sessions closed for days.
    case closed
    /// The last card was answered.
    case done
    /// The tree on its canvas: at a question or a branch, or as a whole.
    case tree(at: String?)

    var place: PanelPlace? {
        switch self {
        case .home, .review, .decided, .closed, .done: return nil
        case .question(let id): return .question(id)
        case .tree(let at): return .tree(at: at)
        }
    }

    init?(place: PanelPlace) {
        switch place {
        case .question(let id): self = .question(id)
        case .tree(let at): self = .tree(at: at)
        case .session, .queue, .shared: return nil
        }
    }

    /// The view it is drawn by. The canvas is one wherever it is opened at: it moves there, and is
    /// not made again. The cards are one too, and slide in it (`QuestionCardView`).
    var view: QuestionsPage {
        switch self {
        case .tree: return .tree(at: nil)
        case .question: return .question("")
        default: return self
        }
    }

    /// Home is the root; the rest lead back to it. Which way the pages slide.
    var depth: Int { self == .home ? 0 : 1 }

    var wantsStage: Bool {
        if case .tree = self { return true }
        return false
    }

    /// What the keys do here, for the footer. A card says it itself: it depends on the question.
    var hint: String? {
        switch self {
        case .home, .done, .question: return nil
        case .review: return "↑ ↓ choose · space untick · → why · ↩ accept · esc back"
        case .decided: return "↑ ↓ choose · space fine · → change · ↩ all fine · esc back"
        case .closed: return "↑ ↓ choose · ↩ open · esc back"
        case .tree: return "arrows move · space folds · 0 whole tree · ⌘F search · esc back"
        }
    }
}

/// The Questions section: which of its pages is in front, and the way between them. The pages
/// themselves are `QuestionsHomeView`, `QuestionCardView`, `QuestionsReviewView` and
/// `QuestionTreeView`; what they do goes through here.
@MainActor
final class QuestionsSection: ObservableObject, NotchSection {
    let model: QuestionsModel
    let search = QuestionsSearch()
    weak var notch: NotchPresenting?
    /// Brings a session's terminal to the front; nil: its page is all there is.
    var onGo: ((SessionFacts) -> Void)?
    @Published private(set) var page = QuestionsPage.home
    private(set) var forward = true
    /// What the page in front was opened as, when others have followed it since (`follow(with:)`).
    private var openedAs: PanelPlace?
    /// The tree's canvas: one, so it opens the way it was left.
    private(set) lazy var canvas = TreeCanvasModel(file: model.folder.map(TreeMemory.file(in:)))
    private var growing: AnyCancellable?
    /// The questions whose cards were drawn: one that is answered is not open any more and still
    /// has to slide away.
    private var cards: [String: Question] = [:]
    /// What each page does with the keys and with Esc: a side panel or a search of its own closes
    /// first. Kept when it is left, for a page turned back to while it still slides away is the same
    /// view, and does not appear a second time.
    private var pages: [QuestionsPage: (keys: (NotchKey) -> Bool, escape: () -> Bool)] = [:]
    /// Since when the page is in front, and when the user last chose something on it by a key.
    private var frontSince: TimeInterval = 0
    private var chosenAt: TimeInterval = 0
    /// Seconds that only go forward; a test has its own.
    var uptime: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    /// How long a page has to be in front before ↩ says yes to it: the second half of a double
    /// press answers nothing that nobody has read.
    static let readable: TimeInterval = 0.3

    init(model: QuestionsModel) { self.model = model }

    // MARK: - Going about

    /// A page of this section, or any other place: Back on it returns here.
    func open(_ place: PanelPlace) { notch?.open(place) }

    /// What a row of the home leads to.
    func open(_ item: QuestionsHomeItem) {
        switch item.kind {
        case .session(let row, _): start(row.questions)
        case .terminal(let facts): go(to: facts)
        case .checks(let checks): start(checks.questions)
        case .review(let review): turn(to: .review(review.id))
        case .closed: turn(to: .closed)
        case .keeperless: break
        case .decided: turn(to: .decided)
        case .sent(let sent): open(.session(sent.session))
        case .found(let question): start([question.id])
        }
    }

    func go(to facts: SessionFacts) { if let onGo { onGo(facts) } else { open(.session(facts.id)) } }

    /// The sessions a tree can be given to.
    var candidates: [SessionFacts] { model.home.candidates }

    /// The page only this section leads to.
    func openReview(_ id: String) { turn(to: .review(id)) }

    /// "Answer": the sessions that stand still first, and only them. What can wait is offered
    /// when nobody waits any more (`QuestionsDoneView`).
    func answerAll() {
        let standing = model.home.standing.flatMap(\.questions)
        start(standing.isEmpty ? model.home.all : standing)
    }

    /// Goes through these questions, card after card.
    func start(_ ids: [String]) {
        guard let first = model.begin(ids) else { return }
        turn(to: .question(first))
    }

    /// The question before or after the one in front, without answering.
    func step(_ step: Int) {
        guard case .question(let id) = page, let next = model.neighbour(of: id, step) else { return }
        follow(with: .question(next), forward: step > 0)
    }

    /// The answer is on its way: the next card, or the end of them.
    func answered(_ question: Question) {
        stopWriting()
        frontSince = uptime()
        if wantsStage { canvas.answered(question.id, closing: model.onTheirWay) } else { leave(question.id) }
    }

    /// The answer to a leaf beside the tree is to be another one.
    func change(_ question: Question, _ answer: LeafAnswer) {
        model.change(question, answer)
        canvas.change(question.id)
    }

    func putOff(_ question: Question, until date: Date) { putOff([question.id], on: question, until: date) }

    private func putOff(_ ids: [String], on question: Question, until date: Date) {
        stopWriting()
        model.putOff(ids, until: date)
        if wantsStage { canvas.leave(question.id) } else { leave(question.id) }
    }

    /// The menu "Later" of a question, on its card and beside the tree.
    func later(_ question: Question) -> [AnswerForm.Later] {
        let choices = QuestionTime.later()
        var later = choices.map { choice in AnswerForm.Later(title: choice.title) { [weak self] in self?.putOff(question, until: choice.date) } }
        let own = question.session.map(model.questions(of:)) ?? []
        if own.count > 1, let tomorrow = choices.first(where: \.isTomorrow) {
            later.append(AnswerForm.Later(title: "All from \(model.name(of: question)) tomorrow") { [weak self] in
                self?.putOff(own, on: question, until: tomorrow.date)
            })
        }
        return later
    }

    private func leave(_ id: String) {
        guard page == .question(id) else { return }
        follow(with: model.next(after: id).map(QuestionsPage.question) ?? .done, forward: true)
    }

    func card(_ id: String) -> Question? {
        if let question = model.question(id) { cards[id] = question }
        return cards[id]
    }

    func form(for question: Question) -> AnswerFormModel { model.form(for: question) { [weak self] in self?.answered($0) } }

    /// The question that is in front to be answered, on its card or beside the tree.
    private var answering: AnswerFormModel? {
        if case .question(let id) = page { return card(id).map(form(for:)) }
        return wantsStage ? canvas.question.map(form(for:)) : nil
    }

    /// The keyboard goes back to the page, before anything slides: the next key is the next page's.
    @discardableResult
    private func stopWriting() -> Bool {
        answering?.stopWriting()
        return notch?.endWriting() ?? false
    }

    /// The card's keys are not its view's: the next card can be chosen on while it still slides in.
    private func press(_ key: NotchKey, on question: Question) -> Bool {
        let form = form(for: question)
        switch key {
        case .left: step(-1)
        case .right: step(1)
        case .up: return form.press(.up)
        case .down: return form.press(.down)
        case .digit(let number): return form.press(.digit(number))
        case .open, .openWithOptions: return form.press(.answer)
        case .later where question.state == .open: QuestionTime.later().first.map { putOff(question, until: $0.date) }
        case .drop where form.taken == nil: form.drop()
        case .text(let text): return form.press(.text(text))
        default: return false
        }
        return true
    }

    /// Back, by a button or Esc: to where the page was asked for, else home.
    func goBack() {
        if let place = openedAs ?? page.place, notch?.goBack(from: place) == true { return }
        turn(to: .home)
    }

    func turn(to next: QuestionsPage, forward: Bool? = nil) {
        guard next != page else { return }
        self.forward = forward ?? (next.depth >= page.depth)
        // Also a field that was only asked to take it.
        stopWriting()
        answering?.isInFront = false
        frontSince = uptime()
        if case .review(let id) = next { model.beginReview(id) }
        if !(next.wantsStage && page.wantsStage) { openedAs = nil }
        if case .question(let id) = next { model.turned(to: id) } else { model.turned(to: nil) }
        page = next
        answering?.isInFront = true
        notch?.sections.pageChanged()
        // An answer takes a while, and the keys; so does the tree.
        switch next {
        case .question, .tree: notch?.pin()
        default: break
        }
    }

    /// The next page in place of this one, as the next question after an answer: Back from it leads
    /// where Back from this one did.
    func follow(with next: QuestionsPage, forward: Bool? = nil) {
        guard next != page else { return }
        let opened = openedAs ?? page.place
        turn(to: next, forward: forward)
        openedAs = opened
    }

    /// The canvas has moved to what it was opened at, and is the user's from now on: coming back to it
    /// does not move it again, and the same place can be asked for once more.
    func arrived() {
        if case .tree(at: .some) = page { page = .tree(at: nil) }
    }

    /// A page says what it does with the keys and with Esc while it is in front.
    func takesKeys(on page: QuestionsPage, _ keys: @escaping (NotchKey) -> Bool, escape: @escaping () -> Bool = { false }) {
        pages[page.view] = (keys, escape)
    }

    /// The answers that wait come back, and the first of them is in front again.
    func undo() {
        guard let group = model.leaving.first?.question.groupID else { return }
        Task { if let id = await model.undo(group) { cameBack(id) } }
    }

    func cameBack(_ id: String) {
        guard page != .question(id) else { return }
        if wantsStage { canvas.go(to: id) } else { follow(with: .question(id), forward: false) }
    }

    /// Opens the question a line speaks of (`QuestionsModel.troubles`).
    func lookAgain(_ trouble: QuestionTrouble) {
        if wantsStage, model.isOpen(trouble.id) { canvas.go(to: trouble.id) } else if wantsStage { open(.question(trouble.id)) } else { turn(to: .question(trouble.id)) }
        model.forget(trouble.id)
    }

    // MARK: - NotchSection

    var preferredContentWidth: CGFloat { PageWidth.form }

    var wantsStage: Bool { page.wantsStage }

    var place: PanelPlace? { page.place }

    func show(_ place: PanelPlace) -> Bool {
        guard let next = QuestionsPage(place: place) else { return false }
        turn(to: next)
        return true
    }

    func wayBack() -> @MainActor () -> Void {
        let page = page, opened = openedAs
        return { [weak self] in
            self?.turn(to: page)
            self?.openedAs = opened
        }
    }

    func content(layout: NotchShellLayout) -> AnyView {
        AnyView(QuestionsSectionView(section: self, size: layout.contentSize))
    }

    func switchAccessory() -> AnyView { AnyView(QuestionsAccessory(section: self, search: search)) }
    func footerStatus() -> AnyView { AnyView(QuestionsFooterStatus(section: self, model: model)) }
    func refreshButton() -> AnyView {
        AnyView(Button { [weak self] in self?.refresh() } label: { NotchIconLabel(symbol: "arrow.clockwise") }
            .buttonStyle(.plain).help("Look again (⌘R)").accessibilityLabel("Look again"))
    }
    func refresh() { model.refresh() }
    func visibilityChanged(_ visible: Bool) {
        if case .question(let id) = page { model.isInView(visible, at: id) } else { model.isInView(visible) }
        // The tree is made while the tab is in view, so its picture is there on the click. An answer
        // that was refused changes nothing in the store, and leaves its reason behind.
        growing = !visible ? nil : model.$parts.combineLatest(model.$troubles).receive(on: DispatchQueue.main).sink { [weak self] parts, _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.canvas.load(parts, closing: self.model.onTheirWay)
            }
        }
    }
    func panelOpenChanged(_ open: Bool) { model.panelChanged(open: open) }
    /// A half-written answer is in the store; its card has to be there again all the same.
    var keepsAliveWhileClosed: Bool {
        if case .question = page { return true }
        return false
    }

    func escape() -> Bool {
        // The first Esc leaves the note, and the card stays.
        if let form = answering, form.isWriting || !wantsStage, stopWriting() { return true }
        if pages[page.view]?.escape() == true { return true }
        guard page != .home else { return false }
        goBack()
        return true
    }

    func handleKey(_ key: NotchKey) -> Bool {
        switch key {
        case .open, .openWithOptions: if !isRead { return true }
        case .digit, .text, .up, .down: chosenAt = uptime()
        default: break
        }
        if wantsStage, !canvas.isSearching, let question = canvas.question, key == .later || key == .drop { return press(key, on: question) }
        if pages[page.view]?.keys(key) == true { return true }
        if case .question(let id) = page, let question = card(id), press(key, on: question) { return true }
        switch key {
        case .undo where !model.leaving.isEmpty: undo()
        // On the canvas it is the canvas's: the home's search would open where nobody sees it.
        case .find where !wantsStage:
            if page != .home { turn(to: .home) }
            search.open()
        default: return false
        }
        return true
    }

    /// ↩ says yes to what is in front: not before it could be read, unless something was chosen on it.
    private var isRead: Bool {
        var since = frontSince
        switch page {
        case .home, .closed: return true
        case .tree:
            guard canvas.question != nil else { return true }
            // Another question by the arrows is another one to read.
            since = max(since, canvas.chosenAt)
            return chosenAt > since || uptime() - since >= Self.readable
        case .question, .review, .decided, .done: return chosenAt > since || uptime() - since >= Self.readable
        }
    }

    /// In the note ↩ answers, as it does outside; ⇧↩ is a new line. In the search it opens what is
    /// chosen among the results, and the arrows go through them.
    func handleKeyWhileWriting(_ key: NotchKey, isRepeat: Bool) -> Bool {
        if page == .home, search.isOpen { return isRepeat && key == .open || pages[page.view]?.keys(key) == true }
        guard key == .open, let form = answering, !wantsStage || form.isWriting else { return false }
        guard !isRepeat, handleKey(.open) else { return true }
        // Answered in part: the next part is chosen by its number again.
        if !form.isWritten(form.part), form.partsLeft > 0 { stopWriting() }
        return true
    }
}

private struct QuestionsSectionView: View {
    @ObservedObject var section: QuestionsSection
    let size: CGSize

    var body: some View {
        VStack(spacing: 0) {
            // Its own height, not the room's: the strip under it takes some.
            PageSwitch(page: section.page.view, forward: section.forward, width: size.width) {
                switch section.page {
                case .home: QuestionsHomeView(section: section, model: section.model, search: section.search)
                case .question(let id): QuestionCardView(section: section, model: section.model, id: id)
                case .review(let id): QuestionsReviewView(section: section, model: section.model, id: id)
                case .decided: QuestionsDecidedView(section: section, model: section.model)
                case .closed: QuestionsClosedView(section: section, model: section.model)
                case .done: QuestionsDoneView(section: section, model: section.model)
                case .tree(let at): QuestionTreeView(section: section, model: section.model, at: at)
                }
            }
            // They lie over the canvas, which keeps its size (`TreePage`).
            if !section.wantsStage {
                QuestionProblem(model: section.model)
                QuestionTroubles(model: section.model) { section.lookAgain($0) }
                LeavingStrip(model: section.model) { section.cameBack($0) }
            }
        }
        .frame(height: size.height)
    }
}

/// The switch row's trailing side: the two views of the tab, and the search.
private struct QuestionsAccessory: View {
    @ObservedObject var section: QuestionsSection
    @ObservedObject var search: QuestionsSearch
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 6) {
            if section.page == .home {
                SearchControl(words: $search.words, isOpen: search.isOpen, open: search.open, focused: $focused)
            }
            // The words that are looked for need the room more.
            if section.wantsStage || (section.page == .home && !search.isOpen) { ViewSwitch(section: section, isTree: section.wantsStage) }
        }
        .onChange(of: search.focusRequest) { _, _ in focused = true }
    }
}

/// "To answer | Tree": the same questions as a list to go through, or as the tree they grew in.
private struct ViewSwitch: View {
    let section: QuestionsSection
    let isTree: Bool
    @Namespace private var pill
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 0) {
            segment("To answer", isOn: !isTree) { section.turn(to: .home) }
            segment("Tree", isOn: isTree) { section.open(.tree(at: nil)) }
        }
        .padding(2)
        .background(Capsule().fill(NotchTheme.card()))
        .animation(reduceMotion ? nil : .spring(response: 0.32, dampingFraction: 0.86), value: isTree)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("View")
    }

    private func segment(_ title: String, isOn: Bool, _ perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            Text(title).font(.system(size: 11, weight: .medium)).lineLimit(1).fixedSize()
                .foregroundStyle(isOn ? NotchTheme.primary() : NotchTheme.secondary())
                .padding(.horizontal, 9).frame(height: 20)
                .background { if isOn { Capsule().fill(NotchTheme.cream.opacity(0.18)).matchedGeometryEffect(id: "pill", in: pill) } }
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

private struct QuestionsFooterStatus: View {
    @ObservedObject var section: QuestionsSection
    @ObservedObject var model: QuestionsModel

    var body: some View {
        if case .question(let id) = section.page, let question = section.card(id) {
            CardFooter(form: section.form(for: question), hasOthers: (model.place(of: id)?.of ?? 1) > 1)
        } else { FooterLine(text: section.page.hint ?? counts) }
    }

    private var counts: String {
        let working = model.home.working == 0 ? nil : "\(model.home.working) working"
        let parts = [model.open.isEmpty ? nil : "\(model.open.count) open", working].compactMap { $0 }
        return parts.isEmpty ? "Nothing waits for you" : parts.joined(separator: " · ")
    }
}

private struct FooterLine: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 10.5)).monospacedDigit().lineLimit(1)
            .foregroundStyle(NotchTheme.secondary())
            .contentTransition(.changes)
            .help(text)
    }
}

/// What the keys do on this card, and in its note.
struct CardFooter: View {
    @ObservedObject var form: AnswerFormModel
    let hasOthers: Bool

    var body: some View { FooterLine(text: Self.words(form, hasOthers: hasOthers)) }

    static func words(_ form: AnswerFormModel, hasOthers: Bool) -> String {
        if form.isWriting { return "↩ answer · ⇧↩ new line · esc leaves the text" }
        return [form.numbers.map { "\($0) choose" } ?? "just type", "↩ answer", hasOthers ? "← → others" : nil, "⌘L in 3 hours",
                form.taken == nil ? "⌘⌫ not needed" : nil, "esc back"].compactMap { $0 }.joined(separator: " · ")
    }
}
