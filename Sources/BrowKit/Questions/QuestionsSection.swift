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
    /// The recommendations that can be taken together.
    case review
    /// The tree on its canvas: at a question or a branch, or as a whole.
    case tree(at: String?)

    var place: PanelPlace? {
        switch self {
        case .home, .review: return nil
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
    /// not made again.
    var view: QuestionsPage {
        if case .tree = self { return .tree(at: nil) }
        return self
    }

    /// Home is the root; the rest lead back to it. Which way the pages slide.
    var depth: Int { self == .home ? 0 : 1 }
}

/// The Questions section: which of its pages is in front, and the way between them. The pages
/// themselves are `QuestionsHomeView`, `QuestionCardView`, `QuestionsReviewView` and
/// `QuestionTreeView`; what they do goes through here.
@MainActor
final class QuestionsSection: ObservableObject, NotchSection {
    let model: QuestionsModel
    /// The tree's canvas, as it was left: made with the first look at it.
    private(set) lazy var canvas = TreeCanvasModel()
    weak var notch: NotchPresenting?
    @Published private(set) var page = QuestionsPage.home
    private(set) var forward = true
    /// What the page in front was opened as, when others have followed it since (`follow(with:)`).
    private var openedAs: PanelPlace?
    /// The page in front takes a key before the section does (`takesKeys`).
    private var pageKeys: ((NotchKey) -> Bool)?
    /// The page in front closes something of its own first on Esc: a side panel, a search.
    private var pageEscape: (() -> Bool)?

    init(model: QuestionsModel) { self.model = model }

    // MARK: - Going about

    /// A page of this section, or any other place: Back on it returns here.
    func open(_ place: PanelPlace) { notch?.open(place) }

    /// The page only this section leads to.
    func openReview() { turn(to: .review) }

    /// Back, by a button or Esc: to where the page was asked for, else home.
    func goBack() {
        if let place = openedAs ?? page.place, notch?.goBack(from: place) == true { return }
        turn(to: .home)
    }

    func turn(to next: QuestionsPage) {
        guard next != page else { return }
        forward = next.depth >= page.depth
        // The canvas that only moves keeps them: it is the same page, and its view is not made again.
        if next.view != page.view {
            pageKeys = nil
            pageEscape = nil
            openedAs = nil
        }
        page = next
        notch?.sections.pageChanged()
    }

    /// The next page in place of this one, as the next question after an answer: Back from it leads
    /// where Back from this one did.
    func follow(with next: QuestionsPage) {
        guard next != page else { return }
        let opened = openedAs ?? page.place
        turn(to: next)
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

    // MARK: - NotchSection

    var preferredContentWidth: CGFloat { PageWidth.form }

    var wantsStage: Bool {
        if case .tree = page { return true }
        return false
    }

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

    func switchAccessory() -> AnyView { AnyView(QuestionsAccessory(section: self)) }
    func footerStatus() -> AnyView { AnyView(QuestionsFooterStatus(model: model)) }
    func refreshButton() -> AnyView { AnyView(EmptyView()) }
    func refresh() {}

    func escape() -> Bool {
        if pageEscape?() == true { return true }
        guard page != .home else { return false }
        goBack()
        return true
    }

    func handleKey(_ key: NotchKey) -> Bool { pageKeys?(key) ?? false }
}

private struct QuestionsSectionView: View {
    @ObservedObject var section: QuestionsSection
    let size: CGSize

    var body: some View {
        PageSwitch(page: section.page.view, forward: section.forward, width: size.width, height: size.height) {
            switch section.page {
            case .home: QuestionsHomeView(section: section, model: section.model)
            case .question(let id): QuestionCardView(section: section, model: section.model, id: id)
            case .review: QuestionsReviewView(section: section, model: section.model)
            case .tree(let at): QuestionTreeView(section: section, model: section.model, at: at)
            }
        }
    }
}

/// The switch row's trailing side: the way to the tree, or the tree's own controls.
private struct QuestionsAccessory: View {
    @ObservedObject var section: QuestionsSection

    var body: some View {
        if case .tree = section.page {
            QuestionTreeControls(section: section, model: section.model)
        } else {
            Button { section.open(.tree(at: nil)) } label: {
                Text("Open tree").font(.system(size: 11.5, weight: .medium)).lineLimit(1)
                    .padding(.horizontal, 10).frame(height: 24)
                    .background(Capsule().fill(Color.white.opacity(0.10)))
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .help("Every question and piece of work, on one canvas")
        }
    }
}

private struct QuestionsFooterStatus: View {
    @ObservedObject var model: QuestionsModel

    var body: some View {
        Text(model.open.isEmpty ? "Nothing waits for you" : "\(model.open.count) open")
            .font(.system(size: 10.5)).monospacedDigit().lineLimit(1)
            .foregroundStyle(NotchTheme.secondary())
    }
}
