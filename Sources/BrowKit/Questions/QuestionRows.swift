// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import GroveAppKit
import GroveCore
import SwiftUI

/// The small picture a row begins with: by shape before colour, like a session's.
enum QuestionGlyph: Equatable {
    /// Yellow: this session stands still until it is answered.
    case waits
    case session(SessionState)
    case open, clock, checked

    /// A session that is idle and has something to ask can wait: a plain ring, not "your turn".
    static func of(_ row: QuestionsHome.Row) -> QuestionGlyph {
        if row.works { return .session(.working) }
        return row.state == .closed ? .session(.closed) : .open
    }
}

struct QuestionGlyphView: View {
    let glyph: QuestionGlyph

    var body: some View {
        Group {
            switch glyph {
            case .waits: SessionStatusGlyph(status: .asksYou, size: 13)
            case .session(let state): SessionStatusGlyph(status: state, size: 13)
            case .open: Circle().strokeBorder(NotchTheme.secondary(), lineWidth: 1.2)
            case .clock: Image(systemName: "clock").font(.system(size: 11.5, weight: .medium)).foregroundStyle(NotchTheme.secondary())
            case .checked: Image(systemName: "checkmark").font(.system(size: 10.5, weight: .bold)).foregroundStyle(NotchTheme.cream)
            }
        }
        .frame(width: 13, height: 13)
        .accessibilityHidden(true)
    }
}

/// One row of a list on the question pages: what it is, a word about it, how much, and where it
/// leads. Under the pointer or with the keys on it, `actions` stand in for the count.
struct QuestionRow<Actions: View>: View {
    let id: String
    let glyph: QuestionGlyph
    let title: String
    var detail: String?
    /// The detail under the title and not after it.
    var isTall = false
    var trailing: String?
    var isFocused = false
    let perform: () -> Void
    @ViewBuilder var actions: () -> Actions
    @State private var isHovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 9) {
            QuestionGlyphView(glyph: glyph)
            if isTall {
                VStack(alignment: .leading, spacing: 1) { name; note }
            } else {
                HStack(alignment: .firstTextBaseline, spacing: 7) { name.layoutPriority(1); note }
            }
            Spacer(minLength: 8)
            if Actions.self != EmptyView.self, isHovered || isFocused {
                actions().transition(.opacity)
            } else if let trailing {
                Text(trailing).font(.system(size: 11.5)).monospacedDigit().foregroundStyle(NotchTheme.secondary())
                    .lineLimit(1).fixedSize().contentTransition(.numericText())
            }
            Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)).foregroundStyle(NotchTheme.secondary())
        }
        .padding(.horizontal, 11)
        .frame(height: isTall ? 46 : 34)
        .background(Color.white.opacity(isFocused ? 0.09 : isHovered ? 0.05 : 0))
        .contentShape(Rectangle())
        .onTapGesture(perform: perform)
        .pointerOver(id, $isHovered)
        .animation(.easeOut(duration: 0.12), value: isHovered || isFocused)
        .accessibilityElement(children: .combine)
        .accessibilityLabel([title, detail, trailing].compactMap { $0 }.joined(separator: ", "))
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(.default, perform)
    }

    private var name: some View {
        Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(NotchTheme.primary()).lineLimit(1).help(title)
    }

    @ViewBuilder
    private var note: some View {
        if let detail {
            Text(detail).font(.system(size: 11.5)).foregroundStyle(NotchTheme.secondary()).lineLimit(1).truncationMode(.tail).help(detail)
        }
    }
}

extension QuestionRow where Actions == EmptyView {
    init(id: String, glyph: QuestionGlyph, title: String, detail: String? = nil, isTall: Bool = false, trailing: String? = nil,
         isFocused: Bool = false, perform: @escaping () -> Void) {
        self.init(id: id, glyph: glyph, title: title, detail: detail, isTall: isTall, trailing: trailing, isFocused: isFocused,
                  perform: perform, actions: { EmptyView() })
    }
}

/// A caption and its list.
struct QuestionGroupView<Content: View>: View {
    let title: String?
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            if let title { SectionCaption(title: title).padding(.horizontal, 2) }
            QuestionList(content: content)
        }
    }
}

/// Which row the keys are on. ↑ and ↓ stop at the ends.
struct RowFocus: Equatable {
    var id: String?

    /// True when the key moved it.
    mutating func move(_ key: NotchKey, in ids: [String]) -> Bool {
        guard key == .up || key == .down, !ids.isEmpty else { return false }
        let now = id.flatMap(ids.firstIndex)
        id = ids[now.map { min(max($0 + (key == .down ? 1 : -1), 0), ids.count - 1) } ?? 0]
        return true
    }
}

