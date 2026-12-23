// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import XCTest
@testable import GroveAppKit
import GroveCore
@testable import BrowKit

/// Who is told what when a session's account is nearly full, and when its queue waits.
@MainActor
final class QueueWatchTests: XCTestCase {
    private final class Poster: @MainActor NotificationPosting, NotificationAnswering {
        var onAnswer: ((QueueNotice, Bool) -> Void)? { didSet { if let early { onAnswer?(early.0, early.1) }; early = nil } }
        /// The click that started Brow.
        var early: (QueueNotice, Bool)?
        var status = NotificationAuthorization.allowed
        private(set) var posted: [LimitNotice] = []
        private(set) var removed: [String] = []
        private(set) var asked = 0
        func authorization() async -> NotificationAuthorization { status }
        func requestAuthorization() async -> NotificationAuthorization { asked += 1; status = .allowed; return status }
        func post(_ notice: LimitNotice) async { posted.append(notice) }
        func removePending() {}
        func removePending(ids: [String]) { removed += ids }
        private(set) var takenBack: [String] = []
        func removeDelivered(ids: [String]) { takenBack += ids }
    }

    private let accounts = MadeUpQueue()
    private let poster = Poster()
    private let engine = StillEngine()
    private var state: AppState!
    private var watch: QueueWatch!
    private var opened: [PanelPlace] = []
    private var now = MadeUpQueue.now

    override func setUp() async throws {
        state = try SessionsWorld.make(now: MadeUpLimits.morning()).state
    }
    override func tearDown() async throws { (state, watch) = (nil, nil) }

    private func start(work: Double = 96, queue: [String] = ["default", "work", "team"]) {
        accounts.accounts[0].week = work
        accounts.fill(state, queue: queue, mover: engine)
        state.queues.now = { [unowned self] in now }
        watch = QueueWatch(state: state, poster: poster, open: { [unowned self] in opened.append($0) }, now: { [unowned self] in now })
    }

    private func look() async {
        state.queues.refreshLimits()
        watch.look()
        await watch.delivery?.value
    }

    func testASessionAtNinetyFivePerCentIsToldOfOnceAndNotMoved() async {
        start()
        await look()
        await look()
        XCTAssertEqual(poster.posted, [LimitNotice(id: "queue.s-checkout", kind: .queue(.init(session: "s-checkout", account: "work")),
                                                   title: "Checkout: address step validation", body: "Work is at 96% of its week. Personal has room.",
                                                   deliverAt: nil, action: "Move to Personal")])
        XCTAssertTrue(engine.asked.isEmpty, "Brow tells; the user moves")
        XCTAssertTrue(state.queues.moves.isEmpty)
    }

    /// "Brow tells you" is not true then, and the page of the queue says so.
    func testThePageKnowsThatMacOSShowsNoNotices() async {
        start()
        await state.queues.askAboutNotices()
        XCTAssertFalse(state.queues.isSilent)
        poster.status = .denied
        await state.queues.askAboutNotices()
        XCTAssertTrue(state.queues.isSilent)
        XCTAssertEqual(poster.asked, 0, "it only looks")
        poster.status = .notDetermined
        await state.queues.askAboutNotices()
        XCTAssertFalse(state.queues.isSilent, "it is asked for with the first queue")
    }

    /// A session without a title is listed by what was last typed into it.
    func testANotificationNeverShowsWhatWasTyped() async throws {
        start()
        for (project, rows) in state.recentSessionsByProject {
            state.recentSessionsByProject[project] = rows.map { row in
                guard row.sessionId == MadeUpQueue.session else { return row }
                let typed = ["The key is under the mat", "The offer is 40 thousand"]
                    .map { SessionPreview(prompt: $0, reply: nil, tool: nil, title: nil, turn: .unknown, at: nil) }
                let untitled = ProjectSessionRow(sessionId: row.sessionId, title: "The key is under the mat", cwd: row.cwd, location: row.location,
                                                 accountName: row.accountName, lastActivity: row.lastActivity, state: row.state, cmuxWorkspaceId: nil,
                                                 preview: typed[0])
                return untitled.with(state: row.state, preview: typed[1], lastActivity: row.lastActivity)
            }
        }
        let ref = try XCTUnwrap(state.session(id: MadeUpQueue.session))
        XCTAssertEqual(ref.title, "The offer is 40 thousand")
        await look()
        XCTAssertEqual(poster.posted.map(\.title), [(ref.cwd as NSString).lastPathComponent])
    }

