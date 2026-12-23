// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

@testable import BrowKit
import Foundation
import GroveCore
import XCTest

/// The section's readings against a real bus in a folder of its own.
final class BusAgentsTests: XCTestCase {
    /// A Mac whose clock and sessions the test moves.
    private final class MadeUpMac: @unchecked Sendable {
        private let lock = NSLock()
        private var seconds: TimeInterval = 5000
        private var wall = MadeUpAgents.now
        private var open: [String: ProcessIdentity] = [:]

        var now: Date { lock.withLock { wall } }
        func pass(minutes: Double) { lock.withLock { seconds += minutes * 60; wall += minutes * 60 } }
        func close(_ session: String) { lock.withLock { open[session] = nil } }

        func session(_ id: String, folder: String) -> Asker {
            lock.withLock {
                let process = ProcessIdentity(pid: pid_t(100 + open.count), startedAt: 1)
                open[id] = process
                return Asker(id: id, configDir: "/made-up/work", cwd: "/made-up/" + folder, process: process)
            }
        }

        var context: HarnessContext {
            HarnessContext(clock: { [self] in lock.withLock { AwakeTime(boot: "first", seconds: seconds) } }, date: { [self] in now },
                           isRunning: { [self] process in lock.withLock { open.values.contains(process) } },
                           process: { [self] id in lock.withLock { open[id] } }, isInside: { _, _ in false })
        }

        func records(_ dirs: [String]) -> [RegisteredSession] {
            lock.withLock {
                open.map { RegisteredSession(pid: $1.pid, sessionId: $0, cwd: "/", status: nil, configDir: "/made-up/work/") }
            }
        }
    }

    private var folder: HarnessFolder!
    private var mac: MadeUpMac!
    private var agents: BusAgents!
    private var bus: Bus!
    private let work = AgentSession.Account(name: "Work", colorIndex: 2)

    override func setUpWithError() throws {
        folder = HarnessFolder(root: FileManager.default.temporaryDirectory.appendingPathComponent("brow-agents-\(UUID().uuidString)"))
        mac = MadeUpMac()
        agents = BusAgents(folder: folder, context: mac.context) { [mac] in mac!.records($0) }
        agents.setAccounts(["/made-up/work": work])
        bus = try Bus.open(folder: folder, context: mac.context)
    }

    override func tearDown() {
        bus = nil
        agents = nil
        try? FileManager.default.removeItem(at: folder.root)
    }

    private func wish(_ minutes: Int, _ purpose: String) -> Wish { Wish("test-box", minutes: minutes, for: purpose, about: "the test server") }

    func testTheBoardAsTheSectionShowsIt() throws {
        XCTAssertTrue(try agents.read().isEmpty)
        let checkout = mac.session("s-1", folder: "checkout-redesign"), media = mac.session("s-2", folder: "media-upload")
        _ = try bus.reserve(wish(48, "full test run"), by: checkout)
        _ = try bus.reserve(wish(10, "check the upload"), by: media)
        let start = mac.now
        mac.pass(minutes: 24)

        let reading = try agents.read()
        let thing = try XCTUnwrap(reading.thing("test-box"))
        XCTAssertEqual(thing.about, "the test server")
        let hold = try XCTUnwrap(thing.hold)
        XCTAssertEqual(hold.who, .session(AgentSession(id: "s-1", name: "checkout-redesign", account: work)))
        XCTAssertEqual(hold.state, .held)
        XCTAssertEqual(hold.purpose, "full test run")
        XCTAssertEqual(hold.minutes, 48)
        XCTAssertEqual(hold.from.timeIntervalSince(start), 0, accuracy: 1)
        XCTAssertEqual(try XCTUnwrap(hold.until).timeIntervalSince(mac.now), 24 * 60, accuracy: 2)
        XCTAssertNil(hold.endsBecauseClosed)
        XCTAssertFalse(hold.isCommand)
        XCTAssertEqual(thing.line.map(\.who.name), ["media-upload"])
        XCTAssertEqual(thing.line.map(\.minutes), [10])
        XCTAssertEqual(reading.sessions.map(\.name), ["checkout-redesign", "media-upload"])
        XCTAssertEqual(reading.inUse, 1)
        XCTAssertEqual(reading.waiting, 1)
    }

