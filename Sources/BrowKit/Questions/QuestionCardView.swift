// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import GroveAppKit
import GroveCore
import SwiftUI

/// The cards of the questions gone through: one leaves to the left, the next comes from the right,
/// and the other way round on the way back.
struct QuestionCardView: View {
    let section: QuestionsSection
    @ObservedObject var model: QuestionsModel
    let id: String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack(alignment: .topLeading) {
            card.id(id)
                .transition(reduceMotion ? .opacity : .asymmetric(
                    insertion: .modifier(active: CardSlide(section: section, isAway: true, comes: true), identity: CardSlide(section: section, isAway: false, comes: true)),
                    removal: .modifier(active: CardSlide(section: section, isAway: true, comes: false), identity: CardSlide(section: section, isAway: false, comes: false))))
        }
        .animation(reduceMotion ? .easeOut(duration: 0.15) : .spring(response: 0.32, dampingFraction: 0.86), value: id)
        .clipped()
    }

    @ViewBuilder
    private var card: some View {
        // The card that slides away was answered a moment ago, and still shows its question.
        if let question = section.card(id) {
            QuestionCard(section: section, model: model, question: question, form: section.form(for: question))
        } else {
            VStack(alignment: .leading, spacing: 0) {
                QuestionPageHead(title: "Questions", subtitle: nil, onBack: { section.goBack() }) { EmptyView() }
                Text(model.isRead ? "This question is not open any more." : "One moment…")
                    .font(.system(size: 13)).foregroundStyle(NotchTheme.secondary()).padding(.leading, 4)
                Spacer(minLength: 0)
            }
        }
    }
}

/// Asks which way only when it moves: a card that leaves was drawn before anybody knew.
private struct CardSlide: ViewModifier {
    let section: QuestionsSection
    let isAway: Bool
    let comes: Bool

    func body(content: Content) -> some View {
        content
            .offset(x: isAway ? (comes == section.forward ? 1 : -1) * (PageWidth.form + 20) : 0)
            .opacity(isAway ? 0.4 : 1)
    }
}

/// One question: the session that waits for it, the answer, and what that session said last.
private struct QuestionCard: View {
    let section: QuestionsSection
    @ObservedObject var model: QuestionsModel
    let question: Question
    @ObservedObject var form: AnswerFormModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            QuestionPageHead(title: model.name(of: question), subtitle: subtitle, onBack: { section.goBack() }) { position }
            AnswerForm(model: form, later: QuestionTime.later().map { choice in
                AnswerForm.Later(title: choice.title) { section.putOff(question, until: choice.date) }
            })
            if let session = question.session, let facts = model.sessions[session], facts.prompt != nil || facts.reply != nil {
                LastMessages(facts: facts) { section.open(.session(session)) }.padding(.top, 14)
            }
            Spacer(minLength: 0)
        }
    }

    private var subtitle: String? {
        guard let session = question.session, let facts = model.sessions[session] else {
            return question.path.joined(separator: " · ")
        }
        let standing: String?
        switch facts.state {
        case .closed?: standing = facts.since.map { "closed since \(QuestionTime.text($0))" }
        case .working?: standing = "working meanwhile"
        case .yourTurn? where facts.standing.works: standing = "working meanwhile"
        case .yourTurn?:
            let idle = "idle" + (QuestionWords.age(facts.since, now: Date()).map { " \($0)" } ?? "")
            standing = question.holds ? "waits for you, \(idle)" : idle
        case .needsPermission?, .asksYou?: standing = "asks in its terminal"
        case nil: standing = nil
        }
        return [facts.project, standing].compactMap { $0 }.joined(separator: " · ")
    }

    private var position: some View {
        HStack(spacing: 2) {
            if question.session != nil {
                Button("Session") { question.session.map { section.open(.session($0)) } }
                    .buttonStyle(QuestionButtonStyle(small: true)).help("What it does, and what was said last").padding(.trailing, 4)
            } else if case .tree = question.origin {
                Button("Tree") { section.open(.tree(at: question.id)) }
                    .buttonStyle(QuestionButtonStyle(small: true)).help("Shows it in the tree").padding(.trailing, 4)
            }
            if let place = model.place(of: question.id), place.of > 1 {
                step(-1, "chevron.left", "The question before (←)")
                Text("\(place.number) of \(place.of)").font(.system(size: 11.5)).monospacedDigit().foregroundStyle(NotchTheme.secondary())
                    .contentTransition(.numericText())
                step(1, "chevron.right", "The next question (→)")
            }
        }
    }

    private func step(_ step: Int, _ symbol: String, _ help: String) -> some View {
        let next = model.neighbour(of: question.id, step)
        return Button { section.step(step) } label: {
            Image(systemName: symbol).font(.system(size: 10, weight: .semibold))
                .foregroundStyle(Color.white.opacity(next == nil ? 0.2 : 0.6)).frame(width: 22, height: 24).contentShape(Rectangle())
        }
        .buttonStyle(.plain).disabled(next == nil).help(help).accessibilityLabel(help)
    }
}

/// The last thing the user said to that session and the last it said, as in Projects. Opens its page.
private struct LastMessages: View {
    let facts: SessionFacts
    let open: () -> Void
    @State private var isHovered = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            RowDivider().padding(.horizontal, -4).padding(.bottom, 8)
            HStack {
                Text("Last messages").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(NotchTheme.secondary())
                Spacer()
                Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)).foregroundStyle(NotchTheme.secondary())
            }
            line("you", facts.prompt, NotchTheme.secondary())
            line("claude", facts.reply, NotchTheme.primary())
        }
        .padding(.horizontal, 4)
        .opacity(isHovered ? 1 : 0.92)
        .contentShape(Rectangle())
        .onTapGesture(perform: open)
        .pointerOver("last messages", $isHovered)
        .help("Opens the session’s page")
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(.default, open)
    }

    @ViewBuilder
    private func line(_ who: String, _ text: String?, _ color: Color) -> some View {
        if let text {
            HStack(alignment: .firstTextBaseline, spacing: 0) {
                Text(who).font(.system(size: 11)).foregroundStyle(NotchTheme.tertiary()).frame(width: 44, alignment: .leading)
                Text(text).font(.system(size: 12.5)).foregroundStyle(color).lineLimit(1).truncationMode(.tail)
            }
        }
    }
}
