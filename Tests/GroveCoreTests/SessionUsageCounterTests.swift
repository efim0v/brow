// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import XCTest
@testable import GroveCore

/// What a conversation has used, over made-up transcripts with every way Claude Code repeats,
/// copies, cuts and rewrites them.
final class SessionUsageCounterTests: XCTestCase {
    private var world: UsageWorld!
    private let session = UsageWorld.id(1)
    private let noon = UsageWorld.noon
    private let hour: TimeInterval = 3600
    private let day: TimeInterval = 86_400

    override func setUpWithError() throws { world = try UsageWorld() }
    override func tearDown() { world = nil }

    private func count(_ session: String? = nil, counter: SessionUsageCounter? = nil, runningSince: Date? = nil,
                       now: Date = UsageWorld.noon, calendar: Calendar = UsageWorld.utc) async throws -> SessionUsage {
        let early = Outlines()
        let usage = try await (counter ?? world.counter(session ?? self.session))
            .count(runningSince: runningSince, now: now, calendar: calendar, outline: early.add)
        // Whatever the files are like, what is said before the count is what the count says.
        if usage.isTrustworthy {
            var said = try XCTUnwrap(early.all.last), counted = usage.outline
            said.subagents.working = Self.withoutTokens(said.subagents.working)
            counted.subagents.working = Self.withoutTokens(counted.subagents.working)
            // It looks at the edges of a file only, and says nothing of what is not there.
            if said.startedAt == nil { counted.startedAt = nil }
            XCTAssertEqual(said, counted)
        }
        return usage
    }

    private static func withoutTokens(_ agents: [WorkingSubagent]) -> [WorkingSubagent] {
        agents.map {
            WorkingSubagent(id: $0.id, description: $0.description, model: $0.model, startedAt: $0.startedAt, tokens: TokenCount(),
                            startedByWorkflow: $0.startedByWorkflow)
        }
    }

    // MARK: - a message counts once

    func testAMessageWithSeveralRecordsCountsOnce() async throws {
        try world.write([
            UsageWorld.prompt("tidy the pier list"),
            UsageWorld.reply("msg_1", written: 100, input: 2, created: 50, cached: 1_000),
            UsageWorld.reply("msg_1", written: 100, input: 2, created: 50, cached: 1_000),
            UsageWorld.prompt("a tool's result"),
            UsageWorld.reply("msg_1", written: 100, input: 2, created: 50, cached: 1_000),
            UsageWorld.reply("msg_2", written: 10, input: 1, cached: 1_100),
        ], to: world.transcript(session))
        let usage = try await count()
        XCTAssertEqual(usage.all.total, TokenCount(written: 110, newInput: 53, cacheRead: 2_100))
        XCTAssertEqual(usage.today, usage.all)
        XCTAssertEqual(usage.sevenDays, usage.all)
        XCTAssertEqual(usage.contextTokens, 1_101)
        XCTAssertEqual(usage.startedAt, noon)
        XCTAssertTrue(usage.isTrustworthy)
    }

    /// Claude Code 2.1.2xx wrote a message's first blocks before it knew the final number.
    func testARecordWrittenWhileClaudeWasWritingCountsForWhatTheMessageCameTo() async throws {
        let lines = [3, 3, 700].map { UsageWorld.reply("msg_1", written: $0, input: 5) }
        try world.write([lines[0]], to: world.transcript(session))
        let counter = world.counter(session)
        var usage = try await count(counter: counter)
        XCTAssertEqual(usage.all.total, TokenCount(written: 3, newInput: 5))
        // The rest of the message comes after the count.
        try world.append(lines[1] + "\n" + lines[2] + "\n", to: world.transcript(session))
        usage = try await count(counter: counter)
        XCTAssertEqual(usage.all.total, TokenCount(written: 700, newInput: 5))
    }

    /// A message that is written over midnight belongs to the day it began.
    func testAMessageOverMidnightIsOneDays() async throws {
        let midnight = noon.addingTimeInterval(-12 * hour)
        try world.write([
            UsageWorld.reply("msg_1", written: 3, input: 5, at: midnight.addingTimeInterval(-5)),
            UsageWorld.reply("msg_1", written: 700, input: 5, at: midnight.addingTimeInterval(5)),
        ], to: world.transcript(session))
        let usage = try await count()
        XCTAssertEqual(usage.today.total, TokenCount())
        XCTAssertEqual(usage.sevenDays.total, TokenCount(written: 700, newInput: 5))
    }

    /// A subagent forked with the whole conversation starts with a copy of it; the message
    /// that started it is copied while Claude is still writing it, with a small number.
    func testAForkedSubagentsCopyOfTheConversationIsNotCountedAgain() async throws {
        let history0 = noon.addingTimeInterval(-hour)
        let history = [UsageWorld.reply("msg_1", written: 100, created: 400, at: history0), UsageWorld.reply("msg_2", written: 5_000, cached: 500)]
        try world.write(history, to: world.transcript(session))
        for number in 1...3 {
            try world.write([
                UsageWorld.reply("msg_1", written: 100, created: 400, at: history0, sidechain: true),
                UsageWorld.reply("msg_2", written: 8, cached: 500, at: noon.addingTimeInterval(20), sidechain: true),
                UsageWorld.reply("msg_1\(number)", written: 30, sidechain: true),
            ], to: world.agentStem(UsageWorld.agent(number), of: session) + ".jsonl")
        }
        // Started when its file was made, not when the copied messages were written.
        for number in 1...3 {
            let stem = world.agentStem(UsageWorld.agent(number), of: session)
            try world.stamp(stem + ".jsonl", born: noon.addingTimeInterval(Double(number)), written: noon.addingTimeInterval(20))
            try world.sidecar(stem, description: "Fork \(number)", fork: number != 3)
        }
        // Forked by a subagent, not by the session: the small number may be read first.
        try world.write([UsageWorld.reply("msg_9", written: 8)], to: world.agentStem(UsageWorld.agent(4), of: session) + ".jsonl")
        try world.write([UsageWorld.reply("msg_9", written: 900)], to: world.agentStem(UsageWorld.agent(5), of: session) + ".jsonl")
        let usage = try await count(runningSince: noon.addingTimeInterval(-60), now: noon.addingTimeInterval(30))
        XCTAssertEqual(usage.all.total, TokenCount(written: 5_100 + 90 + 900, newInput: 400, cacheRead: 500))
        XCTAssertEqual(usage.all.bySubagents, TokenCount(written: 90 + 900))
        XCTAssertEqual(usage.subagents.startedBySession, 5)
        let starts = usage.subagents.working.reduce(into: [:]) { $0[$1.description ?? ""] = $1.startedAt }
        XCTAssertEqual(starts["Fork 1"], noon.addingTimeInterval(1))
        XCTAssertEqual(starts["Fork 2"], noon.addingTimeInterval(2))
        XCTAssertEqual(starts["Fork 3"], history0, "not a fork: its file may have been moved")
    }

