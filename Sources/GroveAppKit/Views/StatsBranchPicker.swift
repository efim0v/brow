// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import SwiftUI
import GroveCore

/// The branches of one repository to pick from, under its row on the Stats tab: a search
/// field and a list, the current branch first and the rest by their last commit.
///
/// Drawn in the panel and not as a menu: a menu of two hundred branches has no search, and
/// one is rebuilt under the pointer each time a count shows its progress.
struct StatsBranchPicker: View {
    let branches: [BranchTip]
    let selected: String
    let onPick: (String) -> Void

    @State private var query: String
    @FocusState private var isSearching: Bool
    @State private var hovered: String?
    @Environment(\.groveAccent) private var accent

    init(branches: [BranchTip], selected: String, query: String = "", onPick: @escaping (String) -> Void) {
        self.branches = branches
        self.selected = selected
        self.onPick = onPick
        _query = State(initialValue: query)
    }

    private static let rowHeight: CGFloat = 24
    /// The half row says that there are more.
    private static let rowsShown = 7.5
    /// With fewer branches than this all of them are in sight.
    private static let searchedFrom = 8

    var body: some View {
        let rows = statsBranchRows(branches, matching: query)
        VStack(alignment: .leading, spacing: 6) {
            if branches.count >= Self.searchedFrom {
                SnapshotSafeTextField(title: "Search \(branches.count) branches", text: $query)
                    .focused($isSearching)
                    .onSubmit { if let first = rows.first { onPick(first.name) } }
                    .onAppear { isSearching = true }
            }
            if rows.isEmpty {
                Text(branches.isEmpty ? "Reading branches…" : "No branch matches.")
                    .font(.caption).foregroundStyle(.secondary)
                    .frame(height: Self.rowHeight)
            } else {
                FadingScrollView {
                    LazyVStack(spacing: 0) { ForEach(rows, id: \.name) { row($0) } }
                }
                .frame(height: min(CGFloat(rows.count), Self.rowsShown) * Self.rowHeight)
            }
        }
    }

    private func row(_ branch: BranchTip) -> some View {
        Button { onPick(branch.name) } label: {
            HStack(spacing: 6) {
                Image(systemName: "checkmark")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(accent)
                    .opacity(branch.name == selected ? 1 : 0)
                Text(branch.name)
                    .font(.caption)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if branch.isCurrent {
                    Text("current")
                        .font(.caption2).foregroundStyle(.secondary)
                        .fixedSize()
                }
                Spacer(minLength: 8)
                Text(relativeAge(branch.date, now: .now))
                    .font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                    .fixedSize()
            }
            .padding(.horizontal, 6)
            .frame(height: Self.rowHeight)
            .background(.white.opacity(hovered == branch.name ? 0.08 : 0),
                        in: RoundedRectangle(cornerRadius: DesignRadius.field, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 ? branch.name : (hovered == branch.name ? nil : hovered) }
        .help(branch.name)
        .accessibilityAddTraits(branch.name == selected ? .isSelected : [])
    }
}
