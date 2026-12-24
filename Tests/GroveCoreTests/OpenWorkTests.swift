// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import XCTest
@testable import GroveCore

/// What a session waits for while its turn is over. Overlooked, it stays silent after a move.
final class OpenWorkTests: XCTestCase {
    private var root: URL!
    private var path: String { root.appendingPathComponent("A.jsonl").path }
    private let start = Date(timeIntervalSince1970: 1_792_000_000)

    override func setUpWithError() throws {
        root = try Fixture.tempDir("open-work")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("A/subagents"), withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: root) }

    private func time(_ seconds: Double) -> String { start.addingTimeInterval(seconds).formatted(.iso8601) }

    private func read(_ lines: String..., until end: Double? = nil) throws -> OpenWork {
        try Data((lines.joined(separator: "\n") + "\n").utf8).write(to: URL(fileURLWithPath: path))
        return OpenWork.read(transcript: path, since: start, until: end.map { start.addingTimeInterval($0) } ?? .distantFuture)
    }

    private func call(_ name: String, _ id: String, at seconds: Double) -> String {
        #"{"type":"assistant","timestamp":"\#(time(seconds))","message":{"role":"assistant","content":[{"type":"tool_use","id":"\#(id)","name":"\#(name)","input":{}}]}}"#
    }
    private func result(_ id: String, _ text: String, at seconds: Double) -> String {
        #"{"type":"user","timestamp":"\#(time(seconds))","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"\#(id)","content":[{"type":"text","text":"\#(text)"}]}]}}"#
    }
    private func notice(task: String, call: String, at seconds: Double) -> String {
        #"{"type":"user","timestamp":"\#(time(seconds))","origin":{"kind":"task-notification"},"message":{"role":"user","content":"<task-notification>\n<task-id>\#(task)</task-id>\n<tool-use-id>\#(call)</tool-use-id>\n</task-notification>"}}"#
    }

    private func agent(_ id: String, _ what: String, parent: String? = nil, last: String, stop: String? = nil, at seconds: Double,
                       finished: Bool = false) throws {
        var meta: [String: Any] = ["description": what]
        if let parent { meta["parentAgentId"] = parent }
        if finished { meta["finished"] = true }
        let file = root.appendingPathComponent("A/subagents/agent-\(id)")
        try JSONSerialization.data(withJSONObject: meta).write(to: file.appendingPathExtension("meta.json"))
        let reason = stop.map { #","stop_reason":"\#($0)""# } ?? ""
        let line = #"{"type":"\#(last)","isSidechain":true,"timestamp":"\#(time(seconds))","message":{"role":"\#(last)","content":[{"type":"text","text":"Aye"}]\#(reason)}}"#
        try Data((line + "\n").utf8).write(to: file.appendingPathExtension("jsonl"))
        try FileManager.default.setAttributes([.modificationDate: start.addingTimeInterval(seconds)], ofItemAtPath: file.path + ".jsonl")
    }

    func testAgentsStoppedInTheMiddleAreFoundAndTheOthersAreNot() throws {
        try agent("a1", "Paint the hull", last: "user", at: 10)
        try agent("a2", "Mix the paint", parent: "a1", last: "assistant", stop: "tool_use", at: 11)
        try agent("a3", "Done", last: "assistant", stop: "end_turn", at: 12)
        try agent("a4", "Marked as done", last: "user", at: 12, finished: true)
        try agent("a5", "From a process before this one", last: "user", at: -50)
        try agent("a6", "Killed by its session", last: "user", at: 12)
        let work = try read(notice(task: "a6", call: "t", at: 13))
        XCTAssertEqual(work.agents, [.init(id: "a1", what: "Paint the hull", parent: nil), .init(id: "a2", what: "Mix the paint", parent: "a1")])
        XCTAssertTrue(work.isWaitedFor)
    }

    /// Resumed since it was reported stopped; and reported stopped only as the session ended.
    func testANoticeCountsOnlyForWhatWasBeforeIt() throws {
        try agent("a1", "Resumed", last: "user", at: 20)
        XCTAssertEqual(try read(notice(task: "a1", call: "t", at: 13)).agents.map(\.id), ["a1"])
        XCTAssertEqual(try read(notice(task: "a1", call: "t", at: 30)).agents, [])
        XCTAssertEqual(try read(notice(task: "a1", call: "t", at: 30), until: 25).agents.map(\.id), ["a1"])
        // An agent's own last word may be that it was stopped with its session.
        let file = try FileHandle(forWritingTo: root.appendingPathComponent("A/subagents/agent-a1.jsonl"))
        try file.seekToEnd()
        try file.write(contentsOf: Data(#"{"type":"user","timestamp":"\#(time(40))","message":{"role":"user","content":"[Request interrupted by user]"}}"#.utf8))
        try file.close()
        XCTAssertEqual(try read("{}", until: 30).agents.map(\.id), ["a1"])
        XCTAssertEqual(try read("{}").agents, [])
    }

    func testAWorkflowIsWaitedForUntilItEndsOrIsStopped() throws {
        let asked = call("Workflow", "t1", at: 5)
        let taken = result("t1", "Workflow launched in background. Task ID: w1\\nRun ID: wf_1", at: 6)
        XCTAssertTrue(try read(asked, taken).hasWorkflows)
        XCTAssertTrue(try read(asked, taken).isWaitedFor)
        XCTAssertFalse(try read(asked, taken, notice(task: "w1", call: "t1", at: 9)).hasWorkflows)
        XCTAssertFalse(try read(asked, result("t1", "No such script.", at: 6)).hasWorkflows)
        let stop = #"{"type":"assistant","timestamp":"\#(time(9))","message":{"role":"assistant","content":[{"type":"tool_use","id":"t2","name":"TaskStop","input":{"task_id":"w1"}}]}}"#
        XCTAssertFalse(try read(asked, taken, stop).hasWorkflows)
    }

    func testALoopWaitsForItsWakeupUntilItComes() throws {
        XCTAssertTrue(try read(call("ScheduleWakeup", "t1", at: 5)).hasWakeup)
        let fired = #"{"type":"system","subtype":"scheduled_task_fire","timestamp":"\#(time(9))","content":"loop wakeup"}"#
        XCTAssertFalse(try read(call("ScheduleWakeup", "t1", at: 5), fired).hasWakeup)
        XCTAssertTrue(try read(fired, call("ScheduleWakeup", "t1", at: 10)).hasWakeup)
        XCTAssertFalse(try read(call("ScheduleWakeup", "t1", at: -5)).hasWakeup, "of a process before this one")
        // What was sent to the API is written down again, later and without a date.
        let sent = #"{"type":"api-request-blob","sessionId":"A","hash":"x","message":{"role":"assistant","content":[{"type":"tool_use","id":"t1","name":"ScheduleWakeup","input":{}}]}}"#
        XCTAssertFalse(try read(call("ScheduleWakeup", "t1", at: 5), fired, sent).hasWakeup)
        // The loop is over by its own word, which is a call of the same tool.
        let stop = call("ScheduleWakeup", "t2", at: 12).replacingOccurrences(of: #""input":{}"#, with: #""input":{"stop":true}"#)
        XCTAssertFalse(try read(call("ScheduleWakeup", "t1", at: 5), fired, call("ScheduleWakeup", "t1", at: 10), fired, stop).hasWakeup)
    }

    func testAnOpenWaitIsWaitedFor() throws {
        let asked = call("mcp__brow__wait", "t1", at: 5)
        let taken = result("t1", "Started server-side task w1. You will be notified.", at: 6)
        XCTAssertTrue(try read(asked, taken).hasWait)
        XCTAssertFalse(try read(asked, taken, notice(task: "w1", call: "t1", at: 9)).hasWait)
        XCTAssertFalse(try read(asked, result("t1", "That time has passed.", at: 6)).hasWait)
        XCTAssertFalse(try read(call("mcp__other__limits", "t1", at: 5), taken).hasWait)
        XCTAssertFalse(try read("{}").isWaitedFor)
    }

    func testAGoalStandsUntilItIsMet() throws {
        func goal(_ met: Bool) -> String { #"{"type":"attachment","timestamp":"\#(time(5))","attachment":{"type":"goal_status","met":\#(met),"condition":"all is painted"}}"# }
        XCTAssertEqual(try read(goal(false)).goal, "all is painted")
        XCTAssertNil(try read(goal(false), goal(true)).goal)
        XCTAssertFalse(try read(goal(false)).isWaitedFor, "a session with a goal goes on by itself while it can")
    }
}