    func testBelowTheLineOrWithoutAQueueNothingIsSaid() async {
        start(work: 94)
        await look()
        XCTAssertEqual(poster.posted, [])
        start(work: 99, queue: [])
        state.queues.save(QueueOrder([]), for: MadeUpQueue.session)
        await look()
        XCTAssertEqual(poster.posted, [])
    }

    func testAQueueWithNobodyFreeIsToldOfAtTheReset() async {
        start(work: 100, queue: ["default", "team"])
        await look()
        let reset = MadeUpQueue.now.addingTimeInterval((7 + 1 / 3) * 3600)
        XCTAssertEqual(poster.posted, [LimitNotice(id: "queue.s-checkout", kind: .queue(.init(session: "s-checkout", account: "team")),
                                                   title: "Checkout: address step validation", body: "Team has room again: the session can go on.",
                                                   deliverAt: reset, action: "Move to Team")])
        // The reset has come, and macOS has said so.
        now = reset.addingTimeInterval(60)
        await look()
        XCTAssertEqual(poster.posted.count, 1)
        XCTAssertEqual(poster.removed, [])
    }

    func testAWaitThatIsOverIsTakenBack() async {
        start(work: 100, queue: ["default", "team"])
        await look()
        state.queues.save(QueueOrder(["default", "team", "work"], current: "default"), for: MadeUpQueue.session)
        await look()
        XCTAssertEqual(poster.removed, ["queue.s-checkout"], "somebody has room now")
        XCTAssertEqual(poster.posted.last?.action, "Move to Personal")
        state.queues.save(QueueOrder(["default", "team"]), for: MadeUpQueue.session)
        await look()
        state.recentSessionsByProject = [:]
        await look()
        XCTAssertEqual(poster.removed, ["queue.s-checkout", "queue.s-checkout"], "the session is closed")
    }

    /// Nobody looks after them any more: they would stay, with a button that does nothing.
    func testProjectsSwitchedOffTakeTheirNoticesAlong() async throws {
        let store = try MadeUpLimits.store(count: 3, now: MadeUpLimits.morning(), appDir: Fixture.tempDir("queue-off-app").path) { _ in }
        let host = WorkspacesHost(store: store, folders: .beside(configFile: try Fixture.tempDir("queue-off").appendingPathComponent("config.json")),
                                  groveGuard: GroveAppGuard(runningBundleIdentifiers: { [] }), groveConfigExists: { true }, watchRunningApps: { _ in NSObject() })
        defer { host.stop() }
        host.poster = poster
        host.start()
        let own = try XCTUnwrap(host.state), watch = try XCTUnwrap(host.queueWatch)
        own.config.projects = state.config.projects
        (own.recentSessionsByProject, own.liveSessions) = (state.recentSessionsByProject, state.liveSessions)
        accounts.accounts[0].week = 96
        accounts.fill(own)
        watch.look()
        host.setEnabled(false)
        await watch.delivery?.value
        XCTAssertEqual(poster.posted.map(\.id), ["queue.s-checkout"])
        XCTAssertEqual(poster.takenBack.last, "queue.s-checkout")
        XCTAssertNil(host.queueWatch)
    }

    func testTheButtonOfTheNoticeMovesTheSessionAndShowsIt() async {
        start()
        await look()
        poster.onAnswer?(QueueNotice(session: "s-checkout", account: "work"), false)
        XCTAssertEqual(opened, [.session("s-checkout")])
        XCTAssertTrue(state.queues.moves.isEmpty)
        poster.onAnswer?(QueueNotice(session: "s-checkout", account: "work"), true)
        guard case .asking? = state.queues.moves["s-checkout"]?.phase else { return XCTFail("it is at work: asked first") }
        XCTAssertEqual(opened.count, 2)
    }

    /// Every account is full, and only the credits of the last one are left.
    func testCreditsAreCalledMoneyAndNotRoom() async {
        accounts.accounts[1].week = 97
        accounts.accounts[2].credits = .on
        start()
        state.queues.save(QueueOrder(["default", "work", "team"], endsOnCredits: true), for: MadeUpQueue.session)
        await look()
        XCTAssertEqual(poster.posted.last?.body, "Work is at 96% of its week. No other account has room. On Team it would go on with usage credits, for money.")
        XCTAssertEqual(poster.posted.last?.action, "Move to Team, on credits")
        XCTAssertEqual(state.queues.advice(for: accounts.ref(state)),
                       .credits(CreditsStep(account: "team", areOn: true, firstFree: "team", freeAt: MadeUpQueue.now.addingTimeInterval((7 + 1 / 3) * 3600))))
        accounts.accounts[2].credits = .off
        await look()
        guard case .waits = state.queues.advice(for: accounts.ref(state)) else { return XCTFail("credits are off there") }
    }

