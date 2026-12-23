// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import XCTest
@testable import BrowKit

/// What the Agents section makes of a reading, before anything is drawn.
@MainActor
final class AgentsReadingTests: XCTestCase {
    private typealias M = MadeUpAgents
    private let now = MadeUpAgents.now
    private var box: SharedThing { M.evening.thing("test-box")! }

    // MARK: - Turns and blocks

    func testTurnsFollowEachOther() {
        XCTAssertEqual(box.turns(at: now), [M.at(19, 34), M.at(19, 44)])
        // Over time: the next one can start now at the earliest.
        XCTAssertEqual(box.turns(at: M.at(19, 50))?.first, M.at(19, 50))
        var kept = box
        kept.hold = .init(who: .you, purpose: "", from: now, until: nil)
        XCTAssertNil(kept.turns(at: now), "the user did not say how long")
    }

    func testTheStripShowsPastHoldAndLine() {
        let blocks = TimeBlock.blocks(of: box, at: now)
        XCTAssertEqual(blocks.map(\.kind), [.past, .held, .line, .line])
        XCTAssertEqual(blocks[1].to, blocks[2].from, accuracy: 0.0001)
        XCTAssertEqual(TimeScale(now: now).place(now), 0.25, accuracy: 0.0001)
        XCTAssertEqual(TimeBlock.blocks(of: M.evening.things[1], at: now).map(\.kind), [.soon], "four minutes left")
        XCTAssertEqual(TimeBlock.blocks(of: M.evening.things[2], at: now).last?.kind, .user)
    }

    func testARunOverItsTimeGrowsWithTheClock() {
        var thing = box
        thing.line = []
        thing.hold = .init(who: .terminal, purpose: "deploy", from: M.at(18, 40), until: M.at(19, 0), isCommand: true)
        XCTAssertEqual(AgentsWords.trailing(thing, at: now).text, "still running")
        XCTAssertEqual(TimeBlock.blocks(of: thing, at: now).last!.to, 0.25, accuracy: 0.0001)
    }

    /// The next in line becomes the one that has it, and that one past: the same two blocks.
    func testBlocksStayTheSameThroughAHandover() {
        let before = AgentsReading(things: [box])
        var after = before
        AgentsChange.free("test-box", box.hold!).apply(to: &after, at: now)
        after = after.following(before)
        let thing = after.things[0]
        XCTAssertEqual(thing.hold?.who, .session(M.media))
        XCTAssertEqual(thing.hold?.state, .offered)
        XCTAssertEqual(thing.hold?.block, box.line[0].block)
        XCTAssertEqual(thing.past[0].block, box.hold?.block)
        // It takes what it was offered: still the same block.
        var taken = after
        taken.things[0].hold = .init(who: .session(M.media), purpose: "check the upload", from: now.addingTimeInterval(9), until: now.addingTimeInterval(609))
        taken = taken.following(after)
        XCTAssertEqual(taken.things[0].hold?.block, box.line[0].block)
        XCTAssertEqual(taken.following(taken), taken)
        for reading in [after, taken] {
            let ids = TimeBlock.blocks(of: reading.things[0], at: now).map(\.id)
            XCTAssertEqual(Set(ids).count, ids.count)
        }
    }

    func testMarksAreHalfHoursWithRoom() {
        XCTAssertEqual(TimeScale(now: now).marks, [M.at(19, 30), M.at(20, 0), M.at(20, 30), M.at(21, 0)])
        XCTAssertEqual(TimeScale(now: M.at(19, 16)).marks.first, M.at(19, 0))
    }

    // MARK: - Changes

    func testAChangeAboutAnOlderHoldDoesNothing() {
        var reading = M.evening
        reading.things[0].hold = .init(who: .session(M.media), purpose: "check", from: now, until: M.at(19, 20))
        let same = reading
        AgentsChange.free("test-box", box.hold!).apply(to: &reading, at: now)
        AgentsChange.give("test-box", box.hold, to: M.sync).apply(to: &reading, at: now)
        XCTAssertEqual(reading, same)
    }

    func testGivingTakesTheSessionOutOfTheLine() {
        var reading = M.evening
        AgentsChange.give("test-box", box.hold, to: M.sync).apply(to: &reading, at: now)
        let thing = reading.things[0]
        XCTAssertEqual(thing.hold?.who, .session(M.sync))
        XCTAssertEqual(thing.hold?.minutes, 30)
        XCTAssertEqual(thing.line.map(\.who), [.session(M.media)])
        XCTAssertEqual(AgentsWords.leftover(thing, at: now)?.who, .session(M.checkout))
        AgentsChange.keep("test-box", thing.hold).apply(to: &reading, at: now)
        XCTAssertEqual(reading.things[0].hold?.who, .you)
        XCTAssertEqual(reading.things[0].past.count, 4, "an offer nobody took was no turn")
    }

    // MARK: - Words

    func testWords() {
        XCTAssertEqual(AgentsWords.trailing(box, at: now).text, "24 min left")
        XCTAssertEqual(AgentsWords.trailing(box, at: M.at(19, 34)).text, "time is up")
        XCTAssertEqual(AgentsWords.minutes(65), "1 h 5 min")
        XCTAssertEqual(AgentsWords.minutes(120), "2 h")
        XCTAssertEqual(AgentsWords.under(box, at: now), "**media-upload** is next, about \(AgentsWords.time(M.at(19, 34))) · then **offline-sync**")
        XCTAssertEqual(AgentsWords.footer(M.evening), "3 shared things in use · 2 sessions wait")
        XCTAssertEqual(AgentsWords.footer(AgentsReading(sessions: [M.media])), "1 session open")
        var reading = M.evening
        reading.needRestart = [M.notes]
        XCTAssertTrue(AgentsWords.footer(reading).hasSuffix(" · 1 needs a restart"))
        XCTAssertFalse(AgentsWords.spoken(box, at: now).contains("*"))
    }

    // MARK: - Long lists

    func testLongListsShowTheirBeginning() {
        var reading = M.evening
        reading.held = (0..<9).map { HeldMessage(id: "h\($0)", from: M.notes, to: M.media, text: "?", at: now) }
        reading.things += (0..<40).map { SharedThing(name: "thing-\($0)", about: "") }
        reading.talks = (0..<40).map { AgentTalk(M.media, AgentSession(id: "x\($0)", name: "x\($0)"), [.init(id: "t\($0)", fromA: true, text: "", at: now)]) }
        let rows = AgentsHomeRows(reading, at: now, unfolded: [])
        XCTAssertEqual(rows.held.count, 2)
        XCTAssertEqual(rows.moreHeld, "7 more wait for you")
        XCTAssertEqual(rows.things.count, 3)
        XCTAssertEqual(rows.moreThings, "40 more are free")
        XCTAssertEqual(rows.talks.count, 12)
        XCTAssertEqual(Set(rows.spots).count, rows.spots.count)
        let open = AgentsHomeRows(reading, at: now, unfolded: [.held, .things, .talks])
        XCTAssertEqual(open.spots.count, 9 * 2 + 1 + 3 + 1 + 40 + 40 + 1)
        XCTAssertEqual(AgentsHomeRows(M.evening, at: now, unfolded: []).freeThings, [])
    }
}
