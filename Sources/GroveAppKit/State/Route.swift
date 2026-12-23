// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Foundation
import GroveCore

/// The panel's navigation state machine: at any moment the panel shows ONE
/// scope (general -> specific), never an overlay. RootView switches over this
/// and animates transitions; AppState.open/goBack mutate it.
public enum Route: Hashable {
    case projects
    case project(UUID)
    case projectSettings(UUID)
    case createWorkspace(UUID)
    /// The Stats-tab settings page (directory+file exclusion tree). Reached from a
    /// gear affordance on the Stats tab; backs out to its project (the Stats tab).
    case statsSettings(UUID)
    /// Sessions discovered disk-wide that don't match any configured project.
    /// Shown as a sibling entry in the projects navigation (footer or cards area).
    case otherSessions
    /// One session, by its id: its last messages, what it has used, its agents. Opened by a click
    /// on its card, and from other sections (`PanelPlace`).
    case session(String)
    /// The accounts a session moves through, by its id.
    case queue(String)
    /// New session / Resume with options: `AppState.launchRequest`, pushed over the screen
    /// it was asked from (`AppState.launchOrigin`), which it goes back to.
    case launch

    /// Scope depth, used to classify a route change as push (deeper or equal)
    /// or pop (shallower) for the transition direction.
    public var depth: Int {
        switch self {
        case .projects: return 0
        case .project, .otherSessions: return 1
        case .projectSettings, .createWorkspace, .statsSettings, .session: return 2
        case .launch, .queue: return 3
        }
    }

    /// Explicit back-map: createWorkspace/projectSettings/statsSettings -> their
    /// project; project/otherSessions -> projects; projects -> itself (root). The launch
    /// form goes back to the screen it was opened from (`AppState.cancelLaunch`), and a page the
    /// host opened to where it was asked for (`AppState.goBackToPlace`), this map aside.
    public var backRoute: Route {
        switch self {
        case .projects: return .projects
        case .project, .otherSessions, .launch, .session: return .projects
        case .queue(let id): return .session(id)
        case .projectSettings(let id), .createWorkspace(let id), .statsSettings(let id):
            return .project(id)
        }
    }
}

// MARK: - The width a page asks for

extension Route {
    /// The width a page's content wants from its host, which gives it that or what the screen
    /// has. Lists and short forms read best narrow; a row that ends in a control needs its
    /// name and the control side by side; the graph's text and the year of statistics take what
    /// they can use. Never less than `narrow`, so a page fits a host that has no more.
    public func preferredContentWidth(tab: MainTab, graph: [CommitNode]) -> CGFloat {
        switch self {
        case .projects, .launch, .statsSettings, .queue: return PageWidth.narrow
        case .otherSessions, .projectSettings, .createWorkspace, .session: return PageWidth.form
        case .project:
            switch tab {
            case .workspaces: return PageWidth.form
            case .graph: return max(PageWidth.form, GraphGutter(graph).width + PageWidth.graphText)
            case .stats: return PageWidth.stats
            }
        }
    }
}

public enum PageWidth {
    public static let narrow: CGFloat = 432
    public static let form: CGFloat = 560
    /// Twice the months of the 432 pt page in the year of commits.
    public static let stats: CGFloat = 720
    /// The commits beside the lanes: chips, subject, author, age.
    public static let graphText: CGFloat = 440
}

/// What the panel can ask the host's Settings window to show.
public enum WorkspacesSettingsLink: Sendable, Equatable {
    /// Workspaces' own settings: projects, folders, the safety net, the material.
    case workspaces
    /// The accounts, with their sharing, capture and default model.
    case accounts
}