    // MARK: - days

    func testTodayAndSevenDaysFollowTheLocalCalendar() async throws {
        // One message an hour for ten days, each of one token.
        let hours = (0..<240).map { noon.addingTimeInterval(-Double($0) * hour) }.reversed()
        try world.write(hours.enumerated().map { UsageWorld.reply("msg_\($0.offset)", written: 1, at: $0.element) },
                        to: world.transcript(session))
        // Noon in London (UTC+1 in September), and what the clock says elsewhere at that moment.
        for (zone, today) in [("GMT", 13), ("Europe/London", 14), ("Asia/Kathmandu", 18), ("Pacific/Kiritimati", 3),
                              ("Pacific/Marquesas", 3), ("Pacific/Pago_Pago", 2)] {
            let usage = try await count(calendar: UsageWorld.calendar(zone))
            XCTAssertEqual(usage.today.total.written, today, zone)
            XCTAssertEqual(usage.sevenDays.total.written, today + 6 * 24, zone)
            XCTAssertEqual(usage.all.total.written, 240, zone)
        }
    }

    /// Counted in one time zone, asked in another one: nothing is read again for it.
    func testAChangeOfTimeZoneNeedsNoReading() async throws {
        try world.write([
            UsageWorld.reply("msg_1", written: 1, at: noon.addingTimeInterval(-13 * hour)),     // 23:00 the day before
            UsageWorld.reply("msg_2", written: 10, at: noon),
        ], to: world.transcript(session))
        let counter = world.counter(session)
        let there = try await count(counter: counter)
        XCTAssertEqual(there.today.total.written, 10)
        let read = counter.bytesRead
        let here = try await count(counter: counter, calendar: UsageWorld.calendar("Asia/Tokyo"))
        XCTAssertEqual(here.today.total.written, 11, "08:00 in Tokyo")
        XCTAssertEqual(counter.bytesRead, read)
        // The next day the numbers move on without a new message.
        let later = try await count(counter: counter, now: noon.addingTimeInterval(day))
        XCTAssertEqual(later.today.total.written, 0)
        XCTAssertEqual(later.sevenDays.total.written, 11)
        let muchLater = try await count(counter: counter, now: noon.addingTimeInterval(30 * day))
        XCTAssertEqual(muchLater.sevenDays.total.written, 0)
        XCTAssertEqual(muchLater.all.total.written, 11)
        // The clock is set back: the days that were put together are read again.
        let back = try await count(counter: counter)
        XCTAssertEqual(back.today.total.written, 10)
        XCTAssertEqual(back.sevenDays.total.written, 11)
    }

    func testAWeekWithAClockChangeHasSevenDays() async throws {
        let berlin = UsageWorld.calendar("Europe/Berlin")
        let now = berlin.date(from: DateComponents(year: 2026, month: 10, day: 27, hour: 9))!   // two days after it
        let start = berlin.date(from: DateComponents(year: 2026, month: 10, day: 21))!
        try world.write([
            UsageWorld.reply("msg_1", written: 1, at: start.addingTimeInterval(-60)),
            UsageWorld.reply("msg_2", written: 10, at: start.addingTimeInterval(60)),
        ], to: world.transcript(session))
        let usage = try await count(now: now, calendar: berlin)
        XCTAssertEqual(usage.sevenDays.total.written, 10)
    }

    // MARK: - models, subagents, context

    func testTheSharesByModelAndBySubagents() async throws {
        try world.write([
            UsageWorld.reply("msg_1", written: 60, input: 10, at: noon.addingTimeInterval(-day)),
            UsageWorld.reply("msg_2", written: 0, model: "<synthetic>"),
        ], to: world.transcript(session))
        try world.write([UsageWorld.reply("msg_3", written: 40, cached: 7, model: "claude-haiku-5-5", sidechain: true)],
                        to: world.agentStem(UsageWorld.agent(1), of: session) + ".jsonl")
        try world.write([UsageWorld.reply("msg_4", written: 100, model: "claude-haiku-5-5", sidechain: true)],
                        to: world.agentStem(UsageWorld.agent(2), of: session, workflow: "wf_1") + ".jsonl")
        let usage = try await count()
        XCTAssertEqual(usage.all.models.map(\.id), ["claude-haiku-5-5", "claude-opus-5-5"])
        XCTAssertEqual(usage.all.models.map(\.share), [0.7, 0.3])
        XCTAssertEqual(usage.all.bySubagents, TokenCount(written: 140, cacheRead: 7))
        XCTAssertEqual(usage.today.models.map(\.id), ["claude-haiku-5-5"])
        XCTAssertEqual(usage.today.total.written, 140)
        XCTAssertEqual(usage.contextTokens, 10, "an error Claude Code wrote itself has no context")
    }

    /// Before subagents had files of their own they wrote into the session's.
    func testOldSubagentsInTheSessionsOwnFile() async throws {
        try world.write([
            UsageWorld.reply("msg_1", written: 10, input: 100),
            UsageWorld.reply("msg_2", written: 5, input: 7, sidechain: true),
        ], to: world.transcript(session))
        let usage = try await count()
        XCTAssertEqual(usage.all.bySubagents, TokenCount(written: 5, newInput: 7))
        XCTAssertEqual(usage.contextTokens, 100)
    }

