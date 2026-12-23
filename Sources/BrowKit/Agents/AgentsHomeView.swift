// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import GroveAppKit
import SwiftUI

/// Agents, home: what waits for the user, who has what and until when, and what the sessions
/// tell each other.
struct AgentsHomeView: View {
    @ObservedObject var section: AgentsSection
    @ObservedObject var model: AgentsModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if !model.isOn { off }
            else if !model.reading.isEmpty { list }
            else if let problem = model.problem { unreadable(problem) }
            else if model.isRead { empty }
        }
        .transition(.opacity)
        .animation(.easeOut(duration: 0.2), value: model.isOn)
        .animation(.easeOut(duration: 0.2), value: model.reading.isEmpty)
        .environment(\.unreachable, model.reading.unreachable)
    }

    // MARK: - The list

    private var list: some View {
        let rows = AgentsHomeRows(model.reading, at: model.now, unfolded: section.unfolded)
        return ScrollViewReader { scroll in
            FadingScrollView(remembersPlace: true) {
                VStack(alignment: .leading, spacing: 0) {
                    if let problem = model.problem { OldReadingNotice(problem: problem, model: model, isFocused: section.focus == .retry) { section.press(.retry) } }
                    waiting(rows)
                    shared(rows)
                    messages(rows)
                }
                .padding(.bottom, 10)
                .animation(AgentMotion.rows(reduceMotion), value: rows)
                .animation(AgentMotion.rows(reduceMotion), value: section.talk)
                .animation(AgentMotion.rows(reduceMotion), value: model.problem)
            }
            .onChange(of: section.focus) { _, focus in reveal(focus, scroll) }
            .onChange(of: section.talk) { _, talk in reveal(talk.map(AgentsSpot.talk), scroll) }
        }
    }

    private func reveal(_ spot: AgentsSpot?, _ scroll: ScrollViewProxy) {
        guard let spot else { return }
        withAnimation(AgentMotion.rows(reduceMotion)) { scroll.scrollTo(spot) }
    }

    @ViewBuilder
    private func waiting(_ rows: AgentsHomeRows) -> some View {
        if !rows.held.isEmpty {
            VStack(spacing: 6) {
                ForEach(rows.held) { message in
                    HeldMessageCard(message: message, now: model.now, refusal: model.refusal?.place == .message(message.id) ? model.refusal?.text : nil, section: section)
                        .id(AgentsSpot.deliver(message.id))
                        .transition(AgentMotion.comesAndGoes(reduceMotion))
                }
                if rows.hiddenHeld > 0 {
                    MoreRow(title: rows.moreHeld, isOpen: section.unfolded.contains(.held), isFocused: section.focus == .more(.held)) { section.press(.more(.held)) }
                }
            }
            .padding(.top, 2).padding(.bottom, 4)
            .transition(AgentMotion.comesAndGoes(reduceMotion))
        }
    }

    @ViewBuilder
    private func shared(_ rows: AgentsHomeRows) -> some View {
        AgentCaption(title: "SHARED", detail: "who has what, and until when")
        QuestionList {
            if rows.things.isEmpty, rows.freeThings.isEmpty {
                Text("No session has reserved anything yet.").font(.system(size: 12.5)).foregroundStyle(NotchTheme.secondary())
                    .padding(.horizontal, 11).frame(height: 36)
            }
            ForEach(rows.things) { thing in
                VStack(spacing: 0) {
                    if thing.id != rows.things.first?.id { RowDivider() }
                    ThingRow(thing: thing, now: model.now, isFocused: section.focus == .thing(thing.name)) { section.press(.thing(thing.name)) }
                }
                .id(AgentsSpot.thing(thing.name))
                .transition(AgentMotion.comesAndGoes(reduceMotion))
            }
            if !rows.freeThings.isEmpty {
                let isOpen = section.unfolded.contains(.things)
                if !rows.things.isEmpty { RowDivider() }
                MoreRow(title: rows.moreThings, isOpen: isOpen, isFocused: section.focus == .more(.things)) { section.press(.more(.things)) }
                    .id(AgentsSpot.more(.things))
                if isOpen {
                    ForEach(rows.freeThings) { thing in
                        FreeThingRow(thing: thing, now: model.now, isFocused: section.focus == .thing(thing.name)) { section.press(.thing(thing.name)) }
                            .id(AgentsSpot.thing(thing.name))
                            .transition(.opacity)
                    }
                }
            }
        }
        if !rows.things.isEmpty { TimeAxis(now: model.now).padding(.top, 3).padding(.horizontal, 12) }
    }

    @ViewBuilder
    private func messages(_ rows: AgentsHomeRows) -> some View {
        AgentCaption(title: "MESSAGES", detail: "between sessions, on any account")
        if rows.talks.isEmpty {
            Text("No session has written to another one yet.").font(.system(size: 12.5)).foregroundStyle(NotchTheme.secondary())
                .padding(.horizontal, 2).padding(.top, 4)
        }
        ForEach(rows.talks) { talk in
            VStack(spacing: 0) {
                RowDivider()
                TalkRow(talk: talk, now: model.now, flight: model.flights[talk.id], isOpen: section.talk == talk.id,
                        isFocused: section.focus == .talk(talk.id), section: section)
                if talk.id == rows.talks.last?.id { RowDivider() }
            }
            .id(AgentsSpot.talk(talk.id))
            .transition(AgentMotion.comesAndGoes(reduceMotion))
        }
        if rows.hiddenTalks > 0 {
            MoreRow(title: rows.moreTalks, isOpen: section.unfolded.contains(.talks), isFocused: section.focus == .more(.talks)) { section.press(.more(.talks)) }
                .id(AgentsSpot.more(.talks))
        }
    }

    // MARK: - Nothing to list

    private var off: some View {
        AgentPagePlain(title: "Let your sessions work together",
                       sentences: ["They can write to each other, on any account, and take turns with what they share: a test server, a staging server, this Mac's builds.",
                                   "A message can wake a session, and that uses its limits. No message counts as your permission.",
                                   "This puts Brow's plugin into Claude Code. What it may do there, and on which accounts, is in Settings."],
                       button: "Turn on", isFocused: section.focus == .main) { section.press(.main) } extra: { EmptyView() }
    }

    private var empty: some View {
        AgentPagePlain(title: "Nothing is shared yet",
                       sentences: ["When a session reserves something or writes to another one, you see it here. To try it, tell a session:"],
                       button: section.hasCopied ? "Copied" : "Copy", isFocused: section.focus == .main) { section.press(.main) } extra: {
            Text(AgentsSection.example).font(.system(size: 13)).lineSpacing(1).foregroundStyle(NotchTheme.primary())
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 13).padding(.vertical, 10)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(NotchTheme.card()))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(NotchTheme.cardEdge(), lineWidth: 1))
        }
    }

    private func unreadable(_ problem: String) -> some View {
        AgentPagePlain(title: "Brow cannot read this right now",
                       sentences: ["Until it can, no session is given a shared thing, so nothing is used by two at once. The sessions themselves go on.", problem],
                       button: "Try again", isFocused: section.focus == .main) { section.press(.main) } extra: { EmptyView() }
    }
}

