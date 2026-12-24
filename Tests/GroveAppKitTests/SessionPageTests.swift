// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import XCTest
@testable import GroveCore
@testable import GroveAppKit

/// What the session page says, as data: its messages, its numbers in words.
final class SessionPageTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_790_000_000)

    private func message(_ author: SessionMessage.Author, _ text: String, _ minutes: Double) -> SessionMessage {
        SessionMessage(author: author, text: text, at: start.addingTimeInterval(minutes * 60))
    }

    // MARK: - The last messages

    func testAReplyBelongsToThePromptBeforeIt() {
        let messages = SessionMessages(newestFirst: [
            message(.you, "and the footer", 9), message(.claude, "The header is done.", 8), message(.you, "start with the header", 5),
            message(.claude, "Ready.", 1),
        ])
        let all = SessionExchange.all(in: messages)
        XCTAssertEqual(all.map(\.prompt?.text), ["and the footer", "start with the header", nil])
        XCTAssertEqual(all.map(\.reply?.text), [nil, "The header is done.", "Ready."], "the newest prompt has no reply yet")
    }

    func testAnEntryKeepsItsNameWhileItsReplyIsWritten() {
        let prompt = message(.you, "start with the header", 5)
        let before = SessionExchange.all(in: SessionMessages(newestFirst: [message(.claude, "Looking", 6), prompt]))
        let after = SessionExchange.all(in: SessionMessages(newestFirst: [message(.claude, "The header is done.", 7), prompt]))
        XCTAssertEqual(before.map(\.id), after.map(\.id), "an open line stays open")
        let twins = SessionExchange.all(in: SessionMessages(newestFirst: [prompt, prompt]))
        XCTAssertEqual(Set(twins.map(\.id)).count, 2, "two of the same moment are still two")
    }

    func testTheUsersOwnPromptIsNeverCrowdedOutByOtherSessions() {
        let peers = (0..<4).map { message(.peer("media-upload"), "build \($0) is ready", Double(20 - $0)) }
        let all = SessionExchange.all(in: SessionMessages(newestFirst: peers + [message(.you, "wait for the build", 2)]))
        let few = SessionExchange.newest(SessionExchange.few, of: all)
        XCTAssertEqual(few.map(\.isOwn), [false, false, true])
        XCTAssertEqual(few.last?.prompt?.text, "wait for the build")
        XCTAssertEqual(SessionExchange.newest(SessionExchange.more, of: all).count, 5)
        XCTAssertEqual(SessionExchange.newest(3, of: Array(all.prefix(2))).count, 2)
    }

    func testAListsPreviewIsEnoughForTheFirstFrame() {
        let answered = SessionPreview(prompt: "start with the header", reply: "Done.", tool: nil, title: nil, turn: .answered, at: start)
        XCTAssertEqual(SessionExchange.all(in: SessionPageModel.messages(of: answered)).map(\.reply?.text), ["Done."])
        let waiting = SessionPreview(prompt: "and the footer", reply: "Done.", tool: nil, title: nil, turn: .working, at: start,
                                     sender: .peer("trail-guide"), replyIsCurrent: false)
        let all = SessionExchange.all(in: SessionPageModel.messages(of: waiting))
        XCTAssertEqual(all.map(\.reply?.text), [nil, "Done."], "an old reply is not the answer to a new prompt")
        XCTAssertEqual(all.first?.prompt?.author, .peer("trail-guide"))
    }

    // MARK: - Words

    func testTokensHaveThreeFiguresAtMost() {
        let words = [0, 7, 938, 999, 1_000, 1_249, 9_940, 9_960, 41_200, 999_499, 999_600, 1_200_000, 270_000_000, 999_700_000, 88_000_000_000]
            .map(TokenCount.short)
        XCTAssertEqual(words, ["0", "7", "938", "999", "1K", "1.2K", "9.9K", "10K", "41K", "999K", "1M", "1.2M", "270M", "1B", "88B"])
    }

    func testAModelsFamilyAndTheMix() {
        XCTAssertEqual(["claude-opus-5-6", "claude-haiku-4-5-20251001", "claude-3-5-haiku-20241022", "acme-gateway/large", ""].map(SessionPageText.family),
                       ["Opus", "Haiku", "Haiku", "acme-gateway/large", "Unknown model"])
        func model(_ id: String, _ share: Double) -> SessionUsage.Span.Model { .init(id: id, tokens: TokenCount(), share: share) }
        XCTAssertEqual(SessionPageText.mix([model("claude-opus-5-5", 0.9), model("claude-haiku-5-5", 0.04), model("claude-opus-5-6", 0.06)]),
                       "Opus 96%, Haiku 4%", "two versions of a family are one word")
        XCTAssertEqual(SessionPageText.mix([model("claude-opus-5-5", 0.994), model("claude-haiku-5-5", 0.006)]), "Opus 99%, Haiku 1%")
        XCTAssertEqual(SessionPageText.mix([model("claude-opus-5-5", 0.999), model("claude-haiku-5-5", 0.001)]), "Opus 100%")
        XCTAssertNil(SessionPageText.mix([]), "nothing written, nothing said")
        XCTAssertEqual(SessionPageText.models([model("claude-opus-5-5", 0.9), model("claude-opus-5-6", 0.1)]), "Opus 5.5 90%, Opus 5.6 10%")
    }

    func testSubagentsInWords() {
        XCTAssertNil(SessionPageText.subagents(.init()))
        XCTAssertEqual(SessionPageText.subagents(.init(startedBySession: 44)), "44 started")
        let agent = WorkingSubagent(id: "a", description: nil, model: nil, startedAt: nil, tokens: TokenCount(), startedByWorkflow: false)
        let busy = SessionUsage.Subagents(startedBySession: 44, startedByWorkflows: 96, workflows: 4, working: [agent])
        XCTAssertEqual(SessionPageText.subagents(busy), "1 working · 140 started")
        XCTAssertEqual(SessionPageText.starters(busy), "44 by the session · 96 in 4 workflows")
        XCTAssertEqual(SessionPageText.starters(.init(startedByWorkflows: 3_100, workflows: 1)), "3,100 in 1 workflow")
        XCTAssertNil(SessionPageText.starters(.init(startedBySession: 44)))
        XCTAssertEqual([20, 60, 6 * 60, 3_600, 7_800, 3 * 86_400].map(SessionPageText.duration), ["now", "1 min", "6 min", "1 h", "2 h 10 min", "3 d"])
    }

    func testTheFooterSaysOnlyWhatIsKnown() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let now = Date(timeIntervalSince1970: 1_798_000_000)       // 23 Dec 2026
        func page(_ usage: SessionUsage) -> SessionPage { SessionPage(id: "s", count: .done(usage)) }
        let begun = Date(timeIntervalSince1970: 1_794_650_000)     // 14 Nov 2026
        XCTAssertEqual(page(SessionUsage(contextTokens: 412_000, startedAt: begun)).footer(now: now, calendar: calendar), "context 412K · started 14 Nov")
        XCTAssertEqual(page(SessionUsage(startedAt: begun.addingTimeInterval(-365 * 86_400))).footer(now: now, calendar: calendar), "started 14 Nov 2025")
        XCTAssertNil(page(SessionUsage()).footer(now: now, calendar: calendar))
        XCTAssertNil(page(SessionUsage()).subagents, "a session that started none has no section that says so")
        XCTAssertEqual(page(SessionUsage(subagents: .init(startedBySession: 3))).subagents?.started, 3)
        XCTAssertNil(SessionPage(id: "s", count: .counting(0.4)).footer(now: now, calendar: calendar))
    }

    func testQuestionsThatHoldUpWorkComeFirstAndPutOffOnesLast() {
        func question(_ id: String, holds: Bool = false, later: Double? = nil) -> Question {
            var question = Question(id: id, kind: .choice, title: id, revision: "1")
            question.holds = holds
            question.laterUntil = later.map { start.addingTimeInterval($0) }
            return question
        }
        let ordered = SessionQuestions.ordered([question("put-off", holds: true, later: 60), question("a"), question("b", holds: true),
                                                question("c", later: -60)], now: start)
        XCTAssertEqual(ordered.map(\.id), ["b", "a", "c", "put-off"])
    }
}
