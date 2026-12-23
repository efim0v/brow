// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Combine
import Foundation
import GroveCore

/// What the answer form (`AnswerForm`) shows and does: one question, the answer begun to it, and
/// the way to a `Reply`. It knows neither where questions are kept nor what holds the form: a
/// changed draft goes out through `onDraft`, an answer through `onReply`.
@MainActor
final class AnswerFormModel: ObservableObject {
    /// One thing to choose.
    struct Row: Equatable, Identifiable {
        enum Value: Hashable {
            /// Claude's own words, taken as they are.
            case advised
            case option(String)
            /// "Something else": what the field below says.
            case ownWords
            case works, doesNotWork, yes, no, noChanges, hasChanges
        }

        let value: Value
        /// The key that chooses it. Options keep the numbers their agent may speak of, so a
        /// recommendation in words above them has none, and 0 chooses it.
        let number: Int?
        let text: String
        /// Claude's recommendation.
        let suggested: Bool
        var id: Value { value }
    }

    /// The keys, whoever hands them on.
    enum Key: Equatable {
        case digit(Int)
        case up, down
        /// ↩, and ⌘↩ from the note.
        case answer
        /// Any other character: it begins the note.
        case text(String)
    }

    /// What Claude went on with when nobody answered. The form then corrects it.
    struct Taken: Equatable {
        let at: Date
        let words: String
    }

    @Published private(set) var question: Question
    @Published private(set) var draft: ReplyDraft
    /// The agent changed the question while it was open here: the choice is gone, the words stay.
    @Published private(set) var hasChanged = false
    /// What happened to it while the user was elsewhere.
    var notice: String? {
        switch question.cameBack {
        case .changed?: return "This question has changed. Your answer did not go out."
        case .page?: return "Your answer was taken back on the page."
        case nil: return hasChanged ? "This question has changed." : nil
        }
    }
    /// Why ↩ did nothing. Said until the next key.
    @Published private(set) var hint: String?
    /// The part the keys choose in.
    @Published private(set) var part = 0
    /// The field with the keyboard: a part's own words, or the note (nil part).
    struct Field: Equatable { var part: Int?; var request: Int }
    @Published private(set) var field = Field(part: nil, request: 0)
    let taken: Taken?
    private let onDraft: (ReplyDraft) -> Void
    private let onReply: (Reply) -> Void

    /// `draft` as it was last given to `onDraft`; nil or empty: nothing was begun.
    init(question: Question, draft: ReplyDraft? = nil, taken: Taken? = nil,
         onDraft: @escaping (ReplyDraft) -> Void = { _ in }, onReply: @escaping (Reply) -> Void = { _ in }) {
        self.question = question
        self.taken = taken
        self.onDraft = onDraft
        self.onReply = onReply
        self.draft = draft.flatMap { $0.isEmpty ? nil : $0 } ?? ReplyDraft()
        if self.draft.isEmpty { preselect() } else { self.draft = settled(self.draft) }
        part = nextPart(after: -1) ?? 0
    }

    // MARK: - What there is to choose

    var hasSeveralParts: Bool { question.parts.count > 1 }

    /// Answered with parts, and not with a yes, a no or a verdict.
    var isPicked: Bool {
        question.kind == .choice || (question.kind == .approval && question.parts.contains { !$0.options.isEmpty })
    }

    /// The answers to one part. None: the field is the answer.
    func rows(_ part: Int = 0) -> [Row] {
        func verdict(_ value: Row.Value, _ number: Int, _ text: String) -> Row { Row(value: value, number: number, text: text, suggested: false) }
        guard isPicked else {
            switch question.kind {
            case .check: return [verdict(.works, 1, "Works"), verdict(.doesNotWork, 2, "Doesn’t work")]
            case .reading: return [verdict(.noChanges, 1, "No changes"), verdict(.hasChanges, 2, "Has changes")]
            case .approval, .choice: return [verdict(.yes, 1, "Yes"), verdict(.no, 2, "No")]
            }
        }
        guard question.parts.indices.contains(part) else { return [] }
        let own = question.parts[part]
        var rows: [Row] = []
        if let words = wordsOfAdvice(part) {
            rows.append(Row(value: .advised, number: own.options.isEmpty ? 1 : nil, text: words, suggested: true))
        }
        for (index, option) in own.options.enumerated() {
            rows.append(Row(value: .option(option.key), number: index + 1, text: option.text, suggested: own.advice == .option(option.key)))
        }
        guard !rows.isEmpty else { return [] }
        return rows + [Row(value: .ownWords, number: max(own.options.count, 1) + 1, text: "Something else", suggested: false)]
    }

