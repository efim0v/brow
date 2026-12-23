// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import GroveAppKit
import GroveCore
import SwiftUI

/// What Claude suggests to many small questions of one session or tree, to be taken together. The
/// important ones, those that need a yes and the checks are never here (`canBeAcceptedAsAdvised`).
/// What is ticked lives in the model (`ReviewChoice`): this view is made again with every visit.
struct QuestionsReviewView: View {
    let section: QuestionsSection
    @ObservedObject var model: QuestionsModel
    /// Whose (`QuestionsHome.Review.id`).
    let id: String
    @State private var focus = RowFocus()
    @State private var opened: Set<String> = []
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var review: QuestionsHome.Review? { model.home.reviews.first { $0.id == id } }
    private var choice: ReviewChoice? { model.reviews[id] }

    var body: some View {
        let groups = Self.topics(model.reviewed(id))
        let questions = groups.flatMap(\.questions)
        let taken = questions.filter { choice?.takes($0) == true }.count
        VStack(alignment: .leading, spacing: 0) {
            QuestionPageHead(title: "Claude's suggestions",
                             subtitle: [choice?.name, "untick what you don't want"].compactMap { $0 }.joined(separator: " · "), onBack: { section.goBack() }) { EmptyView() }
            FocusedScroll(focus: focus.id) {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(groups, id: \.topic) { group in
                        QuestionGroupView(title: group.topic.uppercased()) {
                            ForEach(group.questions) { question in
                                if question.id != group.questions.first?.id { RowDivider() }
                                SuggestionRow(question: question, isTaken: choice?.takes(question) == true, isNew: choice?.isNew(question) == true,
                                              isFocused: focus.id == question.id, isOpen: opened.contains(question.id),
                                              tick: { model.tick(question, in: id) },
                                              open: { opened.formSymmetricDifference([question.id]) },
                                              answer: { section.start([question.id]) })
                                    .id(question.id)
                            }
                        }
                    }
                }
                .padding(.top, 2).padding(.bottom, 12)
                .animation(reduceMotion ? .easeOut(duration: 0.15) : .spring(response: 0.32, dampingFraction: 0.86), value: opened)
            }
            HStack(spacing: 8) {
                if let own = review?.own, !own.isEmpty {
                    Button { section.start(own) } label: {
                        Text(own.count == 1 ? "1 question to answer yourself ›" : "\(own.count) questions to answer yourself ›")
                            .font(.system(size: 12)).foregroundStyle(NotchTheme.secondary()).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                Spacer(minLength: 8)
                Button { accept() } label: { KeyedLabel(text: "Accept \(taken)").contentTransition(.numericText()) }
                    .buttonStyle(QuestionButtonStyle(main: true, dimmed: taken == 0))
                    .animation(.easeOut(duration: 0.2), value: taken)
            }
            .padding(.top, 8)
        }
        .onAppear { section.takesKeys(on: .review(id), press, escape: {
            defer { focus.id = nil }
            return focus.id != nil
        }) }
        // Answered one by one, or taken away by its agent: nothing left to say yes to.
        .onChange(of: questions.isEmpty, initial: true) { _, isEmpty in if isEmpty, section.page == .review(id) { section.goBack() } }
    }

    private func press(_ key: NotchKey) -> Bool {
        let questions = Self.topics(model.reviewed(id)).flatMap(\.questions)
        if focus.move(key, in: questions.map(\.id)) { return true }
        let chosen = questions.first { $0.id == focus.id }
        switch key {
        case .open, .openWithOptions: accept()
        case .text(" "):
            guard let chosen else { return false }
            model.tick(chosen, in: id)
        case .right:
            guard let chosen else { return false }
            opened.formSymmetricDifference([chosen.id])
        case .left:
            guard let chosen, opened.remove(chosen.id) != nil else { return false }
        default: return false
        }
        return true
    }

    private func accept() {
        guard model.reviewed(id).contains(where: { choice?.takes($0) == true }) else { return }
        model.acceptReview(id)
        section.turn(to: .home)
    }

    /// By topic, in the order they were asked.
    static func topics(_ questions: [Question]) -> [(topic: String, questions: [Question])] {
        var order: [String] = []
        var byTopic: [String: [Question]] = [:]
        for question in questions {
            let topic = question.path.last ?? "Other"
            if byTopic[topic] == nil { order.append(topic) }
            byTopic[topic, default: []].append(question)
        }
        return order.map { ($0, byTopic[$0]!) }
    }
}

private struct SuggestionRow: View {
    let question: Question
    let isTaken: Bool
    /// It was not there when the page was opened: it is not accepted unseen.
    let isNew: Bool
    let isFocused: Bool
    let isOpen: Bool
    let tick: () -> Void
    let open: () -> Void
    let answer: () -> Void
    @State private var isHovered = false

