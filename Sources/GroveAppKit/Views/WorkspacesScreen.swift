// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import SwiftUI
import GroveCore

/// Box-drawing-style connector lanes for one tree row, drawn with Canvas:
/// columns 0..<depth carry ancestor trunks (a vertical │ when that lineage
/// continues below this row), column `depth` draws this node's elbow
/// (├─ when more siblings follow, └─ for the last one). Rows stack with
/// spacing 0, so per-row full-height trunks join into continuous lines.
struct TreeConnector: View {
    let depth: Int
    let ancestorContinues: [Bool]
    let isLast: Bool
    @Environment(\.groveAccent) private var accent

    static let indent: CGFloat = 20
    /// The depth ramp: every connector lane is the accent, stepped down in opacity by depth
    /// so nested columns stay distinguishable while the tree reads as one hierarchy.
    static let ramp: [Double] = [1, 0.8, 0.62, 0.48, 0.38, 0.3]

    var body: some View {
        Canvas { context, size in
            let midY = size.height / 2
            func centerX(_ column: Int) -> CGFloat {
                CGFloat(column) * Self.indent + Self.indent / 2
            }
            func color(_ column: Int) -> GraphicsContext.Shading {
                .color(accent.opacity(Self.ramp[column % Self.ramp.count] * 0.8))
            }

            for column in 0..<depth where column < ancestorContinues.count && ancestorContinues[column] {
                var trunk = Path()
                trunk.move(to: CGPoint(x: centerX(column), y: 0))
                trunk.addLine(to: CGPoint(x: centerX(column), y: size.height))
                context.stroke(trunk, with: color(column), lineWidth: 1.5)
            }

            var elbow = Path()
            elbow.move(to: CGPoint(x: centerX(depth), y: 0))
            elbow.addLine(to: CGPoint(x: centerX(depth), y: isLast ? midY : size.height))
            context.stroke(elbow, with: color(depth), lineWidth: 1.5)

            var arm = Path()
            arm.move(to: CGPoint(x: centerX(depth), y: midY))
            arm.addLine(to: CGPoint(x: size.width, y: midY))
            context.stroke(arm, with: color(depth), lineWidth: 1.5)
        }
        .allowsHitTesting(false)
    }
}

/// Primary tab (spec §6.1): the workspace TREE grown from the base branches,
/// a flat recency-sorted alternative ("≡ список"), and the loose-worktrees
/// section grouped by leaf directory name.
struct WorkspacesScreen: View {
    @ObservedObject var state: AppState
    /// Task 15 landmine flag: ImageRenderer does not render ScrollView content
    /// offscreen, so snapshot mode swaps the container to a plain stack.
    @Environment(\.isSnapshotRender) private var isSnapshotRender
    /// Task 18's seam for workspaces-expanded.png: workspace names in this set
    /// render expanded with zero interaction (unioned with `expanded` below).
    @Environment(\.snapshotExpandedWorkspaces) private var snapshotExpanded
    @Environment(\.groveAccent) private var accent

    @State private var expanded: Set<String> = []
    @State private var flatList = false
    @State private var looseExpanded = true
    /// The loose worktrees nobody works in, listed only when asked: a project can hold a
    /// hundred an agent or a script left behind.
    @State private var quietExpanded = false

    init(state: AppState) {
        _state = ObservedObject(wrappedValue: state)
    }

    var body: some View {
        if let id = state.selectedProjectID, state.missingProjects.contains(id) {
            missingFolder(id)
        } else if let snapshot = state.selectedSnapshot {
            content(snapshot: snapshot)
        } else {
            unscanned
        }
    }

    // MARK: - Content

    private func content(snapshot: ProjectSnapshot) -> some View {
        let now = Date()
        let allRows = buildWorkspaceTree(snapshot, now: now)
        let rows = filterTree(allRows, query: state.searchQuery)
        let visible = flatList ? flattenByRecency(rows) : rows
        return FadingScrollView(remembersPlace: true) {
            cardsColumn(snapshot: snapshot, visible: visible, now: now)
        }
    }

