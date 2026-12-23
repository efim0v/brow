// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import GroveCore
import SwiftUI

/// One session's page (route `.session(id)`): who it is and what it does, the last messages, what it waits for,
/// what it has used, who works in it.
///
///     ‹  checkout-redesign                               Go  •••
///        ◌ Working · Bash · npm test · acme-shop
///        ● Work 88% › ● Personal
///     LAST MESSAGES     you … claude …
///     WAITS FOR YOU     ? Keep the old address format?      1 min ›
///     TOKENS            today · 7 days · all
///     SUBAGENTS         3 working · 140 started
///
/// It draws what `SessionPageModel` holds and reads nothing itself.
struct SessionScreen: View {
    @ObservedObject var state: AppState
    @ObservedObject var model: SessionPageModel
    let sessionID: String
    @Environment(\.isSnapshotRender) private var isSnapshotRender
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.groveHost) private var host

    init(state: AppState, sessionID: String) {
        _state = ObservedObject(wrappedValue: state)
        _model = ObservedObject(wrappedValue: state.sessionPage)
        self.sessionID = sessionID
    }

    /// Rows, cards and numbers move together, with the panel's kind of spring.
    static func motion(_ reduceMotion: Bool) -> Animation {
        (reduceMotion ? Animation.easeOut(duration: 0.15) : .spring(response: 0.36, dampingFraction: 0.86)).speed(1 / pace)
    }

    /// How much slower than life the page moves: a render takes its frames from it.
    static var pace = 1.0

    var body: some View {
        let head = state.pageHead(of: sessionID)
        // The page that slides in may still be drawn with the last one's in the model.
        let page = model.page?.id == sessionID ? model.page : nil
        VStack(alignment: .leading, spacing: 0) {
            SessionPageHeader(state: state, head: head, content: head.map(content), queues: state.queues)
            ScrollViewReader { proxy in
                FadingScrollView(remembersPlace: true) {
                    VStack(alignment: .leading, spacing: 0) {
                        if let head {
                            sections(head, page ?? SessionPage(id: sessionID))
                        } else if model.isGone {
                            SessionPageNote("This session is not here any more.").padding(.top, 10)
                        }
                    }
                    .padding(.horizontal, 2)
                    .padding(.bottom, 14)
                    .animation(Self.motion(reduceMotion), value: page)
                    .animation(Self.motion(reduceMotion), value: model.opened)
                    .animation(Self.motion(reduceMotion), value: model.showsEarlier)
                    .animation(Self.motion(reduceMotion), value: model.showsAllQuestions)
                    .animation(Self.motion(reduceMotion), value: head?.state)
                }
                .onChange(of: model.focus) { _, row in
                    guard let row else { return }
                    withAnimation(Self.motion(reduceMotion)) { proxy.scrollTo(row) }
                }
            }
            if !host.isNotch, let footer = page?.footer(now: model.now) {
                SessionPageNote(footer).padding(12)
            }
        }
        // While it is in view, and no longer: the panel keeps this view when it closes.
        .task(id: Following(id: head?.ref.sessionId, isOpen: state.isPanelOpen)) {
            guard !isSnapshotRender, state.isPanelOpen else { return }
            guard let head else {
                // Opened by its id, from a question it left: found, it has a head, and this runs again.
                model.show(sessionID)
                if await !state.findSession(sessionID), !Task.isCancelled { model.notFound(sessionID) }
                return
            }
            model.show(sessionID, preview: head.preview)
            let session = head.ref.sessionId
            await model.follow(sessionID, reader: state.pageReader(of: head)) { [weak state] in
                state?.liveSessions.liveProcess(forSessionId: session, cwd: "")
            }
        }
        .onChange(of: head?.state) { model.stateChanged() }
        .onChange(of: model.focus == nil ? [] : state.pageRows) { _, rows in model.keepFocus(in: rows) }
    }

    /// A session Brow moves to another account goes on under a new id: the page stays, and
    /// follows that one.
    private struct Following: Equatable {
        let id: String?
        let isOpen: Bool
    }

    private func content(_ head: SessionPageHead) -> SessionCardContent {
        head.content(preview: model.page?.id == sessionID ? model.preview : nil, showsPreviews: state.showsMessagePreviews)
    }

    @ViewBuilder private func sections(_ head: SessionPageHead, _ page: SessionPage) -> some View {
        SessionPageSection { SessionPageMessages(state: state, model: model, head: head, content: content(head), page: page) }
        if head.state.needsYou || !page.questions.isEmpty {
            SessionPageSection { SessionPageWaits(state: state, model: model, head: head, content: content(head), page: page) }
        }
        // A session that has written nothing has used nothing anybody could show.
        if page.hasTranscript != false {
            SessionPageSection { SessionPageTokens(count: page.count, now: model.now) }
            if let known = page.known, known.subagents.started > 0 {
                SessionPageSection {
                    SessionPageSubagents(subagents: known.subagents, now: model.now, showsNames: state.showsMessagePreviews)
                }
            }
        }
    }
}