    /// The recommendation where it is words and none of the options. One for all parts together
    /// is a row only when there is one part.
    private func wordsOfAdvice(_ part: Int) -> String? {
        if case .text(let words)? = question.parts[part].advice { return words }
        return question.parts[part].advice == nil && !hasSeveralParts ? question.advice : nil
    }

    func chosen(_ part: Int = 0) -> Row.Value? {
        guard isPicked else {
            switch draft.verdict {
            case .works?: return .works
            case .doesNotWork?: return .doesNotWork
            case .yes?: return .yes
            case .no?: return .no
            case .noChanges?: return .noChanges
            case .hasChanges?: return .hasChanges
            case .picks?, .notNeeded?, nil: return nil
            }
        }
        switch draft.picks[part] {
        case .option(let key)?: return .option(key)
        case .text?: return .ownWords
        case .advised?: return .advised
        case nil: return nil
        }
    }

    /// The part's answer is written and not chosen.
    func isWritten(_ part: Int) -> Bool { isPicked && (chosen(part) == .ownWords || rows(part).isEmpty) }

    /// Every part has a recommendation, or there is one for all of them.
    var canTakeAllAdvised: Bool {
        hasSeveralParts && question.kind == .choice && question.parts.allSatisfy { $0.adviceText != nil || question.advice != nil }
    }

    // MARK: - Choosing

    func choose(_ value: Row.Value, in part: Int = 0) {
        hint = nil
        self.part = part
        var next = draft
        switch value {
        case .works: next.verdict = .works
        case .doesNotWork: next.verdict = .doesNotWork
        case .yes: next.verdict = .yes
        case .no: next.verdict = .no
        case .noChanges: next.verdict = .noChanges
        case .hasChanges: next.verdict = .hasChanges
        case .advised: next.picks[part] = .advised
        case .option(let key): next.picks[part] = .option(key)
        case .ownWords:
            if chosen(part) != .ownWords { next.picks[part] = .text("") }
        }
        // There is one field for one part. What was typed in it stays in it, whichever it is now.
        if isPicked, !hasSeveralParts {
            if value == .ownWords, chosen() != .ownWords {
                next.picks[part] = .text(next.note)
                next.note = ""
            } else if value != .ownWords, case .text(let words)? = draft.picks[part] { next.note = words }
        }
        change(to: next)
        if value == .ownWords { focus(part) } else if needsWords { focus(nil) } else if hasSeveralParts, let next = nextPart(after: part) { self.part = next }
    }

    /// Takes every recommendation. Sends nothing: the user sees what that is first.
    func takeAllAdvised() {
        hint = nil
        var next = draft
        for (index, part) in question.parts.enumerated() {
            if case .option(let key)? = part.advice { next.picks[index] = .option(key) } else { next.picks[index] = .advised }
        }
        change(to: next)
    }

    /// What the field of a part says; nil: the note.
    func words(_ part: Int?) -> String {
        guard let part else { return draft.note }
        if case .text(let words)? = draft.picks[part] { return words }
        return ""
    }

    func write(_ words: String, in part: Int?) {
        guard words != self.words(part) else { return }
        hint = nil
        var next = draft
        if let part { next.picks[part] = words.isEmpty && rows(part).isEmpty ? nil : .text(words) } else { next.note = words }
        change(to: next)
    }

    private func change(to next: ReplyDraft) {
        guard next != draft else { return }
        draft = next
        onDraft(next)
    }

    private func focus(_ part: Int?) { field = Field(part: part, request: field.request + 1) }

    /// The field with one part: its own words while they are the answer, the note otherwise.
    var mainField: Int? { !hasSeveralParts && isWritten(0) ? 0 : nil }

    private func preselect() {
        guard question.kind == .choice, !hasSeveralParts else { return }
        if let taken {
            if let option = question.parts.first?.options.first(where: { $0.text == taken.words }) { draft.picks[0] = .option(option.key) }
        } else if let row = rows().first(where: \.suggested) {
            if case .option(let key) = row.value { draft.picks[0] = .option(key) } else { draft.picks[0] = .advised }
        }
    }

