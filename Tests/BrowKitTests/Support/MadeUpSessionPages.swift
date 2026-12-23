// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Foundation
@testable import GroveCore
@testable import GroveAppKit

/// Session pages for renders: what the page may have to show of the sessions of
/// `SessionsWorld`. Every word is invented.
enum MadeUpSessionPages {
    static func messages(_ now: Date, _ lines: [(author: SessionMessage.Author, text: String, minutes: Double)]) -> SessionMessages {
        SessionMessages(newestFirst: lines.map { SessionMessage(author: $0.author, text: $0.text, at: now.addingTimeInterval(-$0.minutes * 60)) })
    }

    static func question(_ id: String, _ title: String, holds: Bool = true, minutes: Int = 1) -> Question {
        var question = Question(id: id, kind: .choice, title: title, revision: "1")
        question.holds = holds
        question.minutes = minutes
        return question
    }

    static func agent(_ id: String, _ description: String?, _ model: String?, _ minutes: Double?, _ written: Int, _ now: Date) -> WorkingSubagent {
        WorkingSubagent(id: id, description: description, model: model, startedAt: minutes.map { now.addingTimeInterval(-$0 * 60) },
                        tokens: TokenCount(written: written), startedByWorkflow: false)
    }

    static func span(_ written: Int, _ subagents: Int, _ input: Int, _ cache: Int, models: [(String, Double)] = [("claude-opus-5-5", 1)]) -> SessionUsage.Span {
        SessionUsage.Span(total: TokenCount(written: written, newInput: input, cacheRead: cache),
                          bySubagents: TokenCount(written: subagents),
                          models: models.map { .init(id: $0.0, tokens: TokenCount(), share: $0.1) })
    }

    /// Longer than a line, shorter than what is kept of it.
    static let longReply = "9 of 12 checkout tests pass. The three that fail are all about ZIP+4: the old form took nine figures without a dash, the new one asks for it. "
        + "I would take both and write the dash myself, since saved carts have it either way. Fixing the rule next, then the error texts, which still name the old field."

    /// What a list knows of the working session: its newest entry is a tool's result.
    static func preview(_ now: Date, reply: String = "9 of 12 checkout tests pass. Fixing the ZIP+4 rule next.") -> SessionPreview {
        SessionPreview(prompt: "make the address step validate inline, with errors under each field", reply: reply,
                       tool: nil, title: nil, turn: .working, at: now, promptAt: now.addingTimeInterval(-6 * 60), replyAt: now.addingTimeInterval(-30))
    }

    /// Its first count: all but the tokens is there.
    static func counting(_ id: String, _ now: Date) -> SessionPage {
        var page = working(id, now)
        guard case .done(var usage) = page.count else { return page }
        usage.subagents.working = usage.subagents.working.map {
            WorkingSubagent(id: $0.id, description: $0.description, model: $0.model, startedAt: $0.startedAt, tokens: TokenCount(), startedByWorkflow: false)
        }
        page.outline = usage.outline
        page.count = .counting(0.42)
        return page
    }

    /// A long session at work, with subagents and one question.
    static func working(_ id: String, _ now: Date) -> SessionPage {
        SessionPage(id: id, messages: messages(now, [
            (.claude, "9 of 12 checkout tests pass. Fixing the ZIP+4 rule next.", 0.5),
            (.you, "make the address step validate inline, with errors under each field", 6),
            (.claude, "Kept. Two of them were never shown.", 60),
            (.you, "and keep the old error texts", 62),
            (.claude, "Draft is open: three commits, 12 files.", 119),
            (.you, "open a draft pull request when the tests pass", 121),
            (.claude, "The form has four fields and one shared error line.", 170),
            (.you, "look at the address form first", 172),
            (.claude, "Ready.", 180),
            (.you, "let us redo the checkout", 181),
        ]), hasTranscript: true, count: .done(SessionUsage(
            today: span(1_200_000, 1_100_000, 3_400_000, 266_000_000), sevenDays: span(9_800_000, 8_900_000, 21_000_000, 2_400_000_000),
            all: span(296_000_000, 267_000_000, 610_000_000, 88_000_000_000, models: [("claude-opus-5-5", 0.9), ("claude-opus-5-6", 0.06), ("claude-haiku-5-5", 0.04)]),
            contextTokens: 412_000, startedAt: now.addingTimeInterval(-39 * 86_400),
            subagents: .init(startedBySession: 44, startedByWorkflows: 96, workflows: 4, working: [
                agent("a1", "Review the address step", "claude-opus-5-5", 6, 41_000, now),
                agent("a2", "Write tests for ZIP+4", "claude-opus-5-5", 3, 18_000, now),
                agent("a3", "Look up the postal formats", "claude-haiku-5-5", 1, 6_000, now),
            ]))), questions: [question("q-1", "Keep the old address format for saved carts?")])
    }

    static func waits(_ id: String, _ now: Date) -> SessionPage {
        SessionPage(id: id, messages: messages(now, [
            (.claude, "The merge is written. One rule is yours to choose, see Brow.", 180),
            (.you, "resolve offline sync conflicts without losing edits", 182),
            (.claude, "It stays for 30 days and can be restored on both.", 240),
            (.you, "what happens to a note deleted on one phone?", 242),
            (.claude, "Two tests fail now, both for two edits of one note.", 245),
            (.you, "write the failing test first", 250),
        ]), hasTranscript: true, count: .done(SessionUsage(
            today: span(620_000, 540_000, 1_400_000, 120_000_000), sevenDays: span(4_400_000, 3_900_000, 9_000_000, 1_100_000_000),
            all: span(35_000_000, 30_000_000, 71_000_000, 8_200_000_000), contextTokens: 240_000,
            startedAt: now.addingTimeInterval(-14 * 86_400), subagents: .init(startedBySession: 44))),
            questions: [question("q-2", "Two phones edit the same note offline. Which edit wins?")])
    }

    /// Everything too long and too much of it.
    static func crowded(_ id: String, _ now: Date) -> SessionPage {
        let long = "keep the retry queue and the dead letter queue apart, write down which of them the admin screen may replay, and do not touch the signature check while the release is frozen"
        var page = working(id, now)
        page.messages = messages(now, [
            (.peer("release-notes-and-translations-for-the-holiday-campaign"), "the build of the storefront is ready for you", 1),
            (.peer("media-upload"), "limits are 25 MB for images now", 12),
            (.peer("trail-guide"), "the shared types moved to packages/types", 25),
            (.claude, "Noted. " + long, 60),
            (.you, long, 70),
        ])
        page.questions = (1...200).map { question("q-\($0)", $0 % 3 == 0 ? long : "Question \($0): one table or two?", holds: $0 < 3, minutes: $0 % 9 + 1) }
        page.answersWaiting = 2
        guard case .done(var usage) = page.count else { return page }
        usage.subagents.startedByWorkflows = 11_400
        usage.subagents.workflows = 312
        usage.subagents.working = (1...140).map {
            agent("a\($0)", $0 == 2 ? long : "Check part \($0) of the storefront", $0 == 3 ? nil : "claude-opus-5-5", $0 == 4 ? nil : Double($0 * 17), $0 * 7_100, now)
        }
        page.count = .done(usage)
        return page
    }
}
