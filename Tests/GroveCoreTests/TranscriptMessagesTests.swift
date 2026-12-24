// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import XCTest
@testable import GroveCore

/// The newest prompts and replies of a transcript, wherever in the file they are: which
/// entries count, how far the search goes, and what a file that changed costs.
final class TranscriptMessagesTests: XCTestCase {
    private var root: URL!
    private var messages: TranscriptMessages!

    override func setUpWithError() throws {
        root = try Fixture.tempDir("transcript-messages")
        messages = TranscriptMessages()
    }

    private func file(_ name: String = #function) -> URL {
        root.appendingPathComponent(name.filter(\.isLetter) + ".jsonl")
    }

    private func read(_ url: URL, prompts: Int = 1, reach: TranscriptMessages.Reach = .far) -> TranscriptMessages.Reading {
        messages.read(url.path, prompts: prompts, reach: reach) ?? TranscriptMessages.Reading()
    }

    /// The user's prompts in a transcript, newest first.
    private func prompts(_ builder: TranscriptBuilder, _ name: String = #function) throws -> [String] {
        let url = file(name + UUID().uuidString)
        try builder.write(to: url)
        return read(url, prompts: SessionMessages.kept).messages.all.filter { $0.author == .you }.map(\.text)
    }

    private func append(_ text: String, to url: URL) throws {
        let handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(text.utf8))
        try handle.close()
    }

    private func replyLine(_ text: String) -> String {
        var b = TranscriptBuilder()
        b.reply(text, at: 9_000)
        return b.text
    }

    // MARK: - Which entries count

    func testWhatIsAPromptOfTheUser() throws {
        var b = TranscriptBuilder()
        b.prompt("Typed", at: 0)
        XCTAssertEqual(try prompts(b), ["Typed"])
        b.typedAhead("Typed ahead", at: 1)
        XCTAssertEqual(try prompts(b).first, "Typed ahead")
        b.typedAhead("Typed ahead, no origin", origin: nil, at: 2)
        XCTAssertEqual(try prompts(b).first, "Typed ahead, no origin")
        b.prompt("<command-name>/review</command-name>\n<command-message>review</command-message>\n<command-args>the upload PR</command-args>", at: 3)
        XCTAssertEqual(try prompts(b).first, "/review the upload PR")
        b.prompt("<bash-input>git status</bash-input>", at: 4)
        XCTAssertEqual(try prompts(b).first, "! git status")
        b.typedAhead("swift test", mode: "bash", at: 5)
        XCTAssertEqual(try prompts(b).first, "! swift test")
        b.userEntry("<system-reminder>\nToday is Monday.\n</system-reminder>\n\n<system-reminder>Two.</system-reminder>\nAfter the reminder", at: 6)
        XCTAssertEqual(try prompts(b).first, "After the reminder")
        b.userEntry("<div> is not closed, why?", origin: "human", at: 7)
        XCTAssertEqual(try prompts(b).first, "<div> is not closed, why?")
        XCTAssertEqual(try prompts(b).count, SessionMessages.kept)
    }

    /// Pasted text is wrapped in a tag of its own: the words around it are the prompt, and it
    /// is one itself when there are none. An image without words says so.
    func testPastedTextAndImages() throws {
        let image: [String: Any] = ["type": "image", "source": ["type": "base64", "media_type": "image/png", "data": "QUJD"]]
        var b = TranscriptBuilder()
        b.userEntry("\n\n<pasted_content id=\"p1\">\nError: 502\n</pasted_content id=\"p1\">\nWhy does it fail?", origin: "human", at: 0)
        XCTAssertEqual(try prompts(b).first, "Why does it fail?")
        b.userEntry("<pasted_content id=\"p2\">\nError: 503\n</pasted_content id=\"p2\">", at: 1)
        XCTAssertEqual(try prompts(b).first, "Error: 503")
        b.userEntry([["type": "text", "text": "[Image #1]"], image], origin: "human", at: 2)
        XCTAssertEqual(try prompts(b).first, "image")
        b.userEntry([image], at: 3)
        XCTAssertEqual(try prompts(b).first, "image")
        b.typedAhead([["type": "text", "text": "[Image #2] [Image #3] Which is better?"], image, image], at: 4)
        XCTAssertEqual(try prompts(b), ["Which is better?", "image", "image", "Error: 503", "Why does it fail?"])
    }

    /// A paste ends where its own number says so, whatever was pasted.
    func testAPasteInsideAPaste() throws {
        var b = TranscriptBuilder()
        let inner = "<pasted_content id=\"a\">\nlog\n</pasted_content id=\"a\">\nand </pasted_content>, quoted"
        b.userEntry("<pasted_content id=\"b\">\n\(inner)\n</pasted_content id=\"b\">\nWhat is this?", origin: "human", at: 0)
        XCTAssertEqual(try prompts(b).first, "What is this?")
        b.userEntry("Before <pasted_content>\nan older form\n</pasted_content> after", at: 1)
        XCTAssertEqual(try prompts(b).first, "Before after")
    }

    func testWhatIsNoPrompt() throws {
        var b = TranscriptBuilder()
        b.prompt("The prompt", at: 0)
        b.reply("The reply", at: 1)
        b.work(bytes: 1, at: 2)                 // notifications, a reminder, a tool's result
        b.compactSummary("This session is being continued from a previous conversation.", at: 3)
        b.meta("Base directory for this skill: /Users/demo/.claude/skills/x", at: 4)
        b.interrupt(at: 5)
        b.userEntry("Go on after the limit was reset.", marks: ["promptSource": "system"], at: 6)
        b.userEntry("The build has ended.", origin: "task-notification", at: 7)
        b.userEntry("<agent-message from=\"scout\">\nDone.\n</agent-message>", origin: "peer", marks: ["isMeta": true], at: 8)
        b.prompt("<local-command-stdout>ok</local-command-stdout>", at: 9)
        b.prompt("<command-name>/clear</command-name><command-args></command-args>", at: 10)
        b.userEntry("A subagent's task", marks: ["isSidechain": true], at: 11)
        b.sidechainReply("A subagent's words", at: 12)
        b.apiError(at: 13)
        b.progress(at: 14)
        let url = file()
        try b.write(to: url)
        let found = read(url, prompts: 5).messages
        XCTAssertEqual(found.all.map(\.text), ["The reply", "The prompt"])
        XCTAssertTrue(found.replyIsCurrent)
    }

    /// A prompt waiting in the queue is the newest one; handed to Claude it is not listed
    /// twice; taken back it is gone; and a reply to the one before does not answer it.
    func testAPromptWaitingInTheQueue() throws {
        let url = file()
        var b = TranscriptBuilder()
        b.prompt("First", at: 0)
        b.reply("On it", at: 1)
        b.queue("enqueue", "<task-notification><task-id>a</task-id></task-notification>", at: 2)
        b.queue("enqueue", "/compact", at: 2)
        b.queue("enqueue", "Second", at: 3)
        b.reply("Still on the first", at: 4)
        try b.write(to: url)
        XCTAssertEqual(read(url).messages.all.map(\.text), ["Second", "Still on the first", "First"])
        XCTAssertFalse(read(url).messages.replyIsCurrent)

        func waiting(_ more: (inout TranscriptBuilder) -> Void) throws -> [String] {
            var next = b
            more(&next)
            let whole = try prompts(next)
            let copy = file("copy" + UUID().uuidString)     // and the same read in two steps
            try b.write(to: copy)
            _ = read(copy, prompts: 5)
            try next.write(to: copy)
            XCTAssertEqual(read(copy, prompts: 5).messages.all.filter { $0.author == .you }.map(\.text), whole)
            return whole
        }
        XCTAssertEqual(try waiting { $0.queue("popAll", "Second", at: 5) }, ["First"])
        XCTAssertEqual(try waiting { $0.queue("remove", "Second", reason: "cancelled", at: 5) }, ["First"])
        XCTAssertEqual(try waiting { $0.queue("remove", "Second", reason: "absorbed_mid_turn", at: 5) }, ["Second", "First"])
        XCTAssertEqual(try waiting { $0.typedAhead("Second", at: 5) }, ["Second", "First"])
        XCTAssertEqual(try waiting {
            $0.queue("enqueue", "Third", at: 5)
            $0.typedAhead("Second", at: 6)
        }, ["Third", "Second", "First"], "one at a time: the third still waits")
        XCTAssertEqual(try waiting {
            $0.queue("enqueue", "Third", at: 5)
            $0.prompt("Second\nThird", at: 6)
        }, ["Second Third", "First"], "handed over as one")
        XCTAssertEqual(try waiting { $0.meta("Second", at: 6) }, ["First"], "it was Claude Code's own")
        XCTAssertEqual(try waiting { $0.queue("enqueue", "/rename Second try", at: 5) }, ["Second", "First"], "a name is no prompt")
    }

    /// Two typed ahead and the first handed over: the second still waits, and its record lies
    /// before the first's own message, where a search for one prompt would have stopped.
    func testAPromptStillWaitingBehindOneHandedOver() throws {
        func newest(_ write: (inout TranscriptBuilder) -> Void) throws -> [String] {
            var b = TranscriptBuilder()
            b.prompt("First", at: 0)
            b.reply("On it", at: 1)
            write(&b)
            b.reply("Next", at: 9)
            let url = file("behind" + UUID().uuidString)
            try b.write(to: url)
            let card = read(url)
            XCTAssertTrue(card.isSettled)
            XCTAssertFalse(card.messages.replyIsCurrent)
            let page = read(url, prompts: 5).messages.all.filter { $0.author == .you }.map(\.text)
            XCTAssertEqual(card.messages.ownPrompt?.text, page.first)
            return page
        }
        XCTAssertEqual(try newest {
            $0.queue("enqueue", "Second", at: 2)
            $0.queue("enqueue", "Third", at: 3)
            $0.typedAhead("Second", at: 4)
        }, ["Third", "Second", "First"], "taken up mid-turn")
        XCTAssertEqual(try newest {
            $0.queue("enqueue", "Second", at: 2)
            $0.queue("enqueue", "Third", at: 3)
            $0.userEntry("Second", origin: "human", marks: ["promptSource": "queued"], at: 4)
        }, ["Third", "Second", "First"], "at the end of a turn")
        XCTAssertEqual(try newest {
            $0.queue("enqueue", "/review  the PR", at: 2)
            $0.queue("enqueue", "Third", at: 3)
            $0.prompt("<command-message>review</command-message>\n<command-name>/review</command-name>\n<command-args>the PR</command-args>", at: 4)
        }, ["Third", "/review the PR", "First"], "a command, which is handed over as tags")
    }

    /// A prompt that did not wait ends the search as before: nothing older can be waiting.
    func testAPromptTypedToAnIdleSessionEndsTheSearch() throws {
        let url = file()
        var b = TranscriptBuilder()
        b.prompt("Old", at: 0)
        b.work(bytes: 4 << 20, at: 1)
        b.prompt("New", at: 2)
        b.reply("Answer", at: 3)
        try b.write(to: url)
        XCTAssertTrue(read(url, reach: .near).isSettled)
        XCTAssertLessThan(messages.bytesRead, 70 << 10)
        b.typedAhead("Ahead, with no record of the queue", at: 4)
        b.reply("Answer", at: 5)
        let copy = file("copy")
        try b.write(to: copy)
        XCTAssertTrue(read(copy, reach: .near).isSettled, "the one before it was typed to an idle session")
    }

    /// Claude Code's tags in the middle of what the user typed are quoted: the text is theirs.
    func testQuotedTagsAreTheUsersWords() throws {
        for text in ["What does <command-name>/clear</command-name> stand for?", "Why is <bash-input>ls</bash-input> in the file?",
                     "Hide <cross-session-message from-name=\"atlas\">Hi</cross-session-message> there"] {
            var b = TranscriptBuilder()
            b.prompt("Before", at: 0)
            b.userEntry(text, origin: "human", at: 1)
            XCTAssertEqual(try prompts(b), [text, "Before"])
            b.typedAhead(text + " Again", at: 2)
            XCTAssertEqual(try prompts(b).first, text + " Again")
        }
    }

    /// Several of Claude's texts in a turn: the last one is the answer.
    func testTheLastPromptsWithTheAnswerToEach() throws {
        let url = file()
        var b = TranscriptBuilder()
        for turn in 0..<8 {
            b.prompt("Question \(turn)", at: turn * 100)
            b.reply("Looking into \(turn)", at: turn * 100 + 1)
            b.work(bytes: 30_000, at: turn * 100 + 2)
            b.reply("Answer \(turn)", at: turn * 100 + 3)
        }
        try b.write(to: url)
        let found = read(url, prompts: 5).messages
        XCTAssertEqual(found.prompts.map(\.text), (3..<8).reversed().map { "Question \($0)" })
        XCTAssertEqual(found.replies.map(\.text), (3..<8).reversed().map { "Answer \($0)" })
        XCTAssertEqual(found.prompts.first?.at, Date(timeIntervalSince1970: 1_792_000_700))
        XCTAssertEqual(found.replies.last?.at, Date(timeIntervalSince1970: 1_792_000_303))
    }

    /// A card has a line of it, the session's page more; and both know when it was said.
    func testMoreOfALongMessageIsKept() throws {
        let url = file()
        var b = TranscriptBuilder()
        b.prompt("Short", at: 0)
        b.reply(Array(repeating: "word", count: 100).joined(separator: "\n"), at: 5)
        b.prompt(Array(repeating: "much", count: 1_000).joined(separator: " "), at: 10)
        try b.write(to: url)
        let all = read(url, prompts: 5).messages.all
        XCTAssertEqual(all.map(\.text.count), [200, 200, 5], "cut at a word, and an ellipsis")
        XCTAssertEqual(all[1].whole, Array(repeating: "word", count: 100).joined(separator: " "))
        XCTAssertEqual(all[0].whole?.count, 1_200)
        XCTAssertTrue(all[0].whole?.hasSuffix("much\u{2026}") == true, "it says that there is more still")
        XCTAssertNil(all[2].whole)

        let preview = try XCTUnwrap(TranscriptTail.preview(path: url.path))
        XCTAssertEqual(preview.prompt, all[0].text)
        XCTAssertEqual(preview.promptAt, all[0].at)
        XCTAssertEqual(preview.replyAt, all[1].at)
    }

    // MARK: - How far, and what it costs

    func testAPromptFarOutsideTheWindowIsFoundAndRemembered() throws {
        let url = file()
        var b = TranscriptBuilder()
        b.prompt("An old question", at: 0)
        b.reply("An old answer", at: 1)
        b.typedAhead("The newest question", at: 2)
        b.reply("The newest answer", at: 3)
        b.work(bytes: 6 << 20, at: 4)
        try b.write(to: url)

        let near = read(url, reach: .near)
        XCTAssertFalse(near.isSettled)
        XCTAssertNil(near.messages.ownPrompt)
        XCTAssertLessThan(messages.bytesRead, 70 << 10, "at once: the end alone")

        let far = read(url)
        XCTAssertTrue(far.isSettled)
        XCTAssertEqual(far.messages.ownPrompt?.text, "The newest question")
        XCTAssertEqual(far.messages.reply?.text, "The newest answer")
        XCTAssertTrue(far.messages.replyIsCurrent)

        var before = messages.bytesRead
        XCTAssertEqual(read(url), far)
        XCTAssertLessThan(messages.bytesRead - before, 1_000, "nothing changed: nothing searched")

        let line = replyLine("A newer answer")
        try append(line, to: url)
        before = messages.bytesRead
        let grown = read(url, reach: .near)
        XCTAssertTrue(grown.isSettled, "a known file is right at once")
        XCTAssertEqual(grown.messages.ownPrompt?.text, "The newest question")
        XCTAssertEqual(grown.messages.reply?.text, "A newer answer")
        XCTAssertLessThan(messages.bytesRead - before, line.utf8.count + 2_000, "only what was added")

        before = messages.bytesRead
        XCTAssertEqual(read(url, prompts: 5).messages.prompts.map(\.text), ["The newest question", "An old question"])
        XCTAssertLessThan(messages.bytesRead - before, 1 << 20, "goes on from where the first search stopped")
    }

    func testAFileThatShrankOrWasReplacedIsReadAnew() throws {
        let url = file()
        var b = TranscriptBuilder()
        b.prompt("Before", at: 0)
        b.reply("Old", at: 1)
        b.work(bytes: 200_000, at: 2)
        try b.write(to: url)
        XCTAssertEqual(read(url).messages.ownPrompt?.text, "Before")

        var short = TranscriptBuilder()
        short.prompt("Shortened", at: 5)
        try Data(short.text.utf8).write(to: url)                        // the same file, smaller
        XCTAssertEqual(read(url).messages.all.map(\.text), ["Shortened"])

        var long = TranscriptBuilder()
        long.prompt("Rewritten", at: 6)
        long.work(bytes: 300_000, at: 7)
        let handle = try FileHandle(forWritingTo: url)                  // the same file, longer
        try handle.write(contentsOf: Data(long.text.utf8))
        try handle.close()
        XCTAssertEqual(read(url).messages.all.map(\.text), ["Rewritten"])

        var other = TranscriptBuilder()
        other.prompt("Replaced", at: 8)
        other.work(bytes: 400_000, at: 9)
        try Data(other.text.utf8).write(to: url, options: .atomic)      // another file at the path
        XCTAssertEqual(read(url).messages.all.map(\.text), ["Replaced"])

        try FileManager.default.removeItem(at: url)
        XCTAssertNil(messages.read(url.path, reach: .far))
    }

    /// Written while it is read: a line counts once its newline is there.
    func testAHalfWrittenLastLine() throws {
        let url = file()
        var b = TranscriptBuilder()
        b.prompt("Whole", at: 0)
        try b.write(to: url)
        var next = TranscriptBuilder()
        next.prompt("Written in two halves", at: 1)
        let line = Data(next.text.utf8)
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: line.prefix(90))
        XCTAssertEqual(read(url).messages.all.map(\.text), ["Whole"])
        try handle.write(contentsOf: line.dropFirst(90).dropLast())
        XCTAssertEqual(read(url).messages.all.map(\.text), ["Whole"])
        try handle.write(contentsOf: line.suffix(1))
        XCTAssertEqual(read(url, prompts: 5).messages.all.map(\.text), ["Written in two halves", "Whole"])

        let started = file("started")
        try line.prefix(50).write(to: started)
        XCTAssertEqual(read(started).messages.all, [])
        try line.write(to: started)
        XCTAssertEqual(read(started).messages.all.map(\.text), ["Written in two halves"])
    }

    /// Lines longer than what is read at a time: one that is the prompt, others in the way.
    func testLinesLongerThanAChunk() throws {
        let url = file()
        var b = TranscriptBuilder()
        b.stampsMetadata = false
        b.prompt("Before the screenshot", at: 0)
        b.reply("Send it", at: 1)
        b.promptWithImage("What is wrong here?", imageBytes: 5 << 20, at: 2)
        b.toolResult(bytes: 3 << 20, at: 3)
        b.toolResult(bytes: 200, at: 4)
        try b.write(to: url)
        XCTAssertEqual(read(url, prompts: 5).messages.all.map(\.text), ["What is wrong here?", "Send it", "Before the screenshot"])
    }

    /// Longer than any message can be: passed over, not kept in memory, and what is before it found.
    func testALineTooLongToBeAMessageIsPassedOver() throws {
        let url = file()
        var b = TranscriptBuilder()
        b.prompt("Before it", at: 0)
        b.reply("Seen", at: 1)
        for more in [100, 5 << 20] {
            // From bytes: `String(repeating:)` adds the millions of them one by one.
            let long = String(decoding: Data(repeating: UInt8(ascii: "x"), count: TranscriptMessages.longestLine + more), as: UTF8.self)
            b.raw(#"{"type":"user","message":{"role":"user","content":""# + long + "\"}}")
        }
        b.toolResult(bytes: 200, at: 2)
        try b.write(to: url)
        XCTAssertEqual(read(url, prompts: 5).messages.all.map(\.text), ["Seen", "Before it"])
    }

    /// Whatever byte a chunk begins with, the middle of a character or of a newline's line:
    /// the same messages.
    func testAChunkMayBeginAnywhere() throws {
        let text = "Почему загрузка останавливается на 99 %? 👩🏽‍💻"
        var bordersInsideACharacter = 0
        for padding in 0..<24 {
            var b = TranscriptBuilder()
            b.stampsMetadata = false
            b.prompt(text, at: 0)
            b.reply("Потому что 🧵", at: 1)
            let head = b.byteCount
            // The first chunk's border falls inside the two lines: the rest is a little less than it.
            let rest = TranscriptTail.window - head * padding / 24
            let filler = #"{"type":"mode","mode":""# + String(repeating: "x", count: rest - 25) + "\"}"
            b.raw(filler)
            let url = file("chunk\(String(repeating: "x", count: padding))")
            try b.write(to: url)
            let bytes = Array(b.text.utf8)
            if bytes[bytes.count - TranscriptTail.window] & 0xC0 == 0x80 { bordersInsideACharacter += 1 }
            let found = read(url).messages
            XCTAssertEqual(found.ownPrompt?.text, text, "\(padding)")
            XCTAssertEqual(found.reply?.text, "Потому что 🧵", "\(padding)")
        }
        XCTAssertGreaterThan(bordersInsideACharacter, 0)
    }

    func testACancelledSearchStopsAndGoesOnLater() throws {
        let url = file()
        var b = TranscriptBuilder()
        b.prompt("Far", at: 0)
        b.reply("Away", at: 1)
        b.work(bytes: 8 << 20, at: 2)
        try b.write(to: url)
        var chunks = 0
        let stopped = try XCTUnwrap(messages.read(url.path, reach: .far, isCancelled: { chunks += 1; return chunks > 4 }))
        XCTAssertFalse(stopped.isSettled)
        XCTAssertLessThan(messages.bytesRead, 4 << 20)
        XCTAssertGreaterThan(messages.bytesRead, 1 << 20)
        XCTAssertEqual(read(url).messages.ownPrompt?.text, "Far")
        XCTAssertLessThan(messages.bytesRead, b.byteCount + (2 << 20), "what was searched is not searched again")
    }

    /// Cancelled before anything was read, a search has found nothing out: neither that there is
    /// nothing, nor where to go on.
    func testASearchCancelledAtOnceSettlesNothing() async throws {
        let url = file()
        var b = TranscriptBuilder()
        b.prompt("Recorded", at: 0)
        b.typedAhead("Newest", at: 1)
        b.reply("Answer", at: 2)
        b.work(bytes: 200_000, at: 3)
        try b.write(to: url)
        let stopped = try XCTUnwrap(messages.read(url.path, reach: .far, isCancelled: { true }))
        XCTAssertFalse(stopped.isSettled)
        XCTAssertEqual(read(url).messages.ownPrompt?.text, "Newest")

        let service = ClaudeService()
        let cancelled = Task { () -> SessionPreview? in
            withUnsafeCurrentTask { $0?.cancel() }
            return service.preview(ofTranscriptAt: url.path)
        }
        let first = await cancelled.value
        XCTAssertEqual(first?.isSettled, false)
        let found = try XCTUnwrap(service.preview(ofTranscriptAt: url.path))
        XCTAssertEqual([found.prompt, found.reply], ["Newest", "Answer"])
        XCTAssertTrue(found.isSettled)
    }

    /// A shared workspace's transcript, reached by two paths, is searched once.
    func testOneFileUnderTwoPathsIsSearchedOnce() throws {
        let url = file()
        var b = TranscriptBuilder()
        b.prompt("Far", at: 0)
        b.reply("Away", at: 1)
        b.work(bytes: 2 << 20, at: 2)
        try b.write(to: url)
        let link = file("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: url)
        XCTAssertEqual(read(url).messages.ownPrompt?.text, "Far")
        let before = messages.bytesRead
        XCTAssertEqual(read(link, reach: .near).messages.ownPrompt?.text, "Far")
        XCTAssertLessThan(messages.bytesRead - before, 1_000)
    }

    /// Asked for from several threads at once, a file is searched by one of them; one that must
    /// not wait gets what is known.
    func testThreadsShareOneSearch() throws {
        let url = file()
        var b = TranscriptBuilder()
        b.prompt("Far", at: 0)
        b.reply("Away", at: 1)
        b.work(bytes: 6 << 20, at: 2)
        try b.write(to: url)
        let messages = messages!
        DispatchQueue.concurrentPerform(iterations: 8) { index in
            guard let found = messages.read(url.path, reach: index % 4 == 3 ? .near : .far) else { return XCTFail("not opened") }
            if found.isSettled { XCTAssertEqual(found.messages.ownPrompt?.text, "Far") } else { XCTAssertEqual(index % 4, 3) }
        }
        XCTAssertLessThan(messages.bytesRead, b.byteCount + (1 << 20))
    }

    /// Grown by random pieces, read near, far and cut short in between: always what a reader
    /// that sees the file for the first time finds.
    func testAGrowingFileReadsLikeANewOne() throws {
        var b = TranscriptBuilder()
        var random = SystemRandomNumberGenerator()
        for turn in 0..<60 {
            switch Int.random(in: 0..<6, using: &random) {
            case 0: b.prompt("Prompt \(turn)", at: turn)
            case 1: b.typedAhead("Ahead \(turn)", at: turn)
            case 2: b.queue("enqueue", "Waiting \(turn)", at: turn)
            case 3: b.queuedPeerMessage("Peer \(turn)", from: "atlas", at: turn)
            case 4: b.work(bytes: 60_000, at: turn)
            default: b.reply("Reply \(turn)", at: turn)
            }
        }
        let whole = Data(b.text.utf8)
        let url = file()
        XCTAssertTrue(FileManager.default.createFile(atPath: url.path, contents: nil))
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        var at = 0
        while at < whole.count {
            let next = min(whole.count, at + Int.random(in: 1...120_000, using: &random))
            try handle.write(contentsOf: whole[at..<next])
            at = next
            if Bool.random(using: &random) { _ = read(url, reach: .near) }
            if Bool.random(using: &random) {
                var left = Int.random(in: 0...2, using: &random)
                _ = messages.read(url.path, prompts: 5, reach: .far, isCancelled: { left -= 1; return left < 0 })
            }
            let card = read(url)
            let new = try XCTUnwrap(TranscriptMessages().read(url.path, reach: .far))
            XCTAssertEqual(card.messages.ownPrompt, new.messages.ownPrompt)
            XCTAssertEqual(card.messages.reply, new.messages.reply)
            XCTAssertEqual(read(url, prompts: 5), TranscriptMessages().read(url.path, prompts: 5, reach: .far))
        }
    }

    // MARK: - ClaudeService

    /// A list is there at once, with what the end says; settled, it is right, and stays so.
    func testAListSettles() async throws {
        let cwd = "/work/settles"
        let dir = root.appendingPathComponent("projects/" + ClaudeService.mangle(cwd))
        var b = TranscriptBuilder(cwd: cwd)
        b.prompt("Recorded", at: 0)
        b.typedAhead("Typed while Claude worked", at: 1)
        b.work(bytes: 500_000, at: 2)
        let url = dir.appendingPathComponent("s.jsonl")
        try b.write(to: url)
        let service = ClaudeService()
        let account = AccountConfig(name: "demo", configDir: root.path)
        func listed() -> SessionPreview? {
            service.recentSessions(underRoots: [cwd], accounts: [account], limit: 5).first?.preview
        }
        let first = try XCTUnwrap(listed())
        XCTAssertEqual(first.prompt, "Recorded")
        XCTAssertFalse(first.isSettled)

        let anySettled = await service.settlePreviews(ofTranscriptsAt: [url.path])
        XCTAssertTrue(anySettled)
        XCTAssertEqual(listed()?.prompt, "Typed while Claude worked")
        let again = await service.settlePreviews(ofTranscriptsAt: [url.path])
        XCTAssertTrue(again, "whoever searched it: a list that shows it unsettled is behind")
        let none = await service.settlePreviews(ofTranscriptsAt: [])
        XCTAssertFalse(none)

        try append(replyLine("Done"), to: url)
        let grown = try XCTUnwrap(listed())
        XCTAssertEqual(grown.prompt, "Typed while Claude worked")
        XCTAssertEqual(grown.reply, "Done")
        XCTAssertTrue(grown.isSettled)
        XCTAssertEqual(service.messages(ofTranscriptAt: url.path).all.map(\.text), ["Done", "Typed while Claude worked", "Recorded"])
        XCTAssertEqual(ClaudeService().sessions(for: cwd, account: account).first?.preview?.prompt, "Typed while Claude worked",
                       "a folder's own sessions are searched as they are listed: they are not listed again")
    }

    /// A last line longer than the end that is looked at: nothing is known at once, and that is
    /// not the same as nothing being there.
    func testALastLineLongerThanTheEndIsSearchedToo() async throws {
        let cwd = "/work/long"
        let url = root.appendingPathComponent("projects/" + ClaudeService.mangle(cwd) + "/s.jsonl")
        var b = TranscriptBuilder(cwd: cwd)
        b.stampsMetadata = false
        b.prompt("Newest", at: 0)
        b.reply("Answer", at: 1)
        b.toolResult(bytes: TranscriptTail.maxWindow + 100, at: 2)
        try b.write(to: url)
        let service = ClaudeService()
        func listed() -> SessionPreview? {
            service.recentSessions(underRoots: [cwd], accounts: [AccountConfig(name: "demo", configDir: root.path)], limit: 5)
                .first?.preview
        }
        XCTAssertEqual(listed()?.isSettled, false)
        let isSettled = await service.settlePreviews(ofTranscriptsAt: [url.path])
        XCTAssertTrue(isSettled)
        XCTAssertEqual([listed()?.prompt, listed()?.reply], ["Newest", "Answer"])
    }
}