/// What is shown is not from now.
struct OldReadingNotice: View {
    let problem: String
    @ObservedObject var model: AgentsModel
    let isFocused: Bool
    let retry: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Text("Brow cannot read this right now." + (model.readAt.map { " What you see is from \(AgentsWords.moment($0, at: model.now))." } ?? ""))
                .font(.system(size: 12)).foregroundStyle(AgentMotion.warn).lineLimit(1).help(problem)
            Spacer(minLength: 0)
            Button("Try again", action: retry).buttonStyle(QuestionButtonStyle(isFocused: isFocused)).id(AgentsSpot.retry)
        }
        .padding(.leading, 2).padding(.top, 2).padding(.bottom, 4)
        .transition(.opacity)
        .accessibilityElement(children: .contain)
    }
}

/// A message that waits for the user's word.
private struct HeldMessageCard: View {
    let message: HeldMessage
    let now: Date
    let refusal: String?
    @ObservedObject var section: AgentsSection

    private static let paper = Color(.sRGB, red: 0x1A / 255, green: 0x15 / 255, blue: 0x0A / 255)
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 7) {
                Text("Waits for you").foregroundStyle(NotchTheme.needsYou)
                AccountDot(message.from)
                Text(message.from.name).fontWeight(.bold)
                ReachWord(message.from)
                Text("to").fontWeight(.regular).foregroundStyle(NotchTheme.secondary())
                AccountDot(message.to)
                Text(message.to.name).fontWeight(.bold)
                ReachWord(message.to)
                Spacer(minLength: 0)
            }
            .font(.system(size: 12.5, weight: .semibold)).foregroundStyle(NotchTheme.primary()).lineLimit(1)
            .frame(height: 18)
            let fold = AgentsSpot.more(.text(message.id))
            let isWhole = section.unfolded.contains(.text(message.id))
            // In a bubble, as in the talks: a session may have written anything, also what sounds like Brow.
            MessageBubble(message.text, by: message.from, row: message.id, at: AgentsWords.sent(message.at, at: now), lines: message.isLong && !isWhole ? 4 : nil) {
                section.open(.session($0.id))
            }
            .padding(.top, 5).padding(.bottom, message.isLong ? 3 : 6)
            if message.isLong {
                TextButton(title: isWhole ? "Less" : "More", isFocused: section.focus == fold) { section.press(fold) }
                    .padding(.leading, 10).padding(.bottom, 5).id(fold)
            }
            Text(AgentsWords.why(message.why)).font(.system(size: 11.5)).foregroundStyle(NotchTheme.secondary())
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Button("Deliver") { section.press(.deliver(message.id)) }
                    .buttonStyle(QuestionButtonStyle(main: true, isFocused: section.focus == .deliver(message.id)))
                Button("Drop") { section.press(.drop(message.id)) }
                    .buttonStyle(QuestionButtonStyle(isFocused: section.focus == .drop(message.id)))
                    .help("\(message.to.name) never sees it")
                if let refusal { RefusalText(text: refusal).padding(.leading, 4) }
            }
            .padding(.top, 7)
        }
        .padding(.horizontal, 11).padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(shape.fill(Self.paper))
        .overlay(shape.strokeBorder(NotchTheme.needsYou.opacity(0.32), lineWidth: 1))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Waits for you: a message from \(message.from.name) to \(message.to.name)")
    }
}

