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

/// Everything in the section that can be pressed, by a click or by ↩.
enum AgentsSpot: Hashable {
    /// The one button of a page with nothing to list.
    case main
    /// Looks again, over a reading that is not from now.
    case retry
    case deliver(String), drop(String)
    case thing(String)
    case talk(String)
    /// Shows the rest of a list, or folds it.
    case more(AgentsFold)
    /// The page of whoever has the thing.
    case holder(AgentSession)
    case free, give, keep, forget
    case receiver(AgentSession)
    case session(AgentSession, row: String)
}

/// The lists and texts that show their beginning first.
enum AgentsFold: Hashable {
    case held, things, talks
    /// A message that waits for the user, by its id.
    case text(String)
    /// The older messages of a pair.
    case earlier(String)
    case receivers, before

    var isOnHome: Bool { self != .receivers && self != .before }
}

/// The Agents section: what happens between sessions. Its pages are `AgentsHomeView` and
/// `SharedThingView`; what they do goes through here.
@MainActor
final class AgentsSection: ObservableObject, NotchSection {
    let model: AgentsModel
    weak var notch: NotchPresenting?
    @Published private(set) var page = AgentsPage.home
    /// Where the keys are.
    @Published private(set) var focus: AgentsSpot?
    /// The pair whose messages are unfolded.
    @Published private(set) var talk: String?
    /// "Give it to…" is open.
    @Published private(set) var isGiving = false
    @Published private(set) var unfolded: Set<AgentsFold> = []
    @Published private(set) var hasCopied = false

    /// Until then a press of the same button is the rest of a double click: what it would do now
    /// is not what was on it when the user pressed.
    private var settled = DispatchTime.now()
    static let pause: TimeInterval = 0.6

    /// What the empty page suggests to say.
    static let example = "Reserve the test server for 30 minutes before you run the tests, and release it when you are done."

    init(model: AgentsModel) { self.model = model }

    // MARK: - Going about

    /// A page of this section, or any other place: Back on it returns here.
    func open(_ place: PanelPlace) { notch?.open(place) }

    /// Back, by a button or Esc: to where the page was asked for, else home.
    func goBack() {
        if let place = page.place, notch?.goBack(from: place) == true { return }
        turn(to: .home)
    }

    func turn(to next: AgentsPage) {
        guard next != page else { return }
        // Back on the list the keys are where they left it.
        if case .shared(let name) = page, next == .home, focus != nil { focus = .thing(name) } else { focus = nil }
        isGiving = false
        // Home is found again as it was left.
        unfolded = unfolded.filter(\.isOnHome)
        model.forgetRefusal()
        page = next
        notch?.sections.pageChanged()
    }

    func press(_ spot: AgentsSpot) {
        switch spot {
        case .main: pressMain()
        case .retry: model.refresh()
        case .deliver(let id): held(id).map { model.perform(.deliver($0)) }
        case .drop(let id): held(id).map { model.perform(.drop($0)) }
        case .thing(let name): open(.shared(name))
        case .talk(let id): talk = talk == id ? nil : id
        case .more(let fold): unfolded.formSymmetricDifference([fold])
        case .holder(let session), .session(let session, _): open(.session(session.id))
        case .give: isGiving.toggle()
        case .free: if let thing, let hold = thing.hold, DispatchTime.now() >= settled { act(.free(thing.name, hold)) }
        case .keep: if let thing { act(.keep(thing.name, thing.hold)) }
        case .forget:
            guard let thing, thing.canForget else { return }
            act(.forget(thing.name))
            goBack()
        case .receiver(let session): if let thing { act(.give(thing.name, thing.hold, to: session)) }
        }
    }

    private func act(_ change: AgentsChange) {
        isGiving = false
        settled = .now() + Self.pause
        model.perform(change)
    }

    private func pressMain() {
        if !model.isOn { model.turnOn() } else if model.problem != nil { model.refresh() } else { copy() }
    }

    private func copy() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(Self.example, forType: .string)
        hasCopied = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in MainActor.assumeIsolated { self?.hasCopied = false } }
    }

    private func held(_ id: String) -> HeldMessage? { model.reading.held.first { $0.id == id } }

    /// The thing whose page is in front.
    private var thing: SharedThing? {
        guard case .shared(let name) = page else { return nil }
        return model.reading.thing(name)
    }

    // MARK: - Keys

    /// What the page in front has to press, from top to bottom.
    var spots: [AgentsSpot] {
        switch page {
        case .home:
            guard model.isOn, !model.reading.isEmpty else { return model.isOn && !model.isRead && model.problem == nil ? [] : [.main] }
            return (model.problem == nil ? [] : [.retry]) + AgentsHomeRows(model.reading, at: model.now, unfolded: unfolded).spots(talk: talk)
        case .shared:
            guard let thing else { return [] }
            return (model.problem == nil ? [] : [.retry])
                + SharedThingRows(thing, sessions: model.reading.sessions, unfolded: unfolded).spots(isGiving: isGiving)
        }
    }

    func handleKey(_ key: NotchKey) -> Bool {
        let spots = spots
        switch key {
        case .up, .down:
            guard !spots.isEmpty else { return false }
            let next = focus.flatMap(spots.firstIndex).map { $0 + (key == .down ? 1 : -1) }
            focus = spots[min(max(next ?? 0, 0), spots.count - 1)]
        case .open:
            guard let focus, spots.contains(focus) else { return false }
            press(focus)
        case .right:
            switch focus {
            case .thing, .holder, .session: press(focus!)
            case .talk(let id): talk = id
            default: return move(1, in: spots)
            }
        case .left:
            if case .talk(let id) = focus, talk == id { talk = nil } else { return move(-1, in: spots) }
        case .delete:
            switch focus {
            case .deliver(let id), .drop(let id): press(.drop(id))
            default: return false
            }
        default: return false
        }
        return true
    }

    /// ← and → go along the buttons of one row.
    private func move(_ step: Int, in spots: [AgentsSpot]) -> Bool {
        guard let focus, let index = spots.firstIndex(of: focus), spots.indices.contains(index + step), focus.isButton,
              spots[index + step].isButton else { return false }
        self.focus = spots[index + step]
        return true
    }

    func escape() -> Bool {
        if isGiving { isGiving = false; return true }
        if page == .home {
            if talk != nil { talk = nil; return true }
            if focus != nil { focus = nil; return true }
            return false
        }
        goBack()
        return true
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
    func refresh() { model.refresh() }
    func panelOpenChanged(_ open: Bool) { model.panelChanged(open: open) }
    func visibilityChanged(_ visible: Bool) { model.isInView(visible) }
}

private extension AgentsSpot {
    var isButton: Bool {
        switch self {
        case .deliver, .drop, .free, .give, .keep, .forget, .receiver: return true
        case .main, .retry, .thing, .talk, .more, .holder, .session: return false
        }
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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let words = model.note ?? (!model.isOn ? "Off until you turn it on" : model.isRead ? AgentsWords.footer(model.reading) : "")
        Text(words)
            .font(.system(size: 10.5)).monospacedDigit().lineLimit(1)
            .foregroundStyle(NotchTheme.secondary())
            .contentTransition(reduceMotion ? .opacity : .numericText())
            .animation(.easeOut(duration: 0.2), value: words)
            .help(restart ?? words)
            .onChange(of: model.note) { _, note in if let note { AccessibilityNotification.Announcement(note).post() } }
    }

    private var restart: String? {
        let names = model.reading.needRestart.map(\.name)
        guard !names.isEmpty else { return nil }
        return "Open since before Brow was let in: \(names.joined(separator: ", "))"
    }
}
