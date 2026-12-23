// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import GroveCore
import SwiftUI

// The sections of `SessionScreen`, from the top down, and the pieces they are made of.

// MARK: - Last messages

struct SessionPageMessages: View {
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
            SessionPageNote("Message previews are off in Settings.")
        } else if exchanges.isEmpty {
            SessionPageNote(nothing)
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
                    .transition(.sessionPageRow)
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
            // Its lines are at their places at once; the card is still growing to them.
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
    }

    private var nothing: String {
        switch page.hasTranscript {
        case nil: return " "
        case true?: return "No messages yet."
        // Neither an account nor its process says where it writes.
        case false? where head.state.isLive && !knowsFolder: return "Brow does not know the account it runs on, so its messages can't be shown."
        case false?: return head.state.isLive ? "Nothing is written yet: it starts with your first message."
            : "Its transcript is not there any more."
        }
    }

    private var knowsFolder: Bool { head.configDir != nil || state.config.accounts.contains { $0.name == head.ref.accountName } }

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
                    Text(isOpen ? message.whole ?? message.text : message.text)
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
                            .help(QueueClock.time(age, now: model.now))
                    }
                }
            }
            .clipped()
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .modifier(RowFocus(isOn: model.focus == id))
        .help(isOpen ? "" : message.text)
        .id(id)
        .accessibilityLabel(Self.spoken(message, now: model.now, isOpen: isOpen))
        .accessibilityHint(isOpen ? "Folds it again" : "Shows more of it")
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

    static func spoken(_ message: SessionMessage, now: Date, isOpen: Bool = false) -> String {
        let name = message.author == .you ? "You" : message.author == .claude ? "Claude" : "The session " + speaker(message)
        let age = message.at.map { ", \(SessionPreviewCard.age($0, now: now))" } ?? ""
        return "\(name)\(age): \(isOpen ? message.whole ?? message.text : message.text)"
    }
}

// MARK: - Waits for you

struct SessionPageWaits: View {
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
                .transition(.sessionPageRow)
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

struct SessionPageTokens: View {
    let count: SessionPage.Count
    let now: Date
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

    /// Without a row of noughts for a session that never had a subagent.
    private var shown: [(name: String, isPart: Bool, value: @Sendable (SessionUsage.Span) -> Int)] {
        Self.rows.filter { !$0.isPart || usage.map { $0.all.bySubagents.written > 0 } == true }
    }

    /// today, 7 days, all. Of a count made on another day only the last still holds: the others
    /// are counted anew.
    private func spans(_ usage: SessionUsage) -> [SessionUsage.Span?] {
        let isOfToday = usage.day.map { Calendar.current.isDate($0, inSameDayAs: now) } ?? true
        return [isOfToday ? usage.today : nil, isOfToday ? usage.sevenDays : nil, usage.all]
    }

