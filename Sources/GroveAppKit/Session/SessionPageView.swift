// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import GroveCore
import SwiftUI

/// The page of one session: who it is and what it does, the last messages, what it waits for,
/// what it has used, who works in it.
///
///     ‹  checkout-redesign                               Go  •••
///        ◌ Working · Bash · npm test · acme-shop
///        ● Work
///     LAST MESSAGES     you … claude …
///     WAITS FOR YOU     ? Keep the old address format?      1 min ›
///     TOKENS            today · 7 days · all
///     SUBAGENTS         3 working · 140 started
///
/// It draws what `SessionPageModel` holds and reads nothing itself.
struct SessionPageView: View {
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
        reduceMotion ? .easeOut(duration: 0.15) : .spring(response: 0.36, dampingFraction: 0.86)
    }

    var body: some View {
        let head = state.pageHead(of: sessionID)
        // The page that slides in may still be drawn with the last one's in the model.
        let page = model.page?.id == sessionID ? model.page : nil
        VStack(alignment: .leading, spacing: 0) {
            SessionPageHeader(state: state, head: head, content: head.map(content))
            ScrollViewReader { proxy in
                FadingScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        if let head {
                            sections(head, page ?? SessionPage(id: sessionID))
                        } else {
                            Note("This session is not here any more.").padding(.top, 10)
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
                Note(footer).padding(12)
            }
        }
        // While it is in view, and no longer: the panel keeps this view when it closes.
        .task(id: Following(id: head == nil ? nil : sessionID, isOpen: state.isPanelOpen)) {
            guard !isSnapshotRender, state.isPanelOpen, let head else { return }
            model.show(sessionID, preview: head.preview)
            await model.follow(sessionID, reader: state.pageReader(of: head)) { [weak state] in
                state?.liveSessions.liveProcess(forSessionId: sessionID, cwd: "")
            }
        }
        .onChange(of: head?.state) { model.stateChanged() }
    }

    private struct Following: Equatable {
        let id: String?
        let isOpen: Bool
    }

    private func content(_ head: SessionPageHead) -> SessionCardContent {
        head.content(preview: model.page?.id == sessionID ? model.preview : nil, showsPreviews: state.showsMessagePreviews)
    }

    @ViewBuilder private func sections(_ head: SessionPageHead, _ page: SessionPage) -> some View {
        SessionPageMessages(state: state, model: model, head: head, content: content(head), page: page)
        if head.state.needsYou || !page.questions.isEmpty {
            SessionPageWaits(state: state, model: model, head: head, content: content(head), page: page)
                .transition(.opacity)
        }
        // A session that has written nothing has used nothing anybody could show.
        if page.hasTranscript != false {
            SessionPageTokens(count: page.count)
            if let usage = page.usage {
                SessionPageSubagents(subagents: usage.subagents, now: model.now, showsNames: state.showsMessagePreviews)
                    .transition(.opacity)
            }
        }
    }
}

// MARK: - The head

