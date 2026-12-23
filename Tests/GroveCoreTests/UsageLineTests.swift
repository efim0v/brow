// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import XCTest
@testable import GroveCore

/// One line of a transcript, read in place.
final class UsageLineTests: XCTestCase {
    private func read<T>(_ text: String, needsTime: Bool = false, _ body: (UsageLine?) throws -> T) rethrows -> T {
        try Array(text.utf8).withUnsafeBufferPointer { try body(UsageLine($0, needsTime: needsTime)) }
    }

    func testAReplySaysWhatItUsed() throws {
        let text = UsageWorld.reply("msg_1", written: 120, input: 3, created: 40, cached: 9_000, stop: "end_turn")
        try read(text) { line in
            let line = try XCTUnwrap(line)
            XCTAssertEqual(line.kind, .reply)
            XCTAssertEqual(line.tokens, TokenCount(written: 120, newInput: 43, cacheRead: 9_000))
            XCTAssertEqual(line.model.map { String(decoding: $0, as: UTF8.self) }, "claude-opus-5-5")
            XCTAssertEqual(line.time, UsageWorld.noon.timeIntervalSince1970)
            XCTAssertTrue(line.endsTurn)
            XCTAssertFalse(line.isSidechain)
        }
    }

    /// A tool's input may hold any name a record does, `usage` too.
    func testNamesInsideAToolsInputAreNotTheRecords() throws {
        let trap: [[String: Any]] = [["type": "tool_use", "id": "toolu_1", "name": "Write", "input": [
            "usage": ["output_tokens": 999_999, "input_tokens": 999_999], "id": "msg_other", "model": "other",
            "type": "user", "timestamp": "1999-01-01T00:00:00Z", "text": #"{"usage":{"output_tokens":5}} \"#,
        ] as [String: Any]]]
        try read(UsageWorld.reply("msg_1", written: 7, content: trap)) { line in
            let line = try XCTUnwrap(line)
            XCTAssertEqual(line.tokens.written, 7)
            XCTAssertEqual(line.message, Array("msg_1".utf8).withUnsafeBufferPointer { $0.hashed })
            XCTAssertEqual(line.time, UsageWorld.noon.timeIntervalSince1970)
        }
    }

    func testTheOrderOfNamesAndWhiteSpaceDoNotMatter() throws {
        let text = """
         { "timestamp" : "2026-09-15T12:00:00Z" , "message" : { "usage" : { "output_tokens" : 5 , "input_tokens" : null } , \
        "content" : [ ] , "id" : "msg_9" } , "type" : "assistant" }\u{20}\r
        """
        try read(text) { line in
            let line = try XCTUnwrap(line)
            XCTAssertEqual(line.kind, .reply)
            XCTAssertEqual(line.tokens, TokenCount(written: 5))
            XCTAssertNil(line.model)
        }
    }

    func testADamagedLineIsNoLine() {
        let whole = UsageWorld.reply("msg_1", written: 120)
        for length in stride(from: 1, to: whole.utf8.count, by: 7) {
            read(String(whole.prefix(length))) { XCTAssertNil($0, "cut at \(length)") }
        }
        // Cut in the middle, the next record written right behind it.
        read(String(whole.prefix(60)) + whole) { XCTAssertNil($0) }
        for text in ["", "\0\0\0\0", "null", "[]", "17", "}", "{\"type\"", "{\"type\":}", "not json"] {
            read(text) { XCTAssertNil($0, text) }
        }
        read("{}") { XCTAssertEqual($0?.kind, .other) }
    }

    func testOtherRecordsAreLeftAlone() {
        read(#"{"type":"some-new-record","message":{"usage":{"output_tokens":5}}}"#) { XCTAssertEqual($0?.kind, .other) }
        read(#"{"type":["assistant"],"message":"text"}"#) { XCTAssertEqual($0?.kind, .other) }
        read(UsageWorld.compaction()) { XCTAssertEqual($0?.kind, .compaction) }
        read(UsageWorld.derived(UsageWorld.id(1), from: [])) { XCTAssertEqual($0?.kind, .lineage) }
        // The name that says it cannot matter comes first: what follows is read only for the time.
        let prompt = #"{"type":"user","message":{"content":"sort the harbor list"},"timestamp":"2026-09-15T12:00:00.000Z"}"#
        read(prompt) { XCTAssertNil($0?.time) }
        read(prompt, needsTime: true) { XCTAssertEqual($0?.time, UsageWorld.noon.timeIntervalSince1970) }
    }

    func testAReplyWithoutUsageSaysSo() {
        read(#"{"type":"assistant","message":{"id":"msg_1","usage":"none"}}"#) { XCTAssertEqual($0?.hasUsage, false) }
        read(#"{"type":"assistant","message":{"id":"msg_1","usage":{"tokens":{"out":5}}}}"#) { XCTAssertEqual($0?.hasUsage, false) }
        // Any of the four that is missing, or not a number, makes the sum a wrong one.
        let whole = UsageWorld.reply("msg_1", written: 5, input: 6, created: 7, cached: 8)
        read(whole) { XCTAssertEqual($0?.hasUsage, true) }
        for name in ["input_tokens", "output_tokens", "cache_creation_input_tokens", "cache_read_input_tokens"] {
            read(whole.replacingOccurrences(of: "\"\(name)\":", with: "\"new_\(name)\":")) { XCTAssertEqual($0?.hasUsage, false, name) }
        }
        read(whole.replacingOccurrences(of: #""output_tokens":5,"#, with: #""output_tokens":{"text":5},"#)) { XCTAssertEqual($0?.hasUsage, false) }
        read(whole.replacingOccurrences(of: #""cache_read_input_tokens":8"#, with: #""cache_read_input_tokens":null"#)) {
            XCTAssertEqual($0?.hasUsage, true)
            XCTAssertEqual($0?.tokens, TokenCount(written: 5, newInput: 13))
        }
        read(whole.replacingOccurrences(of: #""input_tokens":6"#, with: #""input_tokens":99999999999999999999999"#)) {
            XCTAssertEqual($0?.hasUsage, true)
        }
    }
}
