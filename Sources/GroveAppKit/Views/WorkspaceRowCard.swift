// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import SwiftUI
import GroveCore

/// One workspace node (spec §6.1): collapsed header with name + badge strip,
/// expandable body with per-repo chips, session rows and the Claude/cmux
/// action bar. All actions go through AppState (errors land in actionError).
struct WorkspaceRowCard: View {
    @ObservedObject var state: AppState
    let workspace: FeatureWorkspace
    let badges: WorkspaceBadges
    let isExpanded: Bool
    let now: Date
    let onToggle: () -> Void
    /// Opens the create screen prefilled with forkFrom = this workspace
    /// ("+ child workspace", spec §6.1 node context).
    var onCreateChild: (() -> Void)? = nil
    /// ImageRenderer landmine (verified in this task's PNGs): SwiftUI `Menu`
    /// and `.buttonStyle(.link)` render as yellow/crossed placeholders
    /// offscreen — snapshot mode swaps in static lookalikes.
    @Environment(\.isSnapshotRender) private var isSnapshotRender
    @Environment(\.groveAccent) private var accent
    /// The nested-worktree fold; closed by default so a workspace with 28 of them
    /// opens to its four real repos and a one-line count.
    @State private var nestedExpanded = false
    /// The nested worktrees' numbers by path, read when the fold opens: there can be
    /// hundreds, and a scan does not ask about them.
    @State private var nestedNumbers: [String: AppState.NestedNumbers] = [:]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            header
            if isExpanded {
                Divider()
                repoChips
                if !workspace.nestedWorktrees.isEmpty {
                    nestedWorktreeList
                }
                if !workspace.sessions.isEmpty {
                    sessionRows
                }
                actionBar
            }
        }
        .padding(10)
        .glassCard()
        .contextMenu {
            if let onCreateChild {
                Button("New child workspace…") { onCreateChild() }
            }
        }
    }

    // MARK: - Header + badges

    private var header: some View {
        Button(action: onToggle) {
            HStack(spacing: 8) {
                Circle()
                    .fill(ageColor)
                    .frame(width: 8, height: 8)
                Text(workspace.name)
                    .font(.system(.body, design: .rounded).weight(.semibold))
                    .lineLimit(1)
                Spacer(minLength: 12)
                badgeStrip
                Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var ageColor: Color {
        switch badges.ageBucket {
        case .fresh: return accent
        case .aging: return Palette.mid
        case .stale: return Palette.negative
        case .unknown: return Palette.neutral
        }
    }

    /// Traffic-light age, dirty total, busy/waiting/resumable counts.
    private var badgeStrip: some View {
        HStack(spacing: 10) {
            if let days = badges.ageDays {
                Label("\(days)d", systemImage: "clock")
                    .foregroundStyle(ageColor)
            }
            if let dirty = badges.dirtyTotal {
                if dirty > 0 {
                    Label("\(dirty)", systemImage: "pencil")
                        .foregroundStyle(Palette.mid)
                } else {
                    Image(systemName: "checkmark")
                        .foregroundStyle(.secondary)
                }
            }
            if badges.busyCount > 0 {
                Label("\(badges.busyCount)", systemImage: "circle.fill")
                    .foregroundStyle(accent)
            }
            if badges.waitingCount > 0 {
                Label("\(badges.waitingCount)", systemImage: "circle.fill")
                    .foregroundStyle(Palette.mid)
            }
            if badges.resumableCount > 0 {
                Label("\(badges.resumableCount)", systemImage: "circle.dotted")
                    .foregroundStyle(.secondary)
            }
        }
        .font(.caption)
        .labelStyle(.titleAndIcon)
    }

    // MARK: - Repo chips (branch, start point, +ahead/−behind, dirty; path as tooltip)

    private var repoChips: some View {
        // `.fixedSize(…vertical: true)` makes the row take the TALLEST chip's
        // intrinsic height; each chip then stretches to that height via the
        // `maxHeight: .infinity` frame below, so sibling chips are always the
        // same size (equal width from `maxWidth: .infinity`, equal height here).
        HStack(alignment: .top, spacing: 6) {
            ForEach(workspace.repos, id: \.repo.path) { repoState in
                VStack(alignment: .leading, spacing: 3) {
                    // Line 1: repo name (truncate the middle, never wrap by syllable).
                    HStack(spacing: 4) {
                        Image(systemName: "shippingbox")
                        Text(repoState.repo.dirName).fontWeight(.medium)
                            .lineLimit(1).truncationMode(.middle)
                    }
                    // Line 2: the branch, on its OWN line — single line, middle-
                    // truncated so a long `feat/…` reads cleanly instead of
                    // wrapping per-syllable. Full name stays in the path tooltip.
                    Text(repoState.entry.branch ?? "detached")
                        .lineLimit(1).truncationMode(.middle)
                        .foregroundStyle(.secondary)
                    // Line 3: base + ahead/behind + dirty, their own compact row.
                    HStack(spacing: 6) {
                        if let meta = repoState.meta {
                            Text("from \(meta.baseBranch)")
                                .foregroundStyle(.tertiary)
                                .lineLimit(1).truncationMode(.middle)
                            Text("+\(meta.ahead)").foregroundStyle(accent)
                            Text("−\(meta.behind)").foregroundStyle(Palette.negative)
                            ChangesMark(count: meta.dirtyCount)
                        }
                        if let error = repoState.scanError {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(Palette.negative)
                                .help(error)
                        }
                    }
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                }
                .font(.caption)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                // Repeated mid-row elements: a ConcentricRectangle resolves its
                // corners against the GlassCard container, so a chip adjacent to
                // a card corner inherits the card radius while an inner/mid-row
                // chip collapses to the floor — sibling chips render with
                // different corners (visual bug). A FIXED continuous radius keeps
                // every chip identical. The chip is inset from the card edge by
                // the card's 10pt content padding, so its concentric radius is
                // nested(parent: .card, inset: 10).
                .background(.white.opacity(0.06), in: RoundedRectangle(
                    cornerRadius: DesignRadius.nested(parent: DesignRadius.card, inset: 10),
                    style: .continuous))
                .help(repoState.entry.path)
            }
        }
        // Size the row to the tallest chip's intrinsic height so every chip
        // stretches to match (see the `maxHeight: .infinity` frame above).
        .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: - Nested worktrees — parked inside the workspace by agent runs or by hand

    private var nestedWorktreeList: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button {
                nestedExpanded.toggle()
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: nestedExpanded ? "chevron.down" : "chevron.right").font(.caption2)
                    Image(systemName: "square.stack.3d.down.right").font(.caption2)
                    Text("Nested worktrees").font(.caption.weight(.semibold))
                    Text("\(workspace.nestedWorktrees.count)").font(.caption2).foregroundStyle(.tertiary)
                    Spacer()
                }
                .foregroundStyle(.secondary)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if nestedExpanded {
                ForEach(workspace.nestedWorktrees, id: \.entry.path) { state in
                    HStack(spacing: 6) {
                        Text(relativeNestedPath(state.entry.path))
                            .fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                        Text(state.entry.branch ?? "detached")
                            .foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 8)
                        if let meta = nestedNumbers[state.entry.path]?.meta {
                            Text("+\(meta.ahead)").foregroundStyle(accent)
                            Text("−\(meta.behind)").foregroundStyle(Palette.negative)
                            ChangesMark(count: meta.dirtyCount)
                        }
                    }
                    .font(.caption)
                    .help(state.entry.path)
                }
            }
        }
        .padding(8)
        .background(sessionTableBackground)
        // Again when a scan found something new in the workspace: a commit in one of them, or
        // a base that moved, which its own checkouts show. Closing the fold ends the read that
        // runs, and the next opening counts everything afresh.
        .task(id: nestedExpanded ? workspace.nestedWorktrees + workspace.repos : []) {
            guard nestedExpanded, !isSnapshotRender else {
                if !nestedNumbers.isEmpty { nestedNumbers = [:] }
                return
            }
            await state.readNumbers(of: workspace.nestedWorktrees, known: nestedNumbers) { nestedNumbers = $0 }
        }
    }

    /// `wt/panel-live` for `<umbrella>/wt/panel-live`.
    private func relativeNestedPath(_ path: String) -> String {
        let prefix = workspace.umbrellaPath + "/"
        return path.hasPrefix(prefix) ? String(path.dropFirst(prefix.count)) : (path as NSString).lastPathComponent
    }

    // MARK: - Sessions: one row each, with Go or Resume and the session's own menu

    private var sessionRows: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(workspace.sessions, id: \.id) { session in
                // In the workspace's own card its place goes without saying; a branch other
                // than the workspace's is said.
                let branch = session.preview?.gitBranch ?? session.gitBranch
                SessionPreviewCard(state: state, session: session,
                                   place: branch.flatMap { $0.isEmpty || workspace.repos.contains { $0.entry.branch == branch } ? nil : $0 },
                                   cmuxWorkspaceId: workspace.cmuxWorkspaces.first?.id, density: .full,
                                   highlight: state.searchNeedle)
            }
        }
    }

    @ViewBuilder private var sessionTableBackground: some View {
        let shape = RoundedRectangle(cornerRadius: DesignRadius.field, style: .continuous)
        if isSnapshotRender {
            shape.fill(.white.opacity(0.05)).overlay(shape.strokeBorder(.white.opacity(0.12)))
        } else {
            shape.fill(.black.opacity(0.22)).overlay(shape.strokeBorder(.white.opacity(0.08)))
        }
    }

    private func liveProcess(for session: ClaudeSession) -> LiveProcess? {
        // By id: one process runs one session, the same join every screen uses.
        workspace.liveProcesses.liveProcess(forSessionId: session.id, cwd: session.cwd)
    }

    private func open(_ session: ClaudeSession) {
        let account = state.config.accounts.first { $0.name == session.accountName }
            ?? state.defaultLaunchAccount
            ?? AccountConfig(name: "default", configDir: "~/.claude")
        Task {
            await state.goToSession(session, fallbackCwd: workspace.umbrellaPath,
                                    fallbackTitle: workspace.name, account: account)
        }
    }

    // MARK: - Action bar: New Claude (account menu), Resume, go-to-cmux

    private var actionBar: some View {
        HStack(spacing: 8) {
            if isSnapshotRender {
                // Menu draws a yellow placeholder offscreen — a plain Button
                // (which renders fine) stands in with the primary action.
                Button("New session") {
                    if let account = state.defaultLaunchAccount { launch(account: account) }
                }
            } else {
                Menu("New session") {
                    ForEach(state.accounts) { account in
                        Button(state.menuTitle("", account)) { launch(account: account.config) }
                    }
                } primaryAction: {
                    // Single click launches on the project's default account
                    // (falling back to the first one), spec §6.1.
                    if let account = state.defaultLaunchAccount { launch(account: account) }
                }
                .menuStyle(.button)
                .fixedSize()
            }

            Button("Resume") {
                if let session = latestResumable { open(session) }
            }
            .disabled(latestResumable == nil)

            cmuxButton
            if let onCreateChild {
                Button {
                    onCreateChild()
                } label: {
                    Label("Child", systemImage: "plus")
                }
                .help("Create a stacked child workspace forked from this one")
            }
            Spacer()
        }
        .font(.caption)
        .controlSize(.small)
    }

    /// Newest session that has no matching live process (sessions arrive
    /// sorted newest-first from WorkspaceService).
    private var latestResumable: ClaudeSession? {
        workspace.sessions.first { liveProcess(for: $0) == nil }
    }

    private func launch(account: AccountConfig) {
        state.beginNew(cwd: workspace.umbrellaPath, title: workspace.name, account: account)
    }

    private var cmuxButton: some View {
        CmuxButton(state: state, matches: workspace.cmuxWorkspaces,
                   newWorkspaceCwd: workspace.umbrellaPath,
                   newWorkspaceTitle: workspace.name)
    }
}

