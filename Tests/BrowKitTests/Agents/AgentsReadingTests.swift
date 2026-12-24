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

    /// What does not end on the strip does not look as if it did.
    func testABlockGoesOnBeyondTheStrip() {
        XCTAssertEqual(TimeBlock.blocks(of: box, at: now).map(\.goesOn), [false, false, false, false])
        var thing = box
        thing.hold = .init(who: .session(M.checkout), purpose: "", from: M.at(16, 0), until: M.at(23, 30))
        let block = TimeBlock.blocks(of: thing, at: now).last!
        XCTAssertTrue(block.beganBefore && block.goesOn)
        XCTAssertEqual(TimeBlock.blocks(of: M.evening.things[2], at: now).last?.goesOn, true, "the user said no end")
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

    /// Whose turn has not begun keeps its place, and its block, whatever the user does with the thing.
    func testSkippingChangesTheOrderAndNobodyIsLost() {
        var reading = M.evening
        AgentsChange.free("test-box", box.hold!).apply(to: &reading, at: now)
        reading = reading.following(M.evening)
        let offered = reading.things[0]
        XCTAssertTrue(offered.canSkip)
        let skip = AgentsChange.free("test-box", offered.hold!)
        XCTAssertEqual(skip.note(in: reading), "offline-sync goes first.")
        skip.apply(to: &reading, at: now)
        reading = reading.following(AgentsReading(things: [offered]))
        XCTAssertEqual(reading.things[0].hold?.who, .session(M.sync))
        XCTAssertEqual(reading.things[0].line.map(\.who), [.session(M.media)])
        XCTAssertEqual(reading.things[0].line[0].block, offered.hold?.block)
        XCTAssertEqual(reading.things[0].past.count, offered.past.count, "that was no turn")
        let ids = TimeBlock.blocks(of: reading.things[0], at: now).map(\.id)
        XCTAssertEqual(Set(ids).count, ids.count)
        // The bus gives the place another number: the row stays the same one.
        var real = reading
        real.things[0].line = [.init(id: 71, who: .session(M.media), purpose: "check the upload", minutes: 10)]
        XCTAssertEqual(real.following(reading).things[0].line[0].block, offered.hold?.block)

        var alone = offered
        alone.line = []
        XCTAssertFalse(SharedThingRows(alone, sessions: [], unfolded: []).spots(isGiving: false).contains(.free))
        var same = AgentsReading(things: [alone])
        AgentsChange.free("test-box", alone.hold!).apply(to: &same, at: now)
        XCTAssertEqual(same.things[0], alone)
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
        XCTAssertEqual(reading.things[0].line.map(\.who), [.session(M.sync), .session(M.media)], "it had asked")
        AgentsChange.give("test-box", reading.things[0].hold, to: M.notes).apply(to: &reading, at: now)
        AgentsChange.keep("test-box", reading.things[0].hold).apply(to: &reading, at: now)
        XCTAssertEqual(reading.things[0].line.map(\.who), [.session(M.sync), .session(M.media)], "this one never asked")
    }

    // MARK: - Words

    func testWords() {
        XCTAssertEqual(AgentsWords.trailing(box, at: now).text, "24 min left")
        XCTAssertEqual(AgentsWords.trailing(box, at: M.at(19, 34)).text, "time is up")
        XCTAssertEqual(AgentsWords.minutes(65), "1 h 5 min")
        XCTAssertEqual(AgentsWords.minutes(120), "2 h")
        XCTAssertEqual(AgentsWords.under(box, at: now), "**media-upload** is next, about \(AgentsWords.time(M.at(19, 34))) · then **offline-sync**")
        // Between two minutes it is what one counts on the clock.
        XCTAssertEqual(AgentsWords.left(until: M.at(19, 34).addingTimeInterval(40), at: now), 24)
        XCTAssertEqual(AgentsWords.trailing(M.thing("x", held: M.media), at: M.at(19, 33)).text, "1 min left")
        XCTAssertEqual(AgentsWords.footer(M.evening), "3 shared things in use · 2 sessions wait")
        XCTAssertEqual(AgentsWords.footer(AgentsReading(sessions: [M.media])), "1 session open")
        var reading = M.evening
        reading.notYet = [M.notes]
        XCTAssertTrue(AgentsWords.footer(reading).hasSuffix(" · 1 does not hear yet"))
        let talk = M.evening.talks[0]
        XCTAssertTrue(AgentsWords.spoken(talk, at: now, unreachable: [talk.b.id: .editor]).contains("\(talk.b.name), \(talk.b.account!.title), editor. "))
        for reach in AgentReach.allCases { XCTAssertLessThan(AgentsWords.word(reach).count, 10, "it stands beside a name") }
        XCTAssertFalse(AgentsWords.spoken(box, at: now).contains("*"))
    }

    /// Freed and kept for the next one is not free, and what the last one left running is said first.
    func testAThingKeptForTheNextOne() {
        var reading = M.evening
        AgentsChange.free("test-box", box.hold!).apply(to: &reading, at: now)
        let thing = reading.things[0]
        XCTAssertEqual(AgentsWords.trailing(thing, at: now).text, "kept 10 min")
        XCTAssertEqual(AgentsWords.trailing(thing, at: now).tone, .plain)
        XCTAssertEqual(AgentsWords.under(thing, at: now), "not started yet · then **offline-sync**")
        XCTAssertEqual(AgentsWords.warning(thing, at: now), "checkout-redesign's run may still be going")
        XCTAssertEqual(AgentsWords.consequence(thing), "media-upload has not started yet. Skip it, and offline-sync goes first.")
        XCTAssertTrue(AgentsWords.spoken(thing, at: now).contains("It is kept for media-upload"))
        XCTAssertEqual(AgentsReading(things: [thing]).inUse, 1)
        // A command is not woken: it starts by itself.
        let run = SharedThing(name: "staging", about: "", hold: .init(who: .terminal, purpose: "deploy", state: .offered, from: now, until: M.at(19, 20), isCommand: true))
        XCTAssertEqual(AgentsWords.trailing(run, at: now).text, "starts now")
        XCTAssertTrue(AgentsWords.consequence(run).hasPrefix("The command has not started yet."))
        var moving = M.thing("staging", held: M.sync)
        moving.hold = .init(who: .session(M.sync), purpose: "", from: now, until: M.at(19, 30), isMoving: true)
        XCTAssertEqual(AgentsWords.trailing(moving, at: now).text, "moves to another account")
    }

    /// Another day than today is always said.
    func testMomentsSayTheirDay() {
        let days = now.addingTimeInterval(-2 * 86400)
        let months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
        let calendar = Calendar(identifier: .gregorian)
        let day = "\(calendar.component(.day, from: days)) \(months[calendar.component(.month, from: days) - 1])"
        // As the other pages write them, whatever the Mac's language and region.
        XCTAssertEqual(AgentsWords.moment(M.at(9, 5), at: now), "09:05")
        XCTAssertEqual(AgentsWords.moment(days, at: now), "\(day) 19:10")
        XCTAssertEqual(AgentsWords.spokenMoment(days, at: now), "on \(day) 19:10")
        XCTAssertEqual(AgentsWords.range(days, days + 600, at: now), "\(day) 19:10 – 19:20")
        XCTAssertEqual(AgentsWords.sent(M.at(19, 9), at: now), AgentsWords.time(M.at(19, 9)))
        XCTAssertEqual(AgentsWords.sent(M.at(9, 0), at: now), AgentsWords.time(M.at(9, 0)) + ", 10 h ago")
        XCTAssertTrue(AgentsWords.sent(days, at: now).hasSuffix(", 2 days ago"))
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
        XCTAssertEqual(Set(rows.spots()).count, rows.spots().count)
        let open = AgentsHomeRows(reading, at: now, unfolded: [.held, .things, .talks])
        XCTAssertEqual(open.spots().count, 9 * 2 + 1 + 3 + 1 + 40 + 40 + 1)
        XCTAssertEqual(AgentsHomeRows(M.evening, at: now, unfolded: []).freeThings, [])
    }

    /// Whatever can be clicked is on the keys' way too.
    func testTheKeysReachTheRestOfAText() {
        var reading = M.evening
        reading.held = [HeldMessage(id: "h", from: M.notes, to: M.media, text: String(repeating: "word ", count: 100), at: now)]
        reading.talks = [AgentTalk(M.media, M.sync, (0..<20).map { .init(id: "t\($0)", fromA: true, text: "", at: now) })]
        let talk = reading.talks[0].id
        let spots = AgentsHomeRows(reading, at: now, unfolded: []).spots(talk: talk)
        XCTAssertEqual(Array(spots.prefix(3)), [.more(.text("h")), .deliver("h"), .drop("h")])
        XCTAssertEqual(Array(spots.suffix(4)), [.talk(talk), .session(M.media, row: talk), .session(M.sync, row: talk), .more(.earlier(talk))])
        XCTAssertEqual(reading.talks[0].earlier, 12)
    }
}
