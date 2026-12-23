// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import GroveAppKit
import SwiftUI

/// What the page of a thing lists, in its order: the same for the eye and for the keys.
struct SharedThingRows: Equatable {
    static let mostBefore = 4
    static let mostReceivers = 8

    let thing: SharedThing
    /// Who it can be given to: those in line, in their order, then the other open sessions.
    var receivers: [AgentSession]
    var hiddenReceivers = 0
    var before: [SharedThing.Past]
    var hiddenBefore = 0

    init(_ thing: SharedThing, sessions: [AgentSession], unfolded: Set<AgentsFold>) {
        self.thing = thing
        var seen = Set([thing.hold?.who.key].compactMap { $0 })
        receivers = (thing.line.compactMap(\.who.session) + sessions).filter { seen.insert($0.id).inserted }
        if receivers.count > Self.mostReceivers + 1 {
            hiddenReceivers = receivers.count - Self.mostReceivers
            if !unfolded.contains(.receivers) { receivers = Array(receivers.prefix(Self.mostReceivers)) }
        }
        before = thing.past
        if before.count > Self.mostBefore + 1 {
            hiddenBefore = before.count - Self.mostBefore
            if !unfolded.contains(.before) { before = Array(before.prefix(Self.mostBefore)) }
        }
    }

    /// Whoever is offered it can only be passed over for somebody else.
    var canFree: Bool { thing.hold.map { $0.state == .held || thing.canSkip } ?? false }

    func spots(isGiving: Bool) -> [AgentsSpot] {
        var spots: [AgentsSpot] = thing.hold?.who.session.map { [.holder($0)] } ?? []
        if canFree { spots.append(.free) }
        if thing.canForget { spots.append(.forget) }
        spots.append(.give)
        if isGiving {
            spots += receivers.map { .receiver($0) }
            if hiddenReceivers > 0 { spots.append(.more(.receivers)) }
        }
        if isGiving, thing.hold?.who != .you { spots.append(.keep) }
        spots += thing.line.compactMap { turn in turn.who.session.map { .session($0, row: turn.block) } }
        spots += before.compactMap { past in past.who.session.map { .session($0, row: past.block) } }
        if hiddenBefore > 0 { spots.append(.more(.before)) }
        return spots
    }
}

