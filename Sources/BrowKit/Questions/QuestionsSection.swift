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

    /// What the keys do here, for the footer.
    var hint: String? {
        switch self {
        case .home, .done: return nil
        case .question: return "1–8 choose · ↩ answer · ← → other questions · esc back"
        case .review: return "click a line to see the reason · ↩ accept · esc back"
        case .decided: return "↩ all fine · esc back"
        case .closed: return "esc back"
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
    /// The page in front takes a key before the section does (`takesKeys`).
    private var pageKeys: ((NotchKey) -> Bool)?
    /// The page in front closes something of its own first on Esc: a side panel, a search.
    private var pageEscape: (() -> Bool)?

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
        if wantsStage { canvas.answered(question.id, closing: model.onTheirWay) } else { leave(question.id) }
    }

    func putOff(_ question: Question, until date: Date) {
        model.putOff([question.id], until: date)
        if wantsStage { canvas.leave(question.id) } else { leave(question.id) }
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

    /// The card's keys are not its view's: the next card can be answered while it still slides in.
    private func press(_ key: NotchKey, on question: Question) -> Bool {
        let form = form(for: question)
        switch key {
        case .left: step(-1)
        case .right: step(1)
        case .up: return form.press(.up)
        case .down: return form.press(.down)
        case .digit(let number): return form.press(.digit(number))
        case .open, .openWithOptions: return form.press(.answer)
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
        // The canvas that only moves keeps them: it is the same page, and its view is not made again.
        if next.view != page.view {
            pageKeys = nil
            pageEscape = nil
        }
        if !(next.wantsStage && page.wantsStage) { openedAs = nil }
        if case .question(let id) = next { model.turned(to: id) } else { model.turned(to: nil) }
        page = next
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

    /// A page says what it does with the keys and with Esc while it is in front; the next page
    /// starts with none.
    func takesKeys(on page: QuestionsPage, _ keys: @escaping (NotchKey) -> Bool, escape: @escaping () -> Bool = { false }) {
        guard page.view == self.page.view else { return }
        pageKeys = keys
        pageEscape = escape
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
        model.isInView(visible)
        // The tree is made while the tab is in view, so its picture is there on the click. An answer
        // that was refused changes nothing in the store, and leaves its reason behind.
        growing = !visible ? nil : model.$parts.combineLatest(model.$problem).receive(on: DispatchQueue.main).sink { [weak self] parts, _ in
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
        if pageEscape?() == true { return true }
        guard page != .home else { return false }
        goBack()
        return true
    }

    func handleKey(_ key: NotchKey) -> Bool {
        if pageKeys?(key) == true { return true }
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
        Text(section.page.hint ?? counts)
            .font(.system(size: 10.5)).monospacedDigit().lineLimit(1)
            .foregroundStyle(NotchTheme.secondary())
            .contentTransition(.numericText())
    }

    private var counts: String {
        let working = model.home.working == 0 ? nil : "\(model.home.working) working"
        let parts = [model.open.isEmpty ? nil : "\(model.open.count) open", working].compactMap { $0 }
        return parts.isEmpty ? "Nothing waits for you" : parts.joined(separator: " · ")
    }
}