private struct SessionPageHeader: View {
    @ObservedObject var state: AppState
    let head: SessionPageHead?
    let content: SessionCardContent?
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
                if let head { actions(head.ref) }
            }
            if let head {
                Group {
                    if state.confirmingDelete == head.ref.sessionId {
                        DeleteTranscriptConfirm(onDelete: {
                            state.confirmingDelete = nil
                            SessionMenu.delete(head.ref, state: state)
                            if state.actionError == nil { state.goBack() }
                        }, onCancel: { state.confirmingDelete = nil })
                    } else {
                        account(head.ref.accountName)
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
            SessionStatusGlyph(status: head.state, size: 12)
            line(head).font(.system(size: 11)).lineLimit(1).truncationMode(.tail)
                .contentTransition(.opacity)
        }
        .help(state.displayPath(head.ref.cwd))
        .accessibilityElement(children: .combine)
    }

    /// "Working · Bash · npm test · acme-shop".
    private func line(_ head: SessionPageHead) -> Text {
        let quiet = PanelWhite.tertiary(increased)
        var parts = [Text(head.state.word).foregroundStyle(head.state.color(accent: accent, increased: increased)).fontWeight(.semibold)]
        if let step = content?.step { parts.append(Text(" · " + step).foregroundStyle(PanelWhite.secondary(increased))) }
        parts.append(Text(" · " + head.project).foregroundStyle(quiet))
        return Text.joined(parts)
    }

    /// The account the session runs on, as its card names it. The queue of accounts comes here.
    private func account(_ name: String) -> some View {
        HStack(spacing: 5) {
            if let dot = state.dot(forAccountNamed: name) { Circle().fill(dot).frame(width: 7, height: 7) }
            Text(state.displayName(forAccountNamed: name)).lineLimit(1).truncationMode(.middle)
        }
        .font(.system(size: 11, weight: .medium))
        .foregroundStyle(PanelWhite.secondary(increased))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Account " + state.displayName(forAccountNamed: name))
    }

    private func actions(_ ref: SessionRef) -> some View {
        let sends = state.answersWaiting(for: ref)
        return HStack(spacing: 6) {
            Button { state.goOrResume(ref) } label: {
                Text(ref.isLive ? "Go" : sends ? "Resume and send" : "Resume")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(SessionColors.ink)
                    .padding(.horizontal, 11).frame(height: 26)
                    .background(Capsule().fill(accent))
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .help(ref.isLive ? "Go to this running session (↩)"
                  : sends ? "Resume with your answers to its questions (↩)" : "Resume: a new Claude process with --resume (↩)")
            SessionActionsMenu(state: state, ref: ref) { state.confirmingDelete = ref.sessionId }
        }
        .fixedSize()
    }
}

// MARK: - Last messages

private struct SessionPageMessages: View {
    @ObservedObject var state: AppState
    @ObservedObject var model: SessionPageModel
    let head: SessionPageHead
    let content: SessionCardContent
    let page: SessionPage
    @Environment(\.colorSchemeContrast) private var systemContrast
    @Environment(\.renderContrast) private var renderContrast
    private var increased: Bool { (renderContrast ?? systemContrast) == .increased }

    var body: some View {
        SessionPageCaption(title: "LAST MESSAGES")
        let exchanges = model.exchanges
        if !state.showsMessagePreviews {
            Note("Message previews are off in Settings.")
        } else if exchanges.isEmpty {
            Note(nothing)
        } else {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(exchanges) { exchange in
                    VStack(alignment: .leading, spacing: 4) {
                        if let prompt = exchange.prompt {
                            line(.prompt(exchange.id), prompt, labelWidth: labelWidth(exchanges), age: prompt.at)
                        }
                        if let reply = exchange.reply {
                            line(.reply(exchange.id), reply, labelWidth: labelWidth(exchanges), age: exchange.prompt == nil ? reply.at : nil)
                        } else if exchange.id == exchanges.first?.id, case .step(let step)? = content.claude {
                            // Nothing said yet: the step it is on.
                            row(label: "claude", width: labelWidth(exchanges)) {
                                Text(step).font(.system(size: 12)).foregroundStyle(PanelWhite.secondary(increased)).lineLimit(1)
                                    .help(step)
                            }
                        }
                    }
                    .transition(.opacity.combined(with: .offset(y: -6)))
                }
                if model.hasEarlier {
                    Button { state.open(.earlier, of: head.ref) } label: {
                        Text(model.showsEarlier ? "Less" : "Earlier").font(.system(size: 11)).foregroundStyle(PanelWhite.secondary(increased))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .modifier(RowFocus(isOn: model.focus == .earlier))
                    .id(SessionPageRow.earlier)
                    .padding(.leading, labelWidth(exchanges))
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .glassCard()
        }
    }

    private var nothing: String {
        switch page.hasTranscript {
        case nil: return " "
        case true?: return "No messages yet."
        case false?: return head.state.isLive ? "Nothing is written yet: it starts with your first message."
            : "Its transcript is not there any more."
        }
    }

    /// Wider while another session's name stands among them: it must be readable.
    private func labelWidth(_ exchanges: [SessionExchange]) -> CGFloat {
        exchanges.contains { if case .peer? = $0.prompt?.author { true } else { false } } ? 104 : SessionPreviewCard.labelWidth
    }

    private func line(_ id: SessionPageRow, _ message: SessionMessage, labelWidth: CGFloat, age: Date?) -> some View {
        let isOpen = model.opened.contains(id)
        let speaker = Self.speaker(message)
        return Button { state.open(id, of: head.ref) } label: {
            row(label: speaker, width: labelWidth) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(message.text)
                        .font(.system(size: message.author == .claude ? 12.5 : 12))
                        .foregroundStyle(Color.white.opacity(message.author == .claude ? 0.94 : increased ? 0.85 : 0.7))
                        .lineLimit(isOpen ? nil : 1).truncationMode(.tail)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentTransition(.opacity)
                    if let age {
                        Text(SessionPreviewCard.age(age, now: model.now))
                            .font(.system(size: 10.5)).monospacedDigit().foregroundStyle(PanelWhite.tertiary(increased))
                            .fixedSize()
                            .help(age.formatted(date: .abbreviated, time: .shortened))
                    }
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .modifier(RowFocus(isOn: model.focus == id))
        .help(isOpen ? "" : message.text)
        .id(id)
        .accessibilityLabel(Self.spoken(message, now: model.now))
        .accessibilityHint(isOpen ? "Folds it again" : "Opens the whole text")
    }

    private func row<Content: View>(label: String, width: CGFloat, @ViewBuilder _ content: () -> Content) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            Text(label)
                .font(.system(size: 10.5, weight: .medium)).foregroundStyle(PanelWhite.tertiary(increased))
                .lineLimit(1).truncationMode(.middle)
                .padding(.trailing, 6)
                .frame(width: width, alignment: .leading)
            content().frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// Whose words they are; never "you" for another session's.
    static func speaker(_ message: SessionMessage) -> String {
        switch message.author {
        case .you: return "you"
        case .claude: return "claude"
        case .peer(let name): return name
        }
    }

    static func spoken(_ message: SessionMessage, now: Date) -> String {
        let name = message.author == .you ? "You" : message.author == .claude ? "Claude" : "The session " + speaker(message)
        let age = message.at.map { ", \(SessionPreviewCard.age($0, now: now))" } ?? ""
        return "\(name)\(age): \(message.text)"
    }
}

// MARK: - Waits for you

private struct SessionPageWaits: View {
    @ObservedObject var state: AppState
    @ObservedObject var model: SessionPageModel
    let head: SessionPageHead
    let content: SessionCardContent
    let page: SessionPage
    @Environment(\.colorSchemeContrast) private var systemContrast
    @Environment(\.renderContrast) private var renderContrast
    private var increased: Bool { (renderContrast ?? systemContrast) == .increased }

    var body: some View {
        let questions = model.questions
        SessionPageCaption(title: "WAITS FOR YOU")
        SessionPageList {
            if head.state.needsYou {
                item(.terminal, glyph: head.state, trailing: "in its terminal", isFirst: true) { terminal }
                    .help("Go to its terminal")
            }
            ForEach(Array(questions.enumerated()), id: \.element.id) { index, question in
                let isPutOff = question.laterUntil.map { $0 > model.now } ?? false
                item(.question(question.id), glyph: question.holds ? .asksYou : nil,
                     trailing: isPutOff ? "later" : "\(question.estimate) min", isFirst: index == 0 && !head.state.needsYou) {
                    Text(question.title).foregroundStyle(isPutOff ? PanelWhite.secondary(increased) : Color.white.opacity(0.94))
                }
                .help(question.title)
                .transition(.opacity)
            }
            if questions.count < page.questions.count {
                item(.allQuestions, glyph: nil, trailing: nil, isFirst: false) {
                    Text("\(page.questions.count - questions.count) more").foregroundStyle(PanelWhite.secondary(increased))
                }
            }
        }
    }

    private func item<Label: View>(_ row: SessionPageRow, glyph: SessionState?, trailing: String?, isFirst: Bool,
                                   @ViewBuilder _ label: () -> Label) -> some View {
        Button { state.open(row, of: head.ref) } label: {
            HStack(spacing: 9) {
                if let glyph { SessionStatusGlyph(status: glyph, size: 13) } else {
                    // It can wait: a ring, and no yellow.
                    Circle().strokeBorder(PanelWhite.tertiary(increased), lineWidth: 1.4).frame(width: 13, height: 13)
                        .opacity(row == .allQuestions ? 0 : 1).accessibilityHidden(true)
                }
                label().font(.system(size: 12.5)).lineLimit(1).truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if let trailing {
                    Text(trailing).font(.system(size: 11.5)).monospacedDigit().foregroundStyle(PanelWhite.secondary(increased)).fixedSize()
                    Image(systemName: "chevron.right").font(.system(size: 9.5, weight: .semibold)).foregroundStyle(PanelWhite.tertiary(increased))
                }
            }
            .padding(.horizontal, 10).frame(height: 34)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .overlay(alignment: .top) { if !isFirst { SessionPageHairline() } }
        .modifier(RowFocus(isOn: model.focus == row, inset: 2))
        .id(row)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }

    /// What its terminal shows: "Wants to run npm test", or the question. With previews off the
    /// words stay there.
    private var terminal: Text {
        switch content.claude {
        case .wants(let verb, let input)?:
            return Text.joined([Text(verb + " ").foregroundStyle(SessionColors.needsYou),
                                Text(input).font(.system(size: 11.5, design: .monospaced)).foregroundStyle(Color.white.opacity(0.94))])
        case .question(let question)?:
            return Text(question).foregroundStyle(Color.white.opacity(0.94))
        default:
            return Text(head.state == .needsPermission ? "It needs a permission" : "It asks you something").foregroundStyle(Color.white.opacity(0.94))
        }
    }
}

// MARK: - Tokens

private struct SessionPageTokens: View {
    let count: SessionPage.Count
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.groveAccent) private var accent
    @Environment(\.colorSchemeContrast) private var systemContrast
    @Environment(\.renderContrast) private var renderContrast
    private var increased: Bool { (renderContrast ?? systemContrast) == .increased }

    private static let column: CGFloat = 88
    private static let rows: [(name: String, isPart: Bool, value: @Sendable (SessionUsage.Span) -> Int)] = [
        ("Written", false, { $0.total.written }), ("by subagents", true, { $0.bySubagents.written }),
        ("New input", false, { $0.total.newInput }), ("Read again from cache", false, { $0.total.cacheRead }),
    ]

    private var usage: SessionUsage? { if case .done(let usage) = count { usage } else { nil } }

    var body: some View {
        SessionPageCaption(title: "TOKENS", detail: usage.flatMap { SessionPageText.mix($0.all.models) },
                           help: usage.map { SessionPageText.models($0.all.models) })
        if count == .unreadable {
            Note("Claude Code wrote this session in a way this version of Brow cannot count, so it shows no numbers.")
        } else {
            table
        }
    }

    private var table: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                Spacer(minLength: 0)
                ForEach(["today", "7 days", "all"], id: \.self) { title in
                    Text(title).font(.system(size: 11, weight: .medium)).foregroundStyle(PanelWhite.tertiary(increased))
                        .frame(width: Self.column, alignment: .trailing)
                }
            }
            .frame(height: 24)
            .accessibilityHidden(true)
            ForEach(Self.rows, id: \.name) { row in
                HStack(spacing: 0) {
                    Text(row.name).padding(.leading, row.isPart ? 11 : 0)
                        .font(.system(size: 12.5))
                        .foregroundStyle(row.isPart ? PanelWhite.secondary(increased) : Color.white.opacity(0.94))
                    Spacer(minLength: 8)
                    if let usage {
                        ForEach([usage.today, usage.sevenDays, usage.all].indices, id: \.self) { index in
                            number(row.value([usage.today, usage.sevenDays, usage.all][index]), isPart: row.isPart)
                        }
                    }
                }
                .lineLimit(1)
                .frame(height: 25)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(row.isPart ? "Written by subagents" : row.name)
                .accessibilityValue(usage.map { usage in
                    "today \(SessionPageText.tokens(row.value(usage.today))), 7 days \(SessionPageText.tokens(row.value(usage.sevenDays))), all \(SessionPageText.tokens(row.value(usage.all)))"
                } ?? "counting")
            }
        }
        .padding(.horizontal, 11).padding(.bottom, 5)
        .overlay(alignment: .trailing) { if case .counting(let part) = count { counting(part) } }
        .overlay(alignment: .bottomLeading) { bar }
        .glassCard()
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func number(_ value: Int, isPart: Bool) -> some View {
        Text(SessionPageText.tokens(value))
            .font(.system(size: 12.5, weight: isPart ? .regular : .semibold)).monospacedDigit()
            .foregroundStyle(value == 0 ? PanelWhite.tertiary(increased) : isPart ? PanelWhite.secondary(increased) : Color.white.opacity(0.94))
            .contentTransition(reduceMotion ? .opacity : .numericText(value: Double(value)))
            .frame(width: Self.column, alignment: .trailing)
            .help(value.formatted(.number.locale(Locale(identifier: "en_US"))))
            .transition(.opacity)
    }

    private func counting(_ part: Double) -> some View {
        Text("counting… \(Int(part * 100))%")
            .font(.system(size: 12)).monospacedDigit().foregroundStyle(PanelWhite.secondary(increased))
            .contentTransition(reduceMotion ? .opacity : .numericText(value: part))
            .padding(.trailing, 11).padding(.top, 24)
            .transition(.opacity)
            .accessibilityHidden(true)
    }

    /// Grows along the card's lower edge while a long session is counted for the first time.
    @ViewBuilder private var bar: some View {
        if case .counting(let part) = count {
            GeometryReader { room in
                Rectangle().fill(accent.opacity(0.55)).frame(width: room.size.width * part, height: 2)
                    .frame(maxHeight: .infinity, alignment: .bottom)
            }
            .transition(.opacity)
            .accessibilityHidden(true)
        }
    }
}

// MARK: - Subagents

private struct SessionPageSubagents: View {
    let subagents: SessionUsage.Subagents
    let now: Date
    let showsNames: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var systemContrast
    @Environment(\.renderContrast) private var renderContrast
    private var increased: Bool { (renderContrast ?? systemContrast) == .increased }

    private static let shown = 5

    var body: some View {
        // One more is as long as the line that would stand for it.
        let few = subagents.working.count <= Self.shown + 1 ? subagents.working : Array(subagents.working.prefix(Self.shown))
        SessionPageCaption(title: "SUBAGENTS", detail: SessionPageText.subagents(subagents))
        if few.isEmpty {
            Note(subagents.started == 0 ? "No subagents." : "None is working now.")
        } else {
            SessionPageList {
                ForEach(few) { agent in
                    row(agent)
                        .overlay(alignment: .top) { if agent.id != few.first?.id { SessionPageHairline() } }
                        .transition(.opacity)
                }
                if few.count < subagents.working.count {
                    Text("\(subagents.working.count - few.count) more")
                        .font(.system(size: 11.5)).monospacedDigit().foregroundStyle(PanelWhite.secondary(increased))
                        .padding(.leading, 32).frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
                        .overlay(alignment: .top) { SessionPageHairline() }
                }
            }
        }
        if let starters = SessionPageText.starters(subagents) {
            Note(starters).padding(.top, 6)
        }
    }

    private func row(_ agent: WorkingSubagent) -> some View {
        let name = showsNames ? agent.description ?? "Subagent" : "Subagent"
        let parts = [agent.model.map(SessionPageText.family), agent.startedAt.map { SessionPageText.duration(now.timeIntervalSince($0)) },
                     agent.tokens.written > 0 ? SessionPageText.tokens(agent.tokens.written) : nil].compactMap { $0 }
        return HStack(spacing: 9) {
            SessionStatusGlyph(status: .working, size: 12)
            Text(name).font(.system(size: 12.5)).foregroundStyle(Color.white.opacity(0.94)).lineLimit(1).truncationMode(.tail)
                .help(name)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text(parts.joined(separator: " · "))
                .font(.system(size: 11.5)).monospacedDigit().foregroundStyle(PanelWhite.secondary(increased))
                .contentTransition(reduceMotion ? .opacity : .numericText())
                .fixedSize()
        }
        .padding(.horizontal, 10).frame(height: 34)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(([name, "working"] + parts).joined(separator: ", "))
    }
}

// MARK: - Pieces

/// A section's caption with its number on the right.
private struct SessionPageCaption: View {
    let title: String
    var detail: String? = nil
    var help: String? = nil
    @Environment(\.colorSchemeContrast) private var systemContrast
    @Environment(\.renderContrast) private var renderContrast

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            SectionCaption(title: title)
            Spacer(minLength: 0)
            if let detail {
                Text(detail).font(.system(size: 11, weight: .medium)).monospacedDigit()
                    .foregroundStyle(PanelWhite.tertiary((renderContrast ?? systemContrast) == .increased))
                    .lineLimit(1).truncationMode(.tail)
                    .contentTransition(.opacity)
                    .help(help ?? detail)
                    .transition(.opacity)
            }
        }
        .padding(.horizontal, 2)
        .padding(.top, 14).padding(.bottom, 5)
    }
}

/// Rows in one card.
private struct SessionPageList<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(spacing: 0) { content() }
            .frame(maxWidth: .infinity, alignment: .leading)
            .glassCard()
    }
}

private struct SessionPageHairline: View {
    var body: some View { Rectangle().fill(Color.white.opacity(0.09)).frame(height: 1) }
}

/// A plain sentence in place of a card.
private struct Note: View {
    let text: String
    @Environment(\.colorSchemeContrast) private var systemContrast
    @Environment(\.renderContrast) private var renderContrast

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text).font(.system(size: 11.5)).monospacedDigit()
            .foregroundStyle(PanelWhite.secondary((renderContrast ?? systemContrast) == .increased))
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The ring around the line the keyboard stands on.
private struct RowFocus: ViewModifier {
    let isOn: Bool
    /// How far inside the row's own edge; outside it when negative.
    var inset: CGFloat = -4
    @Environment(\.groveAccent) private var accent

    func body(content: Content) -> some View {
        content.overlay {
            if isOn {
                RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(accent, lineWidth: 2).padding(inset)
                    .allowsHitTesting(false)
            }
        }
    }
}
