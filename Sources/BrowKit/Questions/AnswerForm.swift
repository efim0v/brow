// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import AppKit
import GroveAppKit
import GroveCore
import SwiftUI

/// One question and its answer, whatever holds it: a card, a panel beside the tree. The form
/// draws the question with its reason, the answers to choose from, the field for a note or an own
/// answer, and its buttons. It fits any width from about 300 pt; where it is given less height
/// than it needs, the question scrolls and the buttons stay.
///
/// Whoever holds it keeps the model, gives it the question and the draft kept for it, and gets
/// back a changed draft (save it, it is not an answer) or a reply (send it, then show something
/// else):
///
///     @StateObject var form = AnswerFormModel(
///         question: question, draft: saved,
///         onDraft: { model.keep($0, for: question) },
///         onReply: { model.answer(question, with: $0) })
///
///     AnswerForm(model: form, later: [.init(title: "In 3 hours") { … }])
///         .id(question.id)                                   // one form per question
///         .onChange(of: question) { form.update($1) }        // "This question has changed."
///
/// Keys come to a page from the panel, and the page hands them on: `form.press(.digit(2))`,
/// `.up`, `.down`, `.text("a")`, and `.answer` for ↩, which the field leaves to the page too
/// (`NotchSection.handleKeyWhileWriting`); ⇧↩ is a new line in it.
struct AnswerForm: View {
    struct Later: Identifiable {
        let title: String
        let perform: @MainActor () -> Void
        var id: String { title }
        init(title: String, perform: @escaping @MainActor () -> Void) {
            self.title = title
            self.perform = perform
        }
    }

    @ObservedObject var model: AnswerFormModel
    /// Ways to put the question off. None: no such button.
    var later: [Later] = []
    /// The holder says the hint elsewhere (the footer); else it stands beside the buttons.
    var showsHint = true
    @State private var height: CGFloat?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollViewReader { proxy in
                FadingScrollView {
                    question
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
                }
                // The keys go on to the next part, and to answers the page has no room for.
                .onChange(of: InFront(part: model.part, row: model.chosen(model.part), attention: model.attention)) { old, now in
                    withAnimation(reduceMotion ? nil : .spring(response: 0.32, dampingFraction: 0.86)) {
                        if model.hasSeveralParts { proxy.scrollTo(Self.place(now.part)) } else if old.row != now.row, let row = now.row { proxy.scrollTo(Self.place(row)) }
                    }
                }
            }
            .frame(maxHeight: height)
            .layoutPriority(1)
            AnswerFormButtons(model: model, later: later, showsHint: showsHint)
                .padding(.top, 12)
        }
        .animation(.spring(response: 0.32, dampingFraction: reduceMotion ? 1 : 0.86), value: model.notice)
    }

    private struct InFront: Equatable {
        let part: Int
        let row: AnswerFormModel.Row.Value?
        let attention: Int
    }

    fileprivate static func place(_ part: Int) -> String { "part \(part)" }
    fileprivate static func place(_ row: AnswerFormModel.Row.Value) -> String { "row \(row)" }

    private var question: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let notice = model.notice {
                Label(notice, systemImage: "arrow.triangle.2.circlepath")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(NotchTheme.cream)
                    .padding(.horizontal, 11).frame(maxWidth: .infinity, minHeight: 30, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(NotchTheme.cream.opacity(0.11)))
                    .padding(.bottom, 8)
                    .transition(.opacity.combined(with: .offset(y: reduceMotion ? 0 : -8)))
            }
            QuestionText(question: model.question)
            if model.hasSeveralParts {
                ForEach(model.question.parts.indices, id: \.self) { part in partView(part) }
            } else if !model.rows().isEmpty {
                AnswerRows(model: model, part: 0)
            }
            NoteField(placeholder: placeholder, label: model.mainField == nil ? "Note" : "Your answer", text: model.words(model.mainField),
                      onChange: { model.write($0, in: model.mainField) },
                      focusRequest: model.field.part == nil || !model.hasSeveralParts ? model.field.request : 0,
                      mayTakeKeys: { model.isInFront }, onFocus: focused)
                .padding(.top, 8)
            if let fine {
                Text(fine)
                    .font(.system(size: 11.5)).foregroundStyle(NotchTheme.secondary())
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 4).padding(.top, 8)
            }
        }
        .padding(.top, 2)
    }

    private func partView(_ part: Int) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("\(part + 1). \(model.question.parts[part].title ?? "")")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(model.part == part ? NotchTheme.primary() : Color.white.opacity(0.72))
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 4)
                .accessibilityAddTraits(.isHeader)
            if !model.rows(part).isEmpty { AnswerRows(model: model, part: part) }
            if model.isWritten(part) {
                NoteField(placeholder: "Write your answer", label: "Your answer", text: model.words(part),
                          onChange: { model.write($0, in: part) },
                          focusRequest: model.field.part == part ? model.field.request : 0,
                          mayTakeKeys: { model.isInFront }, onFocus: focused)
                    .transition(.opacity)
            }
        }
        .padding(.top, part == 0 ? 0 : 12)
        .id(Self.place(part))
        .animation(.easeOut(duration: 0.15), value: model.part)
    }

    private func focused(_ isWriting: Bool) { if isWriting { model.isWriting = true } else { model.stopWriting() } }

    private var placeholder: String {
        if model.mainField != nil { return "Write your answer" }
        switch model.chosen() {
        case .doesNotWork?: return "What happened?"
        case .hasChanges?: return "What should change?"
        default: return "Add a note, just type"
        }
    }

    /// What happens without an answer, or besides it.
    private var fine: String? {
        let question = model.question
        if let taken = model.taken, taken.isYours {
            return "Your answer went out \(QuestionTime.when(taken.at)). Another one goes out as a correction."
        }
        if let taken = model.taken {
            return "Claude took this \(QuestionTime.when(taken.at)). Another answer goes out as a correction."
        }
        if question.kind == .approval { return "Claude may still ask in its terminal before it does this." }
        if let at = question.defaultAt, let action = question.defaultDo {
            let number = question.parts.first?.options.firstIndex { $0.text == action }.map { "\($0 + 1)" }
            return "No answer by \(QuestionTime.text(at)): Claude goes on with \(number ?? "“\(action)”")."
        }
        return question.silent.map { "If you don't answer: \($0)" }
    }
}