    /// Workspace creation is a full-screen panel state, never an overlay:
    /// stash the prefill and navigate to the createWorkspace route.
    private func openCreate(_ prefill: CreatePrefill) {
        guard let id = state.selectedProjectID else { return }
        state.createPrefill = prefill
        state.open(.createWorkspace(id))
    }

    /// The whole column, extracted so `content` can swap its container:
    /// ScrollView live, plain unscrolled stack in snapshot mode.
    private func cardsColumn(snapshot: ProjectSnapshot, visible: [WorkspaceTreeRow],
                             now: Date) -> some View {
        // Plain VStack, NOT LazyVStack: ImageRenderer renders lazy
        // containers blank, and workspace counts are small anyway.
        VStack(alignment: .leading, spacing: 0) {
            sessionsSection("PROJECT FOLDER", rows: projectFolderRows(snapshot: snapshot))
            workspacesCaption
            if visible.isEmpty {
                noWorkspacesHint(snapshot: snapshot)
            } else {
                if !flatList { baseHeader(snapshot: snapshot) }
                ForEach(visible) { row in
                    rowView(row, now: now)
                }
            }
            looseSection(snapshot: snapshot)
        }
        .padding(.bottom, 12)
    }

    // MARK: - The project's own folder

    private typealias SessionLine = (ref: SessionRef, status: SessionState, preview: SessionPreview?, place: String)