/// One thing: who has it, its strip, who is next.
private struct ThingRow: View {
    let thing: SharedThing
    let now: Date
    let isFocused: Bool
    let perform: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let hold = thing.hold
        let under = MarkedText(AgentsWords.under(thing, at: now), warning: AgentsWords.warning(thing, at: now))
        Button(action: perform) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 7) {
                    Text(thing.name).font(.system(size: 13.5, weight: .bold)).foregroundStyle(NotchTheme.primary()).layoutPriority(2)
                    if let hold {
                        HStack(spacing: 7) {
                            if let session = hold.who.session { AccountDot(session) }
                            (Text(hold.who.name).fontWeight(.semibold).foregroundStyle(NotchTheme.primary())
                                + Text(hold.purpose.isEmpty ? "" : " · \(hold.purpose)").foregroundStyle(NotchTheme.secondary()))
                                .truncationMode(.tail).help(hold.purpose)
                        }
                        .id(hold.who.key)
                        .transition(AgentMotion.trades(reduceMotion))
                    }
                    Spacer(minLength: 8)
                    ThingEnd(thing: thing, now: now).layoutPriority(1)
                }
                .font(.system(size: 12.5)).lineLimit(1)
                .frame(height: 18)
                TimeStrip(thing: thing, now: now).padding(.top, 6).padding(.bottom, 5)
                under.font(.system(size: 11.5)).lineLimit(1)
                    .frame(height: 16).help(under.plain)
                    .contentTransition(reduceMotion ? .opacity : .interpolate)
                    .animation(.easeOut(duration: 0.25), value: under.plain)
            }
            .padding(.horizontal, 11).padding(.vertical, 8)
            .agentRow("agents thing \(thing.name)", isFocused: isFocused)
        }
        .buttonStyle(.plain)
        .animation(.easeOut(duration: 0.25), value: hold?.who.key)
        .help(thing.about)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(AgentsWords.spoken(thing, at: now))
        .accessibilityHint("Opens \(thing.name)")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(.default, perform)
    }
}

/// "24 min left", "kept 10 min", "Free", "still running".
struct ThingEnd: View {
    let thing: SharedThing
    let now: Date
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let end = AgentsWords.trailing(thing, at: now)
        Text(end.text).font(.system(size: 12.5, weight: .semibold)).monospacedDigit().lineLimit(1)
            .foregroundStyle(end.tone == .free ? Self.free : end.tone == .soon ? AgentMotion.warn : NotchTheme.primary())
            .contentTransition(reduceMotion ? .opacity : .numericText(countsDown: true))
            .animation(.easeOut(duration: 0.3), value: end.text)
    }

    /// The limits' green.
    static let free = Color(.sRGB, red: 0x30 / 255, green: 0xD1 / 255, blue: 0x58 / 255)
}

/// A thing nobody has used for a while.
private struct FreeThingRow: View {
    let thing: SharedThing
    let now: Date
    let isFocused: Bool
    let perform: () -> Void

    var body: some View {
        Button(action: perform) {
            HStack(spacing: 7) {
                Text(thing.name).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(NotchTheme.primary()).layoutPriority(1)
                Text(thing.about).font(.system(size: 11.5)).foregroundStyle(NotchTheme.secondary()).help(thing.about)
                Spacer(minLength: 8)
                if let last = thing.past.first {
                    Text(AgentsWords.age(last.to, at: now)).font(.system(size: 11)).monospacedDigit().foregroundStyle(NotchTheme.secondary())
                        .help("Last used by \(last.who.name)")
                }
            }
            .lineLimit(1).padding(.horizontal, 11).frame(height: 30)
            .agentRow("agents thing \(thing.name)", isFocused: isFocused)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(thing.name), free. \(thing.about)")
    }
}