    // MARK: - The question changes under it

    /// The question as its agent has it now. Another content clears the choice, which was about
    /// something else; the user's own words stay.
    func update(_ new: Question) {
        guard new.id == question.id, new != question else { return }
        let isOther = new.revision != question.revision
        question = new
        guard isOther else { return }
        hasChanged = true
        hint = nil
        part = 0
        change(to: settled(draft.wordsOnly))
    }

    /// Where the field is the whole answer there is no note: the words are the answer.
    private func settled(_ draft: ReplyDraft) -> ReplyDraft {
        guard isPicked, !hasSeveralParts, rows().isEmpty, draft.picks[0] == nil, !Self.isBlank(draft.note) else { return draft }
        return ReplyDraft(picks: [0: .text(draft.note)])
    }

    // MARK: - The answer

    /// Parts without an answer.
    var partsLeft: Int { isPicked ? question.parts.indices.filter { !isAnswered($0) }.count : 0 }

    private func isAnswered(_ part: Int) -> Bool {
        switch draft.picks[part] {
        case .text(let words)?: return !Self.isBlank(words)
        case .option?, .advised?: return true
        case nil: return false
        }
    }

    /// What is chosen says nothing without words: what does not work, what to change.
    private var needsWords: Bool { draft.verdict == .doesNotWork || draft.verdict == .hasChanges }

    /// Why there is no answer yet; nil: `answer()` gives it.
    var missing: String? {
        guard isPicked else {
            if draft.verdict == nil { return "Pick an answer first" }
            guard needsWords, Self.isBlank(draft.note) else { return nil }
            return draft.verdict == .doesNotWork ? "Say what happened first" : "Say what to change first"
        }
        if hasSeveralParts, partsLeft > 0 { return "\(partsLeft) left" }
        if partsLeft > 0 { return isWritten(0) ? "Write your answer first" : "Pick an answer first" }
        if let taken, !hasSeveralParts, Self.isBlank(draft.note), pickedText(0) == taken.words { return "Claude did that already" }
        return nil
    }

    private func pickedText(_ part: Int) -> String? { rows(part).first { $0.value == chosen(part) }?.text }

    /// Gives the answer, or says what is missing.
    func answer() {
        if let missing {
            hint = missing
            if isWritten(part) { focus(part) } else if needsWords { focus(nil) }
            return
        }
        let note = draft.note.trimmingCharacters(in: .whitespacesAndNewlines)
        let verdict: Reply.Verdict = isPicked ? .picks(question.parts.indices.compactMap { draft.picks[$0] }) : draft.verdict!
        onReply(Reply(verdict, note: note.isEmpty ? nil : note))
    }

    /// The question is not needed any more. What was typed goes along.
    func drop() {
        let note = draft.wordsOnly.note.trimmingCharacters(in: .whitespacesAndNewlines)
        onReply(Reply(.notNeeded, note: note.isEmpty ? nil : note))
    }

    // MARK: - Keys

    /// True when the form had a use for the key.
    @discardableResult
    func press(_ key: Key) -> Bool {
        let rows = rows(part)
        switch key {
        case .digit(let number):
            guard let row = rows.first(where: { ($0.number ?? 0) == number }) else { return false }
            choose(row.value, in: part)
        case .up, .down:
            guard !rows.isEmpty else { return false }
            let now = rows.firstIndex { $0.value == chosen(part) }
            let next = now.map { ($0 + (key == .down ? 1 : rows.count - 1)) % rows.count } ?? (key == .down ? 0 : rows.count - 1)
            // Going through the answers of one part stays in it, and takes no keyboard.
            let (part, field) = (part, field)
            choose(rows[next].value, in: part)
            self.part = part
            self.field = field
        case .answer: answer()
        case .text(let text):
            // The key 0 is a choice where there is a recommendation in words.
            if let digit = Int(text), press(.digit(digit)) { return true }
            guard !Self.isBlank(text) else { return false }
            let target = isWritten(part) ? part : nil
            write(words(target) + text, in: target)
            focus(target)
        }
        return true
    }

    private func nextPart(after part: Int) -> Int? {
        let open = question.parts.indices.filter { !isAnswered($0) }
        return open.first { $0 > part } ?? open.first
    }

    private static func isBlank(_ text: String) -> Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
}