/// A page's list whose rows the keys go through: the one they are on comes into view. A row carries
/// its `.id`.
struct FocusedScroll<Content: View>: View {
    let focus: String?
    var remembersPlace = false
    @ViewBuilder let content: () -> Content
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ScrollViewReader { proxy in
            FadingScrollView(remembersPlace: remembersPlace, content: content)
                .onChange(of: focus) { _, id in
                    guard let id else { return }
                    withAnimation(reduceMotion ? nil : .spring(response: 0.32, dampingFraction: 0.86)) { proxy.scrollTo(id) }
                }
        }
    }
}

/// The head of a page: what it is about, and what is done about it.
struct QuestionPageHead<Trailing: View>: View {
    let title: String
    let subtitle: String?
    var onBack: (() -> Void)?
    @ViewBuilder let trailing: () -> Trailing

    var body: some View {
        HStack(alignment: .center, spacing: 6) {
            if let onBack { BackButton(action: onBack) }
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: onBack == nil ? 16 : 14, weight: .bold)).foregroundStyle(NotchTheme.primary())
                    .lineLimit(1).contentTransition(.numericText()).help(title)
                    .accessibilityAddTraits(.isHeader)
                if let subtitle {
                    Text(subtitle).font(.system(size: onBack == nil ? 12 : 11.5)).monospacedDigit().foregroundStyle(NotchTheme.secondary())
                        .lineLimit(1).contentTransition(.numericText()).help(subtitle)
                }
            }
            Spacer(minLength: 8)
            trailing()
        }
        .padding(.leading, onBack == nil ? 2 : 0)
        .frame(height: 36)
        .padding(.bottom, 8)
    }
}

/// What the sessions do meanwhile, where there is nothing to answer.
struct WorkingNow: View {
    let sessions: [SessionFacts]
    let open: (SessionFacts) -> Void

    var body: some View {
        if !sessions.isEmpty {
            QuestionGroupView(title: "WORKING NOW") {
                ForEach(sessions) { session in
                    if session != sessions.first { RowDivider() }
                    QuestionRow(id: "works " + session.id, glyph: .session(.working), title: session.name, detail: session.step,
                                trailing: session.project) { open(session) }
                }
            }
        }
    }
}

/// Why the last thing the user asked for was not done.
struct QuestionProblem: View {
    @ObservedObject var model: QuestionsModel

    var body: some View {
        ZStack {
            if let problem = model.problem {
                Label(problem, systemImage: "exclamationmark.triangle").font(.system(size: 11.5)).foregroundStyle(NotchTheme.needsYou)
                    .lineLimit(2).help(problem).frame(maxWidth: .infinity, alignment: .leading).padding(.top, 6).padding(.leading, 4)
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.15), value: model.problem)
    }
}

/// Answers that are not where the user believes they are, the newest at the bottom, each until he has
/// looked at it or put it away.
struct QuestionTroubles: View {
    @ObservedObject var model: QuestionsModel
    let look: (QuestionTrouble) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        // More than two would take the page: the older ones come when these are read.
        let shown = model.troubles.suffix(2)
        VStack(spacing: 0) {
            ForEach(shown) { trouble in
                row(trouble).transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(reduceMotion ? .easeOut(duration: 0.15) : .spring(response: 0.32, dampingFraction: 0.86), value: model.troubles)
    }

    private func row(_ trouble: QuestionTrouble) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle").font(.system(size: 11)).foregroundStyle(NotchTheme.needsYou).accessibilityHidden(true)
            Text(trouble.text).font(.system(size: 12)).foregroundStyle(NotchTheme.primary()).lineLimit(2)
                .fixedSize(horizontal: false, vertical: true).help(trouble.text)
            Spacer(minLength: 8)
            if let action = trouble.action { Button(action) { look(trouble) }.buttonStyle(QuestionButtonStyle(small: true)).fixedSize() }
            Button { model.forget(trouble.id) } label: {
                Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).foregroundStyle(NotchTheme.secondary()).frame(width: 20, height: 22).contentShape(Rectangle())
            }
            .buttonStyle(.plain).help("I know").accessibilityLabel("Put away")
        }
        .padding(.leading, 12).padding(.trailing, 6).padding(.vertical, 6)
        .frame(minHeight: 34)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(NotchTheme.needsYou.opacity(0.13)))
        .padding(.top, 6)
        .accessibilityElement(children: .contain)
    }
}