    private var advice: String {
        if let advice = question.advice { return advice }
        let parts = question.parts
        guard parts.count > 1 else { return parts.first?.adviceText ?? "" }
        return parts.enumerated().map { "\($0.offset + 1). \($0.element.adviceText ?? "")" }.joined(separator: "  ")
    }

    var body: some View {
        HStack(alignment: .top, spacing: 9) {
            Button(action: tick) {
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(isTaken ? NotchTheme.cream : .clear)
                    .overlay { RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(Color.white.opacity(isTaken ? 0 : 0.4), lineWidth: 1.2) }
                    .overlay { if isTaken { Image(systemName: "checkmark").font(.system(size: 9.5, weight: .bold)).foregroundStyle(NotchTheme.ink) } }
                    .frame(width: 17, height: 17).padding(4).contentShape(Rectangle())
            }
            .buttonStyle(.plain).padding(-4).padding(.top, 1)
            .accessibilityLabel(isTaken ? "Accepted" : "Left out")
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    Text(question.title).font(.system(size: 12.5, weight: .medium)).foregroundStyle(NotchTheme.secondary())
                    if isNew { Text("new").font(.system(size: 10.5, weight: .semibold)).foregroundStyle(NotchTheme.cream) }
                }
                Text(advice).font(.system(size: 13)).foregroundStyle(NotchTheme.primary())
                if isOpen {
                    if let why = question.why, !why.isEmpty {
                        Text(why).font(.system(size: 12)).foregroundStyle(NotchTheme.secondary()).lineLimit(8).padding(.top, 3)
                    }
                    Button("Answer it yourself", action: answer).buttonStyle(QuestionButtonStyle(small: true)).padding(.top, 5)
                }
            }
            .lineLimit(isOpen ? nil : 2)
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        // Something new is there to be read.
        .opacity(isTaken || isNew ? 1 : 0.5)
        .padding(.horizontal, 11).padding(.vertical, 7)
        .background(Color.white.opacity(isFocused ? 0.09 : isHovered ? 0.04 : 0))
        .contentShape(Rectangle())
        .onTapGesture(perform: open)
        .pointerOver("suggestion " + question.id, $isHovered)
        .animation(.easeOut(duration: 0.15), value: isTaken)
        .help(isOpen ? "" : "Shows why")
        .accessibilityElement(children: .contain)
        .accessibilityAction(named: "Show why", open)
    }
}

/// What Claude went on with because nobody answered in time.
struct QuestionsDecidedView: View {
    let section: QuestionsSection
    @ObservedObject var model: QuestionsModel
    @State private var focus = RowFocus()

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            QuestionPageHead(title: "Decided without you", subtitle: "Claude went on with its own suggestion", onBack: { section.goBack() }) { EmptyView() }
            FocusedScroll(focus: focus.id) {
                VStack(alignment: .trailing, spacing: 10) {
                    if model.decided.isEmpty {
                        Text("Nothing left to look at.").font(.system(size: 13)).foregroundStyle(NotchTheme.secondary())
                            .frame(maxWidth: .infinity, alignment: .leading).padding(.leading, 4)
                    } else {
                        QuestionList {
                            ForEach(model.decided, id: \.question.id) { decided in
                                if decided.question.id != model.decided.first?.question.id { RowDivider() }
                                row(decided).id(decided.question.id)
                            }
                        }
                        Button { allFine() } label: { KeyedLabel(text: "All fine") }.buttonStyle(QuestionButtonStyle(main: true))
                    }
                }
                .padding(.top, 2).padding(.bottom, 10)
            }
        }
        // The last of them was dealt with one by one.
        .onChange(of: model.decided.isEmpty) { _, isEmpty in if isEmpty, section.page == .decided { section.goBack() } }
        .onAppear { section.takesKeys(on: .decided, press, escape: {
            defer { focus.id = nil }
            return focus.id != nil
        }) }
    }

    private func press(_ key: NotchKey) -> Bool {
        let ids = model.decided.map(\.question.id)
        if focus.move(key, in: ids) { return true }
        switch key {
        case .open: allFine()
        case .text(" "), .right:
            guard let id = focus.id, let index = ids.firstIndex(of: id) else { return false }
            if key == .right { section.start([id]); return true }
            // The keys go on with the one that takes its place.
            focus.id = index + 1 < ids.count ? ids[index + 1] : index > 0 ? ids[index - 1] : nil
            model.fine([id])
        default: return false
        }
        return true
    }

    private func allFine() {
        model.fine(model.decided.map(\.question.id))
        section.turn(to: .home)
    }

    private func row(_ decided: DeliveredAnswer) -> some View {
        let words = decided.answer.words.map(\.answer).joined(separator: "; ")
        let detail = "took “\(words)” \(QuestionTime.when(decided.answer.givenAt)) · \(model.name(of: decided.question))"
        return HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(decided.question.title).font(.system(size: 13, weight: .semibold)).foregroundStyle(NotchTheme.primary()).lineLimit(1)
                    .help(decided.question.title)
                Text(detail).font(.system(size: 11.5)).foregroundStyle(NotchTheme.secondary()).lineLimit(1).help(detail)
            }
            Spacer(minLength: 8)
            Button("Fine") { model.fine([decided.question.id]) }.buttonStyle(QuestionButtonStyle(small: true))
            Button("Change") { section.start([decided.question.id]) }.buttonStyle(QuestionButtonStyle(small: true))
                .help("Another answer goes to Claude as a correction")
        }
        .padding(.horizontal, 11).frame(height: 46)
        .background(Color.white.opacity(focus.id == decided.question.id ? 0.09 : 0))
        .accessibilityElement(children: .contain)
    }
}