    func testStartedAndWorkingSubagents() async throws {
        let started = noon.addingTimeInterval(-hour)
        try world.write([UsageWorld.reply("msg_1", written: 10)], to: world.transcript(session))
        func agent(_ number: Int, _ name: String, workflow: String? = nil, wrote ago: TimeInterval, finished: Bool = false,
                   parent: Int? = nil, stop: String? = "tool_use", noted: TimeInterval? = nil) throws {
            let stem = world.agentStem(UsageWorld.agent(number), of: session, workflow: workflow)
            try world.write([
                UsageWorld.prompt("look into it", at: noon.addingTimeInterval(-ago - 300)),
                UsageWorld.reply("msg_a\(number)", written: number, input: 2, at: noon.addingTimeInterval(-ago - 200), sidechain: true, stop: stop),
            ], to: stem + ".jsonl", written: noon.addingTimeInterval(-ago))
            try world.sidecar(stem, description: name, finished: finished, parent: parent.map(UsageWorld.agent),
                              written: noon.addingTimeInterval(-(noted ?? ago)))
        }
        try agent(1, "Check the buoys", wrote: 100)
        try agent(2, "Count the ropes", wrote: 5, finished: true)
        try agent(3, "Paint the pier", wrote: 5, finished: true, noted: 600)                    // finished, then asked again
        try agent(4, "Left from before the restart", wrote: 2 * hour)
        try agent(5, "Gone without a word", wrote: 20 * 60)
        try agent(6, "Waits for its own", wrote: 25 * 60)
        try agent(7, "Its own", wrote: 3, parent: 6)
        try agent(8, "Said its last word", wrote: 300, stop: "end_turn")
        try agent(9, "Flow, first", workflow: "wf_1", wrote: 4)
        try agent(10, "Flow, done", workflow: "wf_1", wrote: 4)
        try agent(11, "Flow, failed", workflow: "wf_1", wrote: 4)
        try agent(12, "Another flow", workflow: "wf_2", wrote: 9 * hour)
        let folder = (world.agentStem(UsageWorld.agent(9), of: session, workflow: "wf_1") as NSString).deletingLastPathComponent
        try world.write([
            UsageWorld.json(["type": "launched"]),
            UsageWorld.json(["type": "started", "agentId": UsageWorld.agent(9)]),
            UsageWorld.json(["type": "result", "agentId": UsageWorld.agent(10), "result": "agentId \(UsageWorld.agent(9))"]),
            UsageWorld.json(["type": "failed", "agentId": UsageWorld.agent(11)]),
        ], to: folder + "/journal.jsonl")
        // One that has only just been started: a sidecar, no transcript.
        try world.sidecar(world.agentStem(UsageWorld.agent(13), of: session), description: "Just started")

        let usage = try await count(runningSince: started)
        XCTAssertEqual(usage.subagents.started, 13)
        XCTAssertEqual(usage.subagents.startedBySession, 9)
        XCTAssertEqual(usage.subagents.startedByWorkflows, 4)
        XCTAssertEqual(usage.subagents.workflows, 2)
        XCTAssertEqual(Set(usage.subagents.working.compactMap(\.description)),
                       ["Check the buoys", "Paint the pier", "Waits for its own", "Its own", "Flow, first"])
        let first = try XCTUnwrap(usage.subagents.working.first { $0.description == "Check the buoys" })
        XCTAssertEqual(first.id, UsageWorld.agent(1))
        XCTAssertEqual(first.model, "claude-opus-5-5")
        XCTAssertEqual(first.startedAt, noon.addingTimeInterval(-400))
        XCTAssertEqual(first.tokens, TokenCount(written: 1, newInput: 2))
        XCTAssertFalse(first.startedByWorkflow)
        XCTAssertEqual(usage.subagents.working.map(\.startedAt), usage.subagents.working.map(\.startedAt).sorted { $0! < $1! })

        let closed = try await count()
        XCTAssertEqual(closed.subagents.working, [], "no process, no work")
        XCTAssertEqual(closed.subagents.started, 13)
    }

    func testTheContextAfterACompactionIsNotKnownUntilTheNextReply() async throws {
        try world.write([UsageWorld.reply("msg_1", written: 1, input: 1, cached: 900_000), UsageWorld.compaction()],
                        to: world.transcript(session))
        let counter = world.counter(session)
        var usage = try await count(counter: counter)
        XCTAssertNil(usage.contextTokens)
        XCTAssertEqual(usage.all.total.cacheRead, 900_000, "what was used before it stays used")
        try world.append(UsageWorld.reply("msg_2", written: 1, created: 45_000) + "\n", to: world.transcript(session))
        usage = try await count(counter: counter)
        XCTAssertEqual(usage.contextTokens, 45_000)
    }

    // MARK: - a conversation over several sessions

    /// A move to another account: a new id, the old messages copied with their ids (of late
    /// with 0 for their tokens), the subagents' files copied beside it.
    func testAConversationMovedToAnotherAccountIsOne() async throws {
        let moved = UsageWorld.id(2), agent = UsageWorld.agent(1)
        let leaving = noon.addingTimeInterval(-hour)
        let agentLines = [UsageWorld.reply("msg_a", written: 40, at: noon.addingTimeInterval(-3 * hour), sidechain: true)]
        try world.write([
            UsageWorld.reply("msg_0", written: 500, at: noon.addingTimeInterval(-3 * day)),
            UsageWorld.reply("msg_1", written: 100, input: 30, at: noon.addingTimeInterval(-2 * hour)),
        ], to: world.transcript(session), born: noon.addingTimeInterval(-4 * day), written: leaving)
        try world.write(agentLines, to: world.agentStem(agent, of: session) + ".jsonl", written: leaving)

        let before = try await count()
        XCTAssertEqual(before.all.total.written, 640)

        try world.write([
            UsageWorld.derived(moved, from: [(session, "compact"), (session, "fork")]),
            UsageWorld.reply("msg_1", written: 0, at: noon.addingTimeInterval(-2 * hour)),
        ], to: world.transcript(moved, account: 1), born: leaving)
        try world.write(agentLines + [UsageWorld.reply("msg_b", written: 2, sidechain: true)],
                        to: world.agentStem(agent, of: moved, account: 1) + ".jsonl")

        for keeps in [true, false] {
            let counter = world.counter(moved, keeps: keeps)
            let usage = try await count(counter: counter)
            XCTAssertEqual(usage.all.total, TokenCount(written: 642, newInput: 30))
            XCTAssertEqual(usage.all.bySubagents.written, 42)
            XCTAssertEqual(usage.subagents.started, 1)
            XCTAssertEqual(usage.startedAt, noon.addingTimeInterval(-3 * day))
            XCTAssertEqual(usage.contextTokens, 30, "the copy has no reply of its own yet")
        }
    }

