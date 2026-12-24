// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import GroveAppKit
import GroveCore
import SwiftUI

/// What can be opened from the home, in the order it stands there: what the keys go through.
struct QuestionsHomeItem: Identifiable, Equatable {
    enum Kind: Equatable {
        case session(QuestionsHome.Row, standsStill: Bool)
        case terminal(SessionFacts)
        case checks(QuestionsHome.Checks)
        case review(QuestionsHome.Review)
        case closed([QuestionsHome.Row])
        case keeperless(QuestionsHome.Keeperless)
        case decided(Int)
        case sent(SentAnswers)
        case found(Question)
    }

    let id: String
    let kind: Kind
}

/// Questions, home: what stands still first, then everything that can wait, the oldest first.
struct QuestionsHomeView: View {
    let section: QuestionsSection
    @ObservedObject var model: QuestionsModel
    @ObservedObject var search: QuestionsSearch
    @State private var focus = RowFocus()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    struct Group: Identifiable, Equatable {
        let title: String?
        let items: [QuestionsHomeItem]
        var id: String { title ?? "" }
    }

    static func groups(_ model: QuestionsModel) -> [Group] {
        let home = model.home
        var rest = home.canWait.map { QuestionsHomeItem(id: $0.id, kind: .session($0, standsStill: false)) }
        rest += home.checks.map { QuestionsHomeItem(id: $0.id, kind: .checks($0)) }
        rest += home.reviews.map { QuestionsHomeItem(id: "review " + $0.id, kind: .review($0)) }
        if !home.fromClosed.isEmpty { rest.append(QuestionsHomeItem(id: "closed", kind: .closed(home.fromClosed))) }
        if !model.decided.isEmpty { rest.append(QuestionsHomeItem(id: "decided", kind: .decided(model.decided.count))) }
        return [
            // Without a caption: the head above says what they are.
            Group(title: nil, items: home.standing.map { QuestionsHomeItem(id: $0.id, kind: .session($0, standsStill: true)) }),
            Group(title: "IN THEIR TERMINAL", items: home.inTerminal.map { QuestionsHomeItem(id: "terminal " + $0.id, kind: .terminal($0)) }),
            Group(title: "WHICH SESSION KEEPS THIS?", items: home.keeperless.map { QuestionsHomeItem(id: "keeper " + $0.id, kind: .keeperless($0)) }),
            Group(title: "CAN WAIT", items: rest),
            Group(title: "ANSWERED", items: model.sent.map { QuestionsHomeItem(id: "sent " + $0.session, kind: .sent($0)) }),
        ].filter { !$0.items.isEmpty }
    }

    static func found(_ words: String, in model: QuestionsModel) -> [Group] {
        let hits = QuestionsSearch.hits(words, in: model.open)
        return hits.isEmpty ? [] : [Group(title: hits.count == 1 ? "1 QUESTION" : "\(hits.count) QUESTIONS",
                                          items: hits.map { QuestionsHomeItem(id: "found " + $0.id, kind: .found($0)) })]
    }

    var body: some View {
        let groups = search.words.isEmpty ? Self.groups(model) : Self.found(search.words, in: model)
        VStack(alignment: .leading, spacing: 0) {
            if search.words.isEmpty { head }
            FocusedScroll(focus: focus.id, remembersPlace: true) {
                VStack(alignment: .leading, spacing: 14) {
                    if !search.words.isEmpty, groups.isEmpty {
                        Text("Nothing has “\(search.words)” in it.").font(.system(size: 13)).foregroundStyle(NotchTheme.secondary())
                            .padding(.top, 8).padding(.leading, 2)
                    }
                    ForEach(groups) { group in
                        QuestionGroupView(title: group.title) {
                            ForEach(group.items) { item in
                                if item != group.items.first { RowDivider() }
                                row(item).id(item.id)
                            }
                        }
                        .transition(.opacity)
                    }
                    if search.words.isEmpty, model.home.all.isEmpty { WorkingNow(sessions: model.home.inWork) { section.open(.session($0.id)) } }
                }
                .padding(.top, 2).padding(.bottom, 10)
                .animation(reduceMotion ? .easeOut(duration: 0.15) : .spring(response: 0.32, dampingFraction: 0.86), value: groups)
            }
        }
        .onAppear { section.takesKeys(on: .home, press, escape: leave) }
        // The closure above reads the newest state; a row that is gone gives the keys back.
        .onChange(of: groups.flatMap(\.items).map(\.id)) { _, ids in if let id = focus.id, !ids.contains(id) { focus.id = nil } }
    }

    // MARK: - The head