/// One thing sessions share: who has it now, who is next, who had it before, and what the user
/// can do about it.
struct SharedThingView: View {
    @ObservedObject var section: AgentsSection
    @ObservedObject var model: AgentsModel
    let name: String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let thing = model.reading.thing(name)
        VStack(alignment: .leading, spacing: 0) {
            ScopeHeader(title: name, subtitle: thing?.about, onBack: { section.goBack() })
            if let thing { page(SharedThingRows(thing, sessions: model.reading.sessions, unfolded: section.unfolded)) }
            else if model.isRead {
                Text("Brow knows nothing by this name.").font(.system(size: 13)).foregroundStyle(NotchTheme.secondary()).padding(.leading, 34)
            }
            Spacer(minLength: 0)
        }
        .environment(\.unreachable, model.reading.unreachable)
    }

    private func page(_ rows: SharedThingRows) -> some View {
        ScrollViewReader { scroll in
            FadingScrollView(remembersPlace: true) {
                VStack(alignment: .leading, spacing: 0) {
                    if let problem = model.problem { OldReadingNotice(problem: problem, model: model, isFocused: section.focus == .retry) { section.press(.retry) } }
                    now(rows)
                    next(rows.thing)
                    if !rows.before.isEmpty { before(rows) }
                    Text("Brow keeps the agreement between sessions. It does not lock the server itself.")
                        .font(.system(size: 11.5)).foregroundStyle(NotchTheme.secondary()).padding(.horizontal, 3).padding(.top, 9)
                }
                .padding(.bottom, 10)
                .animation(AgentMotion.rows(reduceMotion), value: rows)
                .animation(AgentMotion.rows(reduceMotion), value: section.isGiving)
                .animation(AgentMotion.rows(reduceMotion), value: model.refusal)
            }
            .onChange(of: section.focus) { _, focus in
                guard let focus else { return }
                withAnimation(AgentMotion.rows(reduceMotion)) { scroll.scrollTo(focus) }
            }
        }
    }

    // MARK: - Now

    @ViewBuilder
    private func now(_ rows: SharedThingRows) -> some View {
        let thing = rows.thing
        AgentCaption(title: "NOW")
        QuestionList {
            VStack(alignment: .leading, spacing: 0) {
                holder(thing).frame(height: 18)
                TimeStrip(thing: thing, now: model.now).padding(.top, 6).padding(.bottom, 5)
                TimeAxis(now: model.now)
                if thing.hold?.isOver(at: model.now) == true || AgentsWords.leftover(thing, at: model.now) != nil { warning(thing) }
                HStack(spacing: 8) {
                    sentence(thing)
                    Spacer(minLength: 4)
                    if let hold = thing.hold, rows.canFree {
                        Button(hold.who == .you ? "Give it back" : hold.state == .offered ? "Skip it" : "Free it") { section.press(.free) }
                            .buttonStyle(QuestionButtonStyle(isFocused: section.focus == .free)).fixedSize().id(AgentsSpot.free)
                    }
                    if thing.canForget {
                        Button("Forget it") { section.press(.forget) }
                            .buttonStyle(AgentButtonStyle(isFocused: section.focus == .forget)).fixedSize().id(AgentsSpot.forget)
                            .help("Whoever wants it next says anew what it is")
                    }
                    Button("Give it to…") { section.press(.give) }
                        .buttonStyle(QuestionButtonStyle(isFocused: section.focus == .give)).fixedSize().id(AgentsSpot.give)
                        .accessibilityValue(section.isGiving ? "Unfolded" : "Folded")
                }
                .padding(.top, 10)
            }
            .padding(.horizontal, 11).padding(.vertical, 8)
            if section.isGiving { tray(rows).transition(.opacity) }
        }
    }

    private func holder(_ thing: SharedThing) -> some View {
        HStack(spacing: 7) {
            if let hold = thing.hold {
                HStack(spacing: 7) {
                    if let session = hold.who.session {
                        AccountDot(session)
                        SessionName(session: session, isFocused: section.focus == .holder(session)) { section.press(.holder(session)) }
                            .id(AgentsSpot.holder(session)).layoutPriority(1)
                        ReachWord(session)
                    } else {
                        Text(hold.who == .you ? "You" : "A terminal").font(.system(size: 13.5, weight: .bold)).foregroundStyle(NotchTheme.primary())
                    }
                    let detail = Self.detail(hold)
                    Text(detail).foregroundStyle(NotchTheme.secondary()).help(detail)
                }
                .id(hold.who.key).transition(AgentMotion.trades(reduceMotion))
                Spacer(minLength: 8)
                let end = AgentsWords.trailing(thing, at: model.now)
                // Figures roll; words that take the place of figures do not, they are of another length.
                let isWords = hold.state == .offered || hold.isMoving
                Text(isWords ? end.text : AgentsWords.range(hold.from, hold.until)).font(.system(size: 12.5, weight: .semibold)).monospacedDigit()
                    .foregroundStyle(end.tone == .soon ? AgentMotion.warn : NotchTheme.primary())
                    .contentTransition(reduceMotion ? .opacity : .numericText()).help(end.text)
                    .id(isWords).transition(AgentMotion.trades(reduceMotion)).layoutPriority(1)
            } else {
                Text("Free").fontWeight(.semibold).foregroundStyle(ThingEnd.free)
                Spacer(minLength: 0)
            }
        }
        .font(.system(size: 12.5)).lineLimit(1)
    }

    private static func detail(_ hold: SharedThing.Hold) -> String {
        if hold.who == .you { return "kept for you" }
        return [hold.purpose.isEmpty ? nil : hold.purpose, hold.who.session?.account?.title].compactMap { $0 }.joined(separator: " · ")
    }

    @ViewBuilder
    private func warning(_ thing: SharedThing) -> some View {
        let words = thing.hold?.isOver(at: model.now) == true ? "Its time is over, and its command is still running there."
            : AgentsWords.leftover(thing, at: model.now).map { past in
                (past.how == .taken ? "You took it from \(past.who.name)." : "\(past.who.name) never gave it back.") + " Its run may still be going there."
            } ?? ""
        Text(words).font(.system(size: 11.5, weight: .medium)).foregroundStyle(AgentMotion.warn).padding(.top, 5)
            .fixedSize(horizontal: false, vertical: true).transition(.opacity)
    }

    /// What it means for whoever has it, beside the buttons that do it; or why it was not done.
    @ViewBuilder
    private func sentence(_ thing: SharedThing) -> some View {
        if let refusal = model.refusal, refusal.place == .thing(name) {
            RefusalText(text: refusal.text)
        } else {
            let words = AgentsWords.consequence(thing)
            Text(words).font(.system(size: 11.5)).foregroundStyle(NotchTheme.secondary())
                .fixedSize(horizontal: false, vertical: true)
                .id(words).transition(AgentMotion.trades(reduceMotion))
        }
    }

    private func tray(_ rows: SharedThingRows) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            RowDivider()
            VStack(alignment: .leading, spacing: 7) {
                Text(rows.receivers.isEmpty ? "No other session is open." : "It goes before everyone in line and has 10 minutes to start.")
                    .font(.system(size: 11.5)).foregroundStyle(NotchTheme.secondary())
                AgentFlow(spacing: 6) {
                    ForEach(rows.receivers) { session in
                        Button { section.press(.receiver(session)) } label: {
                            HStack(spacing: 6) {
                                AccountDot(session)
                                Text(session.name)
                                ReachWord(session)
                            }
                        }
                        .buttonStyle(QuestionButtonStyle(isFocused: section.focus == .receiver(session)))
                        .help(session.account?.title ?? "")
                        .id(AgentsSpot.receiver(session))
                    }
                    if rows.hiddenReceivers > 0 {
                        Button(section.unfolded.contains(.receivers) ? "Fewer" : "\(rows.hiddenReceivers) more") { section.press(.more(.receivers)) }
                            .buttonStyle(QuestionButtonStyle(isFocused: section.focus == .more(.receivers)))
                    }
                    if rows.thing.hold?.who != .you {
                        Button("Keep it for me") { section.press(.keep) }
                            .buttonStyle(QuestionButtonStyle(isFocused: section.focus == .keep))
                            .help("No session gets it until you give it back")
                            .id(AgentsSpot.keep)
                    }
                }
            }
            .padding(.horizontal, 11).padding(.vertical, 9)
        }
    }

    // MARK: - Next and before

    @ViewBuilder
    private func next(_ thing: SharedThing) -> some View {
        let starts = thing.turns(at: model.now)
        AgentCaption(title: "NEXT")
        QuestionList {
            if thing.line.isEmpty { Text("Nobody waits.").font(.system(size: 12.5)).foregroundStyle(NotchTheme.secondary()).padding(.horizontal, 11).padding(.vertical, 9) }
            ForEach(Array(thing.line.enumerated()), id: \.element.block) { index, turn in
                VStack(spacing: 0) {
                    if index > 0 { RowDivider() }
                    TurnRow(turn: turn, number: index + 1, start: AgentsWords.start(starts.map { $0[index] }, isNext: index == 0, in: thing, at: model.now),
                            isFocused: turn.who.session.map { section.focus == .session($0, row: turn.block) } ?? false) {
                        if let session = turn.who.session { section.press(.session(session, row: turn.block)) }
                    }
                }
                .id(turn.who.session.map { AgentsSpot.session($0, row: turn.block) } ?? .thing(turn.block))
                .transition(reduceMotion ? .opacity : .asymmetric(insertion: .opacity.animation(Animation.easeOut(duration: 0.2).delay(0.12).speed(1 / AgentMotion.pace)),
                                                                  removal: .opacity.combined(with: .offset(y: -10)).animation(.easeOut(duration: 0.12).speed(1 / AgentMotion.pace))))
            }
        }
    }

    @ViewBuilder
    private func before(_ rows: SharedThingRows) -> some View {
        AgentCaption(title: "BEFORE")
        QuestionList {
            ForEach(rows.before) { past in
                VStack(spacing: 0) {
                    if past.id != rows.before.first?.id { RowDivider() }
                    PastRow(past: past, now: model.now, isFocused: past.who.session.map { section.focus == .session($0, row: past.block) } ?? false) {
                        if let session = past.who.session { section.press(.session(session, row: past.block)) }
                    }
                }
                .id(past.who.session.map { AgentsSpot.session($0, row: past.block) } ?? .thing(past.block))
                .transition(reduceMotion ? .opacity : .asymmetric(insertion: .opacity.combined(with: .offset(y: -10)), removal: .opacity))
            }
            if rows.hiddenBefore > 0 {
                RowDivider()
                MoreRow(title: section.unfolded.contains(.before) ? "Fewer" : "\(rows.hiddenBefore) more", isOpen: section.unfolded.contains(.before),
                        isFocused: section.focus == .more(.before)) { section.press(.more(.before)) }
                    .id(AgentsSpot.more(.before))
            }
        }
    }
}

