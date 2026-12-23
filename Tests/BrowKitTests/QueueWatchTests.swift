// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import XCTest
@testable import GroveAppKit
import GroveCore
@testable import BrowKit

/// Who is told what when a session's account is nearly full, and when its queue waits.
@MainActor
final class QueueWatchTests: XCTestCase {
    private final class Poster: NotificationPosting, NotificationAnswering {
        var onAnswer: ((String, String, Bool) -> Void)?
        var status = NotificationAuthorization.allowed
        private(set) var posted: [LimitNotice] = []
        private(set) var removed: [String] = []
        private(set) var asked = 0
        func authorization() async -> NotificationAuthorization { status }
        func requestAuthorization() async -> NotificationAuthorization { asked += 1; status = .allowed; return status }
        func post(_ notice: LimitNotice) async { posted.append(notice) }
        func removePending() {}
        func removePending(ids: [String]) { removed += ids }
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
        XCTAssertEqual(poster.posted, [LimitNotice(id: "queue.s-checkout", kind: .queue(session: "s-checkout", account: "work"),
                                                   title: "Checkout: address step validation", body: "Work is at 96%. Personal has room.",
                                                   deliverAt: nil, action: "Move to Personal")])
        XCTAssertTrue(engine.asked.isEmpty, "Brow tells; the user moves")
        XCTAssertTrue(state.queues.moves.isEmpty)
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
        XCTAssertEqual(poster.posted, [LimitNotice(id: "queue.s-checkout", kind: .queue(session: "s-checkout", account: "team"),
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

    func testTheButtonOfTheNoticeMovesTheSessionAndShowsIt() async {
        start()
        await look()
        poster.onAnswer?("s-checkout", "work", false)
        XCTAssertEqual(opened, [.session("s-checkout")])
        XCTAssertTrue(state.queues.moves.isEmpty)
        poster.onAnswer?("s-checkout", "work", true)
        guard case .asking? = state.queues.moves["s-checkout"]?.phase else { return XCTFail("it is at work: asked first") }
        XCTAssertEqual(opened.count, 2)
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