/// "media-upload gets 2 answers in 8 s": the answers that can still be taken back, on every page
/// of the tab. The seconds are counted here and nowhere else, and only while they are seen.
struct LeavingStrip: View {
    @ObservedObject var model: QuestionsModel
    /// Opens the first question that came back.
    let onUndo: (String) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.groveIsShowing) private var isShowing

    struct Leaving: Equatable {
        let group: String
        let name: String
        let count: Int
        let givenAt: Date
        let releaseAt: Date
    }

    /// The next to go: one session's answers go together.
    static func next(_ leaving: [LeavingAnswer], name: (Question) -> String) -> Leaving? {
        guard let first = leaving.first else { return nil }
        let own = leaving.filter { $0.question.groupID == first.question.groupID }
        return Leaving(group: first.question.groupID, name: name(first.question), count: own.count,
                       givenAt: own.map(\.givenAt).max() ?? first.givenAt, releaseAt: first.releaseAt)
    }

    /// `left`: nil while they wait for the user to move on.
    static func words(_ leaving: Leaving, left: Int?) -> String {
        let answers = leaving.count == 1 ? "1 answer" : "\(leaving.count) answers"
        guard let left else { return "\(leaving.name) gets \(answers) when you move on" }
        return "\(leaving.name) gets \(answers) in \(left) s"
    }

    var body: some View {
        let leaving = Self.next(model.leaving, name: model.name(of:))
        ZStack {
            if let leaving {
                TimelineView(WhileShowing(every: 1, isShowing)) { context in
                    strip(leaving, left: leaving.releaseAt.timeIntervalSince(context.date))
                }
                .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(reduceMotion ? .easeOut(duration: 0.15) : .spring(response: 0.32, dampingFraction: 0.86), value: leaving?.group)
    }

    private func strip(_ leaving: Leaving, left: TimeInterval) -> some View {
        let waits = left > HarnessStore.pauseWhenClosed + 1
        let seconds = max(0, Int(left.rounded(.up)))
        return HStack(spacing: 8) {
            Text(Self.words(leaving, left: waits ? nil : seconds))
                .font(.system(size: 12)).monospacedDigit().foregroundStyle(NotchTheme.cream).lineLimit(1).truncationMode(.middle)
                .contentTransition(.numericText())
            Spacer(minLength: 8)
            Button("Undo") { Task { if let id = await model.undo(leaving.group) { onUndo(id) } } }
                .buttonStyle(QuestionButtonStyle(small: true)).help("Takes the answers back (⌘Z)")
            Button("Send now") { model.sendNow(leaving.group) }.buttonStyle(QuestionButtonStyle(small: true))
        }
        .padding(.leading, 12).padding(.trailing, 6)
        .frame(height: 34)
        .background(alignment: .bottomLeading) {
            ZStack(alignment: .bottomLeading) {
                RoundedRectangle(cornerRadius: 12, style: .continuous).fill(NotchTheme.cream.opacity(0.11))
                if !waits {
                    GeometryReader { room in
                        Rectangle().fill(NotchTheme.cream.opacity(0.6))
                            .frame(width: room.size.width * min(1, max(0, left / max(1, leaving.releaseAt.timeIntervalSince(leaving.givenAt)))), height: 2)
                            .frame(maxHeight: .infinity, alignment: .bottom)
                            .animation(.linear(duration: 1), value: seconds)
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .padding(.top, 6)
        .accessibilityElement(children: .contain)
    }
}

/// The words of the question pages that are made from numbers.
enum QuestionWords {
    static func questions(_ count: Int) -> String { count == 1 ? "1 question" : "\(count) questions" }
    static func checks(_ count: Int) -> String { count == 1 ? "1 check" : "\(count) checks" }
    static func sessions(_ count: Int) -> String { count == 1 ? "1 session" : "\(count) sessions" }

    static func age(_ since: Date?, now: Date) -> String? {
        guard let since else { return nil }
        let minutes = Int(now.timeIntervalSince(since) / 60)
        if minutes < 1 { return nil }
        if minutes < 60 { return "\(minutes)m" }
        return minutes < 48 * 60 ? "\(minutes / 60)h" : "\(minutes / 1440)d"
    }

    /// What a session with questions does now, in the fewest words.
    static func standing(_ row: QuestionsHome.Row, now: Date) -> String? {
        if let until = row.fullUntil { return "account full until \(QuestionTime.text(until, now: now))" }
        if row.works { return "working meanwhile" }
        switch row.state {
        case .closed?: return row.since.map { "closed since \(QuestionTime.text($0, now: now))" } ?? "closed"
        case .needsPermission?: return "wants a permission"
        case .asksYou?: return "asks in its terminal"
        case .yourTurn?, .working?: return "idle" + (age(row.since, now: now).map { " \($0)" } ?? "")
        case nil: return nil
        }
    }

    /// Where a session's answers are.
    static func route(_ sent: SentAnswers, _ facts: SessionFacts?, now: Date) -> String {
        let it = sent.count == 1 ? "it" : "them"
        if sent.readAt != nil { return "Claude has your answer\(sent.count == 1 ? "" : "s")" }
        guard let facts, let state = facts.state else { return "your answer\(sent.count == 1 ? " is" : "s are") in the tree" }
        switch AnswerRoute.decide(for: Recipient(id: facts.id, state: state, hears: facts.hears, fullUntil: facts.standing.fullUntil), now: now) {
        case .message where !facts.standing.works: return "is being woken for \(it)"
        case .waitingCall, .message, .nextCall: return "reads \(it) at its next step"
        case .wake: return "has not read \(it) yet"
        case .afterDialog: return "gets \(it) after its own question"
        case .atReset(let date): return "kept until \(QuestionTime.text(date, now: now))"
        case .nextStart: return "kept until it is resumed"
        }
    }
}