    @ViewBuilder
    private var head: some View {
        let words = Self.head(model)
        QuestionPageHead(title: words.title, subtitle: words.subtitle) {
            if !model.home.all.isEmpty {
                Button { section.answerAll() } label: { KeyedLabel(text: "Answer") }
                    .buttonStyle(QuestionButtonStyle(main: model.standing > 0))
                    .help(model.standing > 0 ? "Goes through what stands still" : "Goes through all of them")
            }
        }
    }

    static func head(_ model: QuestionsModel) -> (title: String, subtitle: String?) {
        let home = model.home
        func about(_ minutes: Int) -> String { "about \(max(1, minutes)) min" }
        let working = home.working == 0 ? nil : "\(QuestionWords.sessions(home.working)) \(home.working == 1 ? "is" : "are") working"
        if !home.standing.isEmpty {
            return ("\(QuestionWords.sessions(home.standing.count)) need\(home.standing.count == 1 ? "s" : "") you",
                    "\(QuestionWords.questions(home.standingQuestions)), \(about(home.standingMinutes))")
        }
        if !home.all.isEmpty {
            return ("No session needs you now", "\(QuestionWords.questions(home.all.count)) can wait, \(about(home.canWait.reduce(0) { $0 + $1.minutes }))")
        }
        return ("Nothing waits for you", working)
    }

    // MARK: - Rows

    @ViewBuilder
    private func row(_ item: QuestionsHomeItem) -> some View {
        // Of what was found ↩ opens the first, and it says so.
        let isFocused = focus.id == item.id || (focus.id == nil && !search.words.isEmpty && item.id == items.first?.id)
        let now = Date()
        let open = { section.open(item) }
        switch item.kind {
        case .session(let row, let standsStill):
            let standing = QuestionWords.standing(row, now: now)
            QuestionRow(id: item.id, glyph: standsStill ? .waits : .of(row), title: row.name,
                        detail: standsStill ? [row.project, standing].compactMap { $0 }.joined(separator: " · ") : standing, isTall: standsStill,
                        trailing: "\(QuestionWords.questions(row.questions.count)) · \(row.minutes) min", isFocused: isFocused, perform: open) {
                NotNowMenu { model.putOff(row.questions, until: $0) }
            }
        case .terminal(let facts):
            QuestionRow(id: item.id, glyph: .session(facts.state ?? .asksYou), title: facts.name, detail: Self.wants(facts),
                        trailing: QuestionWords.age(facts.since, now: now), isFocused: isFocused, perform: open) {
                Button("Go") { section.go(to: facts) }.buttonStyle(QuestionButtonStyle(small: true))
            }
        case .checks(let checks):
            QuestionRow(id: item.id, glyph: .open, title: "Check by hand", detail: checks.build.map { "build \($0)" },
                        trailing: "\(QuestionWords.checks(checks.questions.count)) · \(checks.minutes) min", isFocused: isFocused, perform: open) {
                NotNowMenu { model.putOff(checks.questions, until: $0) }
            }
        case .review(let review):
            QuestionRow(id: item.id, glyph: .open, title: "Accept suggestions", detail: "\(review.name), all at once",
                        trailing: "\(review.questions.count)", isFocused: isFocused, perform: open)
        case .closed(let rows):
            QuestionRow(id: item.id, glyph: .session(.closed), title: "From closed sessions", detail: QuestionWords.sessions(rows.count),
                        trailing: QuestionWords.questions(rows.reduce(0) { $0 + $1.questions.count }), isFocused: isFocused, perform: open)
        case .keeperless(let tree):
            KeeperRow(tree: tree, candidates: section.candidates, isFocused: isFocused) { model.assign(tree, to: $0) }
        case .decided(let count):
            QuestionRow(id: item.id, glyph: .clock, title: "Decided without you", detail: "while you were away", trailing: "\(count)",
                        isFocused: isFocused, perform: open)
        case .sent(let sent):
            let facts = model.sessions[sent.session]
            QuestionRow(id: item.id, glyph: .checked, title: facts?.name ?? "A session", detail: QuestionWords.route(sent, facts, now: now),
                        isFocused: isFocused, perform: open)
        case .found(let question):
            QuestionRow(id: item.id, glyph: .open, title: question.title, detail: model.name(of: question), isTall: true, isFocused: isFocused, perform: open) {
                Button("Tree") { section.open(.tree(at: question.id)) }.buttonStyle(QuestionButtonStyle(small: true)).help("Shows it in the tree")
            }
        }
    }

    private static func wants(_ facts: SessionFacts) -> String {
        facts.state == .needsPermission ? "wants a permission" : "asks you a question"
    }

    // MARK: - Keys

    private var items: [QuestionsHomeItem] {
        (search.words.isEmpty ? Self.groups(model) : Self.found(search.words, in: model)).flatMap(\.items)
    }