// MARK: - The head

/// Name, state, account, and what can be done with it. It stands still while the rest scrolls.
private struct SessionPageHeader: View {
    @ObservedObject var state: AppState
    let head: SessionPageHead?
    let content: SessionCardContent?
    /// Its moves are the queues', and the page's name and buttons follow them.
    @ObservedObject var queues: SessionQueues
    private var isMoving: Bool { head.map { queues.moveUnderWay(of: $0.ref.sessionId) != nil } ?? false }
    @Environment(\.groveAccent) private var accent
    @Environment(\.groveHost) private var host
    @Environment(\.colorSchemeContrast) private var systemContrast
    @Environment(\.renderContrast) private var renderContrast
    private var increased: Bool { (renderContrast ?? systemContrast) == .increased }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .center, spacing: 4) {
                BackButton(action: { state.goBack() })
                VStack(alignment: .leading, spacing: 2) {
                    Text(head?.ref.title ?? "Session")
                        .font(.system(size: 14, weight: .bold))
                        .lineLimit(1).truncationMode(.tail)
                        .help(head?.ref.title ?? "")
                        .accessibilityAddTraits(.isHeader)
                    if let head { status(head) }
                }
                Spacer(minLength: 8)
                // Nothing can be done to a session on its way.
                if let head { actions(head.ref).opacity(isMoving ? 0 : 1).allowsHitTesting(!isMoving).accessibilityHidden(isMoving) }
            }
            if let head {
                Group {
                    if state.confirmingDelete == head.ref.sessionId {
                        DeleteTranscriptConfirm(onDelete: {
                            state.confirmingDelete = nil
                            SessionMenu.delete(head.ref, state: state)
                            if state.actionError == nil { state.goBack() }
                        }, onCancel: { state.confirmingDelete = nil })
                    } else if !head.ref.accountName.isEmpty {
                        let models = state.models(of: head.ref.sessionId)
                        SessionAccounts(state: state, ref: head.ref, models: models, offersQueue: true,
                                        waitIsSaid: queues.headline(for: head.ref, state: head.state, models: models) != nil)
                    }
                }
                .padding(.leading, 32)
            }
        }
        .padding(.horizontal, host.isNotch ? 0 : 12)
        .padding(.top, host.isNotch ? 0 : 8)
        .padding(.bottom, 4)
    }

    private func status(_ head: SessionPageHead) -> some View {
        HStack(spacing: 8) {
            let headline = state.queues.headline(for: head.ref, state: head.state, models: state.models(of: head.ref.sessionId))
            SessionHeadGlyph(state: head.state, headline: headline)
            line(head, headline).font(.system(size: 11)).lineLimit(1).truncationMode(.tail)
                .contentTransition(.opacity)
        }
        .animation(.easeOut(duration: 0.2), value: queues.moves)
        .help(state.displayPath(head.ref.cwd))
        .accessibilityElement(children: .combine)
    }

    /// "Working · Bash · npm test · acme-shop".
    private func line(_ head: SessionPageHead, _ headline: SessionHeadline?) -> Text {
        let quiet = PanelWhite.tertiary(increased)
        let said = headline?.words(now: state.queues.now())
        var parts = [Text(said?.state ?? head.state.word)
            .foregroundStyle(headline?.color(accent) ?? head.state.color(accent: accent, increased: increased)).fontWeight(.semibold)]
        if let step = said.map(\.detail) ?? content?.step { parts.append(Text(" · " + step).foregroundStyle(PanelWhite.secondary(increased))) }
        parts.append(Text(" · " + head.project).foregroundStyle(quiet))
        return Text.joined(parts)
    }

    private func actions(_ ref: SessionRef) -> some View {
        let sends = state.answersWaiting(for: ref)
        return HStack(spacing: 6) {
            Button { state.goOrResume(ref) } label: {
                SessionPrimaryLabel(queues: state.queues, ref: ref, size: 11.5, sends: sends)
                    .foregroundStyle(SessionColors.ink)
                    .padding(.horizontal, 11).frame(height: 26)
                    .background(Capsule().fill(accent))
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .help(ref.isLive ? "Go to this running session (↩)"
                  : sends ? "Resume it with your answers to its questions (↩)" : "Resume this session (↩), or choose how first (⌘↩)")
            SessionActionsMenu(state: state, ref: ref) { state.confirmingDelete = ref.sessionId }
        }
        .fixedSize()
        // The button names the account that could start here.
        .task(id: ref.isLive) {
            if !ref.isLive { state.queues.readObstacles(in: ref.cwd, skipsPermissions: state.effectiveSkipPermissions(cwd: ref.cwd)) }
        }
    }
}