/// The question itself: its title, the reason or the steps, and what is known.
struct QuestionText: View {
    let question: Question
    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(question.title)
                .font(.system(size: 17, weight: .bold)).tracking(-0.2)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
                .accessibilityAddTraits(.isHeader)
                .padding(.top, 4).padding(.bottom, 6)
            if let why = question.why { FoldingText(text: why).padding(.bottom, 8) }
            if !question.steps.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(question.steps.indices, id: \.self) { index in
                        HStack(alignment: .firstTextBaseline, spacing: 7) {
                            if question.steps.count > 1 { Text("\(index + 1).").monospacedDigit().foregroundStyle(NotchTheme.secondary()) }
                            Text(question.steps[index]).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .font(.system(size: 13)).foregroundStyle(Color.white.opacity(0.72))
                .padding(.bottom, 8)
            }
            if let expect = question.expect { fact("Expected", expect) }
            if let build = question.build { fact("Build", build) }
            if let known = question.known { fact("Known", known) }
            // One recommendation for several parts belongs to none of the rows.
            if question.parts.count > 1, let advice = question.advice { fact("Claude suggests", advice) }
            if !question.links.isEmpty {
                // Each as wide as its name: five of them in one row would all be cut.
                WrappingRow(spacing: 6) {
                    ForEach(question.links, id: \.url) { link in
                        Button { QuestionLink.open(link, with: openURL) } label: {
                            Label(link.name, systemImage: "arrow.up.right")
                        }
                        .buttonStyle(QuestionButtonStyle(small: true))
                        .help(link.name + "\n" + link.url)
                    }
                }
                .padding(.top, 2).padding(.bottom, 8)
            }
        }
        .padding(.horizontal, 4).padding(.bottom, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func fact(_ name: String, _ text: String) -> some View {
        FoldingText(text: "\(name): \(text)", font: .system(size: 12), color: NotchTheme.secondary(), lines: 3).padding(.bottom, 6)
    }
}

/// Where a question's link leads. An agent wrote it: a page or a document opens, anything that
/// would run is only shown in the Finder.
enum QuestionLink {
    enum Target: Equatable { case open(URL), reveal(URL), nothing }

