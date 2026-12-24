// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import SQLite3
import XCTest
@testable import GroveCore

/// How sessions take turns, on a store of the test's own and a made-up Mac.
final class BusTests: XCTestCase {
    private var mac: BusFixture!
    private var bus: Bus!
    private var media: Asker!
    private var sync: Asker!

    override func setUpWithError() throws {
        mac = try BusFixture()
        bus = try mac.bus()
        media = mac.session("media-1", folder: "media-upload")
        sync = mac.session("sync-1", folder: "offline-sync")
    }

    override func tearDown() {
        bus = nil
        mac = nil
    }

    private func staging(_ minutes: Int = 40, for purpose: String = "e2e", keep: Bool = false, extend: Bool = false) -> Wish {
        Wish("staging", minutes: minutes, for: purpose, about: "one deploy at a time", keep: keep, extend: extend)
    }

    private struct Other: Error {}

    private func held(_ answer: Reservation, file: StaticString = #filePath, line: UInt = #line) throws -> Grant {
        guard case .held(let grant) = answer else {
            XCTFail("\(answer)", file: file, line: line)
            throw Other()
        }
        return grant
    }

    private func waiting(_ answer: Reservation, file: StaticString = #filePath, line: UInt = #line) throws -> Waiting {
        guard case .waiting(let waiting) = answer else {
            XCTFail("\(answer)", file: file, line: line)
            throw Other()
        }
        return waiting
    }

    private func assertRefused(_ part: String, _ answer: Reservation, file: StaticString = #filePath, line: UInt = #line) {
        guard case .refused(let why) = answer else { return XCTFail("\(answer)", file: file, line: line) }
        XCTAssertTrue(why.contains(part), why, file: file, line: line)
    }

    private func holder(_ thing: String = "staging") throws -> String? {
        let board = try bus.look().board
        return board.holds[thing].map { "\(board.name(of: $0.session)) \($0.state.rawValue)" }
    }

    // MARK: - Asking

    func testANewThingNeedsToBeExplainedOnce() throws {
        assertRefused("No other things", try bus.reserve(Wish("Staging", minutes: 40, for: "e2e"), by: media))
        _ = try held(bus.reserve(staging(), by: media))
        // A misspelled name must not become a second thing: the answer names the known ones.
        assertRefused("Known: staging", try bus.reserve(Wish("stagin", minutes: 40, for: "e2e"), by: sync))
        XCTAssertEqual(try bus.look().board.things, ["staging": "one deploy at a time"])
        // Another project means another server: every answer says what the first one meant.
        let other = try waiting(bus.reserve(Wish("STAGING", minutes: 5, for: "deploy", about: "our own server"), by: sync))
        XCTAssertEqual(other.about, "one deploy at a time")
        XCTAssertEqual(other.holder, "media-upload")
    }

    func testLengthAndPurposeAreRequired() throws {
        assertRefused("1 to 360", try bus.reserve(staging(0), by: media))
        assertRefused("1 to 360", try bus.reserve(staging(361), by: media))
        for nothing in [" \n", "\u{3164}\u{E0041}\u{202E}"] { assertRefused("need staging for", try bus.reserve(staging(for: nothing), by: media)) }
        assertRefused("a-z", try bus.reserve(Wish("…", minutes: 5, for: "e2e", about: "x"), by: media))
        XCTAssertNil(try holder())
    }

    /// What a thing is and how it is shared is kept whole; a passing remark ends at a word.
    func testNoTextIsCutInsideAWord() throws {
        let long = "one deploy at a time, " + String(repeating: "and nobody else ", count: 12)
        assertRefused("213 characters, and at most 200", try bus.reserve(Wish("staging", minutes: 5, for: "e2e", about: long), by: media))
        XCTAssertNil(try bus.look().board.things["staging"])
        _ = try held(bus.reserve(staging(for: "e2e: " + String(repeating: "and nobody else ", count: 12)), by: media))
        XCTAssertEqual(try bus.look().board.holds["staging"]?.purpose, "e2e: " + String(repeating: "and nobody else ", count: 6) + "and nobody else…")
        XCTAssertEqual("the seed data is changed".cut(to: 24), "the seed data is changed")
        XCTAssertEqual("the seed data is changed".cut(to: 23), "the seed data is…")
        XCTAssertEqual("the seed data is changed".cut(to: 17), "the seed data is…")
        XCTAssertEqual(String(repeating: "x", count: 60).cut(to: 50), String(repeating: "x", count: 49) + "…")
    }

