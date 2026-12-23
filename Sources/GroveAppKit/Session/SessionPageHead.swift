// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Foundation
import GroveCore

/// Who the session of a page is, from what Workspaces knows already: the lists, what runs now.
struct SessionPageHead: Equatable {
    var ref: SessionRef
    var state: SessionState
    var preview: SessionPreview?
    /// The project it belongs to, else its folder.
    var project: String
    var transcript: String?
    /// The folder its process runs in, for an account Brow does not know.
    var configDir: String?

    /// What it does or waits on, as its card says it.
    func content(preview newer: SessionPreview?, showsPreviews: Bool) -> SessionCardContent {
        SessionCardContent.make(state: state, preview: newer ?? preview, title: ref.title, showsPreviews: showsPreviews)
    }
}

extension AppState {
    /// The session with this id: a project's, one of the other folders', one that only runs and
    /// has written nothing yet, or the one whose card opened its page; where it goes on, when Brow
    /// has moved it to another account. nil when none of them has it.
    func pageHead(of id: String) -> SessionPageHead? {
        let current = queues.current(of: id)
        let moving = queues.moveUnderWay(of: current)
        return (current == id ? nil : listed(current)) ?? listed(id)
            // While it moves, the lists may have only its copy.
            ?? moving?.newSession.flatMap(listed)
    }

    private func listed(_ id: String) -> SessionPageHead? {
        let live = liveSessions.liveProcess(forSessionId: id, cwd: "")
        for project in config.projects {
            if let row = recentSessionsByProject[project.id]?.first(where: { $0.sessionId == id }) {
                return SessionPageHead(ref: SessionRef(row: row), state: row.state, preview: row.preview, project: project.name,
                                       transcript: row.transcriptPath, configDir: live?.configDir)
            }
        }
        func head(_ session: ClaudeSession, project: String?) -> SessionPageHead {
            let state = state(of: session)
            return SessionPageHead(ref: SessionRef(session: session, isLive: state.isLive), state: state, preview: session.preview,
                                   project: project ?? (session.cwd as NSString).lastPathComponent, transcript: session.transcriptPath,
                                   configDir: live?.configDir)
        }
        for project in config.projects {
            if let session = externalSessionsByProject[project.id]?.first(where: { $0.id == id }) { return head(session, project: project.name) }
        }
        if let session = otherSessions.first(where: { $0.id == id }) { return head(session, project: nil) }
        if let live {
            let ref = SessionRef(sessionId: id, cwd: live.cwd, accountName: live.accountName,
                                 title: live.name ?? (live.cwd as NSString).lastPathComponent, isLive: true,
                                 lastActivity: live.startedAt ?? Date())
            return SessionPageHead(ref: ref, state: SessionState.of(live), project: (live.cwd as NSString).lastPathComponent,
                                   configDir: live.configDir)
        }
        guard let opened = openedSession, opened.sessionId == id else { return nil }
        // Its card may have seen it run; nothing does any more.
        let held = queues.moveUnderWay(of: id)?.state ?? .closed
        let ref = SessionRef(sessionId: id, cwd: opened.cwd, accountName: opened.accountName, title: opened.title, isLive: held.isLive,
                             lastActivity: opened.lastActivity)
        return SessionPageHead(ref: ref, state: held, project: (opened.cwd as NSString).lastPathComponent)
    }

    /// The reader of a session's page.
    func pageReader(of head: SessionPageHead) -> any SessionPageReading {
        pageReaderOverride?(head)
            ?? SessionPageReader(id: head.ref.sessionId, cwd: head.ref.cwd, transcript: head.transcript, configDir: head.configDir,
                                 accounts: config.accounts, claude: claude, folder: harness)
    }

    /// Looks on the disk for a session no list has, whose page was opened by its id alone: from a
    /// question it left, or from the Agents tab. False when there is none.
    func findSession(_ id: String) async -> Bool {
        let current = queues.current(of: id)
        let reader = SessionPageReader(id: current, cwd: nil, transcript: nil, accounts: config.accounts, claude: claude, folder: harness)
        guard let session = await reader.session() else { return false }
        objectWillChange.send()
        openedSession = SessionRef(session: session, isLive: false)
        return true
    }

    /// Where the questions of the sessions are.
    var harness: HarnessFolder { .live(home: folders.home) }

    // MARK: - The keyboard on the page

    /// The lines ↑ and ↓ go through.
    var pageRows: [SessionPageRow] {
        guard let page = sessionPage.page, let head = pageHead(of: page.id) else { return [] }
        return sessionPage.rows(showsMessages: showsMessagePreviews, terminal: head.state.needsYou)
    }

    public func movePageFocus(by step: Int) { sessionPage.moveFocus(by: step, in: pageRows) }

    /// ↩ on the page: opens the line with the focus; without one it is Go or Resume, as on the
    /// session's card. Never in place of a line that has just gone: that would start a session, or
    /// take the user to it, on a key meant for a message or a question.
    public func openFocusedPageRow() {
        guard let page = sessionPage.page, let head = pageHead(of: page.id) else { return }
        guard let row = sessionPage.focus else { return goOrResume(head.ref) }
        let rows = pageRows
        sessionPage.keepFocus(in: rows)
        if rows.contains(row) { open(row, of: head.ref) }
    }

    /// Go, Resume, or Resume and send: answers that wait for a closed session go with it.
    func goOrResume(_ ref: SessionRef) { SessionMenu.primary(ref, state: self, sending: answersWaiting(for: ref)) }

    func answersWaiting(for ref: SessionRef) -> Bool {
        guard !ref.isLive, let page = sessionPage.page, page.answersWaiting > 0 else { return false }
        return pageHead(of: page.id)?.ref.sessionId == ref.sessionId
    }

    /// ⌘↩ on the page: Resume with options; false while the session runs.
    public func resumeWithOptions(_ id: String) -> Bool {
        guard let ref = session(id: id), !ref.isLive else { return false }
        beginResume(ref)
        return true
    }

    /// What a line does when it is clicked.
    func open(_ row: SessionPageRow, of ref: SessionRef) {
        switch row {
        case .prompt, .reply: sessionPage.toggle(row)
        case .earlier: sessionPage.toggleEarlier()
        case .terminal: goOrResume(ref)
        case .question(let id): go(to: .question(id))
        case .allQuestions: sessionPage.showAllQuestions()
        }
    }
}
