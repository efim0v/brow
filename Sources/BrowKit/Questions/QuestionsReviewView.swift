// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import GroveAppKit
import GroveCore
import SwiftUI

/// What Claude suggests to many small questions of one session or tree, to be taken together. The
/// important ones, those that need a yes and the checks are never here (`canBeAcceptedAsAdvised`).
struct QuestionsReviewView: View {
    let section: QuestionsSection
    @ObservedObject var model: QuestionsModel
    /// Whose (`QuestionsHome.Review.id`).
    let id: String
    @State private var left: Set<String> = []
    @State private var opened: Set<String> = []
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var review: QuestionsHome.Review? { model.home.reviews.first { $0.id == id } }
    private var questions: [Question] { review?.questions.compactMap(model.question) ?? [] }
    private var taken: [String] { questions.map(\.id).filter { !left.contains($0) } }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            QuestionPageHead(title: "Claude’s suggestions", subtitle: "\(review?.name ?? "") · untick what you don’t want", onBack: { section.goBack() }) { EmptyView() }
            FadingScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(Self.topics(questions), id: \.topic) { group in
                        QuestionGroupView(title: group.topic.uppercased()) {
                            ForEach(group.questions) { question in
                                if question.id != group.questions.first?.id { RowDivider() }
                                SuggestionRow(question: question, isTaken: !left.contains(question.id), isOpen: opened.contains(question.id),
                                              tick: { left.formSymmetricDifference([question.id]) },
                                              open: { opened.formSymmetricDifference([question.id]) },
                                              answer: { section.start([question.id]) })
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
                Button { accept() } label: { KeyedLabel(text: "Accept \(taken.count)").contentTransition(.numericText()) }
                    .buttonStyle(QuestionButtonStyle(main: true, dimmed: taken.isEmpty))
                    .animation(.easeOut(duration: 0.2), value: taken.count)
            }
            .padding(.top, 8)
        }
        .onAppear { section.takesKeys(on: .review(id)) { key in
            guard key == .open || key == .openWithOptions else { return false }
            accept()
            return true
        } }
    }

    private func accept() {
        guard !taken.isEmpty else { return }
        model.acceptAdvice(taken)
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
                Text(question.title).font(.system(size: 12.5, weight: .medium)).foregroundStyle(NotchTheme.secondary())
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
        .opacity(isTaken ? 1 : 0.5)
        .padding(.horizontal, 11).padding(.vertical, 7)
        .background(Color.white.opacity(isHovered ? 0.04 : 0))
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

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            QuestionPageHead(title: "Decided without you", subtitle: "Claude went on with its own suggestion", onBack: { section.goBack() }) { EmptyView() }
            FadingScrollView {
                VStack(alignment: .trailing, spacing: 10) {
                    if model.decided.isEmpty {
                        Text("Nothing left to look at.").font(.system(size: 13)).foregroundStyle(NotchTheme.secondary())
                            .frame(maxWidth: .infinity, alignment: .leading).padding(.leading, 4)
                    } else {
                        QuestionList {
                            ForEach(model.decided, id: \.question.id) { decided in
                                if decided.question.id != model.decided.first?.question.id { RowDivider() }
                                row(decided)
                            }
                        }
                        Button { allFine() } label: { KeyedLabel(text: "All fine") }.buttonStyle(QuestionButtonStyle(main: true))
                    }
                }
                .padding(.top, 2).padding(.bottom, 10)
            }
        }
        .onAppear { section.takesKeys(on: .decided) { key in
            guard key == .open else { return false }
            allFine()
            return true
        } }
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
        .accessibilityElement(children: .contain)
    }
}

/// Questions of sessions closed for days: by session, each to be answered or cleared.
struct QuestionsClosedView: View {
    let section: QuestionsSection
    @ObservedObject var model: QuestionsModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            QuestionPageHead(title: "From closed sessions", subtitle: "Closed for more than three days", onBack: { section.goBack() }) { EmptyView() }
            FadingScrollView {
                QuestionList {
                    ForEach(model.home.fromClosed) { row in
                        if row.id != model.home.fromClosed.first?.id { RowDivider() }
                        QuestionRow(id: row.id, glyph: .session(.closed), title: row.name, detail: QuestionWords.standing(row, now: Date()),
                                    trailing: QuestionWords.questions(row.questions.count), perform: { section.start(row.questions) }) {
                            // A tree's questions are its agent's to take away.
                            if !row.isTrees {
                                Button("Clear all") { model.clear(row) }.buttonStyle(QuestionButtonStyle(small: true)).help("Deletes them. Nobody is told")
                            }
                        }
                    }
                }
                .padding(.top, 2).padding(.bottom, 10)
            }
        }
        .onAppear { section.takesKeys(on: .closed) { _ in false } }
    }
}

/// The last card was answered.
struct QuestionsDoneView: View {
    let section: QuestionsSection
    @ObservedObject var model: QuestionsModel

    var body: some View {
        let working = model.home.working
        VStack(alignment: .leading, spacing: 0) {
            QuestionPageHead(title: model.open.isEmpty ? "All answered" : "Nothing for now",
                             subtitle: model.open.isEmpty ? (working == 0 ? nil : "\(QuestionWords.sessions(working)) \(working == 1 ? "is" : "are") working")
                                : "\(QuestionWords.questions(model.open.count)) left for later") {
                Button { section.goBack() } label: { KeyedLabel(text: "Done") }.buttonStyle(QuestionButtonStyle(main: true))
            }
            FadingScrollView {
                WorkingNow(sessions: model.home.inWork) { section.open(.session($0.id)) }.padding(.top, 2).padding(.bottom, 10)
            }
        }
        .onAppear { section.takesKeys(on: .done) { key in
            guard key == .open else { return false }
            section.goBack()
            return true
        } }
    }
}
