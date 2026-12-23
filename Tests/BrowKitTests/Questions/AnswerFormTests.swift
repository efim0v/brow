// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import SwiftUI
import XCTest
@testable import GroveAppKit
@testable import GroveCore
@testable import BrowKit

@MainActor
final class AnswerFormTests: XCTestCase {
    private var drafts: [ReplyDraft] = []
    private var replies: [Reply] = []

    private func form(_ question: Question, draft: ReplyDraft? = nil, taken: AnswerFormModel.Taken? = nil) -> AnswerFormModel {
        drafts = []
        replies = []
        return AnswerFormModel(question: question, draft: draft, taken: taken,
                               onDraft: { self.drafts.append($0) }, onReply: { self.replies.append($0) })
    }

    func testTheRecommendationIsChosenAndReturnTakesIt() {
        let form = form(SampleQuestions.choice)
        XCTAssertEqual(form.rows().map(\.number), [1, 2, 3, 4])
        XCTAssertEqual(form.chosen(), .option("1"))
        XCTAssertTrue(drafts.isEmpty, "looking at a question begins no answer")
        form.press(.answer)
        XCTAssertEqual(replies, [Reply(.picks([.option("1")]))])
    }

    func testDigitsAndArrowsChooseAndEveryStepIsADraft() {
        let form = form(SampleQuestions.choice)
        form.press(.digit(3))
        XCTAssertEqual(drafts.last?.picks[0], .option("3"))
        form.press(.down)
        XCTAssertEqual(form.chosen(), .ownWords)
        form.press(.down)
        XCTAssertEqual(form.chosen(), .option("1"), "round to the first one")
        form.press(.up)
        XCTAssertEqual(form.chosen(), .ownWords)
        XCTAssertTrue(form.press(.digit(5)), "there is no fifth answer: it is the beginning of his own")
        XCTAssertEqual(form.draft.picks[0], .text("5"))
    }

    /// "Just type" makes a note; "Something else" makes the same words the answer, and back.
    func testTypedWordsAreTheNoteOrTheAnswer() {
        let form = form(SampleQuestions.choice)
        form.press(.text("n"))
        form.write("not on mobile data", in: form.mainField)
        XCTAssertEqual(form.draft, ReplyDraft(picks: [0: .option("1")], note: "not on mobile data"))
        XCTAssertEqual(form.field.request, 1, "the field has the keyboard now")
        form.stopWriting()
        form.press(.digit(4))
        XCTAssertEqual(form.draft, ReplyDraft(picks: [0: .text("not on mobile data")]))
        form.press(.digit(2))
        XCTAssertEqual(form.draft, ReplyDraft(picks: [0: .option("2")], note: "not on mobile data"))
        form.answer()
        XCTAssertEqual(replies, [Reply(.picks([.option("2")]), note: "not on mobile data")])
    }

    /// Publishing, paying, deleting: suggested or not, the user says it himself.
    func testWhatNeedsAYesIsNotChosenBeforehand() {
        let publish = SampleQuestions.make("q-pub", "Publish the beta to 40 testers?", options: ["Yes, now", "Not yet"], advice: .option("1"))
        let form = form(publish)
        XCTAssertNil(form.chosen())
        form.answer()
        XCTAssertTrue(replies.isEmpty)
        form.press(.digit(1))
        form.answer()
        XCTAssertEqual(replies, [Reply(.picks([.option("1")]))])
    }

    func testAnEmptyOwnAnswerIsNotSentAndTheFormSaysWhy() {
        let form = form(SampleQuestions.choice)
        form.press(.digit(4))
        form.press(.answer)
        XCTAssertEqual(form.hint, "Write your answer first")
        XCTAssertTrue(replies.isEmpty)
        form.write("  50 MB  ", in: 0)
        XCTAssertNil(form.hint)
        form.answer()
        XCTAssertEqual(replies.count, 1)
    }