/// A place in line.
private struct TurnRow: View {
    let turn: SharedThing.Turn
    let number: Int
    let start: String
    let isFocused: Bool
    let perform: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: perform) {
            HStack(spacing: 9) {
                Text("\(number)").font(.system(size: 11, weight: .bold)).monospacedDigit().foregroundStyle(NotchTheme.ink)
                    .contentTransition(reduceMotion ? .opacity : .numericText(countsDown: true))
                    .frame(width: 20, height: 20).background(Circle().fill(NotchTheme.cream))
                AccountDot(turn.who.session)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 6) {
                        Text(turn.who.name).font(.system(size: 12.5, weight: .bold)).foregroundStyle(NotchTheme.primary())
                        ReachWord(turn.who.session)
                    }
                    let detail = ["\(turn.purpose.isEmpty ? "" : turn.purpose + ", ")\(AgentsWords.minutes(turn.minutes))",
                                  turn.who.session?.account?.title].compactMap { $0 }.joined(separator: " · ")
                    Text(detail).font(.system(size: 11)).foregroundStyle(NotchTheme.secondary()).help(detail)
                }
                Spacer(minLength: 8)
                Text(start).font(.system(size: 11.5)).monospacedDigit().foregroundStyle(NotchTheme.secondary())
                    .contentTransition(reduceMotion ? .opacity : .numericText()).layoutPriority(1)
            }
            .lineLimit(1).padding(.horizontal, 11).padding(.vertical, 7)
            .agentRow("agents \(turn.block)", isFocused: isFocused)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
    }
}