    func testTheUsersActionsGoThroughTheBus() throws {
        let checkout = mac.session("s-1", folder: "checkout-redesign"), media = mac.session("s-2", folder: "media-upload")
        _ = try bus.reserve(wish(48, "full test run"), by: checkout)
        _ = try bus.takeNews(for: media)
        mac.pass(minutes: 5)

        try agents.give("test-box", to: "s-2")
        var thing = try XCTUnwrap(try agents.read().thing("test-box"))
        XCTAssertEqual(thing.hold?.state, .offered)
        XCTAssertEqual(thing.hold?.who.name, "media-upload")
        XCTAssertEqual(thing.past.map(\.how), [.taken])
        XCTAssertEqual(thing.past.first?.who.name, "checkout-redesign")
        XCTAssertEqual(thing.past.first?.mayStillRun, true)

        try agents.keepForUser("test-box")
        thing = try XCTUnwrap(try agents.read().thing("test-box"))
        XCTAssertEqual(thing.hold?.who, .you)
        XCTAssertNil(thing.hold?.until)

        try agents.takeBack("test-box")
        XCTAssertNil(try agents.read().thing("test-box")?.hold)

        mac.close("s-2")
        XCTAssertThrowsError(try agents.give("test-box", to: "s-2")) {
            XCTAssertEqual($0.localizedDescription, "That session is not open any more, so nothing changed.")
        }
    }

    /// What the section shows at the click is what the bus answers a moment later.
    func testTheClickShowsWhatTheBusWillSay() throws {
        let checkout = mac.session("s-1", folder: "checkout-redesign"), media = mac.session("s-2", folder: "media-upload")
        _ = try bus.reserve(wish(48, "full test run"), by: checkout)
        _ = try bus.reserve(wish(10, "check the upload"), by: media)
        mac.pass(minutes: 5)
        for makes in [{ AgentsChange.free("test-box", $0) }, { .keep("test-box", $0) }] as [(SharedThing.Hold) -> AgentsChange] {
            var shown = try agents.read()
            let change = makes(try XCTUnwrap(shown.thing("test-box")?.hold))
            change.apply(to: &shown, at: mac.now)
            try agents.perform(change)
            let thing = try XCTUnwrap(shown.thing("test-box")), real = try XCTUnwrap(try agents.read().thing("test-box"))
            XCTAssertEqual(thing.hold?.who, real.hold?.who)
            XCTAssertEqual(thing.hold?.state, real.hold?.state)
            XCTAssertEqual(thing.line.map(\.id), real.line.map(\.id))
            XCTAssertEqual(thing.past.first?.how, real.past.first?.how)
        }
    }

    func testAClosedSessionHasFiveMinutes() throws {
        let checkout = mac.session("s-1", folder: "checkout-redesign")
        _ = try bus.reserve(wish(48, "full test run"), by: checkout)
        XCTAssertEqual(try agents.read().thing("test-box")?.hold?.who.session?.account, work)
        mac.close("s-1")
        let hold = try XCTUnwrap(try agents.read().thing("test-box")?.hold)
        XCTAssertEqual(try XCTUnwrap(hold.endsBecauseClosed).timeIntervalSince(mac.now), 300, accuracy: 2)
        // It has no record any more; the dot keeps its colour.
        XCTAssertEqual(hold.who.session?.account, work)
        XCTAssertEqual(try agents.read().sessions, [])
        mac.pass(minutes: 5.1)
        let thing = try XCTUnwrap(try agents.read().thing("test-box"))
        XCTAssertNil(thing.hold)
        XCTAssertEqual(thing.past.map(\.how), [.closed])
    }

    func testAChangeFromAnotherProcessIsHeard() throws {
        let heard = expectation(description: "heard")
        heard.assertForOverFulfill = false
        let watching = agents.watch { heard.fulfill() }
        _ = try bus.reserve(wish(48, "full test run"), by: mac.session("s-1", folder: "checkout-redesign"))
        wait(for: [heard], timeout: 10)
        withExtendedLifetime(watching) {}
    }

    func testADamagedStoreIsReadAgainWhenItIsPutRight() throws {
        let broken = HarnessFolder(root: folder.root.appendingPathComponent("broken"))
        try FileManager.default.createDirectory(at: broken.root, withIntermediateDirectories: true)
        try Data(repeating: 7, count: 9000).write(to: broken.database)
        let agents = BusAgents(folder: broken, context: mac.context) { _ in [] }
        XCTAssertThrowsError(try agents.read())
        XCTAssertThrowsError(try agents.takeBack("test-box"))
        try FileManager.default.removeItem(at: broken.database)
        XCTAssertNoThrow(try agents.read())
    }

    @MainActor
    func testTheAccountsByFolder() {
        let row = AccountRow(account: DiscoveredAccount(organizationUuid: "o", email: nil, tier: nil, configDir: "/made-up/work/", aliasDirs: ["/made-up/old"], tokenExpiresAt: nil),
                             name: "Work", snapshot: nil, status: .ok, tokenStatus: "")
        XCTAssertEqual(AgentsHost.accounts([row]).keys.sorted(), ["/made-up/old", "/made-up/work"])
    }
}