    func testTheNumberIsOfTheLimitThatIsFull() async {
        accounts.accounts[0].scoped = [.init(model: "Opus", used: 97, resetsAt: MadeUpQueue.now.addingTimeInterval(9_000), readAt: MadeUpQueue.now)]
        start(work: 40)
        for (project, rows) in state.recentSessionsByProject {
            state.recentSessionsByProject[project] = rows.map { row in
                guard row.sessionId == MadeUpQueue.session, let old = row.preview else { return row }
                let preview = SessionPreview(prompt: old.prompt, reply: old.reply, tool: old.tool, title: old.title, turn: old.turn, at: old.at,
                                             model: "claude-opus-4-9")
                return row.with(state: row.state, preview: preview, lastActivity: row.lastActivity)
            }
        }
        await look()
        XCTAssertEqual(poster.posted.last?.body, "Work is at 97% of its Opus week. Personal has room.")
    }

    /// The button was pressed while Brow was not running.
    func testAClickThatStartsBrowIsCarriedOutOnceTheSessionsAreRead() async {
        accounts.accounts[0].week = 96
        accounts.fill(state, mover: engine)
        let rows = state.recentSessionsByProject
        state.recentSessionsByProject = [:]
        poster.early = (QueueNotice(session: "s-checkout", account: "work"), true)
        watch = QueueWatch(state: state, poster: poster, open: { [unowned self] in opened.append($0) }, now: { MadeUpQueue.now })
        XCTAssertEqual(opened, [.session("s-checkout")])
        await look()
        XCTAssertTrue(state.queues.moves.isEmpty)
        state.recentSessionsByProject = rows
        await look()
        XCTAssertEqual(state.queues.moves["s-checkout"]?.to, "work")
    }

    func testAnEarlyClickIsNotCarriedOutLongAfterIt() async {
        accounts.accounts[0].week = 96
        accounts.fill(state, mover: engine)
        let rows = state.recentSessionsByProject
        state.recentSessionsByProject = [:]
        poster.early = (QueueNotice(session: "s-checkout", account: "work"), true)
        var clock = MadeUpQueue.now
        watch = QueueWatch(state: state, poster: poster, open: { _ in }, now: { clock })
        await look()
        clock += 600
        state.recentSessionsByProject = rows
        await look()
        XCTAssertTrue(state.queues.moves.isEmpty)
    }

    func testAnOldButtonIsCheckedAgain() async throws {
        start()
        await look()
        accounts.accounts[1].week = 100
        state.queues.refreshLimits()
        poster.onAnswer?(QueueNotice(session: "s-checkout", account: "work"), true)
        guard case .failed(let full, _)? = state.queues.moves["s-checkout"]?.phase else { return XCTFail("Personal is full by now") }
        XCTAssertTrue(full.hasPrefix("Personal is full until "), full)
        poster.onAnswer?(QueueNotice(session: "s-checkout", account: "renamed-since"), true)
        guard case .failed(let gone, _)? = state.queues.moves["s-checkout"]?.phase else { return XCTFail("nothing may stay under way") }
        XCTAssertEqual(gone, "Renamed-since is not set up here any more. Nothing was changed.")
        state.queues.move(accounts.ref(state), to: "renamed-since")
        XCTAssertEqual(state.queues.moves["s-checkout"]?.isUnderWay, false)
        XCTAssertTrue(engine.asked.isEmpty)
    }

    func testANoticeGoesOnceItsMoveBegins() async {
        start()
        await look()
        XCTAssertEqual(poster.takenBack, [])
        state.queues.move(accounts.ref(state), to: "work")
        state.queues.confirm("s-checkout")
        await look()
        XCTAssertEqual(poster.takenBack, ["queue.s-checkout"])
        engine.finish(.kept("Personal is signed out."))
    }

    func testTheFirstQueueAsksForLeaveToNotify() async {
        start(work: 10, queue: [])
        poster.status = .notDetermined
        state.queues.save(QueueOrder(["default", "work"]), for: MadeUpQueue.session)
        await watch.delivery?.value
        XCTAssertEqual(poster.asked, 1)
    }

    func testTheKeysOfTheEditor() {
        XCTAssertEqual(NotchKeyPress(keyCode: 126, characters: "", modifiers: [.option, .function], editingText: false).command, .section(.raise))
        XCTAssertEqual(NotchKeyPress(keyCode: 125, characters: "", modifiers: .option, editingText: false).command, .section(.lower))
        XCTAssertNil(NotchKeyPress(keyCode: 125, characters: "", modifiers: .option, editingText: true).command)
    }
}
