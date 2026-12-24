// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

@testable import BrowKit
import Foundation
@testable import GroveCore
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

    func testForgettingAThingAndSeeingItsNotes() throws {
        let checkout = mac.session("s-1", folder: "checkout-redesign")
        _ = try bus.reserve(wish(48, "full test run"), by: checkout)
        _ = try bus.release("test-box", note: "test data is still in there", by: checkout)
        XCTAssertEqual(try agents.read().thing("test-box")?.past.map(\.note), ["test data is still in there"])
        try agents.forget("test-box")
        XCTAssertNil(try agents.read().thing("test-box"))
    }

    /// The store was deleted under the running app, and the sessions have made a new one.
    func testItReadsTheStoreThatIsThereNow() throws {
        let checkout = mac.session("s-1", folder: "checkout-redesign")
        _ = try bus.reserve(wish(48, "full test run"), by: checkout)
        XCTAssertNotNil(try agents.read().thing("test-box")?.hold)
        try FileManager.default.removeItem(at: folder.root)
        bus = try Bus.open(folder: folder, context: mac.context)
        _ = try bus.reserve(Wish("staging", minutes: 5, for: "deploy", about: "the server"), by: checkout)
        XCTAssertEqual(try agents.read().things.map(\.name), ["staging"])
    }

    func testTheUsersActionsGoThroughTheBus() throws {
        let checkout = mac.session("s-1", folder: "checkout-redesign"), media = mac.session("s-2", folder: "media-upload")
        _ = try bus.reserve(wish(48, "full test run"), by: checkout)
        _ = try bus.takeNews(for: media)
        mac.pass(minutes: 5)

        func hold() throws -> SharedThing.Hold? { try agents.read().thing("test-box")?.hold }
        try agents.give("test-box", from: hold(), to: "s-2")
        var thing = try XCTUnwrap(try agents.read().thing("test-box"))
        XCTAssertEqual(thing.hold?.state, .offered)
        XCTAssertEqual(thing.hold?.who.name, "media-upload")
        XCTAssertEqual(thing.past.map(\.how), [.taken])
        XCTAssertEqual(thing.past.first?.who.name, "checkout-redesign")
        XCTAssertEqual(thing.past.first?.mayStillRun, true)

        try agents.keepForUser("test-box", from: hold())
        thing = try XCTUnwrap(try agents.read().thing("test-box"))
        XCTAssertEqual(thing.hold?.who, .you)
        XCTAssertNil(thing.hold?.until)

        XCTAssertThrowsError(try agents.forget("test-box"), "the user has it")
        try agents.takeBack("test-box", from: XCTUnwrap(hold()))
        XCTAssertNil(try agents.read().thing("test-box")?.hold)

        mac.close("s-2")
        XCTAssertThrowsError(try agents.give("test-box", from: nil, to: "s-2")) {
            XCTAssertEqual($0.localizedDescription, "That session is not open any more, so nothing was changed.")
        }
    }

    @MainActor
    private func eventually(_ what: String, _ condition: () -> Bool) async {
        for _ in 0..<1500 where !condition() { try? await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(condition(), what)
    }

    /// From one session's message to the notice, while the panel is closed, and back again.
    @MainActor
    func testAHeldMessageIsTold() async throws {
        let notes = mac.session("s-1", folder: "release-notes"), checkout = mac.session("s-2", folder: "checkout-redesign")
        _ = try bus.names(of: [notes, checkout])
        try bus.noteMode(of: notes, in: "bypassPermissions")
        try bus.noteMode(of: checkout, in: "default")
        let poster = HeldNoticesTests.Poster(), model = AgentsModel(source: agents, clock: { [mac] in mac!.now }), host = AgentsHost(model: model)
        // The host does not keep it: whether a notice is wanted is asked of the app's own.
        let limits = try MadeUpLimits.store(now: MadeUpLimits.morning(), appDir: folder.root.path)
        host.start(store: limits, isOn: { true }, turnOn: {}, poster: poster)
        await eventually("it was looked at") { model.isRead }
        _ = try bus.send(Letter(to: "checkout-redesign", "Can you publish the notes?", asks: true), by: notes)
        await eventually("it was told") { !poster.posted.isEmpty }
        XCTAssertEqual(poster.posted.map(\.title), ["release-notes writes to checkout-redesign"])
        XCTAssertEqual(model.reading.unreachable, ["s-1": .noPlugin, "s-2": .noPlugin], "and the tab says why neither is woken")
        try bus.noteMode(of: checkout, in: "bypassPermissions")
        await eventually("it was taken back") { poster.standing.isEmpty }
        XCTAssertEqual(poster.standing, [], "both skip the questions now, so it went on by itself")
        withExtendedLifetime((host, limits)) {}
    }

    func testMessagesWaitForTheUserAndThenGoOn() throws {
        let notes = mac.session("s-1", folder: "release-notes"), checkout = mac.session("s-2", folder: "checkout-redesign")
        _ = try bus.names(of: [notes, checkout])
        _ = try bus.send(Letter(to: "checkout-redesign", "Can you publish the notes once your tests pass?", asks: true), by: notes)
        _ = try bus.send(Letter(to: "checkout-redesign", "They are in the drafts."), by: notes)
        let start = mac.now
        mac.pass(minutes: 2)

        var shown = try agents.read()
        XCTAssertEqual(shown.held.map(\.text), ["Can you publish the notes once your tests pass?", "They are in the drafts."])
        let first = try XCTUnwrap(shown.held.first)
        XCTAssertEqual(first.from, AgentSession(id: "s-1", name: "release-notes", account: work))
        XCTAssertEqual(first.to.name, "checkout-redesign")
        XCTAssertEqual(first.why, .modeUnknown, "no turn of theirs has ended yet")
        XCTAssertEqual(first.at.timeIntervalSince(start), 0, accuracy: 1)
        XCTAssertEqual(shown.talks, [], "nobody got anything")

        // The click shows what the bus says a moment later, but for the time.
        AgentsChange.deliver(first).apply(to: &shown, at: mac.now)
        try agents.deliver(first.id)
        try agents.drop(shown.held[0].id)
        var after = try agents.read()
        XCTAssertEqual(after.held, [])
        XCTAssertEqual(after.talks.map(\.id), shown.talks.map(\.id))
        XCTAssertEqual(after.talks.first?.messages.map(\.text), ["Can you publish the notes once your tests pass?"], "what was dropped is nowhere")
        XCTAssertEqual(after.talks.first?.messages.map(\.state), [.unread])
        XCTAssertEqual(after.talks.first?.a.name, "release-notes")
        for again in [agents.deliver, agents.drop] {
            XCTAssertThrowsError(try again(first.id)) {
                XCTAssertEqual($0.localizedDescription, "This message does not wait for you any more, so nothing was changed.")
            }
        }

        _ = try bus.takeMail(for: checkout)
        _ = try bus.send(Letter(to: nil, "They are out.", answers: first.id), by: checkout)
        after = try agents.read()
        XCTAssertEqual(after.talks.first?.messages.map(\.fromA), [true, false])
        XCTAssertEqual(after.talks.first?.messages.map(\.state), [.read, .unread], "an answer to what the user let through goes by itself")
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

    /// The page still shows one session when the next one has begun: the click is about the first.
    func testAClickNeverHitsTheNextSession() throws {
        let checkout = mac.session("s-1", folder: "checkout-redesign"), media = mac.session("s-2", folder: "media-upload")
        _ = try bus.reserve(wish(48, "full test run"), by: checkout)
        _ = try bus.reserve(wish(10, "check the upload"), by: media)
        let seen = try XCTUnwrap(try agents.read().thing("test-box")?.hold)
        mac.pass(minutes: 1)
        _ = try bus.release("test-box", by: checkout)
        _ = try bus.reserve(wish(10, "check the upload"), by: media)
        let s2 = AgentSession(id: "s-2", name: "media-upload")
        for change in [AgentsChange.free("test-box", seen), .give("test-box", seen, to: s2), .keep("test-box", seen)] {
            XCTAssertThrowsError(try agents.perform(change)) {
                XCTAssertEqual($0.localizedDescription, "Meanwhile media-upload has it, so nothing was changed.")
            }
        }
        let thing = try XCTUnwrap(try agents.read().thing("test-box"))
        XCTAssertEqual(thing.hold?.who.name, "media-upload")
        XCTAssertEqual(thing.hold?.state, .held)
        XCTAssertEqual(thing.past.map(\.how), [.returned])
        _ = try bus.release("test-box", by: media)
        XCTAssertThrowsError(try agents.perform(.free("test-box", try XCTUnwrap(thing.hold)))) {
            XCTAssertEqual($0.localizedDescription, "It was given back meanwhile, so nothing was changed.")
        }
    }

    /// Two actions one after another, the second before the bus has answered the first: it is about
    /// what the first one brings.
    func testASecondClickMayComeBeforeTheAnswer() throws {
        let checkout = mac.session("s-1", folder: "checkout-redesign"), media = mac.session("s-2", folder: "media-upload"),
            sync = mac.session("s-3", folder: "offline-sync")
        for (asker, purpose) in [(checkout, "full test run"), (media, "check the upload"), (sync, "try the migration")] { _ = try bus.reserve(wish(10, purpose), by: asker) }
        mac.pass(minutes: 5)
        var shown = try agents.read()
        let free = AgentsChange.free("test-box", try XCTUnwrap(shown.thing("test-box")?.hold))
        free.apply(to: &shown, at: mac.now)
        let skip = AgentsChange.free("test-box", try XCTUnwrap(shown.thing("test-box")?.hold))
        skip.apply(to: &shown, at: mac.now)
        mac.pass(minutes: 0.05)
        try agents.perform(free)
        try agents.perform(skip)
        let thing = try XCTUnwrap(shown.thing("test-box")), real = try XCTUnwrap(try agents.read().thing("test-box"))
        XCTAssertEqual(real.hold?.who.name, "offline-sync")
        XCTAssertEqual(real.line.map(\.who.name), ["media-upload"])
        XCTAssertEqual(thing.hold?.who, real.hold?.who)
        XCTAssertEqual(thing.line.map(\.who), real.line.map(\.who))
        XCTAssertEqual(real.past.count, 1)
    }

    /// Its own time runs out before the five minutes do: that is the end the bus knows.
    func testAClosedSessionEndsWithItsTime() throws {
        _ = try bus.reserve(wish(48, "full test run"), by: mac.session("s-1", folder: "checkout-redesign"))
        mac.pass(minutes: 46)
        mac.close("s-1")
        let hold = try XCTUnwrap(try agents.read().thing("test-box")?.hold)
        XCTAssertEqual(try XCTUnwrap(hold.endsBecauseClosed).timeIntervalSince(mac.now), 120, accuracy: 2)
        mac.pass(minutes: 2.1)
        XCTAssertNil(try agents.read().thing("test-box")?.hold)
    }

    /// While Brow moves a session its clock stands: nothing runs out, and it is not "closed".
    func testASessionThatMovesKeepsItsTime() throws {
        _ = try bus.reserve(wish(48, "full test run"), by: mac.session("s-1", folder: "checkout-redesign"))
        mac.pass(minutes: 40)
        try bus.store.recordMove(from: "s-1", to: "s-1-moved")
        mac.close("s-1")
        mac.pass(minutes: 9)
        let hold = try XCTUnwrap(try agents.read().thing("test-box")?.hold)
        XCTAssertTrue(hold.isMoving)
        XCTAssertNil(hold.endsBecauseClosed)
        XCTAssertEqual(try XCTUnwrap(hold.until).timeIntervalSince(mac.now), 8 * 60, accuracy: 2)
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
        wait(for: [heard], timeout: 30)
        withExtendedLifetime(watching) {}
    }

    /// A deleted store takes the file with it that says when something has changed.
    func testAChangeInTheNewStoreIsHeardToo() throws {
        let lock = NSLock()
        nonisolated(unsafe) var heard: XCTestExpectation?
        let watching = agents.watch { lock.withLock { heard?.fulfill() } }
        try FileManager.default.removeItem(at: folder.root)
        bus = try Bus.open(folder: folder, context: mac.context)
        XCTAssertEqual(try agents.read().things, [])
        // What was said of the old file has been said by now.
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        let change = expectation(description: "heard")
        change.assertForOverFulfill = false
        lock.withLock { heard = change }
        _ = try bus.reserve(wish(48, "full test run"), by: mac.session("s-1", folder: "checkout-redesign"))
        wait(for: [change], timeout: 30)
        withExtendedLifetime(watching) {}
    }

    /// The whole way: two `brow bus with` in processes of their own, the store between them, and
    /// an open panel that nobody tells to look.
    @MainActor
    func testTheScreenFollowsTwoCommandsInTwoProcesses() async throws {
        let tool = Bundle(for: Self.self).bundleURL.deletingLastPathComponent().appendingPathComponent("brow")
        try FileManager.default.createDirectory(at: folder.root, withIntermediateDirectories: true)
        func launch(_ purpose: String) throws -> Process {
            let process = Process(), end = folder.root.appendingPathComponent(purpose)
            process.executableURL = tool
            process.arguments = ["bus", "with", "staging", "--minutes", "5", "--for", purpose, "--about", "one deploy at a time", "--",
                                 "/bin/sh", "-c", "for i in $(seq 600); do [ -e \"$0\" ] && exit 0; sleep 0.05; done", end.path]
            process.environment = ["BROW_STATE_DIR": folder.root.path, "HOME": folder.root.path, "CFFIXED_USER_HOME": folder.root.path, "PATH": "/usr/bin:/bin"]
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try process.run()
            return process
        }
        func end(_ purpose: String) { FileManager.default.createFile(atPath: folder.root.appendingPathComponent(purpose).path, contents: nil) }
        let model = AgentsModel(source: BusAgents(folder: folder) { _ in [] })
        model.panelChanged(open: true)
        defer { model.panelChanged(open: false) }
        func thing() -> SharedThing? { model.reading.thing("staging") }
        func eventually(_ what: String, _ condition: () -> Bool) async {
            for _ in 0..<1500 where !condition() { try? await Task.sleep(for: .milliseconds(20)) }
            XCTAssertTrue(condition(), "\(what): \(String(describing: thing()))")
        }

        let first = try launch("deploy")
        await eventually("the first has it") { thing()?.hold?.purpose == "deploy" && thing()?.hold?.state == .held }
        XCTAssertEqual(thing()?.hold?.who, .terminal)
        XCTAssertEqual(thing()?.hold?.isCommand, true)
        XCTAssertEqual(AgentsWords.trailing(try XCTUnwrap(thing()), at: model.now).text, "5 min left")
        let second = try launch("tests")
        await eventually("the second waits") { thing()?.line.map(\.purpose) == ["tests"] }

        // Freed by the user: the second starts, and the first goes on, which the screen says.
        model.perform(.free("staging", try XCTUnwrap(thing()?.hold)))
        await eventually("the second has it") { thing()?.hold?.purpose == "tests" && thing()?.hold?.state == .held && thing()?.hold?.isGuess == false }
        XCTAssertNil(model.refusal)
        XCTAssertTrue(first.isRunning)
        XCTAssertEqual(AgentsWords.warning(try XCTUnwrap(thing()), at: model.now), "a command may still be running there")
        end("deploy")
        first.waitUntilExit()
        end("tests")
        second.waitUntilExit()
        await eventually("nobody has it") { thing() != nil && thing()?.hold == nil }
        XCTAssertEqual(thing()?.past.map(\.how), [.returned, .taken])
        XCTAssertNil(AgentsWords.warning(try XCTUnwrap(thing()), at: model.now), "its command is over")
    }

    func testADamagedStoreIsReadAgainWhenItIsPutRight() throws {
        let broken = HarnessFolder(root: folder.root.appendingPathComponent("broken"))
        try FileManager.default.createDirectory(at: broken.root, withIntermediateDirectories: true)
        try Data(repeating: 7, count: 9000).write(to: broken.database)
        let agents = BusAgents(folder: broken, context: mac.context) { _ in [] }
        XCTAssertThrowsError(try agents.read())
        XCTAssertThrowsError(try agents.keepForUser("test-box", from: nil))
        try FileManager.default.removeItem(at: broken.database)
        XCTAssertNoThrow(try agents.read())
    }

    /// Somebody new sees what the section is for, before anything of Brow is in an account; and
    /// the switch elsewhere turns it over.
    @MainActor
    func testTheSectionIsThereBeforeItIsOn() async throws {
        final class Switch: @unchecked Sendable { var isOn = false, fails = true }
        let turned = Switch(), store = try MadeUpLimits.store(now: MadeUpLimits.morning(), appDir: folder.root.path)
        let host = AgentsHost(model: MadeUpAgents.model(nil))
        host.model.isShown = false
        func until(_ condition: () -> Bool) async {
            for _ in 0..<3_000 where !condition() { try? await Task.sleep(for: .milliseconds(10)) }
        }
        host.start(store: store, isOn: { turned.isOn }, turnOn: {
            if turned.fails { throw BusAgents.Refused("There is no plugin in this copy.") }
            turned.isOn = true
        }, poster: HeldNoticesTests.Poster())
        await until { host.model.isShown }
        XCTAssertTrue(host.model.isShown)
        XCTAssertFalse(host.model.isOn)
        host.section.press(.main)
        XCTAssertFalse(host.model.isOn, "it could not be turned on")
        XCTAssertEqual(host.model.note, "There is no plugin in this copy.")
        turned.fails = false
        host.section.press(.main)
        XCTAssertTrue(host.model.isOn && turned.isOn)
        turned.isOn = false
        host.toolsChanged()
        await until { !host.model.isOn }
        XCTAssertFalse(host.model.isOn)
    }

    @MainActor
    func testTheAccountsByFolder() {
        let row = AccountRow(account: DiscoveredAccount(organizationUuid: "o", email: nil, tier: nil, configDir: "/made-up/work/", aliasDirs: ["/made-up/old"], tokenExpiresAt: nil),
                             name: "Work", snapshot: nil, status: .ok, tokenStatus: "")
        XCTAssertEqual(AgentsHost.accounts([row]).keys.sorted(), ["/made-up/old", "/made-up/work"])
    }
}
