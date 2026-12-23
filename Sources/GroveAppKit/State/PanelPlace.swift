// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Foundation

/// A page that can be opened from anywhere — a card in Projects, a question, a notification —
/// whichever section of the host's panel draws it. Whoever opens one names the place, never
/// the section or the view: Back and Esc on it return to where it was asked for.
public enum PanelPlace: Hashable, Sendable {
    /// A session's page, by its id.
    case session(String)
    /// The queue of accounts of a session, by its id.
    case queue(String)
    /// One question's card, by its id.
    case question(String)
    /// The question tree on its canvas: at a question or a branch, or as a whole.
    case tree(at: String?)
    /// A thing sessions share, by its name.
    case shared(String)

    /// The same for places that are one page: the canvas moves to where it is opened at, it is not
    /// another one.
    public var page: PanelPlace {
        if case .tree = self { return .tree(at: nil) }
        return self
    }
}

extension Route {
    /// The page as a place anyone can open; nil for the pages only Projects leads to.
    public var place: PanelPlace? {
        switch self {
        case .session(let id): return .session(id)
        case .queue(let id): return .queue(id)
        case .projects, .project, .projectSettings, .createWorkspace, .statsSettings, .otherSessions, .launch: return nil
        }
    }

    /// The route of a place Projects draws; nil for the places of other sections.
    public init?(place: PanelPlace) {
        switch place {
        case .session(let id): self = .session(id)
        case .queue(let id): self = .queue(id)
        case .question, .tree, .shared: return nil
        }
    }
}