    /// A tree's options keep their numbers: its texts speak of "option 2".
    func testARecommendationInWordsStandsFirstAndTakesNoOptionsNumber() {
        let form = form(SampleQuestions.inWords)
        XCTAssertEqual(form.rows().map(\.number), [nil, 1, 2, 3, 4])
        XCTAssertEqual(form.chosen(), .advised)
        form.press(.digit(2))
        XCTAssertEqual(form.chosen(), .option("2"))
        form.press(.digit(0))
        form.answer()
        XCTAssertEqual(replies, [Reply(.picks([.advised]))])
    }

    func testSeveralPartsLeaveOnlyWhenEachHasAnAnswer() {
        let form = form(SampleQuestions.parts)
        XCTAssertNil(form.chosen(0), "several parts are not chosen for the user")
        XCTAssertEqual(form.missing, "4 left")
        form.press(.digit(1))
        XCTAssertEqual(form.part, 1, "the keys go on with the next part")
        form.press(.digit(2))
        XCTAssertEqual(form.missing, "2 left")
        form.answer()
        XCTAssertTrue(replies.isEmpty)
        form.press(.digit(2))
        XCTAssertEqual(form.chosen(2), .ownWords)
        form.press(.text("Y"))
        form.write("Yes, for one", in: 2)
        form.choose(.advised, in: 3)
        XCTAssertNil(form.missing)
        form.answer()
        XCTAssertEqual(replies, [Reply(.picks([.advised, .option("2"), .text("Yes, for one"), .advised]))])
    }

    func testAllAsSuggestedFillsAndDoesNotSend() {
        let form = form(SampleQuestions.parts)
        XCTAssertTrue(form.canTakeAllAdvised)
        form.takeAllAdvised()
        XCTAssertTrue(replies.isEmpty)
        form.answer()
        XCTAssertEqual(replies, [Reply(.picks([.advised, .option("1"), .advised, .advised]))])
    }

    /// Nothing is chosen for a question that needs a real yes, and ↩ does nothing.
    func testAYesIsNeverChosenForTheUser() {
        let form = form(SampleQuestions.approval)
        XCTAssertNil(form.chosen())
        form.press(.answer)
        XCTAssertTrue(replies.isEmpty)
        form.press(.digit(1))
        form.press(.answer)
        XCTAssertEqual(replies, [Reply(.yes)])
    }

    func testWhatDoesNotWorkNeedsWords() {
        let form = form(SampleQuestions.check)
        form.press(.digit(2))
        form.answer()
        XCTAssertTrue(replies.isEmpty)
        XCTAssertEqual(form.hint, "Say what happened first")
        form.write("It bounces back", in: nil)
        form.answer()
        XCTAssertEqual(replies, [Reply(.doesNotWork, note: "It bounces back")])
    }

    func testReadingAndFreeText() {
        let reading = form(SampleQuestions.reading)
        reading.press(.digit(1))
        reading.answer()
        XCTAssertEqual(replies, [Reply(.noChanges)])
        let free = form(SampleQuestions.free)
        XCTAssertTrue(free.rows().isEmpty)
        free.answer()
        XCTAssertTrue(replies.isEmpty)
        free.press(.text("L"))
        free.write("Last seen", in: free.mainField)
        free.answer()
        XCTAssertEqual(replies, [Reply(.picks([.text("Last seen")]))])
    }

    func testAChangedQuestionClearsTheChoiceAndKeepsTheWords() {
        let form = form(SampleQuestions.choice, draft: ReplyDraft(picks: [0: .option("2")], note: "ask the phone team"))
        var same = SampleQuestions.choice
        same.minutes = 3
        form.update(same)
        XCTAssertFalse(form.hasChanged, "only how long it takes: the question is the same")
        var other = same
        other.revision = "2"
        other.parts[0].options.reverse()
        form.update(other)
        XCTAssertTrue(form.hasChanged)
        XCTAssertNil(form.chosen())
        XCTAssertEqual(form.draft.note, "ask the phone team")
        form.answer()
        XCTAssertTrue(replies.isEmpty, "↩ must not answer a question nobody has read")
    }

