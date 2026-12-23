// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import SwiftUI
import GroveCore

/// What a session's menu needs to know about the session, whichever row draws it: the
/// Projects list, a project's folder, a workspace, a loose worktree, the other folders.
public struct SessionRef: Equatable, Sendable {
    public let sessionId: String
    public let cwd: String
    /// The account the session belongs to, by its name in Grove's config.
    public let accountName: String
    public let title: String
    public let isLive: Bool
    /// The cmux workspace showing it, when known.
    public let cmuxWorkspaceId: String?
    public let lastActivity: Date

    public init(sessionId: String, cwd: String, accountName: String, title: String, isLive: Bool,
                cmuxWorkspaceId: String? = nil, lastActivity: Date) {
        self.sessionId = sessionId
        self.cwd = cwd
        self.accountName = accountName
        self.title = title
        self.isLive = isLive
        self.cmuxWorkspaceId = cmuxWorkspaceId
        self.lastActivity = lastActivity
    }

    public init(row: ProjectSessionRow) {
        self.init(sessionId: row.sessionId, cwd: row.cwd, accountName: row.accountName, title: row.title,
                  isLive: row.isLive, cmuxWorkspaceId: row.cmuxWorkspaceId, lastActivity: row.lastActivity)
    }

    public init(session: ClaudeSession, isLive: Bool, cmuxWorkspaceId: String? = nil) {
        let title = session.title ?? session.preview?.title ?? session.preview?.prompt ?? String(session.id.prefix(8))
        self.init(sessionId: session.id, cwd: session.cwd, accountName: session.accountName,
                  title: title, isLive: isLive,
                  cmuxWorkspaceId: cmuxWorkspaceId, lastActivity: session.lastActivity)
    }
}

/// One item of a session's menu, as data: the live menu and an offscreen render of it draw
/// the same list.
public struct SessionMenuItem: Identifiable {
    public enum Kind {
        case action
        case submenu([SessionMenuItem])
        case separator
    }

    public let id: String
    public let title: String
    /// "↩", "⌘↩".
    public let shortcut: String?
    /// An account's limits, "5h 41% · week 93%".
    public let detail: String?
    /// An account's colour.
    public let dot: Color?
    public let destructive: Bool
    public let enabled: Bool
    public let kind: Kind
    let perform: @MainActor () -> Void

    init(id: String, title: String, shortcut: String? = nil, detail: String? = nil, dot: Color? = nil,
         destructive: Bool = false, enabled: Bool = true, kind: Kind = .action,
         perform: @escaping @MainActor () -> Void = {}) {
        self.id = id
        self.title = title
        self.shortcut = shortcut
        self.detail = detail
        self.dot = dot
        self.destructive = destructive
        self.enabled = enabled
        self.kind = kind
        self.perform = perform
    }

    static func separator(_ id: String) -> SessionMenuItem { SessionMenuItem(id: id, title: "", kind: .separator) }
}

/// Everything the project's Claude tab could do to a session, on the session itself.
@MainActor
public enum SessionMenu {
    public static func items(for ref: SessionRef, state: AppState,
                             onAskDelete: @escaping @MainActor () -> Void) -> [SessionMenuItem] {
        let others = state.accounts.filter { $0.config.name != ref.accountName }
        // On its way to another account: there is nothing yet to go to, to start or to delete.
        let isMoving = state.queues.moveUnderWay(of: ref.sessionId) != nil
        var items: [SessionMenuItem] = []
        if isMoving {
            return [SessionMenuItem(id: "copy-id", title: "Copy session ID") { state.copySessionID(ref.sessionId) },
                    SessionMenuItem(id: "reveal", title: "Show transcript in Finder") {
                        state.revealTranscript(sessionId: ref.sessionId, cwd: ref.cwd, accountName: ref.accountName)
                    }]
        }
        if ref.isLive {
            items.append(SessionMenuItem(id: "primary", title: "Go", shortcut: "↩") { primary(ref, state: state) })
        } else {
            let offer = state.queues.offer(for: ref)
            items.append(SessionMenuItem(id: "primary", title: offer.title, shortcut: "↩", detail: offer.used.map { "\($0)%" }) {
                primary(ref, state: state)
            })
            items.append(SessionMenuItem(id: "options", title: "Resume with options…", shortcut: "⌘↩") { state.beginResume(ref) })
        }
        if ref.isLive, state.queues.mover != nil, !others.isEmpty {
            items.append(SessionMenuItem(id: "move-to", title: "Move to", kind: .submenu(others.map { account in
                // Full, it can still be chosen, and is asked about.
                let against = state.queues.reason(against: account.config.name, for: ref)
                return SessionMenuItem(id: "move-to-" + account.id, title: account.name,
                                       detail: against?.words ?? state.limits(for: account.config)?.label, dot: account.dot,
                                       enabled: against?.isFull ?? true) {
                    state.queues.move(ref, to: account.config.name)
                }
            })))
        }
        if !others.isEmpty {
            items.append(SessionMenuItem(id: "queue", title: "Accounts for this session…") { state.openQueue(of: ref) })
        }
        items.append(SessionMenuItem(id: "copy-id", title: "Copy session ID") { state.copySessionID(ref.sessionId) })
        items.append(SessionMenuItem(id: "reveal", title: "Show transcript in Finder") {
            state.revealTranscript(sessionId: ref.sessionId, cwd: ref.cwd, accountName: ref.accountName)
        })
        // Not under a running session: its process still writes the file.
        if !ref.isLive {
            items.append(.separator("before-delete"))
            items.append(SessionMenuItem(id: "delete", title: "Delete transcript…", destructive: true) { onAskDelete() })
        }
        return items
    }