    var body: some View {
        SessionPageCaption(title: "TOKENS", detail: usage.flatMap { SessionPageText.mix($0.all.models) },
                           help: usage.map { SessionPageText.models($0.all.models) })
        if case .unreadable = count {
            SessionPageNote("Claude Code wrote this session in a way this version of Brow cannot count, so it shows no numbers.")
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
            ForEach(shown, id: \.name) { row in
                HStack(spacing: 0) {
                    Text(row.name).padding(.leading, row.isPart ? 11 : 0)
                        .font(.system(size: 12.5))
                        .foregroundStyle(row.isPart ? PanelWhite.secondary(increased) : Color.white.opacity(0.94))
                    Spacer(minLength: 8)
                    if row.name == "Written", case .counting(let part) = count { counting(part) }
                    if let usage {
                        ForEach(Array(spans(usage).enumerated()), id: \.offset) { _, span in
                            number(span.map(row.value), isPart: row.isPart)
                        }
                    }
                }
                .lineLimit(1)
                .frame(height: 25)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(row.isPart ? "Written by subagents" : row.name)
                .accessibilityValue(usage.map { usage in
                    zip(["today", "7 days", "all"], spans(usage)).map { name, span in
                        "\(name) \(span.map { TokenCount.short(row.value($0)) } ?? "counting")"
                    }.joined(separator: ", ")
                } ?? "counting")
            }
        }
        .padding(.horizontal, 11).padding(.bottom, 5)
        .overlay(alignment: .bottomLeading) { bar }
        .glassCard()
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    /// nil: not known yet.
    private func number(_ value: Int?, isPart: Bool) -> some View {
        Text(value.map(TokenCount.short) ?? "…")
            .font(.system(size: 12.5, weight: isPart ? .regular : .semibold)).monospacedDigit()
            .foregroundStyle(value ?? 0 == 0 ? PanelWhite.tertiary(increased) : isPart ? PanelWhite.secondary(increased) : Color.white.opacity(0.94))
            .contentTransition(reduceMotion ? .opacity : .changes)
            .frame(width: Self.column, alignment: .trailing)
            .help(value.map(SessionPageText.whole) ?? "")
            .transition(.opacity)
    }

    private func counting(_ part: Double) -> some View {
        Text(part > 0 ? "counting… \(Int(part * 100))%" : "counting…")
            .font(.system(size: 12)).monospacedDigit().foregroundStyle(PanelWhite.secondary(increased))
            .contentTransition(reduceMotion ? .opacity : .changes)
            .transition(.opacity.animation(Animation.easeOut(duration: 0.12).speed(1 / SessionScreen.pace)))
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

struct SessionPageSubagents: View {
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
            SessionPageNote("None is working now.").transition(.sessionPageRow)
        } else {
            SessionPageList {
                ForEach(few) { agent in
                    row(agent)
                        .overlay(alignment: .top) { if agent.id != few.first?.id { SessionPageHairline() } }
                        .transition(.sessionPageRow)
                }
                if few.count < subagents.working.count {
                    Text("\(subagents.working.count - few.count) more")
                        .font(.system(size: 11.5)).monospacedDigit().foregroundStyle(PanelWhite.secondary(increased))
                        .padding(.leading, 32).frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
                        .overlay(alignment: .top) { SessionPageHairline() }
                }
            }
            .transition(.sessionPageRow)
        }
        if let starters = SessionPageText.starters(subagents) {
            SessionPageNote(starters).padding(.top, 6)
        }
    }

    private func row(_ agent: WorkingSubagent) -> some View {
        let name = showsNames ? agent.description ?? "Subagent" : "Subagent"
        let parts = [agent.model.map(SessionPageText.family), agent.startedAt.map { SessionPageText.duration(now.timeIntervalSince($0)) },
                     agent.tokens.written > 0 ? TokenCount.short(agent.tokens.written) : nil].compactMap { $0 }
        return HStack(spacing: 9) {
            SessionStatusGlyph(status: .working, size: 12)
            Text(name).font(.system(size: 12.5)).foregroundStyle(Color.white.opacity(0.94)).lineLimit(1).truncationMode(.tail)
                .help(name)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text(parts.joined(separator: " · "))
                .font(.system(size: 11.5)).monospacedDigit().foregroundStyle(PanelWhite.secondary(increased))
                .contentTransition(reduceMotion ? .opacity : .changes)
                .fixedSize()
        }
        .padding(.horizontal, 10).frame(height: 34)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(([name, "working"] + parts).joined(separator: ", "))
    }
}

// MARK: - Pieces

/// A section of the page. It moves as one piece: what comes into it while the page makes room
/// goes along with it. A new one shows itself once the others have moved aside.
struct SessionPageSection<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) { content() }
            .geometryGroup()
            .transition(.sessionPageRow)
    }
}

@MainActor
extension AnyTransition {
    /// In after the others have made room, out before they close it.
    static var sessionPageRow: AnyTransition {
        .asymmetric(insertion: .opacity.animation(Animation.easeOut(duration: 0.2).delay(0.14).speed(1 / SessionScreen.pace)),
                    removal: .opacity.animation(Animation.easeOut(duration: 0.1).speed(1 / SessionScreen.pace)))
    }
}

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
struct SessionPageNote: View {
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
    var inset: CGFloat = -3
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
