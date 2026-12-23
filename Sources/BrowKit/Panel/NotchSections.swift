// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Combine
import GroveAppKit
import SwiftUI

/// The open panel's sections, in the switch's order.
public enum NotchTab: String, CaseIterable, Sendable {
    case limits, projects, questions, agents

    public var title: String {
        switch self {
        case .limits: return "Limits"
        case .projects: return "Projects"
        case .questions: return "Questions"
        case .agents: return "Agents"
        }
    }

    /// ⌘1 to ⌘4, each section's own whichever of the others are there.
    public var shortcut: Character {
        switch self {
        case .limits: return "1"
        case .projects: return "2"
        case .questions: return "3"
        case .agents: return "4"
        }
    }
}

/// A key the panel hands to the section in front, while the panel is pinned.
public enum NotchKey: Equatable, Sendable {
    case up, down
    /// ⌥↑ and ⌥↓: what has the focus, one place up or down its list.
    case raise, lower
    /// ← and →: the question before and after; → on a session card opens its page.
    case left, right
    /// 1 to 9, without ⌘: a question's answers.
    case digit(Int)
    /// ↩: Go, Resume, or the form's own action.
    case open
    /// ⌘↩: Resume with options.
    case openWithOptions
    /// ⌫: dismiss what has the focus (a suggestion).
    case delete
    /// ⌘L: later, and ⌘⌫: not at all. A question put off, or dropped.
    case later, drop
    /// ⌘F
    case find
    /// Tab inside a form.
    case tab
    /// ⌘+, ⌘− and ⌘0 on a canvas; ⌘0 shows all of it.
    case zoomIn, zoomOut, zoomToFit
    /// ⌘Z outside a text field: takes back what the section can still take back.
    case undo
    /// Any other character typed while no field has the keyboard: a note begins with it.
    case text(String)
}

/// What one section of the panel draws and does. The panel draws Limits itself;
/// Workspaces registers Projects while it runs, `QuestionsHost` and `AgentsHost` theirs. Every view returned observes
/// its own state: the panel installs them once and never rebuilds them on a publish.
@MainActor
public protocol NotchSection: AnyObject {
    /// How wide the page in front wants its content. The panel gives it that, or what the
    /// screen has. A section whose page changes says so (`NotchSections.pageChanged()`).
    var preferredContentWidth: CGFloat { get }
    /// The page in front takes the stage: nearly the whole screen (`NotchGeometry.stage`), pinned
    /// while it has it. `preferredContentWidth` then says nothing.
    var wantsStage: Bool { get }
    /// The page in front as a place, when it is one: opened again it is already there. nil for the
    /// pages only this section leads to.
    var place: PanelPlace? { get }
    /// Shows a page of this section, asked for from anywhere; false when there is no such page
    /// now. Only the page: the panel turns to the section and takes its size.
    func show(_ place: PanelPlace) -> Bool
    /// The page in front, as something that shows it again: where Back returns to.
    func wayBack() -> @MainActor () -> Void
    /// The section's content: under the switch row, above the footer, `layout.contentWidth`
    /// wide. Scrolls on its own where it is taller than its room.
    func content(layout: NotchShellLayout) -> AnyView
    /// The switch row's trailing side: the section's own actions, 24 × 24 each.
    func switchAccessory() -> AnyView
    /// The footer's status line, 10.5 pt.
    func footerStatus() -> AnyView
    /// What the footer shows before the pin: Limits' share button. Empty elsewhere.
    func footerAccessory() -> AnyView
    /// The footer's ⟳, with its own busy state.
    func refreshButton() -> AnyView
    /// ⌘R and the ⟳.
    func refresh()
    /// Esc: true when the section went back a screen or closed something of its own; false
    /// at its root, where Esc closes the panel. A page opened as a `PanelPlace` goes back through
    /// `NotchPresenting.goBack(from:)` first, as its Back button does.
    func escape() -> Bool
    /// A key the panel did not use: true when the section used it.
    func handleKey(_ key: NotchKey) -> Bool
    /// ↩, ↑ or ↓ while a text field has the keyboard: the field's own unless the section uses it,
    /// as a search does whose results the arrows go through. `isRepeat`: the key is held down.
    func handleKeyWhileWriting(_ key: NotchKey, isRepeat: Bool) -> Bool
    /// The section came into view (true) or left it (false): the panel opened on it, the
    /// switch moved to it or away, the panel closed.
    func visibilityChanged(_ visible: Bool)
    /// The panel opened (true) or closed (false), whichever section is in front: what keeps
    /// the switch's marks current on every section.
    func panelOpenChanged(_ open: Bool)
    /// True while the section holds something that rebuilding its view would lose — a form
    /// half filled, a creation's log: the closed panel then keeps the shell in the tree.
    var keepsAliveWhileClosed: Bool { get }
}