    /// Delete transcript…, once the row has asked: the transcript is gone for good, from the
    /// account's folders and the safety net alike, and its agents and tasks with it.
    public static func delete(_ ref: SessionRef, state: AppState) {
        state.purgeTranscript(id: ref.sessionId)
    }

    /// ↩ on a session: Go to it while it runs, Resume it where its button says when it does not;
    /// `sending`, with the user's answers it has not had.
    public static func primary(_ ref: SessionRef, state: AppState, sending: Bool = false) {
        // Between two processes: a second one would run the conversation twice.
        guard state.queues.moveUnderWay(of: ref.sessionId) == nil else { return }
        if ref.isLive {
            let row = ProjectSessionRow(sessionId: ref.sessionId, title: ref.title, cwd: ref.cwd,
                                        location: (ref.cwd as NSString).lastPathComponent,
                                        accountName: ref.accountName, lastActivity: ref.lastActivity,
                                        state: .working, cmuxWorkspaceId: ref.cmuxWorkspaceId)
            Task { await state.openSession(row) }
        } else {
            let id = ref.sessionId, folder = state.harness
            let answers: @Sendable (AccountConfig) async -> StartWords? = { await SessionPageReader.answers(for: id, openingOn: $0, folder: folder) }
            Task { await state.resume(ref, saying: sending ? answers : nil) }
        }
    }
}

/// The ••• button that opens a session's menu. Offscreen, where a `Menu` draws as a
/// placeholder, a still glyph.
struct SessionActionsMenu: View {
    @ObservedObject var state: AppState
    let ref: SessionRef
    let onAskDelete: () -> Void
    @Environment(\.isSnapshotRender) private var isSnapshotRender

    var body: some View {
        if isSnapshotRender {
            SessionMenuGlyph()
        } else {
            Menu {
                SessionMenuContent(items: SessionMenu.items(for: ref, state: state, onAskDelete: onAskDelete))
            } label: {
                SessionMenuGlyph()
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("More for this session")
            .onAppear { state.queues.lookOnce(in: ref.cwd) }
            .accessibilityLabel("More for this session")
        }
    }
}

/// "•••" in a small circle.
struct SessionMenuGlyph: View {
    var body: some View {
        Image(systemName: "ellipsis")
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.white.opacity(0.75))
            .frame(width: 22, height: 22)
            .background(Circle().fill(.white.opacity(0.08)))
            .contentShape(Circle())
    }
}

/// The items as menu content: buttons, submenus, separators. The account's limits follow
/// its name, as every picker writes them.
struct SessionMenuContent: View {
    let items: [SessionMenuItem]

    var body: some View {
        ForEach(items) { item in
            switch item.kind {
            case .separator:
                Divider()
            case .submenu(let children):
                Menu(item.title) { SessionMenuContent(items: children) }
                    .disabled(!item.enabled)
            case .action:
                Button(role: item.destructive ? .destructive : nil) { item.perform() } label: {
                    Text(item.detail.map { "\(item.title) — \($0)" } ?? item.title)
                }
                .disabled(!item.enabled)
            }
        }
    }
}

/// Delete, asked in the card itself: no dialog, nothing that covers the panel.
struct DeleteTranscriptConfirm: View {
    let onDelete: () -> Void
    let onCancel: () -> Void
    @Environment(\.groveAccent) private var accent

    var body: some View {
        HStack(spacing: 8) {
            Text("Delete it with its agents and tasks?")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.white.opacity(0.9))
                .lineLimit(1)
            Spacer(minLength: 6)
            Button(action: onDelete) {
                Text("Delete").font(.system(size: 12, weight: .semibold)).foregroundStyle(.white)
                    .padding(.horizontal, 10).frame(height: 22)
                    .background(Capsule().fill(Color(red: 0.85, green: 0.27, blue: 0.24)))
            }
            .buttonStyle(.plain)
            Button(action: onCancel) {
                Text("Cancel").font(.system(size: 12, weight: .medium)).foregroundStyle(.white.opacity(0.85))
                    .padding(.horizontal, 10).frame(height: 22)
                    .background(Capsule().fill(.white.opacity(0.10)))
            }
            .buttonStyle(.plain)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Delete this transcript with its agents and tasks? It cannot be undone.")
    }
}
