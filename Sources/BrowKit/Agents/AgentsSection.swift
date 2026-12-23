// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Combine
import GroveAppKit
import SwiftUI

/// The pages of the Agents section.
enum AgentsPage: Hashable {
    /// The shared things on one time scale, and the messages under them.
    case home
    /// One shared thing, by its name: now, next, before.
    case shared(String)

    var place: PanelPlace? {
        if case .shared(let name) = self { return .shared(name) }
        return nil
    }
}

/// The Agents section: what happens between sessions. Its pages are `AgentsHomeView` and
/// `SharedThingView`.
@MainActor
final class AgentsSection: ObservableObject, NotchSection {
    let model: AgentsModel
    weak var notch: NotchPresenting?
    @Published private(set) var page = AgentsPage.home

    init(model: AgentsModel) { self.model = model }

    /// A page of this section, or any other place: Back on it returns here.
    func open(_ place: PanelPlace) { notch?.open(place) }

    /// Back, by a button or Esc: to where the page was asked for, else home.
    func goBack() {
        if let place = page.place, notch?.goBack(from: place) == true { return }
        turn(to: .home)
    }

    func turn(to next: AgentsPage) {
        guard next != page else { return }
        page = next
        notch?.sections.pageChanged()
    }

    // MARK: - NotchSection

    var preferredContentWidth: CGFloat { PageWidth.form }

    var place: PanelPlace? { page.place }

    func show(_ place: PanelPlace) -> Bool {
        guard case .shared(let name) = place else { return false }
        turn(to: .shared(name))
        return true
    }

    func wayBack() -> @MainActor () -> Void {
        let page = page
        return { [weak self] in self?.turn(to: page) }
    }

    func content(layout: NotchShellLayout) -> AnyView {
        AnyView(AgentsSectionView(section: self, size: layout.contentSize))
    }

    func footerStatus() -> AnyView { AnyView(AgentsFooterStatus(model: model)) }
    func refreshButton() -> AnyView { AnyView(EmptyView()) }
    func refresh() {}

    func escape() -> Bool {
        guard page != .home else { return false }
        goBack()
        return true
    }
}

private struct AgentsSectionView: View {
    @ObservedObject var section: AgentsSection
    let size: CGSize

    var body: some View {
        PageSwitch(page: section.page, forward: section.page != .home, width: size.width, height: size.height) {
            switch section.page {
            case .home: AgentsHomeView(section: section, model: section.model)
            case .shared(let name): SharedThingView(section: section, model: section.model, name: name)
            }
        }
    }
}

private struct AgentsFooterStatus: View {
    @ObservedObject var model: AgentsModel

    var body: some View {
        Text(model.shared.isEmpty ? "Nothing shared is in use"
             : "\(model.shared.count) shared thing\(model.shared.count == 1 ? "" : "s") in use")
            .font(.system(size: 10.5)).monospacedDigit().lineLimit(1)
            .foregroundStyle(NotchTheme.secondary())
    }
}