public extension NotchSection {
    var preferredContentWidth: CGFloat { NotchGeometry.contentWidth }
    var wantsStage: Bool { false }
    var place: PanelPlace? { nil }
    func show(_ place: PanelPlace) -> Bool { false }
    func wayBack() -> @MainActor () -> Void { {} }
    func switchAccessory() -> AnyView { AnyView(EmptyView()) }
    func footerAccessory() -> AnyView { AnyView(EmptyView()) }
    func escape() -> Bool { false }
    func handleKey(_ key: NotchKey) -> Bool { false }
    func handleKeyWhileWriting(_ key: NotchKey, isRepeat: Bool) -> Bool { false }
    func visibilityChanged(_ visible: Bool) {}
    func panelOpenChanged(_ open: Bool) {}
    var keepsAliveWhileClosed: Bool { false }
}

/// Which sections the panel has. Limits is always there; the others while whoever provides
/// them registers them.
@MainActor
public final class NotchSections: ObservableObject {
    @Published public private(set) var registered: [NotchTab: any NotchSection] = [:]

    public init() {}

    public func register(_ tab: NotchTab, _ section: any NotchSection) {
        if let current = registered[tab], current === section { return }
        registered[tab] = section
    }

    public func unregister(_ tab: NotchTab) {
        guard let gone = registered[tab] else { return }
        registered[tab] = nil
        // The panel only tells the sections it has.
        gone.visibilityChanged(false)
    }

    /// A section shows another page: the panel asks for its size again, at once, so the page is
    /// laid out at the size it gets and never at the one before it.
    public func pageChanged() {
        objectWillChange.send()
        onPageChange?()
    }

    /// The panel's own; the tests' sections have none.
    var onPageChange: (() -> Void)?

    public func section(_ tab: NotchTab) -> (any NotchSection)? { registered[tab] }

    /// The registered sections, in the switch's order.
    public var tabs: [NotchTab] { NotchTab.allCases.filter { registered[$0] != nil } }

    /// More than one: the panel draws the switch row.
    public var showsSwitch: Bool { tabs.count > 1 }
}

/// A section's number in the switch. Yellow means one thing only: this many sessions stand still
/// until the user does something. The rest is said quietly.
public struct NotchMark: Equatable, Sendable {
    public var needsYou = 0
    public var quiet = 0

    public init(needsYou: Int = 0, quiet: Int = 0) {
        self.needsYou = needsYou
        self.quiet = quiet
    }
}

/// The small marks the panel carries: sessions waiting for the user (a count on Projects),
/// the questions and the agents' numbers, and the sessions running as each account. Their
/// provider sets them.
@MainActor
public final class NotchBadges: ObservableObject {
    @Published public var projectsNeedYou = 0
    /// Yellow: sessions that stand still on a question. Quiet: the questions that can wait.
    @Published public var questions = NotchMark()
    /// Yellow: what waits for the user between sessions. Quiet: shared things in use.
    @Published public var agents = NotchMark()
    /// The sessions running as each account, by the account's config folder (as Limits
    /// lists it): the "N live" chip after its name.
    @Published public var liveByConfigDir: [String: Int] = [:]
    /// Opens Projects narrowed to the account in a config folder: what the chip does.
    public var openAccount: ((String) -> Void)?

    public init() {}

    public func mark(_ tab: NotchTab) -> NotchMark {
        switch tab {
        case .limits: return NotchMark()
        case .projects: return NotchMark(needsYou: projectsNeedYou)
        case .questions: return questions
        case .agents: return agents
        }
    }

    /// The live count for an account by its config folder, however the folder is spelled.
    public func live(configDir: String) -> Int {
        liveByConfigDir[Self.key(configDir)] ?? 0
    }

    /// One spelling of a config folder: `~` expanded, no trailing slash.
    nonisolated public static func key(_ dir: String) -> String {
        var path = (dir as NSString).expandingTildeInPath
        while path.count > 1 && path.hasSuffix("/") { path.removeLast() }
        return path
    }
}
