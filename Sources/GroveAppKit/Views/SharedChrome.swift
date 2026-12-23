// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import SwiftUI

/// A card's label in the screen's accent: Stats, Stats settings.
struct CardLabel: View {
    let title: String
    let systemImage: String
    @Environment(\.groveAccent) private var accent
    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: systemImage).foregroundStyle(accent)
            Text(title).foregroundStyle(.primary)
        }
        .font(.caption.weight(.semibold))
    }
}

/// An account's colour before its name; a quiet white for one the panel does not list.
public struct AccountDot: View {
    let color: Color?

    public init(_ color: Color?) { self.color = color }

    public var body: some View {
        Circle().fill(color ?? .white.opacity(0.45)).frame(width: 7, height: 7).accessibilityHidden(true)
    }
}

/// A section's caption: PROJECT FOLDER, WORKSPACES, LOOSE WORKTREES. 10 pt semibold
/// capitals, a little tracking, in the quietest white.
public struct SectionCaption: View {
    let title: String
    @Environment(\.colorSchemeContrast) private var systemContrast
    @Environment(\.renderContrast) private var renderContrast

    public init(title: String) { self.title = title }

    public var body: some View {
        Text(title)
            .font(.system(size: 10, weight: .semibold))
            .tracking(0.6)
            .foregroundStyle(.white.opacity((renderContrast ?? systemContrast) == .increased ? 0.6 : 0.36))
            .accessibilityAddTraits(.isHeader)
    }
}