    static func target(_ text: String) -> Target {
        let path = (text as NSString).expandingTildeInPath
        guard let url = path.hasPrefix("/") ? URL(fileURLWithPath: path) : URL(string: text) else { return .nothing }
        switch url.scheme?.lowercased() {
        case "http", "https": return .open(url)
        case "file":
            let documents: Set<String> = ["md", "txt", "pdf", "html", "htm", "png", "jpg", "jpeg", "gif", "csv", "json"]
            return documents.contains(url.pathExtension.lowercased()) ? .open(url) : .reveal(url)
        default: return .nothing
        }
    }

    @MainActor
    static func open(_ link: Question.Link, with openURL: OpenURLAction) {
        switch target(link.url) {
        case .open(let url): openURL(url)
        case .reveal(let url): NSWorkspace.shared.activateFileViewerSelecting([url])
        case .nothing: break
        }
    }
}

/// The answers to one part, one of them chosen.
private struct AnswerRows: View {
    @ObservedObject var model: AnswerFormModel
    let part: Int

    var body: some View {
        let rows = model.rows(part)
        QuestionList {
            ForEach(rows) { row in
                if row.id != rows.first?.id { RowDivider() }
                AnswerRow(id: "answer \(model.question.id) \(part) \(row.id)", row: row, isOn: model.chosen(part) == row.value, tag: tag(row)) { model.choose(row.value, in: part) }
                    .id(model.hasSeveralParts ? "\(part) \(row.value)" : AnswerForm.place(row.value))
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(model.question.parts.indices.contains(part) ? model.question.parts[part].title ?? "Answers" : "Answers")
    }

    private func tag(_ row: AnswerFormModel.Row) -> String? {
        if let taken = model.taken { return row.text == taken.words ? (taken.isYours ? "your answer" : "taken") : nil }
        return row.suggested ? "Claude suggests" : nil
    }
}

private struct AnswerRow: View {
    let id: String
    let row: AnswerFormModel.Row
    let isOn: Bool
    let tag: String?
    let choose: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: choose) {
            HStack(spacing: 10) {
                badge
                Text(row.text)
                    .font(.system(size: 13)).foregroundStyle(NotchTheme.primary())
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if let tag {
                    Text(tag)
                        .font(.system(size: 10.5, weight: .semibold)).foregroundStyle(NotchTheme.cream)
                        .padding(.horizontal, 8).padding(.vertical, 2.5)
                        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(NotchTheme.cream.opacity(0.15)))
                        .fixedSize()
                }
            }
            .padding(.horizontal, 11).padding(.vertical, 7)
            .frame(minHeight: 38)
            .background(isOn ? NotchTheme.cream.opacity(0.10) : Color.white.opacity(isHovered ? 0.045 : 0))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pointerOver(id, $isHovered)
        .animation(.easeOut(duration: 0.15), value: isOn)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([row.text, tag].compactMap { $0 }.joined(separator: ", "))
        .accessibilityAddTraits(isOn ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction(.default, choose)
    }

    private var badge: some View {
        Group {
            if let number = row.number { Text("\(number)") } else { Image(systemName: "star.fill").font(.system(size: 9)) }
        }
        .font(.system(size: 11, weight: .bold)).monospacedDigit()
        .foregroundStyle(isOn ? NotchTheme.ink : NotchTheme.secondary())
        .frame(width: 20, height: 20)
        .background(Circle().fill(isOn ? NotchTheme.cream : .clear))
        .overlay(Circle().strokeBorder(isOn ? NotchTheme.cream : Color.white.opacity(0.42), lineWidth: 1.5))
    }
}

/// Later, Not needed, All as recommended, Answer.
private struct AnswerFormButtons: View {
    @ObservedObject var model: AnswerFormModel
    let later: [AnswerForm.Later]
    let showsHint: Bool
    @Environment(\.isSnapshotRender) private var isSnapshotRender