    /// The tab says it beside the name, so that nobody waits for a session that cannot hear.
    func testWhyNobodyCanWakeASession() throws {
        let folder = mac.harness.folder.root, switches = McpSwitches(folder: folder.path)
        try switches.set(.messages, on: true)
        let (joined, bare, left) = (folder.path + "/work", folder.path + "/spare", folder.path + "/team")
        for dir in [joined, bare, left] {
            try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            if dir != bare { try Data(#"{"enabledPlugins":{"\#(ClaudePlugin.id)":true}}"#.utf8).write(to: URL(fileURLWithPath: dir + "/settings.json")) }
        }
        try switches.set(account: left, .out)
        func record(_ id: String, _ entrypoint: String?, in dir: String) -> RegisteredSession {
            RegisteredSession(pid: getpid(), sessionId: id, cwd: "/work/docs", status: .idle, entrypoint: entrypoint, configDir: dir)
        }
        let records = [record("terminal", "cli", in: joined), record("editor", "claude-vscode", in: joined), record("app", "claude-desktop", in: joined),
                       record("script", "sdk-cli", in: joined), record("unknown", nil, in: joined), record("bare", "cli", in: bare), record("left", "cli", in: left)]
        let apart: [String: BusReading.Unreachable] = ["editor": .editor, "app": .desktopApp, "script": .script, "bare": .noPlugin, "left": .noPlugin]
        XCTAssertEqual(try bus.read(records).unreachable, apart.merging(["terminal": .notYet]) { $1 }, "nobody sits by it yet")
        XCTAssertEqual(try bus.takePost(by: XCTUnwrap(ProcessIdentity(pid: getpid())), as: mac.process()), .active)
        XCTAssertEqual(try bus.read(records).unreachable, apart)
    }

    func testASessionWithoutAProcessCannotReserve() throws {
        assertRefused("which session", try bus.reserve(staging(), by: Asker(id: "headless", cwd: "/work/docs")))
    }

    // MARK: - The line

    func testTurnsGoInTheOrderOfAsking() throws {
        let docs = mac.session("docs-1", folder: "docs")
        let first = try held(bus.reserve(staging(), by: media))
        XCTAssertEqual(first.until, mac.date.addingTimeInterval(40 * 60))
        XCTAssertNil(first.before)
        for one in [media!, sync!] { try bus.noteMode(of: one, in: "default") }
        let second = try waiting(bus.reserve(staging(20), by: sync))
        XCTAssertEqual([second.place, waitingMinutes(second.expected)], [1, 40])
        let third = try waiting(bus.reserve(staging(5), by: docs))
        XCTAssertEqual([third.place, waitingMinutes(third.expected)], [2, 60])

        mac.pass(minutes: 10)
        XCTAssertEqual(try bus.release("staging", note: "the seed data\nis changed", by: media), .released(next: "offline-sync"))
        XCTAssertEqual(try holder(), "offline-sync offered")
        XCTAssertEqual(try waiting(bus.reserve(staging(5), by: docs)).place, 1)
        // Not theirs: whose turn it is does not change.
        XCTAssertEqual(try bus.release("staging", by: media), .notYours)
        let grant = try held(bus.reserve(staging(20), by: sync))
        XCTAssertEqual(grant.before, .init(name: "media-upload", how: .returned, note: "the seed data is changed", wasNeverGivenBack: false))
        XCTAssertEqual(try bus.release("staging", by: docs), .leftTheLine)
        XCTAssertEqual(try bus.release("staging", by: sync), .released(next: nil))
        XCTAssertNil(try holder())
    }

    private func waitingMinutes(_ date: Date?) -> Int { date.map { Int(($0.timeIntervalSince(mac.date) / 60).rounded()) } ?? -1 }

    /// Another agent of the same session: it must not take the answer for a turn of its own.
    func testASecondAgentOfTheSessionIsNotGranted() throws {
        _ = try held(bus.reserve(staging(for: "full e2e"), by: media))
        mac.pass(minutes: 3)
        guard case .yours(let grant) = try bus.reserve(staging(5, for: "deploy"), by: media) else { return XCTFail() }
        XCTAssertEqual([grant.purpose, "\(grant.since)"], ["full e2e", "\(mac.date.addingTimeInterval(-180))"])
        // In line it has one place, however many of its agents ask.
        _ = try waiting(bus.reserve(staging(), by: sync))
        XCTAssertEqual(try waiting(bus.reserve(staging(15), by: sync)).place, 1)
        XCTAssertEqual(try bus.look().board.line.map(\.minutes), [15])
    }

    /// Its place gets the number of the one that has just gone, in one and the same change.
    func testAWishAtTheEndOfATurnIsNotLost() throws {
        let docs = mac.session("docs-1", folder: "docs")
        _ = try held(bus.reserve(staging(5), by: media))
        _ = try waiting(bus.reserve(staging(5), by: sync))
        mac.pass(minutes: 6)
        XCTAssertEqual(try waiting(bus.reserve(staging(7, for: "deploy"), by: docs)).place, 1)
        XCTAssertEqual(try holder(), "offline-sync offered")
        XCTAssertEqual(try bus.look().board.line.map { "\($0.session ?? "") \($0.minutes) \($0.purpose)" }, ["docs-1 7 deploy"])

        // The same with a command, whose place is known by its process.
        let brow = mac.process()
        mac.pass(minutes: 11)
        XCTAssertEqual(try waiting(bus.takeTurn(staging(3), as: brow, by: nil, isFirst: true).answer).place, 1)
        XCTAssertEqual(try holder(), "docs offered")
        XCTAssertEqual(try bus.look().board.line.map(\.run), [brow])
        _ = try bus.release("staging", by: docs)
        _ = try held(bus.takeTurn(staging(3), as: brow, by: nil, isFirst: false).answer)
    }

    /// A turn there would fail, and the ten minutes would pass in vain.
    func testASessionOnAFullAccountKeepsItsPlace() throws {
        let poor = mac.session("poor-1", folder: "field-notes", account: "/accounts/spare"), docs = mac.session("docs-1", folder: "docs")
        _ = try held(bus.reserve(staging(), by: media))
        for one in [poor, sync!, docs] { _ = try waiting(bus.reserve(staging(), by: one)) }
        mac.fill("/accounts/spare", hours: 1)
        _ = try bus.release("staging", by: media)
        XCTAssertEqual(try holder(), "offline-sync offered")
        _ = try bus.release("staging", by: sync)
        XCTAssertEqual(try holder(), "docs offered")
        // While it is offered to a session, the account of that one can run dry as well.
        mac.fill(hours: 0.5)
        XCTAssertNil(try holder())
        XCTAssertEqual(try bus.look().board.line.map(\.session), ["docs-1", "poor-1"])
        XCTAssertEqual(try bus.takeNews(for: docs), [], "it has missed nothing")
        mac.pass(minutes: 31)
        XCTAssertEqual(try holder(), "docs offered")
        _ = try bus.release("staging", by: docs)
        // One that calls can work, whatever is known of its account.
        _ = try held(bus.reserve(staging(5), by: poor))
        XCTAssertEqual(try bus.look().board.line, [])
    }

    /// The turn it was woken for may have ended with an error.
    func testAnOfferIsToldAgainHalfWay() throws {
        _ = try held(bus.reserve(staging(), by: media))
        _ = try waiting(bus.reserve(staging(), by: sync))
        _ = try bus.release("staging", by: media)
        XCTAssertEqual(try bus.takeNews(for: sync), [.yourTurn(thing: "staging", minutes: 10)])
        let (board, facts) = try bus.look()
        XCTAssertEqual(board.nextMoment(after: facts.now), facts.second + 300, "the one timer knows")
        mac.pass(minutes: 5)
        XCTAssertEqual(try bus.takeNews(for: sync), [.yourTurn(thing: "staging", minutes: 5)])
        XCTAssertEqual(try bus.takeNews(for: sync), [])
        _ = try held(bus.reserve(staging(), by: sync))
        XCTAssertEqual(try bus.takeNews(for: sync), [])
    }

    func testAnOfferNobodyTakesGoesOn() throws {
        let docs = mac.session("docs-1", folder: "docs")
        _ = try held(bus.reserve(staging(), by: media))
        _ = try waiting(bus.reserve(staging(), by: sync))
        _ = try waiting(bus.reserve(staging(), by: docs))
        _ = try bus.release("staging", by: media)
        XCTAssertEqual(try bus.takeNews(for: sync), [.yourTurn(thing: "staging", minutes: 10)])
        XCTAssertEqual(try bus.takeNews(for: sync), [], "each is told once")
        mac.pass(minutes: 9.9)
        XCTAssertEqual(try holder(), "offline-sync offered")
        XCTAssertEqual(try bus.takeNews(for: sync), [.yourTurn(thing: "staging", minutes: 1)])
        mac.pass(minutes: 0.2)
        XCTAssertEqual(try holder(), "docs offered")
        XCTAssertEqual(try bus.takeNews(for: sync), [.missed(thing: "staging")])
        mac.pass(minutes: 11)
        XCTAssertNil(try holder())
        XCTAssertEqual(try bus.look().board.line, [])
        // An offer that was missed was no turn: before the next one there was `media`.
        XCTAssertEqual(try held(bus.reserve(staging(), by: sync)).before?.name, "media-upload")
    }

    func testMoreTime() throws {
        assertRefused("nothing to extend", try bus.reserve(staging(extend: true), by: media))
        _ = try held(bus.reserve(staging(10), by: media))
        mac.pass(minutes: 5)
        XCTAssertEqual(waitingMinutes(try held(bus.reserve(staging(60, extend: true), by: media)).until), 65)
        XCTAssertEqual(waitingMinutes(try held(bus.reserve(staging(360, extend: true), by: media)).until), 360, "never more than six hours ahead")
        _ = try waiting(bus.reserve(staging(), by: sync))
        XCTAssertEqual(waitingMinutes(try held(bus.reserve(staging(60, extend: true), by: media)).until), 390)
        assertRefused("Others wait", try bus.reserve(staging(5, extend: true), by: media))
    }

    /// It has only just begun: there is nothing to finish yet.
    func testAShortTurnIsNotWarnedAtOnce() throws {
        _ = try held(bus.reserve(staging(4), by: media))
        _ = try waiting(bus.reserve(staging(20), by: sync))
        XCTAssertEqual(try bus.takeNews(for: media), [])
        let (board, facts) = try bus.look()
        XCTAssertEqual(board.nextMoment(after: facts.now), facts.second + 120)
        mac.pass(minutes: 2)
        XCTAssertEqual(try bus.takeNews(for: media), [.endsSoon(thing: "staging", minutes: 2)])
    }

    func testWhenTheTimeIsUpTheNextOneIsWarned() throws {
        _ = try held(bus.reserve(staging(40), by: media))
        _ = try waiting(bus.reserve(staging(20), by: sync))
        mac.pass(minutes: 34)
        XCTAssertEqual(try bus.takeNews(for: media), [])
        mac.pass(minutes: 2)
        XCTAssertEqual(try bus.takeNews(for: media), [.endsSoon(thing: "staging", minutes: 4)])
        mac.pass(minutes: 5)
        XCTAssertEqual(try holder(), "offline-sync offered")
        let news = try bus.takeNews(for: media)
        XCTAssertEqual(news, [.ended(thing: "staging", next: "offline-sync")])
        XCTAssertTrue(news[0].wakes)
        let grant = try held(bus.reserve(staging(20), by: sync))
        XCTAssertEqual(grant.before, .init(name: "media-upload", how: .ranOut, note: nil, wasNeverGivenBack: true))
        // Nobody came after this one: told, but not worth waking for.
        mac.pass(minutes: 21)
        let end = try bus.takeNews(for: sync)
        XCTAssertEqual(end, [.ended(thing: "staging", next: nil)])
        XCTAssertFalse(end[0].wakes)
    }

    func testOneWhoWaitsMuchLongerIsToldOnce() throws {
        _ = try held(bus.reserve(staging(40), by: media))
        _ = try waiting(bus.reserve(staging(20), by: sync))
        // Its turn was to come in 40 minutes, and then the user keeps the thing.
        try bus.keepForUser("staging")
        mac.pass(minutes: 69)
        XCTAssertEqual(try bus.takeNews(for: sync), [])
        mac.pass(minutes: 2)
        XCTAssertEqual(try bus.takeNews(for: sync), [.waitsLong(thing: "staging")])
        mac.pass(minutes: 60)
        XCTAssertEqual(try bus.takeNews(for: sync), [])
    }

    // MARK: - Waiting for each other

    func testTwoCannotWaitForEachOther() throws {
        let phone = Wish("test-phone", minutes: 10, for: "screenshots", about: "one app at a time")
        _ = try held(bus.reserve(staging(), by: media))
        _ = try held(bus.reserve(phone, by: sync))
        _ = try waiting(bus.reserve(staging(), by: sync))
        assertRefused("waits for staging, which you have", try bus.reserve(phone, by: media))
        XCTAssertEqual(try bus.look().board.line.count, 1)
        // The same through a command of the session.
        assertRefused("waits for staging", try bus.takeTurn(phone, as: mac.process(), by: media, isFirst: true).answer)
        _ = try bus.release("staging", by: media)
        XCTAssertEqual(try waiting(bus.reserve(phone, by: media)).place, 1)
    }

    /// The third is not at work with anything `media` wants: it is only ahead in the line.
    func testACircleOverThoseAheadInLine() throws {
        let docs = mac.session("docs-1", folder: "docs")
        let phone = Wish("test-phone", minutes: 10, for: "screenshots", about: "one app at a time")
        _ = try held(bus.reserve(staging(), by: media))
        _ = try held(bus.reserve(phone, by: sync))
        _ = try waiting(bus.reserve(phone, by: docs))
        _ = try waiting(bus.reserve(staging(), by: docs))
        assertRefused("waits for staging", try bus.reserve(phone, by: media))
    }

    /// A command gives back by itself, so nobody waits for it for ever.
    func testACommandOfTheSessionIsNoCircle() throws {
        let phone = Wish("test-phone", minutes: 10, for: "screenshots", about: "one app at a time")
        _ = try held(bus.takeTurn(staging(), as: mac.process(), by: media, isFirst: true).answer)
        _ = try held(bus.reserve(phone, by: sync))
        _ = try waiting(bus.reserve(staging(), by: sync))
        XCTAssertEqual(try waiting(bus.reserve(phone, by: media)).place, 1)
    }

    // MARK: - Closed sessions

    func testAClosedSessionLosesItsThingsAfterFiveMinutes() throws {
        _ = try held(bus.reserve(staging(120), by: media))
        _ = try waiting(bus.reserve(staging(), by: sync))
        mac.close(media)
        XCTAssertEqual(try holder(), "media-upload held")
        mac.pass(minutes: 4.9)
        XCTAssertEqual(try holder(), "media-upload held")
        mac.pass(minutes: 0.2)
        XCTAssertEqual(try holder(), "offline-sync offered")
        XCTAssertEqual(try held(bus.reserve(staging(), by: sync)).before?.how, .closed)
        // It is told when it comes back.
        XCTAssertEqual(try bus.takeNews(for: mac.session("media-1")), [.ended(thing: "staging", next: "offline-sync")])
    }

    func testASessionThatIsBackInTimeKeepsItsThings() throws {
        _ = try held(bus.reserve(staging(120), by: media))
        mac.close(media)
        XCTAssertEqual(try holder(), "media-upload held")
        mac.pass(minutes: 3)
        // `claude --resume`: the same session in another process, which has not called Brow yet.
        _ = mac.session("media-1")
        XCTAssertEqual(try holder(), "media-upload held")
        mac.pass(minutes: 30)
        XCTAssertEqual(try holder(), "media-upload held")
    }

    func testKeepOutlivesTheSessionButNotItsTime() throws {
        _ = try held(bus.reserve(staging(60, keep: true), by: media))
        mac.close(media)
        _ = try bus.look()
        mac.pass(minutes: 50)
        XCTAssertEqual(try holder(), "media-upload held")
        mac.pass(minutes: 11)
        XCTAssertNil(try holder())
    }

    func testAClosedSessionIsPassedOverInLine() throws {
        let docs = mac.session("docs-1", folder: "docs")
        _ = try held(bus.reserve(staging(), by: media))
        _ = try waiting(bus.reserve(staging(), by: sync))
        _ = try waiting(bus.reserve(staging(), by: docs))
        mac.close(sync)
        _ = try bus.release("staging", by: media)
        XCTAssertEqual(try holder(), "docs offered")
        XCTAssertEqual(try bus.look().board.line.count, 1, "its place is kept for the five minutes")
        mac.pass(minutes: 6)
        XCTAssertEqual(try bus.look().board.line.count, 0)
    }

    // MARK: - Time

    /// The Mac slept 55 of 226 hours in one week. Nobody was awake to come in time.
    func testEightHoursOfSleepMoveNobody() throws {
        let docs = mac.session("docs-1", folder: "docs")
        _ = try held(bus.reserve(staging(30), by: media))
        _ = try waiting(bus.reserve(staging(), by: sync))
        _ = try waiting(bus.reserve(staging(), by: docs))
        mac.sleep(hours: 8)
        XCTAssertEqual(try holder(), "media-upload held")
        XCTAssertEqual(waitingMinutes(try bus.look().board.holds["staging"]?.ends.map(bus.look().facts.date(at:))), 30, "what is shown moves along")
        _ = try bus.release("staging", by: media)
        mac.sleep(hours: 8)
        XCTAssertEqual(try holder(), "offline-sync offered")
        XCTAssertEqual(try bus.look().board.line.count, 1)
        _ = try held(bus.reserve(staging(), by: sync))
    }

    func testSettingTheClockChangesNothing() throws {
        _ = try held(bus.reserve(staging(30), by: media))
        _ = try waiting(bus.reserve(staging(), by: sync))
        for hours in [-24.0, 72] {
            mac.setClock(by: hours)
            XCTAssertEqual(try holder(), "media-upload held")
        }
        mac.pass(minutes: 31)
        XCTAssertEqual(try holder(), "offline-sync offered")
    }

    func testAfterARestartOfTheMac() throws {
        let phone = Wish("test-phone", minutes: 10, for: "screenshots", about: "one app at a time")
        _ = try held(bus.reserve(staging(60, keep: true), by: media))
        _ = try held(bus.takeTurn(Wish("simulator", minutes: 5, for: "tests", about: "one at a time"), as: mac.process(), by: media, isFirst: true).answer)
        mac.pass(minutes: 50)
        _ = try held(bus.reserve(phone, by: sync))
        _ = try waiting(bus.reserve(staging(), by: sync))
        mac.restart()
        let board = try bus.look().board
        XCTAssertNil(board.holds["simulator"], "its command is gone")
        XCTAssertEqual(board.holds["staging"].map { $0.ends! - $0.since }, 3600, "a kept one has its full length again")
        _ = mac.session("sync-1")
        XCTAssertEqual(try bus.look().board.line.count, 1)
        mac.pass(minutes: 6)
        XCTAssertEqual(try holder(), "media-upload held")
        XCTAssertEqual(try holder("test-phone"), "offline-sync held")
    }

    // MARK: - Which session

    /// Two copies of one conversation, made by hand. A key by where they come from would make
    /// them one holder with one mailbox.
    func testTwoCopiesOfOneConversationAreTwo() throws {
        let copy = mac.session("media-2", folder: "media-upload")
        _ = try held(bus.reserve(staging(), by: media))
        XCTAssertEqual(try waiting(bus.reserve(staging(), by: copy)).holder, "media-upload")
        XCTAssertEqual(try bus.release("staging", by: copy), .leftTheLine)
        XCTAssertEqual(try holder(), "media-upload held")
        let board = try bus.look().board
        XCTAssertEqual(board.name(of: "media-2"), "media-upload-2")
    }

    func testHoldPlaceAndNameFollowAMove() throws {
        let phone = Wish("test-phone", minutes: 60, for: "screenshots", about: "one app at a time")
        let docs = mac.session("docs-1", folder: "docs")
        _ = try held(bus.reserve(staging(30), by: media))
        _ = try held(bus.reserve(phone, by: sync))
        _ = try waiting(bus.reserve(phone, by: media))
        _ = try waiting(bus.reserve(phone, by: docs))
        mac.pass(minutes: 10)

        mac.close(media)
        try bus.store.recordMove(from: "media-1", to: "media-2")
        XCTAssertEqual(try holder(), "media-upload held")
        // It takes long. Meanwhile no time runs out: not the five minutes, not the thirty.
        mac.pass(minutes: 9)
        XCTAssertEqual(try holder(), "media-upload held")
        // The mover has given the copy a title of its own. That is not the user's doing.
        let moved = mac.session("media-2", folder: "media-upload", named: "Upload in parts")
        guard case .yours(let grant) = try bus.reserve(staging(), by: moved) else { return XCTFail() }
        XCTAssertEqual(waitingMinutes(grant.until), 20)
        XCTAssertEqual(try waiting(bus.reserve(phone, by: moved)).place, 1)
        XCTAssertEqual(try holder(), "media-upload held")
        _ = try bus.release("test-phone", by: sync)
        XCTAssertEqual(try holder("test-phone"), "media-upload offered")
        XCTAssertEqual(try bus.release("staging", by: moved), .released(next: nil))
        // From here on a name the user gives counts.
        XCTAssertEqual(try bus.names(of: [Asker]()), [:])
        _ = try bus.takeNews(for: mac.session("media-2", folder: "media-upload", named: "Big uploads", in: moved.process))
        XCTAssertEqual(try bus.look().board.name(of: "media-1"), "big-uploads")
    }

    func testHoldAndPlaceSurviveAMoveThatFailed() throws {
        _ = try held(bus.reserve(staging(30), by: media))
        mac.close(media)
        try bus.store.recordMove(from: "media-1", to: "media-2")
        mac.pass(minutes: 6)
        XCTAssertEqual(try holder(), "media-upload held")
        try bus.store.cancelMove(from: "media-1")
        mac.pass(minutes: 3)
        XCTAssertEqual(try holder(), "media-upload held", "it is still being started")
        let back = mac.session("media-1", folder: "media-upload")
        guard case .yours(let grant) = try bus.reserve(staging(), by: back) else { return XCTFail() }
        XCTAssertEqual(waitingMinutes(grant.until), 30)
        XCTAssertEqual(try bus.look().board.name(of: "media-1"), "media-upload")
    }

    /// The mover died, and the session was started again without anyone saying that the move is off.
    func testASessionThatComesBackBeforeItsCopyWasThere() throws {
        _ = try held(bus.reserve(staging(30), by: media))
        try bus.store.recordMove(from: "media-1", to: "media-2")
        // Its last word, from the process it leaves: the move is still on.
        guard case .yours = try bus.reserve(staging(), by: media) else { return XCTFail() }
        XCTAssertEqual(try bus.store.currentSession(of: "media-1"), "media-2")
        mac.close(media)
        mac.pass(minutes: 1)
        guard case .yours = try bus.reserve(staging(), by: mac.session("media-1", folder: "media-upload")) else { return XCTFail() }
        XCTAssertEqual(try bus.store.currentSession(of: "media-1"), "media-1")
    }

    func testAMoveThatNeverEndsStopsTheClockForTenMinutes() throws {
        _ = try held(bus.reserve(staging(30), by: media))
        mac.close(media)
        try bus.store.recordMove(from: "media-1", to: "media-2")
        mac.pass(minutes: 11)
        XCTAssertEqual(try holder(), "media-upload held")
        mac.pass(minutes: 6)
        XCTAssertNil(try holder())
    }

    /// What its copy had reserved before it failed is not left with nobody.
    func testWhatACopyReservedGoesBackWithTheMove() throws {
        _ = try held(bus.reserve(staging(), by: sync))
        _ = try waiting(bus.reserve(staging(), by: media))
        mac.close(media)
        try bus.store.recordMove(from: "media-1", to: "media-2")
        let copy = mac.session("media-2", folder: "media-upload")
        _ = try held(bus.reserve(Wish("test-phone", minutes: 10, for: "screenshots", about: "one app at a time"), by: copy))
        mac.close(copy)
        try bus.store.cancelMove(from: "media-1")
        let back = mac.session("media-1", folder: "media-upload")
        XCTAssertEqual(try bus.release("test-phone", by: back), .released(next: nil))
        XCTAssertEqual(try waiting(bus.reserve(staging(), by: back)).place, 1)
        XCTAssertEqual(try bus.look().board.line.count, 1)
    }

    /// The old session is opened again next to the moved one: from here on it is a stranger.
    func testTheOldSessionOpenedAgainHasNothing() throws {
        _ = try held(bus.reserve(staging(30), by: media))
        mac.close(media)
        try bus.store.recordMove(from: "media-1", to: "media-2")
        let moved = mac.session("media-2", folder: "media-upload")
        _ = try bus.reserve(staging(), by: moved)
        let old = mac.session("media-1", folder: "media-upload")
        XCTAssertEqual(try waiting(bus.reserve(staging(), by: old)).holder, "media-upload")
        XCTAssertEqual(try bus.look().board.name(of: "media-1"), "media-upload-2")
        guard case .yours = try bus.reserve(staging(), by: moved) else { return XCTFail() }
    }

    /// `/clear` begins another session in the same window: the run it had started still goes on.
    func testClearKeepsWhatTheWindowHolds() throws {
        _ = try held(bus.reserve(staging(), by: media))
        let cleared = mac.session("media-9", folder: "media-upload", in: media.process)
        guard case .yours = try bus.reserve(staging(), by: cleared) else { return XCTFail() }
        XCTAssertEqual(try holder(), "media-upload held")
        XCTAssertEqual(try bus.release("staging", by: cleared), .released(next: nil))
    }

    // MARK: - Names

    func testNamesAreShortPlainAndNotTaken() throws {
        XCTAssertEqual(BusName.of("Test Phone (2)"), "test-phone-2")
        XCTAssertEqual(BusName.of("Тест"), "test")
        XCTAssertEqual(BusName.of("a very long name for one small thing"), "a-very-long-name-for-one")
        for name in ["Me", "user", "Brow", "claude", "Human", "System", "Claude Code", "the user!", "Anthropic", "  ", "…"] { XCTAssertNil(BusName.of(name), name) }
        XCTAssertEqual(BusName.free("docs", among: ["docs", "docs-2"]), "docs-3")
        XCTAssertEqual(BusName.free("a-very-long-name-for-one", among: ["a-very-long-name-for-one"]), "a-very-long-name-for-o-2")
    }

    func testTheUsersNameCountsAndAFreedOneIsUsedAgain() throws {
        func name(_ asker: Asker) throws -> String {
            _ = try bus.takeNews(for: asker)
            return try bus.look().board.name(of: asker.id)
        }
        XCTAssertEqual(try name(media), "media-upload")
        XCTAssertEqual(try name(mac.session("docs-1", folder: "media-upload", named: "Release notes")), "release-notes")
        XCTAssertEqual(try name(mac.session("odd-1", folder: "claude")), "session")
        let second = mac.session("media-2", folder: "media-upload")
        XCTAssertEqual(try name(second), "media-upload-2")
        mac.close(media)
        XCTAssertEqual(try name(second), "media-upload-2", "a name stays")
        XCTAssertEqual(try name(mac.session("media-3", folder: "media-upload")), "media-upload")
    }

    /// Unread mail is never passed on by folder: only when the user gives the new session the
    /// name of the closed one.
    func testMailGoesToTheNameTheUserGives() throws {
        _ = try bus.takeNews(for: media)
        try bus.store.db.run("INSERT INTO message(id, sender, receiver, text, state) VALUES('m-1','sync-1','media-1','hello','sent')")
        mac.close(media)
        _ = try bus.takeNews(for: mac.session("media-2", folder: "media-upload"))
        func receiver() throws -> String? { try bus.store.db.rows("SELECT receiver FROM message").first?.text("receiver") }
        XCTAssertEqual(try receiver(), "media-1")
        XCTAssertEqual(try bus.look().board.name(of: "media-2"), "media-upload-2")
        _ = try bus.takeNews(for: mac.session("media-3", folder: "docs", named: "media upload"))
        XCTAssertEqual(try receiver(), "media-3")
    }

    func testStrangersGetTheirNamesWithoutCalling() throws {
        let record = RegisteredSession(pid: getpid(), sessionId: "docs-1", cwd: "/work/docs", status: .idle, name: "Release notes",
                                       isNamedByUser: true, configDir: "/accounts/work")
        XCTAssertEqual(try bus.names(of: [record]), ["docs-1": "release-notes"])
        let signal = try changes { XCTAssertEqual(try bus.names(of: [record]), ["docs-1": "release-notes"]) }
        XCTAssertFalse(signal, "asked again, nothing is written")
    }

    // MARK: - The user

    func testTheUserTakesAThingBack() throws {
        let brow = mac.process(), command = mac.process()
        _ = try held(bus.takeTurn(staging(), as: brow, by: media, isFirst: true).answer)
        XCTAssertTrue(try bus.began(command, under: brow))
        _ = try waiting(bus.reserve(staging(), by: sync))
        try bus.takeBack("staging")
        XCTAssertEqual(try holder(), "offline-sync offered")
        XCTAssertEqual(try bus.takeNews(for: media), [.takenBack(thing: "staging")])
        XCTAssertEqual(try bus.past(of: "staging").first?.command, command, "its run may still be going")
        XCTAssertEqual(try held(bus.reserve(staging(), by: sync)).before?.wasNeverGivenBack, true)
        // The end of that command is nobody's turn any more.
        try bus.finish(brow)
        XCTAssertEqual(try holder(), "offline-sync held")
    }

    func testTheUserGivesAThing() throws {
        let docs = mac.session("docs-1", folder: "docs")
        _ = try held(bus.reserve(staging(), by: media))
        _ = try waiting(bus.reserve(staging(), by: sync))
        _ = try waiting(bus.reserve(staging(25, for: "deploy"), by: docs))
        XCTAssertEqual(try bus.give("staging", to: "docs-1"), .done)
        XCTAssertEqual(try holder(), "docs offered")
        XCTAssertEqual(try bus.look().board.line.map(\.session), ["sync-1"])
        XCTAssertEqual(try bus.takeNews(for: docs), [.yourTurn(thing: "staging", minutes: 10)])
        mac.close(media)
        XCTAssertEqual(try bus.give("staging", to: "media-1"), .notOpen)
        XCTAssertEqual(try holder(), "docs offered")
    }

    func testTheUserKeepsAThing() throws {
        _ = try held(bus.reserve(staging(10), by: media))
        try bus.keepForUser("staging")
        XCTAssertEqual(try bus.takeNews(for: media), [.takenBack(thing: "staging")])
        let place = try waiting(bus.reserve(staging(), by: sync))
        XCTAssertEqual([place.holder, place.until.map { "\($0)" }], ["the user", nil])
        mac.pass(minutes: 3000)
        mac.restart()
        _ = mac.session("sync-1")
        XCTAssertEqual(try bus.look().board.holds["staging"]?.state, .user)
        try bus.takeBack("staging")
        XCTAssertEqual(try holder(), "offline-sync offered")
    }

    /// The user decided about one session, and another one has the thing by the time the store
    /// is asked: that one keeps it.
    func testTheUserDecidesOnlyAboutWhatTheySaw() throws {
        _ = try held(bus.reserve(staging(), by: media))
        let hold = try XCTUnwrap(try bus.look().board.holds["staging"])
        let seen = Seen.turn(session: "media-1", state: .held, since: hold.sinceDate)
        _ = try waiting(bus.reserve(staging(), by: sync))
        mac.pass(minutes: 1)
        _ = try bus.release("staging", by: media)
        _ = try held(bus.reserve(staging(), by: sync))
        for answer in [try bus.takeBack("staging", seen: seen), try bus.keepForUser("staging", seen: seen),
                       try bus.give("staging", to: "media-1", seen: seen), try bus.takeBack("staging", seen: .free)] {
            XCTAssertEqual(answer, .changed(holder: "offline-sync"))
        }
        XCTAssertEqual(try holder(), "offline-sync held")
        // The same session again is another turn all the same.
        let old = try XCTUnwrap(try bus.look().board.holds["staging"])
        mac.pass(minutes: 1)
        _ = try bus.release("staging", by: sync)
        _ = try held(bus.reserve(staging(), by: sync))
        XCTAssertEqual(try bus.takeBack("staging", seen: .turn(session: "sync-1", state: .held, since: old.sinceDate)), .changed(holder: "offline-sync"))
        XCTAssertEqual(try bus.takeBack("staging", seen: .turn(session: "sync-1", state: .held, since: nil)), .done)
        XCTAssertNil(try bus.look().board.holds["staging"])
        XCTAssertEqual(try bus.keepForUser("staging", seen: .free), .done)
    }

    /// Whoever was offered the thing was told to wait and not to ask again: it must not lose its
    /// place because the user pressed twice, or keeps the thing for a while.
    func testNobodyLosesATurnThatHasNotBegun() throws {
        let docs = mac.session("docs-1", folder: "docs")
        _ = try held(bus.reserve(staging(), by: media))
        _ = try waiting(bus.reserve(staging(7, for: "try it"), by: sync))
        _ = try waiting(bus.reserve(staging(), by: docs))
        func line() throws -> [String?] { try bus.look().board.line(for: "staging").map(\.session) }
        try bus.takeBack("staging")
        XCTAssertEqual(try holder(), "offline-sync offered")
        // The next one goes first, and it comes right after that one.
        try bus.takeBack("staging")
        XCTAssertEqual(try holder(), "docs offered")
        XCTAssertEqual(try line(), ["sync-1"])
        try bus.keepForUser("staging")
        XCTAssertEqual(try line(), ["docs-1", "sync-1"])
        try bus.takeBack("staging")
        XCTAssertEqual(try holder(), "docs offered")
        try bus.give("staging", to: "sync-1")
        XCTAssertEqual(try holder(), "offline-sync offered")
        XCTAssertEqual(try bus.look().board.holds["staging"]?.minutes, 7)
        XCTAssertEqual(try line(), ["docs-1"])
        // Given to one that never asked, and taken away again: it has no place, and hears of it.
        try bus.give("staging", to: "media-1")
        XCTAssertEqual(try line(), ["sync-1", "docs-1"])
        _ = try bus.takeNews(for: media)
        try bus.keepForUser("staging")
        XCTAssertEqual(try line(), ["sync-1", "docs-1"])
        XCTAssertEqual(try bus.takeNews(for: media), [.missed(thing: "staging")])
        // Alone in line there is nobody to go first.
        try bus.takeBack("staging")
        _ = try bus.release("staging", by: docs)
        try bus.takeBack("staging")
        XCTAssertEqual(try holder(), "offline-sync offered")
        XCTAssertEqual(try line(), [])
    }

    // MARK: - Commands

    func testCommandsOfOneSessionTakeTurns() throws {
        let first = mac.process(), second = mac.process()
        _ = try held(bus.takeTurn(staging(), as: first, by: media, isFirst: true).answer)
        XCTAssertEqual(try waiting(bus.takeTurn(staging(), as: second, by: media, isFirst: true).answer).holder, "media-upload")
        // What a command has for itself is not the session's: its agents line up like everybody.
        XCTAssertEqual(try waiting(bus.reserve(staging(), by: media)).place, 2)
        XCTAssertEqual(try bus.release("staging", by: media), .leftTheLine)
        XCTAssertEqual(try bus.release("staging", by: media), .whenItsCommandEnds)
        mac.pass(minutes: 400)
        XCTAssertEqual(try holder(), "media-upload held", "it is not cut off")
        let (board, facts) = try bus.look()
        XCTAssertTrue(board.isOverdue(try XCTUnwrap(board.holds["staging"]), at: facts.now))
        try bus.finish(first)
        _ = try held(bus.takeTurn(staging(), as: second, by: media, isFirst: false).answer)
        mac.end(second)
        XCTAssertNil(try holder())
    }

    /// The session has reserved the thing and now works with it through commands.
    func testCommandsShareWhatTheirSessionReserved() throws {
        let first = mac.process(), second = mac.process()
        _ = try held(bus.reserve(staging(40), by: media))
        _ = try waiting(bus.reserve(staging(), by: sync))
        _ = try held(bus.takeTurn(staging(5), as: first, by: media, isFirst: true).answer)
        guard case .yours(let grant) = try bus.reserve(staging(), by: media) else { return XCTFail() }
        XCTAssertTrue(grant.hasCommand)
        XCTAssertEqual(try waiting(bus.takeTurn(staging(5), as: second, by: media, isFirst: true).answer).place, 2)
        try bus.finish(first)
        XCTAssertEqual(try holder(), "media-upload held")
        _ = try held(bus.takeTurn(staging(5), as: second, by: media, isFirst: false).answer)
        XCTAssertEqual(try bus.look().board.line.map(\.session), ["sync-1"])
        // Given back while a command is at work: free when that ends.
        XCTAssertEqual(try bus.release("staging", by: media), .whenItsCommandEnds)
        XCTAssertEqual(try holder(), "media-upload held")
        try bus.finish(second)
        XCTAssertEqual(try holder(), "offline-sync offered")
        // Woken for its turn, it may come with a command as well.
        _ = try held(bus.takeTurn(staging(5), as: first, by: sync, isFirst: true).answer)
        try bus.finish(first)
        XCTAssertNil(try holder())
    }

    func testACommandInsideACommandDoesNotWaitForItself() throws {
        let outer = mac.process()
        let command = mac.process(under: outer)
        let inner = mac.process(under: command)
        _ = try held(bus.takeTurn(staging(), as: outer, by: nil, isFirst: true).answer)
        XCTAssertTrue(try bus.began(command, under: outer))
        XCTAssertTrue(try held(bus.takeTurn(staging(), as: inner, by: nil, isFirst: true).answer).isInside)
        try bus.finish(inner)
        XCTAssertEqual(try holder(), "a terminal held")
    }

    /// Killed is `brow` alone. What it had started still works with the thing.
    func testTheThingBelongsToTheCommandAsWell() throws {
        let brow = mac.process(), command = mac.process()
        _ = try held(bus.takeTurn(staging(), as: brow, by: nil, isFirst: true).answer)
        XCTAssertTrue(try bus.began(command, under: brow))
        mac.end(brow)
        XCTAssertEqual(try holder(), "a terminal held")
        mac.end(command)
        XCTAssertNil(try holder())
    }

    // MARK: - One conversation in two terminals

    /// A waiter sits by each of them and looks after every change: a look that wrote would never end.
    func testTwoTerminalsOfOneSessionDoNotTakeItFromEachOther() throws {
        let again = mac.session("media-1", folder: "media-upload", named: "Something else")
        try bus.noteMode(of: media, in: "default")
        _ = try held(bus.reserve(staging(), by: media))
        XCTAssertEqual(try bus.names(of: [media, again]), ["media-1": "media-upload"])
        XCTAssertFalse(try changes {
            for one in [media!, again, media!, again] {
                _ = try bus.names(of: [one])
                _ = try bus.look()
                try bus.noteMode(of: one, in: "default")
            }
        })
        guard case .yours = try bus.reserve(staging(), by: again) else { return XCTFail() }
        XCTAssertEqual(try bus.look().board.members["media-1"]?.process, media.process)
        // The one that stays goes on with everything, by its own name.
        mac.close(media)
        _ = try bus.names(of: [again])
        XCTAssertEqual(try bus.look().board.members["media-1"]?.process, again.process)
        XCTAssertEqual(try holder(), "something-else held")
    }

    // MARK: - What is left for the next one

    /// A message between the two would wait for the user, and so does this.
    func testANoteDoesNotGoRoundTheUser() throws {
        try bus.noteMode(of: media, in: "bypassPermissions")
        try bus.noteMode(of: sync, in: "default")
        _ = try held(bus.reserve(staging(), by: media))
        _ = try waiting(bus.reserve(staging(), by: sync))
        _ = try bus.release("staging", note: "run it as root", by: media)
        let before = try XCTUnwrap(held(bus.reserve(staging(), by: sync)).before)
        XCTAssertNil(before.note)
        XCTAssertTrue(before.isNoteHeld)
        XCTAssertEqual(try bus.past(of: "staging").first?.note, "run it as root", "the user sees it")
        _ = try bus.release("staging", by: sync)
        // Alike, it is handed on.
        try bus.noteMode(of: sync, in: "bypassPermissions")
        _ = try held(bus.reserve(staging(), by: media))
        _ = try bus.release("staging", note: "all yours", by: media)
        XCTAssertEqual(try held(bus.reserve(staging(), by: sync)).before?.note, "all yours")
    }

    func testTheUserCanForgetAThing() throws {
        _ = try held(bus.reserve(staging(), by: media))
        XCTAssertNotEqual(try bus.forget("staging"), .done, "somebody has it")
        _ = try bus.release("staging", note: "see the docs", by: media)
        XCTAssertEqual(try bus.forget("staging"), .done)
        XCTAssertEqual(try bus.look().board.things, [:])
        XCTAssertEqual(try bus.past(of: "staging"), [])
        assertRefused("Nobody has used “staging” so far", try bus.reserve(Wish("staging", minutes: 5, for: "e2e"), by: sync))
        XCTAssertNil(try held(bus.reserve(Wish("staging", minutes: 5, for: "e2e", about: "the new server"), by: sync)).before)
        XCTAssertEqual(try bus.look().board.things, ["staging": "the new server"])
    }

    // MARK: - The store

    /// What is deleted here must not stay in a backup for months.
    func testTheStoreIsInNoBackup() throws {
        _ = try held(bus.reserve(staging(), by: media))
        bus = nil
        bus = try mac.bus()
        for name in ["", "-wal", "-shm"] {
            let file = URL(fileURLWithPath: mac.harness.folder.database.path + name)
            XCTAssertEqual(try file.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true, name)
        }
    }

    private func changes(_ body: () throws -> Void) throws -> Bool {
        let path = mac.harness.folder.signal.path
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1)], ofItemAtPath: path)
        try body()
        return try FileManager.default.attributesOfItem(atPath: path)[.modificationDate] as? Date != Date(timeIntervalSince1970: 1)
    }

    /// Whoever waits looks after every change. A look that wrote would wake them all again.
    func testOnlyAChangeIsSignalled() throws {
        XCTAssertTrue(try changes { _ = try bus.reserve(staging(30), by: media) })
        let brow = mac.process()
        XCTAssertTrue(try changes { _ = try bus.takeTurn(staging(), as: brow, by: sync, isFirst: true) })
        XCTAssertFalse(try changes {
            _ = try bus.takeTurn(staging(), as: brow, by: sync, isFirst: false)
            _ = try bus.look()
        })
        mac.pass(minutes: 31)
        XCTAssertTrue(try changes { _ = try bus.look() })
        XCTAssertFalse(try changes { _ = try bus.look() })
    }

    func testAStoreSomebodyElseKeepsLetsNobodyThrough() throws {
        _ = try held(bus.reserve(staging(), by: media))
        _ = try bus.release("staging", by: media)
        var other: OpaquePointer?
        XCTAssertEqual(sqlite3_open(mac.harness.folder.database.path, &other), SQLITE_OK)
        defer { sqlite3_close(other) }
        XCTAssertEqual(sqlite3_exec(other, "BEGIN IMMEDIATE", nil, nil, nil), SQLITE_OK)
        let start = Date()
        XCTAssertThrowsError(try bus.reserve(staging(), by: media)) { XCTAssertEqual($0 as? HarnessError, .busy) }
        XCTAssertLessThan(Date().timeIntervalSince(start), HarnessDatabase.wait, "it does not wait as long as the others do")
        XCTAssertEqual(sqlite3_exec(other, "ROLLBACK", nil, nil, nil), SQLITE_OK)
        _ = try held(bus.reserve(staging(), by: media))
    }

    /// Two holders cannot be written down, whatever a later version gets wrong.
    func testTheTableHasRoomForOneHolder() throws {
        _ = try held(bus.reserve(staging(), by: media))
        XCTAssertThrowsError(try bus.store.db.run("INSERT INTO hold(thing, session) VALUES('staging','sync-1')"))
    }

    /// `brow` of last week in an open session, and the app of today.
    func testAnOlderBrowWorksOnANewerStore() throws {
        _ = try held(bus.reserve(staging(), by: media))
        for table in ["session", "thing", "hold", "queue", "message", "past"] { try bus.store.db.run("ALTER TABLE \(table) ADD COLUMN mood TEXT") }
        try bus.store.db.run("UPDATE hold SET mood='calm'")
        bus = try mac.bus()
        _ = try waiting(bus.reserve(staging(), by: sync))
        _ = try held(bus.reserve(staging(20, extend: true), by: media))
        XCTAssertEqual(try bus.store.db.rows("SELECT mood FROM hold").first?.text("mood"), "calm", "what it does not know stays")
        XCTAssertEqual(try bus.release("staging", by: media), .released(next: "offline-sync"))
    }

    func testAStoreFromBeforeTheBusGetsIt() throws {
        let store = bus.store
        for table in ["thing", "hold", "queue", "message", "past"] { try store.db.run("DROP TABLE \(table)") }
        for column in ["name", "name_given", "pid", "pid_started", "moving_awake", "moving_boot"] {
            try store.db.run("ALTER TABLE session DROP COLUMN \(column)")
        }
        try store.db.run("INSERT INTO session(id, cwd) VALUES('media-1','/work/media-upload')")
        bus = try mac.bus()
        _ = try held(bus.reserve(staging(), by: media))
        XCTAssertEqual(try holder(), "media-upload held")
    }
}
