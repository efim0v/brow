// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import GroveAppKit

extension PanelPlace {
    /// The section that draws it.
    var tab: NotchTab {
        switch self {
        case .session, .queue: return .projects
        case .question, .tree: return .questions
        case .shared: return .agents
        }
    }
}

/// The way back from the pages opened with `NotchPresenting.open(_:)`, newest last. A page's own
/// Back asks here first, by the place it is; what a section does between its own pages
/// (Projects' `Route.backRoute`) stays its own.
@MainActor
struct NotchTrail {
    struct Step {
        /// The section it was asked for in.
        let tab: NotchTab
        let place: PanelPlace
        /// Shows the page the place's own section had in front before.
        let restore: @MainActor () -> Void
    }

    /// More steps than anyone goes back; a trail that only grows would keep every closure.
    static let limit = 20
    private(set) var steps: [Step] = []

    mutating func add(_ step: Step) {
        steps.append(step)
        if steps.count > Self.limit { steps.removeFirst(steps.count - Self.limit) }
    }

    /// The step that led to `place`, taken off the trail; nil when the newest one led elsewhere:
    /// the page was reached another way, and the section knows its own way back.
    mutating func leave(_ place: PanelPlace) -> Step? {
        guard steps.last?.place.page == place.page else { return nil }
        return steps.removeLast()
    }

    mutating func clear() { steps.removeAll() }
}