/// A turn that is over.
private struct PastRow: View {
    let past: SharedThing.Past
    let now: Date
    let isFocused: Bool
    let perform: () -> Void

    var body: some View {
        let detail = past.purpose.isEmpty ? "" : " · \(past.purpose)"
        Button(action: perform) {
            VStack(alignment: .leading, spacing: 0) {
                turn(detail)
                if let note = past.note {
                    Text("Left a note: \(note)").font(.system(size: 11.5)).foregroundStyle(NotchTheme.secondary()).lineLimit(4)
                        .fixedSize(horizontal: false, vertical: true).help(note).padding(.horizontal, 11).padding(.bottom, 7)
                }
            }
            .agentRow("agents \(past.block)", isFocused: isFocused)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
    }

    private func turn(_ detail: String) -> some View {
        HStack(spacing: 9) {
            Text(AgentsWords.range(past.from, past.to, at: now)).monospacedDigit().foregroundStyle(NotchTheme.secondary()).frame(minWidth: 86, alignment: .leading).layoutPriority(2)
            (Text(past.who.name == "you" ? "You" : past.who.name).fontWeight(.semibold).foregroundStyle(NotchTheme.primary())
                + Text(detail).foregroundStyle(NotchTheme.secondary())).help(past.who.name + detail)
            Spacer(minLength: 8)
            Text(AgentsWords.how(past)).font(.system(size: 11.5)).foregroundStyle(NotchTheme.secondary()).layoutPriority(1)
        }
        .font(.system(size: 12.5)).lineLimit(1).padding(.horizontal, 11).frame(height: 29)
    }
}

/// Buttons side by side, on as many lines as they need.
private struct AgentFlow: Layout {
    let spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        let places = places(subviews, width: width)
        return CGSize(width: width.isFinite ? width : places.map(\.maxX).max() ?? 0, height: places.map(\.maxY).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (view, place) in zip(subviews, places(subviews, width: bounds.width)) {
            view.place(at: CGPoint(x: bounds.minX + place.minX, y: bounds.minY + place.minY), proposal: ProposedViewSize(place.size))
        }
    }

    private func places(_ subviews: Subviews, width: CGFloat) -> [CGRect] {
        var x: CGFloat = 0, y: CGFloat = 0
        return subviews.map { view in
            let size = view.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width { x = 0; y += size.height + spacing }
            defer { x += size.width + spacing }
            return CGRect(origin: CGPoint(x: x, y: y), size: CGSize(width: min(size.width, width), height: size.height))
        }
    }
}