    @ViewBuilder
    private func sessionsSection(_ title: String, rows: [SessionLine]) -> some View {
        if !rows.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                SectionCaption(title: title).padding(.leading, 2)
                ForEach(onCards(rows), id: \.card) { _, row in
                    SessionPreviewCard(state: state, ref: row.ref, sessionState: row.status, preview: row.preview,
                                       place: row.place, density: .full, highlight: state.searchNeedle)
                }
            }
            .padding(.bottom, 14)
        }
    }

    /// A session that moves to another account keeps its card.
    private func onCards(_ rows: [SessionLine]) -> [(card: String, row: SessionLine)] {
        let listed = Set(rows.map(\.ref.sessionId))
        return rows.compactMap { row in
            state.queues.card(of: row.ref.sessionId, isLive: row.ref.isLive, lastActivity: row.ref.lastActivity, among: listed).map { ($0, row) }
        }
    }

    /// The sessions that ran in the project's own folder, or anywhere under it outside a
    /// workspace — what the project's Claude tab listed as "External". Their state comes
    /// from the Projects list's index where it knows it; the rest are closed.
    private func projectFolderRows(snapshot: ProjectSnapshot) -> [SessionLine] {
        guard let id = state.selectedProjectID else { return [] }
        let inSnapshot = Set((snapshot.workspaces.flatMap(\.sessions) + snapshot.loose.flatMap(\.sessions))
            .map { $0.cwd + "\u{0}" + $0.id })
        let indexed = Dictionary((state.recentSessionsByProject[id] ?? []).map { ($0.sessionId, $0) },
                                 uniquingKeysWith: { first, _ in first })
        let needle = state.searchNeedle
        var seen = Set<String>()
        return (state.externalSessionsByProject[id] ?? []).compactMap { session in
            let key = session.cwd + "\u{0}" + session.id
            guard !inSnapshot.contains(key), seen.insert(key).inserted else { return nil }
            let row = indexed[session.id]
            let status = row?.state ?? state.state(of: session)
            let ref = SessionRef(session: session, isLive: status.isLive, cmuxWorkspaceId: row?.cmuxWorkspaceId)
            guard needle.isEmpty || AppState.matches(session, needle: needle) else { return nil }
            let branch = session.preview?.gitBranch ?? session.gitBranch
            let place = branch.flatMap { $0.isEmpty ? nil : $0 } ?? (session.cwd as NSString).lastPathComponent
            return (ref, status, row?.preview ?? session.preview, place)
        }
    }

    /// WORKSPACES, with the tree/list switch.
    private var workspacesCaption: some View {
        HStack(spacing: 8) {
            SectionCaption(title: "WORKSPACES").padding(.leading, 2)
            Spacer()
            viewToggle
        }
        .padding(.bottom, 6)
    }

    private func rowView(_ row: WorkspaceTreeRow, now: Date) -> some View {
        let connectorWidth = flatList ? 0 : CGFloat(row.depth + 1) * TreeConnector.indent
        return WorkspaceRowCard(
            state: state,
            workspace: row.workspace,
            badges: row.badges,
            isExpanded: isExpanded(row.name),
            now: now,
            onToggle: { toggle(row.name) },
            onCreateChild: { openCreate(CreatePrefill(forkFrom: row.workspace)) }
        )
        .padding(.vertical, 3)
        .padding(.leading, connectorWidth)
        .background(alignment: .leading) {
            if !flatList {
                TreeConnector(depth: row.depth,
                              ancestorContinues: row.ancestorContinues,
                              isLast: row.isLast)
                    .frame(width: connectorWidth)
            }
        }
    }

    /// Interactive expansion unioned with the snapshot pre-expansion seam.
    private func isExpanded(_ name: String) -> Bool {
        expanded.contains(name) || snapshotExpanded.contains(name)
    }

    private func toggle(_ name: String) {
        if expanded.contains(name) {
            expanded.remove(name)
        } else {
            expanded.insert(name)
        }
    }

    /// Pure-SwiftUI tree/list toggle in the capsule style of ProjectScreen's
    /// tab strip (Task 15). NOT Picker(.segmented): segmented controls are
    /// AppKit-backed and ImageRenderer draws them as a yellow error
    /// placeholder offscreen. The selected pill is a translucent capsule
    /// (selectionCapsule); the SwiftUI GlassEffectContainer is gone — it crashes
    /// nested inside the AppKit NSGlassEffectView window substrate.
    private var viewToggle: some View {
        HStack(spacing: 2) {
            toggleButton("point.3.connected.trianglepath.dotted", isOn: !flatList,
                         help: "Tree") { flatList = false }
            toggleButton("list.bullet", isOn: flatList,
                         help: "Flat list") { flatList = true }
        }
    }

    private func toggleButton(_ systemImage: String, isOn: Bool, help: String,
                              action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 11))
                .foregroundStyle(isOn ? Color.white : Color.white.opacity(0.5))
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .selectionCapsule(isOn: isOn)
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(help)
    }

    /// The trunk all roots hang from: "base" plus the base branches seen by the scan.
    private func baseHeader(snapshot: ProjectSnapshot) -> some View {
        HStack(spacing: 8) {
            Circle()
                .fill(Color(white: 0.6))
                .frame(width: 7, height: 7)
                .padding(.leading, 7)   // centers on TreeConnector column 0
            Text("base")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
            Text(baseSummary(snapshot: snapshot))
                .font(.caption)
                .foregroundStyle(.tertiary)
            Spacer()
        }
        .padding(.bottom, 2)
    }

    private func baseSummary(snapshot: ProjectSnapshot) -> String {
        // Stacked children measure against their PARENT's feature branch, so only
        // root workspaces (parentName == nil) contribute real base branches here.
        let bases = Set(snapshot.workspaces
            .filter { $0.parentName == nil }
            .flatMap { workspace in
                workspace.repos.compactMap { $0.meta?.baseBranch }
            })
        return bases.sorted().joined(separator: " · ")
    }

    // MARK: - Loose worktrees, grouped by leaf directory name

    @ViewBuilder
    private func looseSection(snapshot: ProjectSnapshot) -> some View {
        let all = looseFiltered(snapshot: snapshot)
        if !all.isEmpty {
            let worked = all.filter { !$0.isQuiet }
            // One line together, not a row each.
            let quiet = all.filter(\.isQuiet)
            // A search lists what it finds, quiet or not.
            let showsQuiet = quietExpanded || !state.searchQuery.isEmpty
            // The accounts and their limits, once for every row's "New session" menu: per row
            // they were read again for each of a hundred rows on every publish.
            let launch = state.accounts.map { (account: $0, title: state.menuTitle("", $0)) }
            VStack(alignment: .leading, spacing: 6) {
                Button { looseExpanded.toggle() } label: {
                    HStack(spacing: 6) {
                        SectionCaption(title: "LOOSE WORKTREES").padding(.leading, 2)
                        // The ones listed; the quiet ones count on their own line.
                        if !worked.isEmpty {
                            Text("\(worked.count)").font(.system(size: 10, weight: .semibold)).foregroundStyle(.tertiary)
                        }
                        Image(systemName: looseExpanded ? "chevron.down" : "chevron.right")
                            .font(.system(size: 9, weight: .semibold)).foregroundStyle(.tertiary)
                        Spacer()
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                if looseExpanded {
                    ForEach(Self.looseGroups(worked), id: \.leaf) { group in
                        looseGroupView(group, launch: launch)
                    }
                    if !quiet.isEmpty {
                        Button { quietExpanded.toggle() } label: {
                            HStack(spacing: 6) {
                                Text(quiet.count == 1 ? "1 with no session" : "\(quiet.count) with no session")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Image(systemName: showsQuiet ? "chevron.down" : "chevron.right")
                                    .font(.system(size: 9, weight: .semibold)).foregroundStyle(.tertiary)
                                Spacer()
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help("Worktrees no session ran in: what agents and scripts left behind")
                        if showsQuiet {
                            ForEach(Self.looseGroups(quiet), id: \.leaf) { group in
                                looseGroupView(group, launch: launch)
                            }
                        }
                    }
                }
            }
            .padding(.top, 14)
        }
    }

    /// The loose worktrees the search finds (all of them without one).
    private func looseFiltered(snapshot: ProjectSnapshot) -> [LooseWorktree] {
        let query = state.searchQuery
        guard !query.isEmpty else { return snapshot.loose }
        return snapshot.loose.filter { loose in
            let leaf = (loose.entry.path as NSString).lastPathComponent
            return leaf.localizedCaseInsensitiveContains(query)
                || (loose.entry.branch?.localizedCaseInsensitiveContains(query) ?? false)
        }
    }

    /// Grouped by their folder's name, the groups in name order.
    static func looseGroups(_ loose: [LooseWorktree]) -> [(leaf: String, members: [LooseWorktree])] {
        let grouped = Dictionary(grouping: loose) { ($0.entry.path as NSString).lastPathComponent }
        return grouped.keys.sorted().map { (leaf: $0, members: grouped[$0]!) }
    }

    private func looseGroupView(_ group: (leaf: String, members: [LooseWorktree]),
                                launch: [(account: WorkspacesAccount, title: String)]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(group.leaf)
                .font(.system(size: 12, weight: .semibold))
            ForEach(group.members, id: \.entry.path) { loose in
                looseRow(loose, launch: launch)
            }
        }
        .padding(.vertical, 2)
    }

    private func looseRow(_ loose: LooseWorktree, launch: [(account: WorkspacesAccount, title: String)]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text(loose.repo.dirName)
                    .foregroundStyle(.secondary)
                Text(loose.entry.branch ?? "detached")
                if let meta = loose.meta {
                    Text("+\(meta.ahead)").foregroundStyle(accent)
                    Text("−\(meta.behind)").foregroundStyle(Palette.negative)
                    ChangesMark(count: meta.dirtyCount)
                }
                Spacer()
                if isSnapshotRender {
                    // ImageRenderer landmine (verified in this task's PNGs):
                    // Menu draws a yellow placeholder offscreen — a plain
                    // Button stands in with the primary (default-account) action.
                    Button("New session") {
                        if let account = state.defaultLaunchAccount {
                            launchLooseClaude(loose, account: account)
                        }
                    }
                } else {
                    // "New session", as on a workspace's row: the word "Claude" alone named the
                    // project's old Claude tab, and says nothing of what the button does.
                    Menu("New session") {
                        ForEach(launch, id: \.account.id) { entry in
                            Button(entry.title) {
                                launchLooseClaude(loose, account: entry.account.config)
                            }
                        }
                    } primaryAction: {
                        // Single click launches on the project's default
                        // account (falling back to the first one), spec §6.1.
                        if let account = state.defaultLaunchAccount {
                            launchLooseClaude(loose, account: account)
                        }
                    }
                    .menuStyle(.button)
                    .fixedSize()
                }
                if !loose.cmuxWorkspaces.isEmpty {
                    // Same escape-hatch Menu as the workspace cards (v1.2.1
                    // fix 2); a loose row with NO match keeps no cmux button,
                    // exactly as before.
                    CmuxButton(state: state, matches: loose.cmuxWorkspaces,
                               newWorkspaceCwd: loose.entry.path,
                               newWorkspaceTitle: (loose.entry.path as NSString).lastPathComponent)
                }
            }
            // Spec §2: loose rows list their sessions too, with the same
            // Resume / go-to routing as workspace cards (goToSession picks the
            // hook-mapped cmux workspace first, and resumes it otherwise).
            ForEach(loose.sessions, id: \.id) { session in
                SessionPreviewCard(state: state, session: session,
                                   place: loose.entry.branch ?? (loose.entry.path as NSString).lastPathComponent,
                                   highlight: state.searchNeedle)
                    .font(.body)
            }
        }
        .font(.caption)
        .controlSize(.small)
        .help(loose.entry.path)
    }

    private func launchLooseClaude(_ loose: LooseWorktree, account: AccountConfig) {
        Task {
            await state.launchClaude(cwd: loose.entry.path,
                                     title: (loose.entry.path as NSString).lastPathComponent,
                                     account: account, resume: nil)
        }
    }

    // MARK: - Empty states (spec §7)

    /// Before the project's first scan: its sessions, which the index knows without git, and
    /// that its workspaces are on their way.
    @ViewBuilder private var unscanned: some View {
        let rows = indexedRows
        if rows.isEmpty {
            scanStatus.frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            FadingScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    sessionsSection("SESSIONS", rows: rows)
                    scanStatus.frame(maxWidth: .infinity).padding(.vertical, 12)
                }
                .padding(.bottom, 12)
            }
        }
    }

    private var indexedRows: [SessionLine] {
        let needle = state.searchNeedle
        return ProjectsListModel.sorted(state.selectedProjectID.flatMap { state.recentSessionsByProject[$0] } ?? [])
            .filter { ProjectsListModel.matches($0, needle: needle) }
            .map { (SessionRef(row: $0), $0.state, $0.preview, $0.location) }
    }

    private var scanStatus: some View {
        VStack(spacing: 8) {
            if state.isScanning {
                ProgressView()
                Text("Scanning project…")
                    .font(.headline)
            } else {
                Image(systemName: "tree")
                    .font(.largeTitle)
                    .foregroundStyle(.secondary)
                Text("No scan data yet")
                    .font(.headline)
                Text("Refresh (⌘R) to scan this project's workspaces.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func missingFolder(_ id: UUID) -> some View {
        VStack(spacing: 8) {
            Image(systemName: "folder.badge.questionmark")
                .font(.largeTitle)
                .foregroundStyle(.secondary)
            Text("Folder is missing")
                .font(.headline)
            Text(state.displayPath(expandTilde(state.selectedProject?.path ?? "")))
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1).truncationMode(.middle)
            Button("Remove from the list") { Task { await state.removeMissingProject(id: id) } }
                .controlSize(.small)
                .help(MissingFolderMark.help)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func noWorkspacesHint(snapshot: ProjectSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(state.searchQuery.isEmpty
                 ? "No workspaces yet"
                 : "No workspaces match “\(state.searchQuery)”")
                .font(.subheadline)
            if state.searchQuery.isEmpty {
                Text(snapshot.repos.isEmpty
                     ? "No repos found (scan depth \(snapshot.project.scanDepth))."
                     : "\(snapshot.repos.count) repo(s) found — create the first workspace.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 20)
    }
}