    /// The only field of a question without options is its answer: words that came back as a note
    /// stand there again.
    func testWordsOfAChangedFreeQuestionStayInItsField() {
        let form = form(SampleQuestions.free, draft: ReplyDraft(picks: [0: .text("Last seen")]))
        var other = SampleQuestions.free
        other.revision = "2"
        form.update(other)
        XCTAssertEqual(form.words(form.mainField), "Last seen")
    }

    func testACorrectionIsAnotherAnswer() {
        let form = form(SampleQuestions.withDefault, taken: .init(at: SampleQuestions.now, words: "Yes, until the tab is closed"))
        XCTAssertEqual(form.chosen(), .option("1"))
        form.answer()
        XCTAssertTrue(replies.isEmpty)
        form.press(.digit(2))
        form.answer()
        XCTAssertEqual(replies, [Reply(.picks([.option("2")]))])
    }

    func testNotNeededTakesTheTypedWordsAlong() {
        let form = form(SampleQuestions.choice)
        form.write("we drop video", in: nil)
        form.drop()
        XCTAssertEqual(replies, [Reply(.notNeeded, note: "we drop video")])
    }

    /// Every reply the form gives is one the store and a tree take.
    func testTheStoreTakesWhatTheFormGives() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("answer-form-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = try HarnessStore(folder: HarnessFolder(root: folder))
        let new = NewQuestion(title: "Raise the limit?", why: "Clips are 90 MB.",
                              parts: [Question.Part(options: [.init(key: "1", text: "Yes, 200 MB"), .init(key: "2", text: "No")], advice: .option("1"))])
        let id = try store.ask([new], from: Asker(id: "one"))[0].id
        let question = try XCTUnwrap(store.question(id))
        let form = form(question)
        form.press(.answer)
        XCTAssertEqual(try store.answer(id, with: XCTUnwrap(replies.first), revision: question.revision).words.map(\.answer), ["Yes, 200 MB"])
    }

    func testLinksOfAnAgentOpenPagesAndRunNothing() {
        XCTAssertEqual(QuestionLink.target("https://example.com/a"), .open(URL(string: "https://example.com/a")!))
        XCTAssertEqual(QuestionLink.target("/tmp/notes.md"), .open(URL(fileURLWithPath: "/tmp/notes.md")))
        XCTAssertEqual(QuestionLink.target("/tmp/setup.command"), .reveal(URL(fileURLWithPath: "/tmp/setup.command")))
        XCTAssertEqual(QuestionLink.target("shortcuts://run"), .nothing)
    }

    func testRenderTheForm() throws {
        let out = try QuestionPictures.folder()
        let later = [AnswerForm.Later(title: "In 3 hours") {}]
        func shoot(_ name: String, _ form: AnswerFormModel, width: CGFloat = PageWidth.form, height: CGFloat = 470) throws {
            try QuestionPictures.shoot(AnswerForm(model: form, later: later), width: width, height: height, to: out.appendingPathComponent("form-\(name).png"))
        }
        try shoot("choice", form(SampleQuestions.choice))
        try shoot("words", form(SampleQuestions.inWords))
        try shoot("parts", form(SampleQuestions.parts, draft: ReplyDraft(picks: [0: .advised, 1: .option("2"), 2: .text("Yes, for one release")])), height: 620)
        try shoot("check", form(SampleQuestions.check, draft: ReplyDraft(verdict: .doesNotWork, note: "It bounces back when I let go early.\nTwice out of five.")))
        try shoot("approval", form(SampleQuestions.approval))
        try shoot("reading", form(SampleQuestions.reading))
        try shoot("free", form(SampleQuestions.free))
        try shoot("default", form(SampleQuestions.withDefault))
        try shoot("taken", form(SampleQuestions.withDefault, taken: .init(at: SampleQuestions.now, words: "Yes, until the tab is closed")))
        let changed = form(SampleQuestions.choice, draft: ReplyDraft(picks: [0: .option("2")], note: "ask the phone team"))
        var other = SampleQuestions.choice
        other.revision = "2"
        changed.update(other)
        changed.answer()
        try shoot("changed", changed)
        try shoot("narrow", form(SampleQuestions.inWords), width: 320, height: 520)
    }
}