    var body: some View {
        HStack(spacing: 8) {
            if !later.isEmpty { laterMenu }
            if model.taken == nil {
                Button("Not needed") { model.drop() }
                    .buttonStyle(QuestionButtonStyle())
                    .help("Tells Claude to drop the question (⌘⌫)")
            }
            Spacer(minLength: 0)
            if showsHint, let hint = model.hint, hint != label {
                Text(hint).font(.system(size: 11.5)).foregroundStyle(NotchTheme.needsYou).lineLimit(1)
                    .transition(.opacity)
            }
            if model.canTakeAllAdvised {
                Button("All as suggested") { model.takeAllAdvised() }
                    .buttonStyle(QuestionButtonStyle())
            }
            Button { model.answer() } label: { KeyedLabel(text: label).contentTransition(.numericText()) }
                .buttonStyle(QuestionButtonStyle(main: true, dimmed: model.missing != nil))
                .animation(.easeOut(duration: 0.2), value: label)
        }
        .animation(.easeOut(duration: 0.15), value: model.hint)
    }

    private var label: String {
        if model.hasSeveralParts, let missing = model.missing { return missing }
        return model.taken == nil ? "Answer" : "Change"
    }

    @ViewBuilder
    private var laterMenu: some View {
        let label = KeyedLabel(text: "Later", symbol: "chevron.down")
        if isSnapshotRender {
            Button {} label: { label }.buttonStyle(QuestionButtonStyle())
        } else {
            Menu {
                ForEach(later) { item in Button(item.title) { item.perform() } }
            } label: { label }
                .menuStyle(.button)
                .buttonStyle(QuestionButtonStyle())
                .menuIndicator(.hidden)
                .fixedSize()
                .help("Not an answer, and Claude is not told")
        }
    }
}

/// Times as the question pages say them: "07:00", or "Thu 07:00" on another day of the week
/// ahead or behind, else "20 Dec".
enum QuestionTime {
    static func text(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        let format = DateFormatter()
        format.calendar = calendar
        format.timeZone = calendar.timeZone
        format.locale = Locale(identifier: "en_GB")
        if calendar.isDate(date, inSameDayAs: now) { format.dateFormat = "HH:mm" }
        else if abs(date.timeIntervalSince(now)) < 6 * 86_400 { format.dateFormat = "EEE HH:mm" }
        else { format.dateFormat = "d MMM" }
        return format.string(from: date)
    }

    /// "at 07:00", "on Thu 07:00", "on 20 Dec".
    static func when(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        (calendar.isDate(date, inSameDayAs: now) ? "at " : "on ") + text(date, now: now, calendar: calendar)
    }

    struct Later: Identifiable, Equatable {
        let title: String
        let date: Date
        var isTomorrow = false
        var id: String { title }
    }

    /// When a question can come back: today, tomorrow morning, on a Monday morning.
    static func later(now: Date = Date(), calendar: Calendar = .current) -> [Later] {
        func nine(_ day: Date?) -> Date? { day.flatMap { calendar.date(bySettingHour: 9, minute: 0, second: 0, of: $0) } }
        let tomorrow = nine(calendar.date(byAdding: .day, value: 1, to: now))
        // On a Sunday that is the Monday after tomorrow's.
        let monday = calendar.nextDate(after: tomorrow ?? now, matching: DateComponents(weekday: 2), matchingPolicy: .nextTime)
        return [Later(title: "In 3 hours", date: now.addingTimeInterval(3 * 3600))]
            + [tomorrow.map { Later(title: "Tomorrow at 09:00", date: $0, isTomorrow: true) },
               nine(monday).map { Later(title: "Next week", date: $0) }].compactMap { $0 }
    }
}