    private var chosen: QuestionsHomeItem? { items.first { $0.id == focus.id } }

    private func press(_ key: NotchKey) -> Bool {
        switch key {
        case .up, .down:
            // The first result is marked already.
            if focus.id == nil, !search.words.isEmpty { focus.id = items.first?.id }
            return focus.move(key, in: items.map(\.id))
        case .open:
            if let item = chosen ?? (search.words.isEmpty ? nil : items.first) { section.open(item) }
            else if search.words.isEmpty, !model.home.all.isEmpty { section.answerAll() } else { return false }
        case .right:
            guard let item = chosen else { return false }
            section.open(item)
        case .later:
            guard let date = QuestionTime.later().first?.date else { return false }
            switch chosen?.kind {
            case .session(let row, _)?: model.putOff(row.questions, until: date)
            case .checks(let checks)?: model.putOff(checks.questions, until: date)
            default: return false
            }
        default: return false
        }
        return true
    }

    private func leave() -> Bool {
        if focus.id != nil { focus.id = nil; return true }
        return search.close()
    }
}

/// "Not now ▾" on a row: the agents are not told.
struct NotNowMenu: View {
    let putOff: (Date) -> Void
    @Environment(\.isSnapshotRender) private var isSnapshotRender

    var body: some View {
        let label = KeyedLabel(text: "Not now", symbol: "chevron.down")
        if isSnapshotRender {
            Button {} label: { label }.buttonStyle(QuestionButtonStyle(small: true))
        } else {
            Menu {
                ForEach(QuestionTime.later()) { choice in Button(choice.title) { putOff(choice.date) } }
            } label: { label }
                .menuStyle(.button).buttonStyle(QuestionButtonStyle(small: true)).menuIndicator(.hidden).fixedSize()
                .help("They come back by themselves. Claude is not told")
        }
    }
}

/// A tree nobody is known to work on: the user says which session does, once.
private struct KeeperRow: View {
    let tree: QuestionsHome.Keeperless
    let candidates: [SessionFacts]
    let isFocused: Bool
    let choose: (String) -> Void
    @Environment(\.isSnapshotRender) private var isSnapshotRender

    var body: some View {
        HStack(spacing: 9) {
            QuestionGlyphView(glyph: .open)
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                Text(tree.title).font(.system(size: 13, weight: .semibold)).foregroundStyle(NotchTheme.primary()).lineLimit(1).help(tree.title)
                Text(QuestionWords.questions(tree.questions)).font(.system(size: 11.5)).foregroundStyle(NotchTheme.secondary()).lineLimit(1)
            }
            Spacer(minLength: 8)
            let label = KeyedLabel(text: "Choose", symbol: "chevron.down")
            if isSnapshotRender {
                Button {} label: { label }.buttonStyle(QuestionButtonStyle(small: true))
            } else {
                Menu {
                    if candidates.isEmpty { Text("No sessions are known") }
                    ForEach(candidates) { session in
                        Button([session.name, session.project].compactMap { $0 }.joined(separator: " · ")) { choose(session.id) }
                    }
                } label: { label }
                    .menuStyle(.button).buttonStyle(QuestionButtonStyle(small: true)).menuIndicator(.hidden).fixedSize()
                    .help("Your answers go to the session you choose")
            }
        }
        .padding(.horizontal, 11).frame(height: 34)
        .background(Color.white.opacity(isFocused ? 0.09 : 0))
        .accessibilityElement(children: .contain)
    }
}

/// The search over every open question: its title and every text of it.
@MainActor
final class QuestionsSearch: ObservableObject {
    @Published var words = ""
    @Published private(set) var isOpen = false
    @Published private(set) var focusRequest = 0

    func open() {
        isOpen = true
        focusRequest += 1
    }

    /// True when there was something to close.
    @discardableResult
    func close() -> Bool {
        guard isOpen || !words.isEmpty else { return false }
        isOpen = false
        words = ""
        return true
    }

    /// Every word has to be somewhere in the question. Those with all of them in the title first.
    nonisolated static func hits(_ words: String, in questions: [Question]) -> [Question] {
        let wanted = words.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !wanted.isEmpty else { return [] }
        func has(_ text: String) -> Bool { wanted.allSatisfy { text.localizedStandardContains($0) } }
        let titled = questions.filter { has($0.title) }
        let ids = Set(titled.map(\.id))
        return titled + questions.filter { question in
            guard !ids.contains(question.id) else { return false }
            let parts = question.parts.flatMap { [$0.title, $0.adviceText].compactMap { $0 } + $0.options.map(\.text) }
            return has(([question.title, question.why, question.topic, question.advice, question.expect].compactMap { $0 } + question.steps + parts).joined(separator: "\n"))
        }
    }
}