/// The files changed in a checkout: how many, a tick for none, and nothing at all while
/// nobody has looked.
struct ChangesMark: View {
    let count: Int?

    var body: some View {
        if let count {
            Text(count > 0 ? "✎\(count)" : "✓").foregroundStyle(count > 0 ? Palette.mid : .secondary)
        }
    }
}

/// The cmux action for one worktree context (workspace action bar / loose
/// row). Matches come from current_directory equality — but a cmux
/// workspace's current_directory is the cwd of its FOCUSED PANE, i.e.
/// transient: any long-lived workspace merely cd'd into the worktree gets
/// matched (v1.2.1 fix 2, diagnosed live). So with matches the button is a
/// Menu — "Go to <title>" per match PLUS "New cmux workspace here" as the
/// escape hatch — whose primaryAction (plain click) jumps to the match. With no
/// match it stays the plain "cmux" button (spec §6.1: never a dead control). The
/// plain click asks cmux for its workspaces either way, and opens a new one only
/// when none is there: the matches here can be older than what cmux has now.
struct CmuxButton: View {
    @ObservedObject var state: AppState
    let matches: [CmuxWorkspace]
    let newWorkspaceCwd: String
    let newWorkspaceTitle: String
    /// Menu renders as a yellow placeholder under ImageRenderer — snapshot
    /// mode swaps in a plain-Button lookalike with the primary action, so the
    /// PNGs keep showing the same "cmux" label.
    @Environment(\.isSnapshotRender) private var isSnapshotRender

    var body: some View {
        if matches.isEmpty {
            Button("cmux") { goThere() }
                .help("Go to the cmux workspace here, or open a new one")
        } else if isSnapshotRender {
            Button("cmux") { goThere() }
        } else {
            Menu("cmux") {
                ForEach(matches, id: \.id) { match in
                    Button("Go to “\(match.title.isEmpty ? match.id : match.title)”") {
                        Task { await state.goToCmux(match) }
                    }
                }
                Divider()
                Button("New cmux workspace here") { openShell() }
            } primaryAction: {
                goThere()
            }
            .menuStyle(.button)
            .fixedSize()
            .help("Click: go to the matched cmux workspace; menu: all matches or a new one")
        }
    }

    private func goThere() {
        Task { await state.goToCmux(in: newWorkspaceCwd, title: newWorkspaceTitle, known: matches) }
    }

    private func openShell() {
        Task { await state.openCmuxShell(cwd: newWorkspaceCwd, title: newWorkspaceTitle) }
    }
}