/// Questions of sessions closed for days: by session, each to be answered or cleared.
struct QuestionsClosedView: View {
    let section: QuestionsSection
    @ObservedObject var model: QuestionsModel
    @State private var focus = RowFocus()

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            QuestionPageHead(title: "From closed sessions", subtitle: "Closed for more than three days", onBack: { section.goBack() }) { EmptyView() }
            FocusedScroll(focus: focus.id) {
                QuestionList {
                    ForEach(model.home.fromClosed) { row in
                        if row.id != model.home.fromClosed.first?.id { RowDivider() }
                        QuestionRow(id: row.id, glyph: .session(.closed), title: row.name, detail: QuestionWords.standing(row, now: Date()),
                                    trailing: QuestionWords.questions(row.questions.count), isFocused: focus.id == row.id, perform: { section.start(row.questions) }) {
                            // A tree's questions are its agent's to take away.
                            if !row.isTrees {
                                Button("Clear all") { model.clear(row) }.buttonStyle(QuestionButtonStyle(small: true)).help("Deletes them. Nobody is told")
                            }
                        }
                        .id(row.id)
                    }
                }
                .padding(.top, 2).padding(.bottom, 10)
            }
        }
        .onChange(of: model.home.fromClosed.isEmpty) { _, isEmpty in if isEmpty, section.page == .closed { section.goBack() } }
        .onAppear { section.takesKeys(on: .closed, { key in
            let rows = model.home.fromClosed
            if focus.move(key, in: rows.map(\.id)) { return true }
            guard key == .open || key == .right, let row = rows.first(where: { $0.id == focus.id }) else { return false }
            section.start(row.questions)
            return true
        }, escape: {
            defer { focus.id = nil }
            return focus.id != nil
        }) }
    }
}

/// The last card was answered. When only what stood still was gone through, the rest is offered here,
/// and nobody has to go on.
struct QuestionsDoneView: View {
    let section: QuestionsSection
    @ObservedObject var model: QuestionsModel

    static func words(_ model: QuestionsModel) -> (title: String, subtitle: String?) {
        let home = model.home, working = home.working
        if !home.standing.isEmpty { return QuestionsHomeView.head(model) }
        if !home.all.isEmpty { return ("Nobody waits any more", "\(QuestionWords.questions(home.all.count)) can wait") }
        if !model.open.isEmpty { return ("Nothing for now", "\(QuestionWords.questions(model.open.count)) left for later") }
        return ("All answered", working == 0 ? nil : "\(QuestionWords.sessions(working)) \(working == 1 ? "is" : "are") working")
    }

    var body: some View {
        let words = Self.words(model), hasMore = !model.home.all.isEmpty
        VStack(alignment: .leading, spacing: 0) {
            QuestionPageHead(title: words.title, subtitle: words.subtitle) {
                HStack(spacing: 8) {
                    Button { section.goBack() } label: { if hasMore { Text("Done") } else { KeyedLabel(text: "Done") } }
                        .buttonStyle(QuestionButtonStyle(main: !hasMore))
                    if hasMore { Button { section.answerAll() } label: { KeyedLabel(text: "Go on") }.buttonStyle(QuestionButtonStyle(main: true)) }
                }
            }
            FadingScrollView {
                WorkingNow(sessions: model.home.inWork) { section.open(.session($0.id)) }.padding(.top, 2).padding(.bottom, 10)
            }
        }
        .onAppear { section.takesKeys(on: .done) { key in
            guard key == .open else { return false }
            if model.home.all.isEmpty { section.goBack() } else { section.answerAll() }
            return true
        } }
    }
}
