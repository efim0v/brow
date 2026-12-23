// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import SwiftUI
import AppKit
import GroveCore

/// Commit graph tab (spec §6.2): repo selector, Canvas lane graph over the
/// last 300 commits of `git log --all` with lazy "Load more" paging, message/
/// author/relative-age columns, and ref chips (HEAD / local / origin/ remote /
/// tag) with a branch context menu: create workspace from branch, open Claude
/// in the branch's worktree (when checked out), copy name.
struct GraphScreen: View {
    @ObservedObject var state: AppState
    @Environment(\.isSnapshotRender) private var isSnapshotRender
    @Environment(\.groveHost) private var host
    @Environment(\.groveAccent) private var accent

    /// Shared with GraphLanesCanvas.
    static let rowHeight: CGFloat = 24
    /// Fixed 8-color palette; lane color = palette[lane % 8].
    static let lanePalette: [Color] = [.cyan, .green, .orange, .purple,
                                       .pink, .yellow, .red, .blue]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            repoStrip
            Divider()
            if state.graphNodes.isEmpty {
                emptyState
            } else {
                graphBody
            }
        }
        .task(id: autoSelectKey) {
            // Live default selection only; the snapshot fixture pre-loads
            // nodes. Re-runs when the project changes OR its scan lands
            // (repo paths appear), so a nil/stale selection — cleared by
            // AppState on project switch (v1.2.1 fix 1) — reloads the graph
            // for the new project's first repo.
            guard !isSnapshotRender,
                  let repo = graphAutoSelectRepo(current: state.graphRepoPath,
                                                 repos: state.selectedSnapshot?.repos ?? [])
            else { return }
            await state.loadGraph(repoPath: repo.path)
        }
    }

    /// .task identity for the auto-select: selected project + the scanned
    /// repo paths (the snapshot can land AFTER the screen appears).
    private struct AutoSelectKey: Equatable {
        let projectID: UUID?
        let repoPaths: [String]
    }

    private var autoSelectKey: AutoSelectKey {
        AutoSelectKey(projectID: state.selectedProjectID,
                      repoPaths: state.selectedSnapshot?.repos.map(\.path) ?? [])
    }

    // MARK: - Repo selector (pure SwiftUI capsules — snapshot-safe; NOT an
    // AppKit-backed Picker, which renders as an error placeholder offscreen)

    private var repoStrip: some View {
        HStack(spacing: 6) {
            Text("Repo")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            // One row of chips that scrolls sideways and never wraps a name: a project
            // with many repositories keeps its graph where it is.
            if isSnapshotRender {
                chips.fixedSize().frame(maxWidth: .infinity, alignment: .leading).clipped()
            } else {
                ScrollView(.horizontal, showsIndicators: false) { chips }
            }
            Text("\(state.graphNodes.count) commits")
                .font(.caption)
                .foregroundStyle(.tertiary)
                .fixedSize()
        }
        .padding(.horizontal, host.isNotch ? 0 : 12)
        .padding(.vertical, 8)
    }

    /// Selected chip = translucent capsule fill; idle chips keep their faint fill.
    private var chips: some View {
        HStack(spacing: 6) {
            ForEach(state.selectedSnapshot?.repos ?? [], id: \.path) { repo in
                let isSelected = repo.path == state.graphRepoPath
                Button {
                    Task { await state.loadGraph(repoPath: repo.path) }
                } label: {
                    Text(repo.dirName)
                        .font(.caption.weight(isSelected ? .semibold : .regular))
                        .lineLimit(1)
                        .fixedSize()
                        .padding(.horizontal, 9)
                        .padding(.vertical, 3)
                        .selectionCapsule(isOn: isSelected, idleOpacity: 0.04)
                }
                .buttonStyle(.plain)
            }
        }
    }

    // MARK: - Graph body (plain VStack in snapshots: ScrollView content is
    // not rendered offscreen)

    @ViewBuilder private var graphBody: some View {
        let rows = graphRows
        FadingScrollView {
            VStack(alignment: .leading, spacing: 0) {
                rows
            }
            .padding(.bottom, 8)
        }
    }

    private var graphRows: some View {
        let nodes = state.graphNodes
        let now = Date()
        let gutter = GraphGutter(nodes)
        let starts = gutter.textStarts(nodes)
        let expandedIndex = nodes.firstIndex { $0.hash == state.expandedCommit }
        let extra = expansionHeight()
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(zip(nodes, starts)), id: \.0.hash) { node, start in
                commitRow(node, now: now)
                    .frame(height: Self.rowHeight)
                    .padding(.leading, start)
                if node.hash == state.expandedCommit {
                    expandedCommitPanel()
                        .frame(height: extra)
                        .padding(.leading, start)
                }
            }
            if state.graphCanLoadMore {
                Button("Load more") {
                    Task { await state.loadMoreGraph() }
                }
                .controlSize(.small)
                .padding(.leading, starts.last ?? gutter.width)
                .padding(.vertical, 6)
            }
        }
        .background(alignment: .topLeading) {
            GraphLanesCanvas(nodes: nodes, spacing: gutter.spacing, expandedRow: expandedIndex, expandedExtra: extra)
                .frame(width: gutter.width, height: CGFloat(nodes.count) * Self.rowHeight + extra)
                .clipped()
        }
        .padding(.top, 4)
    }

    /// Height of the inline file-change panel below the expanded commit (0 when
    /// none): a small spinner while loading, else header + up to 10 file rows.
    private func expansionHeight() -> CGFloat {
        guard state.expandedCommit != nil else { return 0 }
        guard let files = state.expandedCommitFiles else { return 42 }
        return CGFloat(26 + min(files.count, 10) * 18 + 10)
    }

    private func commitRow(_ node: CommitNode, now: Date) -> some View {
        Button {
            Task { await state.expandCommit(node.hash) }
        } label: {
            HStack(spacing: 6) {
                refs(of: node)
                Text(node.subject)
                    .font(.callout)
                    .lineLimit(1)
                Spacer(minLength: 12)
                Text(node.author)
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                Text(relativeAge(node.date, now: now))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(width: 32, alignment: .trailing)
            }
            .padding(.trailing, 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(state.expandedCommit == node.hash ? Color.white.opacity(0.06) : .clear)
    }

    /// The file list for the expanded commit: per-file +adds/−dels + a total.
    @ViewBuilder private func expandedCommitPanel() -> some View {
        VStack(alignment: .leading, spacing: 3) {
            if let files = state.expandedCommitFiles {
                let adds = files.reduce(0) { $0 + max(0, $1.additions) }
                let dels = files.reduce(0) { $0 + max(0, $1.deletions) }
                HStack(spacing: 8) {
                    Text("\(files.count) file\(files.count == 1 ? "" : "s")")
                        .font(.caption2).foregroundStyle(.secondary)
                    Spacer(minLength: 8)
                    Text("+\(adds)").foregroundStyle(accent)
                    Text("−\(dels)").foregroundStyle(Palette.negative)
                }
                .font(.caption2.weight(.semibold).monospacedDigit())
                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(files) { f in
                            HStack(spacing: 8) {
                                Text(f.path).lineLimit(1).truncationMode(.middle)
                                Spacer(minLength: 8)
                                if f.isBinary {
                                    Text("bin").foregroundStyle(.tertiary)
                                } else {
                                    Text("+\(f.additions)").foregroundStyle(accent)
                                    Text("−\(f.deletions)").foregroundStyle(Palette.negative)
                                }
                            }
                            .font(.caption2.monospacedDigit())
                        }
                    }
                }
            } else {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Loading changes…").font(.caption2).foregroundStyle(.secondary)
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.white.opacity(0.04))
    }

    // MARK: - Ref chips

    private func chipColor(_ kind: RefKind) -> Color {
        switch kind {
        case .head: return .green
        case .local: return .cyan
        case .remote: return .purple
        case .tag: return .orange
        }
    }

    /// The commit's branches and tags: two at most, the names cut in the middle — shorter
    /// when two share the row — and "+N" for the rest, so the subject keeps its room.
    @ViewBuilder private func refs(of node: CommitNode) -> some View {
        let chips = visibleRefChips(refChips(node.refs))
        ForEach(chips.shown) { chip in
            refChipView(chip, limit: chips.shown.count == 1 ? 28 : 16)
        }
        if !chips.folded.isEmpty {
            Text("+\(chips.folded.count)")
                .font(.caption2.weight(.medium).monospacedDigit())
                .foregroundStyle(.secondary)
                .fixedSize()
                .contextMenu {
                    ForEach(chips.folded) { chip in
                        Menu(chip.name) { chipMenu(chip) }
                    }
                }
                .help(chips.folded.map(\.rawRef).joined(separator: "\n"))
        }
    }

    private func refChipView(_ chip: RefChip, limit: Int) -> some View {
        HStack(spacing: 3) {
            switch chip.kind {
            case .head: Image(systemName: "arrowtriangle.right.fill").font(.system(size: 7))
            case .remote: Image(systemName: "cloud.fill").font(.system(size: 7))
            case .tag: Image(systemName: "tag.fill").font(.system(size: 7))
            case .local: EmptyView()
            }
            Text(middleTruncated(chip.name, limit: limit))
                .font(.caption2.weight(chip.kind == .head ? .bold : .medium))
        }
        .fixedSize()
        .foregroundStyle(chipColor(chip.kind))
        .padding(.horizontal, 7)
        .padding(.vertical, 2)
        .background(chipColor(chip.kind).opacity(0.18), in: Capsule())
        .overlay(Capsule().strokeBorder(chipColor(chip.kind).opacity(0.5)))
        .contextMenu { chipMenu(chip) }
        .help(chip.rawRef)
    }

    /// Spec §6.2 branch-chip actions. Tags only get Copy.
    @ViewBuilder private func chipMenu(_ chip: RefChip) -> some View {
        if let branch = chip.branch {
            Button("Create workspace from this branch…") {
                // Creation is a full-screen panel state, never an overlay.
                guard let id = state.selectedProjectID else { return }
                state.createPrefill = CreatePrefill(name: sanitizedWorkspaceName(fromBranch: branch),
                                                    branch: branch, forkFrom: nil, base: branch)
                state.open(.createWorkspace(id))
            }
            if let snapshot = state.selectedSnapshot,
               let location = worktreeLocation(forBranch: branch, in: snapshot) {
                Button("Open Claude in \(location.title)") {
                    let account = state.defaultLaunchAccount
                        ?? AccountConfig(name: "default", configDir: "~/.claude")
                    Task {
                        await state.launchClaude(cwd: location.cwd, title: location.title,
                                                 account: account, resume: nil)
                    }
                }
            } else {
                Button("Open Claude in worktree of this branch") {}
                    .disabled(true)
                    .help("Branch is not checked out in any scanned worktree")
            }
        }
        Button("Copy name") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(chip.branch ?? chip.name, forType: .string)
        }
    }

    // MARK: - Empty state (spec §7)

    private var emptyState: some View {
        VStack(spacing: 8) {
            Image(systemName: "point.3.connected.trianglepath.dotted")
                .font(.largeTitle)
                .foregroundStyle(.secondary)
            Text(state.selectedSnapshot == nil
                 ? "No scan data yet — refresh first (⌘R)."
                 : "Pick a repo to load its commit graph.")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// All lanes/dots/links for the loaded page, drawn in one Canvas behind the
/// text rows. Row i center sits at y = i*rowHeight + rowHeight/2; lane L dot
/// at x = GraphGutter.inset + L*spacing. Parent links: straight vertical segment
/// on the same lane, a cubic S-curve across lanes, and a short fading stub
/// when the parent is beyond the loaded page.
struct GraphLanesCanvas: View {
    let nodes: [CommitNode]
    /// `GraphGutter.spacing`.
    let spacing: CGFloat
    /// The expanded commit's row index and the extra vertical space below it, so
    /// rows AFTER it shift down by that amount and their dots stay aligned.
    var expandedRow: Int? = nil
    var expandedExtra: CGFloat = 0

    var body: some View {
        Canvas { context, _ in
            // First row wins on duplicate hashes (defense in depth — AppState
            // dedups pages, but a trap inside Canvas would crash the whole
            // menu-bar app; same pattern as TreeModel's session map).
            let rowOf = Dictionary(nodes.enumerated().map { ($0.element.hash, $0.offset) },
                                   uniquingKeysWith: { first, _ in first })
            func yShift(_ row: Int) -> CGFloat {
                if let e = expandedRow, row > e { return expandedExtra }
                return 0
            }
            func center(lane: Int, row: Int) -> CGPoint {
                CGPoint(x: GraphGutter.inset + CGFloat(lane) * spacing,
                        y: CGFloat(row) * GraphScreen.rowHeight + GraphScreen.rowHeight / 2 + yShift(row))
            }
            func color(_ lane: Int) -> Color {
                GraphScreen.lanePalette[lane % GraphScreen.lanePalette.count]
            }

            // Links under the dots.
            for (row, node) in nodes.enumerated() {
                let from = center(lane: node.lane, row: row)
                for parentHash in node.parents {
                    guard let parentRow = rowOf[parentHash] else {
                        var stub = Path()
                        stub.move(to: from)
                        stub.addLine(to: CGPoint(x: from.x, y: from.y + GraphScreen.rowHeight / 2))
                        context.stroke(stub, with: .color(color(node.lane).opacity(0.35)),
                                       lineWidth: 1.5)
                        continue
                    }
                    let parent = nodes[parentRow]
                    let to = center(lane: parent.lane, row: parentRow)
                    var path = Path()
                    path.move(to: from)
                    if parent.lane == node.lane {
                        path.addLine(to: to)
                    } else {
                        // Take the horizontal offset in a SHORT rounded bend near
                        // the lower-lane endpoint; the higher (branch) lane stays
                        // straight-vertical for the rest, so a branch never drifts
                        // diagonally across many rows (issue #3).
                        let bend = min(GraphScreen.rowHeight, abs(to.y - from.y))
                        if node.lane > parent.lane {
                            // Child in the higher lane: vertical, then bend to the parent.
                            let turnY = to.y - bend
                            path.addLine(to: CGPoint(x: from.x, y: turnY))
                            let midY = (turnY + to.y) / 2
                            path.addCurve(to: to,
                                          control1: CGPoint(x: from.x, y: midY),
                                          control2: CGPoint(x: to.x, y: midY))
                        } else {
                            // Child in the lower lane: bend up into the branch lane, then vertical.
                            let turnY = from.y + bend
                            let midY = (from.y + turnY) / 2
                            path.addCurve(to: CGPoint(x: to.x, y: turnY),
                                          control1: CGPoint(x: from.x, y: midY),
                                          control2: CGPoint(x: to.x, y: midY))
                            path.addLine(to: to)
                        }
                    }
                    // The branch-side (higher) lane owns the link color, so a
                    // feature lane keeps its color through fork and merge.
                    let owner = max(node.lane, parent.lane)
                    context.stroke(path, with: .color(color(owner).opacity(0.8)), lineWidth: 1.5)
                }
            }

            // Dots on top.
            for (row, node) in nodes.enumerated() {
                let p = center(lane: node.lane, row: row)
                let dot = CGRect(x: p.x - 3.5, y: p.y - 3.5, width: 7, height: 7)
                context.fill(Path(ellipseIn: dot), with: .color(color(node.lane)))
            }
        }
        .allowsHitTesting(false)
    }
}
