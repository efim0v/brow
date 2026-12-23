// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Foundation

/// An answer in the file of a connected tree, read back into words: Brow's own as well as one
/// given on the tree's page.
public struct LeafAnswer: Sendable, Equatable {
    /// The same as Brow's own answer; nil when the page can say what Brow cannot ("later",
    /// "not checked", some parts of several).
    public let reply: Reply?
    public let words: [AnswerWords]
    public let note: String?

    public init(reply: Reply?, words: [AnswerWords], note: String? = nil) {
        self.reply = reply
        self.words = words
        self.note = note
    }

    /// Brow's answer, before it is in the file.
    init?(_ reply: Reply, to question: Question) {
        guard let words = try? reply.words(for: question) else { return nil }
        self.init(reply: reply, words: words, note: isBlank(reply.note) ? nil : reply.note)
    }

    /// The other way round from `WorkTree.fields(for:to:)`. nil when nothing is filled in.
    init?(_ answer: Any?, to question: Question) {
        guard WorkTree.value(answer) != nil, let fields = answer as? [String: Any] else { return nil }
        let text = WorkTree.text(fields["text"])
        let verdicts: [Question.Kind: [String: Reply.Verdict]] = [
            .check: ["ok": .works, "bad": .doesNotWork], .approval: ["yes": .yes, "no": .no], .reading: ["ok": .noChanges, "edits": .hasChanges],
        ]
        if let pick = (question.kind == .check ? fields["status"] : fields["opt"]) as? String, !pick.isEmpty {
            if let verdict = verdicts[question.kind]?[pick] {
                self.init(verdict, text, to: question)
            } else if let option = question.parts.first?.options.first(where: { $0.key == pick }) {
                self.init(.picks([.option(option.key)]), text, to: question)
            } else {
                let known = ["skip": "Not checked", "later": "Later"]
                self.init(reply: nil, words: [AnswerWords(question: nil, answer: known[pick] ?? pick, advised: false)], note: text)
            }
            return
        }
        guard question.parts.contains(where: { $0.title != nil }) else {
            if fields["rec"] as? Bool == true {
                self.init(.picks([.advised]), text, to: question)
            } else if text == Reply.Verdict.notNeeded.plain {
                self.init(.notNeeded, nil, to: question)
            } else if question.kind == .choice, let text {
                self.init(.picks([.text(text)]), nil, to: question)
            } else {
                self.init(reply: nil, words: [], note: text)
            }
            return
        }
        // Several questions: `q2` is the user's own answer to the second, `r2` a tick at its
        // recommendation, `rec` one at the recommendation for all. The page allows both.
        var words: [AnswerWords] = []
        var picks: [Reply.Pick] = []
        var isBrows = true
        let forAll = fields["rec"] as? Bool == true
        for (index, part) in question.parts.enumerated() {
            let own = WorkTree.text(fields["q\(index + 1)"])
            let advice = fields["r\(index + 1)"] as? Bool == true ? part.adviceText
                : own == nil && forAll && part.advice == nil ? question.advice : nil
            if own != nil, advice != nil { isBrows = false }
            guard let answer = own.map({ own in advice.map { "\($0) \(own)" } ?? own }) ?? advice else { continue }
            words.append(AnswerWords(question: part.title, answer: answer, advised: own == nil))
            picks.append(own.map(Reply.Pick.text) ?? .advised)
        }
        isBrows = isBrows && picks.count == question.parts.count
        if words.isEmpty, text == Reply.Verdict.notNeeded.plain {
            self.init(.notNeeded, nil, to: question)
            return
        }
        if words.isEmpty, forAll, let advice = question.adviceBeside { words = [AnswerWords(question: nil, answer: advice, advised: true)] }
        self.init(reply: isBrows ? Reply(.picks(picks), note: text) : nil, words: words, note: text)
    }

    private init(_ verdict: Reply.Verdict, _ note: String?, to question: Question) {
        let reply = Reply(verdict, note: note)
        // "Doesn't work" without a word is an answer on the page, and none here.
        let words = try? reply.words(for: question)
        self.init(reply: words == nil ? nil : reply, words: words ?? [AnswerWords(question: nil, answer: verdict.plain, advised: false)], note: note)
    }
}
