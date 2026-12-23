// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import XCTest
@testable import GroveCore

final class KnownRecordsTests: XCTestCase {
    private func unknown(_ lines: [String], beside: [String] = []) throws -> [String: Int] {
        let folder = try Fixture.tempDir("known")
        try Data((lines.joined(separator: "\n") + "\n").utf8).write(to: folder.appendingPathComponent("a.jsonl"))
        for name in beside { try FileManager.default.createDirectory(at: folder.appendingPathComponent("a/" + name), withIntermediateDirectories: true) }
        return KnownRecords.unknown(in: folder.path + "/a.jsonl")
    }

    func testWhatIsKnownIsNotNews() throws {
        XCTAssertEqual(try unknown([#"{"type":"user","message":{}}"#, #"{"parentUuid":null,"type":"assistant"}"#,
                                    #"{"type":"attachment","attachment":{"type":"goal_status"}}"#], beside: ["tool-results", "subagents"]), [:])
    }

    func testNewNamesAreCountedAndNothingElseOfThem() throws {
        let found = try unknown([#"{"type":"tide-table","water":"high at the red buoy"}"#, #"{"uuid":"1","type":"tide-table"}"#,
                                 #"{"type":"user","message":{"content":[{"type":"gull"}]}}"#,
                                 #"{"type":"attachment","attachment":{"type":"gull_count","gulls":["Anna"]}}"#], beside: ["charts", "My boat 2026.pdf"])
        XCTAssertEqual(found, ["record tide-table": 2, "attachment gull_count": 1, "file charts": 1, "file (another name)": 1])
        XCTAssertEqual(KnownRecords.words(for: found), "attachment gull_count, file (another name), file charts, record tide-table (2)")
    }

    /// "Failed since 2.1.360", and what nobody had looked for, out of the week's journals.
    func testWhatTheMovesOnFileSayTogether() {
        func journal(_ step: MoveJournal.Step, _ claude: String?, _ unknown: [String: Int]? = nil) -> MoveJournal {
            var journal = MoveJournal(id: UUID().uuidString, step: step, at: 0, times: [:], mover: .current, root: "a", oldSession: "a", newSession: "b",
                                      old: .current, from: "/pear", to: "/plum", cwd: "/harbor", transcript: "/pear/a.jsonl", place: nil, run: "r",
                                      wasWorking: false)
            (journal.claude, journal.unknown) = (claude, unknown)
            return journal
        }
        let good = journal(.moved, "2.1.359", ["record tide-table": 3, "file charts": 1])
        XCTAssertNil([good, journal(.lost, "2.1.358")].failing, "the last one went through")
        let bad = [journal(.starting, "2.1.361"), journal(.returned, "2.1.361"), journal(.lost, "2.1.360", ["record tide-table": 1]), good]
        XCTAssertEqual(bad.failing?.moves, 2, "one is still under way")
        XCTAssertEqual(bad.failing?.since, "2.1.360")
        XCTAssertEqual(bad.news, "file charts, record tide-table (3)")
        XCTAssertNil([journal(.moved, nil)].news)
    }

    /// The check that is run before a release has no lists of its own. It reads these out of the
    /// source, with this expression: whoever writes them in another way changes both.
    func testTheListsCanBeReadFromTheSource() throws {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/GroveCore/Services/KnownRecords.swift")
        let source = try String(contentsOf: file, encoding: .utf8)
        let lists = source.matches(of: #/static let (\w+) = words\("""([^"]*)"""\)/#).reduce(into: [String: Set<String>]()) {
            $0[String($1.output.1)] = Set($1.output.2.split(whereSeparator: \.isWhitespace).map(String.init))
        }
        XCTAssertEqual(lists, ["records": KnownRecords.records, "attachments": KnownRecords.attachments, "beside": KnownRecords.beside])
        XCTAssertEqual(source.firstMatch(of: #/static let asOf = "([\d.]+)"/#).map { String($0.output.1) }, KnownRecords.asOf)
        XCTAssertTrue(KnownRecords.records.contains("file-history-snapshot"))
    }
}