    /// The first count after a move goes on from the old session's: only the new files' ends
    /// are read.
    func testAMoveDoesNotReadTheOldFilesAgain() async throws {
        let moved = UsageWorld.id(2)
        let old = (0..<400).map { UsageWorld.reply("msg_\($0)", written: 1, at: noon.addingTimeInterval(-2 * hour)) }
        let stem = world.agentStem(UsageWorld.agent(1), of: session)
        try world.write(old, to: world.transcript(session), born: noon.addingTimeInterval(-3 * hour), written: noon.addingTimeInterval(-hour))
        try world.write(old.map { $0.replacingOccurrences(of: "msg_", with: "sub_") }, to: stem + ".jsonl")
        _ = try await count()

        let own = [UsageWorld.derived(moved, from: [(session, "fork")]), UsageWorld.reply("msg_new", written: 1_000)]
        try world.write(own, to: world.transcript(moved, account: 1), born: noon.addingTimeInterval(-hour / 2))
        let copy = world.agentStem(UsageWorld.agent(1), of: moved, account: 1) + ".jsonl"
        try FileManager.default.createDirectory(atPath: (copy as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try FileManager.default.copyItem(atPath: stem + ".jsonl", toPath: copy)
        try world.append(UsageWorld.reply("sub_new", written: 50) + "\n", to: copy)
        try world.stamp(copy, written: noon)

        let counter = world.counter(moved)
        let usage = try await count(counter: counter)
        XCTAssertEqual(usage.all.total.written, 1_850)
        XCTAssertEqual(usage.all.bySubagents.written, 450)
        XCTAssertLessThan(counter.bytesRead, 4_000)
    }

    /// Both go on after a `/branch`: what the first session does then is not the second's.
    func testWhatAnEarlierSessionDidAfterTheCopyIsNotCounted() async throws {
        let branch = UsageWorld.id(2)
        try world.write([
            UsageWorld.reply("msg_1", written: 100, at: noon.addingTimeInterval(-3 * hour)),
            UsageWorld.reply("msg_2", written: 7_000, at: noon.addingTimeInterval(-hour)),
        ], to: world.transcript(session), born: noon.addingTimeInterval(-4 * hour))
        try world.write([UsageWorld.reply("msg_a", written: 9_000, at: noon.addingTimeInterval(-hour), sidechain: true)],
                        to: world.agentStem(UsageWorld.agent(1), of: session) + ".jsonl")
        // And one forked then, whose copy of the conversation begins long before.
        let fork = world.agentStem(UsageWorld.agent(2), of: session)
        try world.write([
            UsageWorld.reply("msg_1", written: 100, at: noon.addingTimeInterval(-3 * hour), sidechain: true),
            UsageWorld.reply("msg_f", written: 800, at: noon.addingTimeInterval(-hour), sidechain: true),
        ], to: fork + ".jsonl", born: noon.addingTimeInterval(-hour - 60))
        try world.sidecar(fork, description: "A fork", fork: true)
        _ = try await count()
        try world.write([
            UsageWorld.reply("msg_1", written: 100, at: noon.addingTimeInterval(-3 * hour)),
            UsageWorld.derived(branch, from: [(session, "branch")]),
            UsageWorld.reply("msg_3", written: 5),
        ], to: world.transcript(branch), born: noon.addingTimeInterval(-2 * hour))
        let usage = try await count(branch)
        XCTAssertEqual(usage.all.total.written, 105)
        XCTAssertEqual(usage.subagents.started, 0)
        let first = try await count()
        XCTAssertEqual(first.all.total.written, 16_900, "the first session is not touched by it")
    }

    /// The first session goes on and is compacted: the branch still knows what it was given.
    func testACompactionAfterTheCopyIsTheEarlierSessionsOwn() async throws {
        let branch = UsageWorld.id(2)
        let old = UsageWorld.reply("msg_1", written: 100, input: 5_000, at: noon.addingTimeInterval(-3 * hour))
        try world.write([old], to: world.transcript(session), born: noon.addingTimeInterval(-4 * hour))
        try world.write([UsageWorld.derived(branch, from: [(session, "branch")]), old.replacingOccurrences(of: "5000", with: "0")
            .replacingOccurrences(of: #""output_tokens":100"#, with: #""output_tokens":0"#)],
                        to: world.transcript(branch), born: noon.addingTimeInterval(-2 * hour))
        for keeps in [false, true] {
            let counter = world.counter(branch, keeps: keeps)
            var usage = try await count(counter: counter)
            XCTAssertEqual(usage.contextTokens, 5_000)
            try world.append(UsageWorld.compaction(at: noon.addingTimeInterval(-hour)) + "\n", to: world.transcript(session))
            usage = try await count(counter: counter)
            XCTAssertEqual(usage.contextTokens, 5_000)
            // The first session's own count, saved after its compaction, is not where to begin.
            let first = try await count()
            XCTAssertNil(first.contextTokens)
        }
        try FileManager.default.removeItem(at: world.state.appendingPathComponent(branch + ".usage"))
        let usage = try await count(branch)
        XCTAssertEqual(usage.contextTokens, 5_000)
    }

    // MARK: - one session in several places

    /// Claude Code links the transcript into the folder a session goes to work in, and leaves
    /// the subagents where they were.
    func testTheSubagentsBesideAnotherCopyOfTheTranscriptCount() async throws {
        let path = world.transcript(session), other = world.transcript(session, project: "-Users-demo-Code-pier")
        try world.write([UsageWorld.reply("msg_1", written: 10, input: 3)], to: path)
        try world.write([UsageWorld.reply("msg_a", written: 1_000, sidechain: true)],
                        to: world.agentStem(UsageWorld.agent(1), of: session) + ".jsonl")
        try world.write([UsageWorld.reply("msg_b", written: 500, sidechain: true)],
                        to: world.agentStem(UsageWorld.agent(2), of: session, workflow: "wf_1") + ".jsonl")
        try FileManager.default.createDirectory(atPath: (other as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try FileManager.default.linkItem(atPath: path, toPath: other)
        // The same folder under a second name, too.
        try FileManager.default.createSymbolicLink(atPath: world.accounts[1] + "/projects/-Users-demo-Code-quay",
                                                   withDestinationPath: (path as NSString).deletingLastPathComponent)
        let linked = world.counter(session, keeps: false)
        var usage = try await count(counter: linked)
        XCTAssertEqual(usage.all.total, TokenCount(written: 1_510, newInput: 3))
        XCTAssertEqual(usage.all.bySubagents.written, 1_500)
        XCTAssertEqual([usage.subagents.startedBySession, usage.subagents.startedByWorkflows], [1, 1])
        let whole = [path, world.agentStem(UsageWorld.agent(1), of: session) + ".jsonl",
                     world.agentStem(UsageWorld.agent(2), of: session, workflow: "wf_1") + ".jsonl"]
            .compactMap { SessionTranscripts.Stat(path: $0)?.size }.reduce(0, +)
        XCTAssertEqual(linked.bytesRead, whole, "another name of a file is not another file")

        // A copy now, and it goes on; so does work beside it.
        try FileManager.default.removeItem(atPath: other)
        try FileManager.default.copyItem(atPath: path, toPath: other)
        try world.append(UsageWorld.reply("msg_2", written: 5, input: 7) + "\n", to: other)
        try world.write([UsageWorld.reply("msg_c", written: 200, sidechain: true)],
                        to: (other as NSString).deletingPathExtension + "/subagents/agent-\(UsageWorld.agent(3)).jsonl")
        for counter in [world.counter(session, keeps: false), linked, world.counter(session)] {
            usage = try await count(counter: counter)
            XCTAssertEqual(usage.all.total, TokenCount(written: 1_715, newInput: 10))
            XCTAssertEqual(usage.all.bySubagents.written, 1_700)
            XCTAssertEqual(usage.subagents.started, 3)
            XCTAssertEqual(usage.contextTokens, 7)
        }
    }

    /// Moved under its own id: both places have everything, and then both go on.
    func testASessionInTwoAccountsThatBothGoOn() async throws {
        let agent = UsageWorld.agent(1)
        let lines = [UsageWorld.reply("msg_1", written: 10, input: 1, at: noon.addingTimeInterval(-hour))]
        let agentLines = [UsageWorld.reply("msg_a", written: 100, sidechain: true)]
        for account in 0...1 {
            try world.write(lines, to: world.transcript(session, account: account), written: noon.addingTimeInterval(Double(account)))
            try world.write(agentLines, to: world.agentStem(agent, of: session, account: account) + ".jsonl", written: noon)
        }
        let counter = world.counter(session)
        var usage = try await count(counter: counter)
        XCTAssertEqual(usage.all.total.written, 110)
        XCTAssertEqual(usage.subagents.started, 1)
        XCTAssertEqual(counter.bytesRead, [world.transcript(session), world.agentStem(agent, of: session) + ".jsonl"]
            .compactMap { SessionTranscripts.Stat(path: $0)?.size }.reduce(0, +), "what a move left behind is not read again")

        // The one written last has the context, whichever it is; every message counts.
        for (round, account) in [1, 0, 1].enumerated() {
            let at = noon.addingTimeInterval(Double(round + 1) * 60)
            try world.append(UsageWorld.reply("msg_\(round + 2)", written: 1, input: 20 + round, at: at) + "\n",
                             to: world.transcript(session, account: account))
            try world.stamp(world.transcript(session, account: account), written: at)
            try world.append(UsageWorld.reply("msg_a\(round)", written: 100, sidechain: true) + "\n",
                             to: world.agentStem(agent, of: session, account: account) + ".jsonl")
            try world.stamp(world.agentStem(agent, of: session, account: account) + ".jsonl", written: at)
            for asked in [counter, world.counter(session, keeps: false)] {
                usage = try await count(counter: asked)
                XCTAssertEqual(usage.all.total.written, 110 + 101 * (round + 1))
                XCTAssertEqual(usage.all.bySubagents.written, 200 + 100 * round)
                XCTAssertEqual(usage.contextTokens, 20 + round)
                XCTAssertEqual(usage.subagents.started, 1)
                XCTAssertEqual(usage.startedAt, noon.addingTimeInterval(-hour))
            }
        }
        let read = counter.bytesRead
        _ = try await count(counter: counter)
        XCTAssertEqual(counter.bytesRead, read, "each place is known by itself")
    }

    /// The copy written last does not have the beginning.
    func testACopyThatBeginsLater() async throws {
        try world.write([UsageWorld.reply("msg_1", written: 10, input: 1, at: noon.addingTimeInterval(-hour)),
                         UsageWorld.reply("msg_2", written: 20, input: 2, at: noon.addingTimeInterval(-60))],
                        to: world.transcript(session), written: noon.addingTimeInterval(-60))
        try world.write([UsageWorld.reply("msg_3", written: 40, input: 3)], to: world.transcript(session, account: 1), written: noon)
        let usage = try await count()
        XCTAssertEqual(usage.all.total, TokenCount(written: 70, newInput: 6))
        XCTAssertEqual(usage.startedAt, noon.addingTimeInterval(-hour))
        XCTAssertEqual(usage.contextTokens, 3)
    }

    /// Several moves, the first session's file long deleted; then a copy so new that only its
    /// copied messages say where they are from.
    func testALongChainWithAMissingSession() async throws {
        let ids = (1...4).map(UsageWorld.id)
        for (index, id) in ids.enumerated() where index > 0 {
            var lines = [UsageWorld.derived(id, from: ids[..<index].map { ($0, "fork") })]
            lines.append(UsageWorld.reply("msg_\(index)", written: 1 << index, at: noon.addingTimeInterval(Double(index - 5) * hour)))
            try world.write(lines, to: world.transcript(id, account: index % 2), born: noon.addingTimeInterval(Double(index - 5) * hour - 60))
        }
        var usage = try await count(ids[3])
        XCTAssertEqual(usage.all.total.written, 2 + 4 + 8)

        let last = UsageWorld.id(5)
        try world.write([UsageWorld.reply("msg_9", written: 100, more: ["forkedFrom": ["sessionId": ids[3], "messageUuid": "x"]])],
                        to: world.transcript(last), born: noon)
        for keeps in [true, false] {
            usage = try await count(counter: world.counter(last, keeps: keeps))
            XCTAssertEqual(usage.all.total.written, 14 + 100, "it names its parent, and that one the others")
        }
    }

    // MARK: - files that change, and files that are broken

    func testOnlyWhatWasAddedIsRead() async throws {
        let path = world.transcript(session)
        try world.write((0..<2_000).map { UsageWorld.reply("msg_\($0)", written: 1) }, to: path)
        let counter = world.counter(session)
        _ = try await count(counter: counter)
        let whole = counter.bytesRead
        XCTAssertEqual(whole, SessionTranscripts.Stat(path: path)?.size)
        let more = UsageWorld.reply("msg_new", written: 10) + "\n"
        try world.append(more, to: path)
        var usage = try await count(counter: counter)
        XCTAssertEqual(usage.all.total.written, 2_010)
        XCTAssertEqual(counter.bytesRead - whole, more.utf8.count)
        await counter.save()

        // The app starts anew: the count is on disk.
        let next = world.counter(session)
        usage = try await count(counter: next)
        XCTAssertEqual(usage.all.total.written, 2_010)
        XCTAssertEqual(next.bytesRead, 0)
        try world.append(more.replacingOccurrences(of: "msg_new", with: "msg_newer"), to: path)
        usage = try await count(counter: next)
        XCTAssertEqual(usage.all.total.written, 2_020)
        XCTAssertLessThan(next.bytesRead, 2 * more.utf8.count)
    }

    /// The file is read while Claude Code writes it: at any moment, any part of a line.
    func testAFileThatIsBeingWritten() async throws {
        let path = world.transcript(session)
        let text = (0..<6).map { UsageWorld.reply("msg_\($0)", written: 1 << $0, content: [["type": "text", "text": "crème, 港, \"quoted\" \\ and\nmore"]]) + "\n" }.joined()
        try world.write([], to: path)
        let counter = world.counter(session, keeps: false)
        let bytes = Array(text.utf8)
        var at = 0
        while at < bytes.count {
            let end = min(bytes.count, at + 97)
            try world.append(raw: Data(bytes[at..<end]), to: path)
            at = end
            let usage = try await count(counter: counter)
            let whole = bytes[..<at].filter { $0 == 0x0A }.count
            let written = usage.all.total.written
            XCTAssertTrue(written == (1 << whole) - 1 || written == (2 << whole) - 1, "\(written) after \(whole) lines")
        }
        let usage = try await count(counter: counter)
        XCTAssertEqual(usage.all.total.written, 63)
    }

    func testDamagedLinesAndUnknownRecordsAreSteppedOver() async throws {
        let whole = UsageWorld.reply("msg_1", written: 10)
        var data = Data((whole + "\n" + String(whole.prefix(80)) + "\n").utf8)
        data.append(Data(repeating: 0, count: 300))
        data.append(Data("\n\n\n{\"type\":\"brand-new\",\"message\":{\"usage\":{\"output_tokens\":7}}}\n".utf8))
        data.append(Data([0xFF, 0xFE, 0x22, 0x0A]))
        data.append(Data((UsageWorld.reply("msg_2", written: 100) + "\n").utf8))
        // The last line of a program that was killed: whole, but without its newline.
        data.append(Data(UsageWorld.reply("msg_3", written: 1_000).utf8))
        try world.write(raw: data, to: world.transcript(session))
        let usage = try await count()
        XCTAssertEqual(usage.all.total.written, 1_110)
        XCTAssertTrue(usage.isTrustworthy)
    }

    /// Longer than a piece, and longer than any line should be.
    func testVeryLongLines() async throws {
        let long = UsageWorld.reply("msg_1", written: 10, content: [["type": "text", "text": String(repeating: "wave \"n\" ", count: 500_000)]])
        var data = Data((long + "\n").utf8)
        data.append(Data(repeating: 0x61, count: TranscriptPieces.longestLine + 5_000_000))
        data.append(Data(("\n" + UsageWorld.reply("msg_2", written: 100) + "\n").utf8))
        try world.write(raw: data, to: world.transcript(session))
        let counter = world.counter(session)
        var usage = try await count(counter: counter)
        XCTAssertEqual(usage.all.total.written, 110)
        try world.append(UsageWorld.reply("msg_3", written: 1_000) + "\n", to: world.transcript(session))
        usage = try await count(counter: counter)
        XCTAssertEqual(usage.all.total.written, 1_110)
        XCTAssertEqual(counter.bytesRead, SessionTranscripts.Stat(path: world.transcript(session))?.size)
    }

    /// Claude Code rewrites a transcript now and then, shorter or longer: what it held was used.
    func testAFileThatIsWrittenAnew() async throws {
        let path = world.transcript(session)
        let lines = (0..<20).map { UsageWorld.reply("msg_\($0)", written: 1) }
        try world.write(lines, to: path)
        let counter = world.counter(session)
        _ = try await count(counter: counter)
        try world.write(Array(lines[15...]) + [UsageWorld.reply("msg_20", written: 100)], to: path)
        var usage = try await count(counter: counter)
        XCTAssertEqual(usage.all.total.written, 120)
        // Longer than before, with another beginning.
        try world.write([UsageWorld.prompt("a new first line")] + lines + [UsageWorld.reply("msg_21", written: 1_000)], to: path)
        usage = try await count(counter: counter)
        XCTAssertEqual(usage.all.total.written, 1_120)
        try FileManager.default.removeItem(atPath: path)
        do {
            _ = try await count(counter: counter)
            XCTFail("there is no such session")
        } catch let error as GroveError {
            guard case .io = error else { return XCTFail("\(error)") }
        }
    }

    /// Records whose usage is written another way: no numbers are better than wrong ones.
    func testAnUnknownShapeIsNotTrusted() async throws {
        func strange(_ range: Range<Int>) -> [String] {
            range.map { UsageWorld.json(["type": "assistant", "timestamp": UsageWorld.time(noon.addingTimeInterval(Double($0))),
                                         "message": ["id": "odd_\($0)", "usage": ["out": 5]]]) }
        }
        func good(_ range: Range<Int>) -> [String] {
            range.map { UsageWorld.reply("msg_\($0)", written: 1, at: noon.addingTimeInterval(Double($0))) }
        }
        var number = 10
        func trusts(_ lines: [String], subagent: [String] = []) async throws -> Bool {
            number += 1
            let id = UsageWorld.id(number)
            try world.write(lines, to: world.transcript(id))
            if !subagent.isEmpty { try world.write(subagent, to: world.agentStem(UsageWorld.agent(1), of: id) + ".jsonl") }
            let first = try await count(id).isTrustworthy
            let saved = try await count(id).isTrustworthy
            XCTAssertEqual(first, saved, "what is on disk says the same")
            return first
        }
        var answers = [try await trusts(strange(0..<50)), try await trusts(strange(0..<1)),
                       // The format changes late in a long conversation, whose files are read
                       // in any order.
                       try await trusts(good(0..<1_000) + strange(1_000..<1_006)),
                       try await trusts(good(0..<1_000), subagent: strange(1_000..<1_006)),
                       try await trusts(good(0..<1) + strange(2_000..<2_006), subagent: good(1..<1_000)),
                       // It changed and changed back.
                       try await trusts(good(0..<100) + strange(100..<150) + good(150..<250))]
        XCTAssertEqual(answers, Array(repeating: false, count: 6))
        answers = [try await trusts(good(0..<1)), try await trusts([UsageWorld.prompt("sort the buoys")]), try await trusts([]),
                   // A few odd ones are nothing.
                   try await trusts(good(0..<100) + strange(100..<105) + good(105..<200))]
        XCTAssertEqual(answers, Array(repeating: true, count: 4))
        let filler = [["type": "text", "text": String(repeating: "x", count: 1_100_000)]]
        let renamed = UsageWorld.reply("msg_1", written: 5, content: filler).replacingOccurrences(of: #""type":"assistant""#, with: #""type":"answer""#)
        let silent = try await trusts([renamed])
        XCTAssertFalse(silent, "a megabyte and no reply in it")
    }

    /// The change comes while the page is open, a few messages at a time.
    func testTrustEndsSoonAfterTheFormatChanges() async throws {
        let path = world.transcript(session)
        try world.write((0..<500).map { UsageWorld.reply("msg_\($0)", written: 1, at: noon.addingTimeInterval(Double($0))) }, to: path)
        let counter = world.counter(session)
        var trusted = 0
        for number in 500..<510 {
            if try await count(counter: counter).isTrustworthy { trusted += 1 }
            try world.append(UsageWorld.reply("msg_\(number)", written: 1, at: noon.addingTimeInterval(Double(number)))
                .replacingOccurrences(of: "cache_read_input_tokens", with: "cached_input_tokens") + "\n", to: path)
        }
        XCTAssertEqual(trusted, 6)
    }

    func testTheNewestRepliesAreTheNewestByTime() {
        let replies = (0..<200).map { (time: $0 * 7 % 200, isRead: $0 * 7 % 200 % 3 != 0) }
        var newest = UsageLedger.Newest(), halves = [UsageLedger.Newest(), UsageLedger.Newest()]
        for (index, reply) in replies.enumerated() {
            newest.add(at: reply.time, isRead: reply.isRead)
            halves[index % 2].add(at: reply.time, isRead: reply.isRead)
        }
        XCTAssertEqual(newest.times, Array(150..<200))
        XCTAssertEqual(newest.isRead, (150..<200).map { $0 % 3 != 0 })
        halves[0].add(halves[1])
        XCTAssertEqual(halves[0], newest, "file by file it comes to the same")
    }

    func testARecordWithoutATimeCountsInAllOnly() async throws {
        try world.write([#"{"type":"assistant","message":{"id":"msg_1","model":"claude-opus-5-5","usage":{"input_tokens":0,"cache_creation_input_tokens":null,"cache_read_input_tokens":0,"output_tokens":5}}}"#],
                        to: world.transcript(session))
        let usage = try await count()
        XCTAssertEqual(usage.all.total.written, 5)
        XCTAssertEqual(usage.sevenDays.total.written, 0)
        XCTAssertNil(usage.startedAt)
        XCTAssertFalse(usage.isTrustworthy, "today would be too low")
    }

    // MARK: - what is kept

    func testTheCountOnDiskIsTheUsersAloneAndHoldsNoText() async throws {
        let secret = "lighthouse keeper"
        try world.write([UsageWorld.prompt(secret), UsageWorld.reply("msg_1", written: 5, content: [["type": "text", "text": secret]])],
                        to: world.transcript(session))
        let stem = world.agentStem(UsageWorld.agent(1), of: session)
        try world.write([UsageWorld.reply("msg_2", written: 5)], to: stem + ".jsonl")
        try world.sidecar(stem, description: secret)
        _ = try await count(runningSince: noon.addingTimeInterval(-day))
        let names = try FileManager.default.contentsOfDirectory(atPath: world.state.path)
        XCTAssertEqual(names, [session + ".usage"])
        let file = world.state.appendingPathComponent(names[0])
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int, 0o600)
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: world.state.path)[.posixPermissions] as? Int, 0o700)
        let data = try Data(contentsOf: file)
        for text in ["lighthouse", "keeper", "harbor", "msg_1", world.root.lastPathComponent] {
            XCTAssertNil(data.range(of: Data(text.utf8)), text)
        }
    }

    func testADamagedCountIsMadeAnew() async throws {
        try world.write((0..<50).map { UsageWorld.reply("msg_\($0)", written: 1) }, to: world.transcript(session))
        _ = try await count()
        let file = world.state.appendingPathComponent(session + ".usage")
        let good = try Data(contentsOf: file)
        var bad = good
        bad[bad.count / 2] ^= 0x10
        for data in [bad, good.prefix(good.count - 9), Data(), Data(repeating: 7, count: 400)] {
            try data.write(to: file)
            let counter = world.counter(session)
            let usage = try await count(counter: counter)
            XCTAssertEqual(usage.all.total.written, 50)
            XCTAssertGreaterThan(counter.bytesRead, 0)
        }
    }

    func testCancellingStopsAndKeepsWhatWasRead() async throws {
        let path = world.transcript(session)
        let filler = [["type": "text", "text": String(repeating: "x", count: 20_000)]]
        try world.write((0..<1_500).map { UsageWorld.reply("msg_\($0)", written: 1, content: filler) }, to: path)
        let size = try XCTUnwrap(SessionTranscripts.Stat(path: path)).size
        let counter = world.counter(session)
        let gone = Task { try await self.count(counter: counter) }
        gone.cancel()
        do {
            _ = try await gone.value
            XCTFail("it was cancelled")
        } catch is CancellationError {}
        XCTAssertLessThan(counter.bytesRead, size)

        // Cancelled in the middle, from the first word about it.
        let box = TaskBox()
        let session = session, noon = noon
        let half = world.counter(session)
        box.task = Task {
            try await half.count(now: noon, calendar: UsageWorld.utc, outline: { _ in box.task?.cancel() })
        }
        _ = try? await box.task?.value
        let next = world.counter(session)
        let usage = try await count(counter: next)
        XCTAssertEqual(usage.all.total.written, 1_500)
        XCTAssertLessThanOrEqual(half.bytesRead + next.bytesRead, size, "nothing is read twice")
    }

    func testProgressGrowsToTheWhole() async throws {
        let filler = [["type": "text", "text": String(repeating: "x", count: 200_000)]]
        for number in 1...6 {
            try world.write((0..<100).map { UsageWorld.reply("msg_\(number)_\($0)", written: 1, content: filler) },
                            to: world.agentStem(UsageWorld.agent(number), of: session) + ".jsonl")
        }
        try world.write([UsageWorld.prompt("count them")], to: world.transcript(session))
        let seen = Seen(), counter = world.counter(session)
        counter.reportInterval = 0
        let usage = try await counter.count(now: noon, calendar: UsageWorld.utc) { seen.add($0) }
        XCTAssertEqual(usage.all.total.written, 600)
        XCTAssertEqual(seen.all.map(\.fraction).max(), 1)
        for progress in seen.all {
            XCTAssertGreaterThan(progress.bytesToRead, 100_000_000)
            XCTAssertLessThanOrEqual(progress.bytesRead, progress.bytesToRead)
        }
    }

    /// Everything but the tokens is said before a byte is counted, and a count that was stopped
    /// goes on from the share it had.
    func testWhatNeedsNoCountComesFirstAndAStoppedCountGoesOn() async throws {
        let filler = [["type": "text", "text": String(repeating: "x", count: 200_000)]]
        for number in 1...6 {
            let stem = world.agentStem(UsageWorld.agent(number), of: session)
            try world.write((0..<100).map { UsageWorld.reply("msg_\(number)_\($0)", written: 1, content: filler) }, to: stem + ".jsonl",
                            written: noon.addingTimeInterval(-5))
            try world.sidecar(stem, description: "Part \(number)", written: noon.addingTimeInterval(-900))
        }
        try world.write([UsageWorld.prompt("count them", at: noon.addingTimeInterval(-hour)), UsageWorld.reply("msg_0", written: 1, input: 7, cached: 400)],
                        to: world.transcript(session))
        let half = world.counter(session), early = Outlines(), box = TaskBox(), readBefore = Outlines.Number(), stopped = Seen()
        half.reportInterval = 0
        let session = session, noon = noon, hour = hour
        box.task = Task {
            try await half.count(runningSince: noon.addingTimeInterval(-hour), now: noon, calendar: UsageWorld.utc, progress: { progress in
                stopped.add(progress)
                if progress.fraction > 0.3 { box.task?.cancel() }
            }, outline: { outline in
                readBefore.value = half.bytesRead
                early.add(outline)
            })
        }
        _ = try? await box.task?.value
        let outline = try XCTUnwrap(early.all.first)
        XCTAssertEqual(readBefore.value, 0)
        XCTAssertEqual(outline.contextTokens, 407)
        XCTAssertEqual(outline.startedAt, noon.addingTimeInterval(-hour))
        XCTAssertEqual(outline.subagents.started, 6)
        XCTAssertEqual(Set(outline.subagents.working.compactMap(\.description)), Set((1...6).map { "Part \($0)" }))
        XCTAssertEqual(outline.subagents.working.first?.model, "claude-opus-5-5")

        let reached = try XCTUnwrap(stopped.all.map(\.fraction).max())
        XCTAssertLessThan(reached, 1, "it was stopped on the way")
        let next = Seen(), other = world.counter(session)
        other.reportInterval = 0
        _ = try await other.count(now: noon, calendar: UsageWorld.utc) { next.add($0) }
        let first = try XCTUnwrap(next.all.first)
        XCTAssertEqual(first.bytesToRead, stopped.all.last?.bytesToRead, "a share of the whole, not of what is left")
        XCTAssertGreaterThanOrEqual(first.fraction, 0.3, "it goes on from there")
    }

    func testAnIdIsNeverAPath() {
        let transcripts = SessionTranscripts(configDirs: world.accounts)
        for id in ["", "..", "../../secret", "a/b", "*"] { XCTAssertNil(transcripts.session(id)?.born, id) }
    }

    func testWhatIsASubagentsId() {
        for id in ["a0123456789abcdef", "areviewer-0123456789abcdef"] { XCTAssertTrue(SessionTranscripts.isAgentId(id), id) }
        for id in ["", "a", "a0123456789abcde", "b0123456789abcdef", "a-0123456789abcdef", "areviewer0123456789abcdef", "a0123456789ABCDEF"] {
            XCTAssertFalse(SessionTranscripts.isAgentId(id), id)
        }
    }
}

private final class TaskBox: @unchecked Sendable {
    var task: Task<SessionUsage, Error>?
}

private final class Outlines: @unchecked Sendable {
    final class Number: @unchecked Sendable { var value = -1 }
    private let lock = NSLock()
    private var values: [SessionOutline] = []
    @Sendable func add(_ value: SessionOutline) { lock.withLock { values.append(value) } }
    var all: [SessionOutline] { lock.withLock { values } }
}

private final class Seen: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [SessionUsageProgress] = []
    func add(_ value: SessionUsageProgress) { lock.withLock { values.append(value) } }
    var all: [SessionUsageProgress] { lock.withLock { values } }
}
