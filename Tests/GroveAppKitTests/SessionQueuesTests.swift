// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import GroveCore
import XCTest
@testable import GroveAppKit

/// The queues and moves the screens share, over invented files and an invented engine.
@MainActor
final class SessionQueuesTests: XCTestCase {
    private final class Files: QueueStoring, @unchecked Sendable {
        private let lock = NSLock()
        private var queues: [String: AccountQueue]
        private var failure: Error?
        init(_ queues: [String: AccountQueue] = [:], failure: Error? = nil) { (self.queues, self.failure) = (queues, failure) }
        func all() -> [String: AccountQueue] {
            let read = lock.withLock { queues }
            Thread.sleep(forTimeInterval: readingTakes)
            return read
        }
        var readingTakes: TimeInterval = 0
        /// How long a change takes to be on disk.
        var slowness: TimeInterval = 0
        func change(_ session: String, _ body: @Sendable (AccountQueue?) -> AccountQueue?) throws -> AccountQueue? {
            Thread.sleep(forTimeInterval: slowness)
            return try lock.withLock {
                if let failure { throw failure }
                queues[session] = body(queues[session])
                return queues[session]
            }
        }
        /// `brow queue`, while Brow runs.
        func set(_ queue: AccountQueue, for session: String) { lock.withLock { queues[session] = queue } }
        /// A move, once it has written down where the conversation goes on.
        func follow(from old: String, to new: String) { lock.withLock { queues[new] = queues.removeValue(forKey: old) } }
    }

    /// Goes through the steps it is given, one each time `go` is called.
    private final class Engine: SessionMoving, @unchecked Sendable {
        let gate = DispatchSemaphore(value: 0)
        let news: [MoveNews]
        let end: MoveEnd
        private(set) var asked: [(session: String, account: String, newTab: Bool)] = []
        private(set) var prompts: [String?] = []
        var losses: [String] = []
        /// What it has to say about Claude Code, and how often it was asked.
        var warning: String?
        private(set) var looks = 0
        init(_ news: [MoveNews] = [], end: MoveEnd) { (self.news, self.end) = (news, end) }

        /// Every name it was given for an account. Two cards may ask at once.
        var named: Set<String> { lock.withLock { heard } }
        private var heard: Set<String> = []
        private let lock = NSLock()
        private func hear(_ accounts: [AccountConfig]) { lock.withLock { heard.formUnion(accounts.map(\.name)) } }
        func losses(_ session: String, to account: AccountConfig, accounts: [AccountConfig]) async -> [String] {
            hear([account] + accounts)
            return losses
        }

        func alarm() async -> String? {
            looks += 1
            return warning
        }

        func move(_ session: String, to account: AccountConfig, accounts: [AccountConfig], newTab: Bool,
                  news tell: @escaping @Sendable (MoveNews) -> Void) async -> MoveEnd {
            asked.append((session, account.name, newTab))
            hear([account] + accounts)
            for item in news { tell(item) }
            await withCheckedContinuation { done in DispatchQueue.global().async { self.gate.wait(); done.resume() } }
            return end
        }
        func resume(_ session: String, cwd: String, on account: AccountConfig, accounts: [AccountConfig], options: ResumeOptions, saying: SessionMover.Saying?,
                    opening: @escaping SessionMover.Opening, news: @escaping @Sendable (MoveNews) -> Void) async -> MoveEnd {
            prompts.append(await saying?(session, account)?.text)
            return await move(session, to: account, accounts: accounts, newTab: false, news: news)
        }
        var works = true
        func isReady() async -> Bool { works }
        /// What moves that were cut off have come to, for the next one who asks.
        var left: [(session: String, from: String, to: String, cwd: String, end: MoveEnd)] = []
        private(set) var recoveries = 0
        func recover() async -> [(session: String, from: String, to: String, cwd: String, end: MoveEnd)] {
            recoveries += 1
            try? await Task.sleep(for: .milliseconds(50))
            defer { left = [] }
            return left
        }
    }

    private final class Limits: AccountLimitsProviding {
        let byName: [String: AccountLimits]
        init(_ byName: [String: AccountLimits]) { self.byName = byName }
        func limits(forConfigDirs dirs: [String]) -> AccountLimits? { dirs.compactMap { byName[($0 as NSString).lastPathComponent] }.first }
        /// Brow's names for them: "Personal" for the folder "personal".
        var isNamed = false
        func label(forConfigDirs dirs: [String]) -> AccountLabel? {
            isNamed ? dirs.first.map { AccountLabel(name: ($0 as NSString).lastPathComponent.capitalized, plan: nil) } : nil
        }
    }

    private func state(_ sessionState: SessionState = .yourTurn) -> AppState {
        let state = SnapshotMode.fixtureState()
        state.mayWrite = { false }
        state.queues.readLists = { _ in }
        state.queues.work = { _, _, _, _ in StoppedWork() }
        state.queues.announce = { [unowned self] in said.append($0) }
        state.queues.obstacles = [ws: [:]]
        state.config.accounts = ["work", "personal", "team"].map { AccountConfig(name: $0, configDir: "/made-up/" + $0) }
        state.recentSessionsByProject = [state.config.projects[0].id: [row("old", "work", sessionState)]]
        state.liveSessions = [LiveProcess(pid: 1, sessionId: "old", cwd: "/ws", status: "idle", accountName: "work"),
                              LiveProcess(pid: 2, sessionId: "other", cwd: "/ws2", status: "idle", accountName: "team")]
        return state
    }

    private var said: [String] = []
    private let ws = SessionQueues.Place(folder: "/ws", skipsPermissions: false)

    private func row(_ id: String, _ account: String, _ state: SessionState = .yourTurn, at: Date = Date(timeIntervalSince1970: 1_000)) -> ProjectSessionRow {
        ProjectSessionRow(sessionId: id, title: "Address step", cwd: "/ws", location: "checkout-redesign", accountName: account,
                          lastActivity: at, state: state, cmuxWorkspaceId: nil)
    }

    private func rows(_ state: AppState) -> [ProjectSessionRow] { state.recentSessionsByProject.values.joined().map { $0 } }
    private func ref(_ state: AppState) -> SessionRef { SessionRef(row: rows(state)[0]) }
    private func wait(_ what: String, _ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async {
        let end = Date().addingTimeInterval(30)
        while !condition(), Date() < end { try? await Task.sleep(nanoseconds: 5_000_000) }
        XCTAssertTrue(condition(), what, file: file, line: line)
    }

    // MARK: - The queue

    func testAChangeIsKeptUnderTheSessionAndOneAccountAloneIsNone() async {
        let state = state(), files = Files()
        state.queues.store = files
        var first = 0
        state.queues.onFirstQueue = { first += 1 }
        state.queues.toggle("personal", in: ref(state))
        await state.queues.pendingSave?.value
        XCTAssertEqual(files.all()["old"], AccountQueue(["/made-up/work", "/made-up/personal"]))
        state.queues.toggle("personal", in: ref(state))
        await state.queues.pendingSave?.value
        XCTAssertNil(files.all()["old"])
        XCTAssertEqual(first, 1)
    }

    func testQueuesOnDiskAreReadAndNamedByAccount() async {
        let state = state()
        state.queues.store = Files(["old": AccountQueue(["/made-up/team", "/made-up/work"], endsOnCredits: true)])
        await wait("read") { !state.queues.queues.isEmpty }
        let order = state.queues.order(of: "old", runningAs: "work")
        XCTAssertEqual(order.accounts, ["team", "work"])
        XCTAssertTrue(order.endsOnCredits)
    }

    func testAQueueThatCannotBeKeptIsSaid() async {
        let state = state()
        state.queues.store = Files(failure: GroveError.io("disk full"))
        state.queues.toggle("team", in: ref(state))
        await state.queues.pendingSave?.value
        XCTAssertTrue(state.actionError?.contains("The account queue was not saved") == true, state.actionError ?? "nil")
    }

    func testAChangeIsMadeOnTheQueueAsItIsOnDisk() async {
        let state = state(), files = Files(["old": AccountQueue(["/made-up/work", "/made-up/personal"])])
        state.queues.store = files
        await wait("read") { state.queues.isRead }
        files.set(AccountQueue(["/made-up/work", "/made-up/team"]), for: "old")
        state.queues.toggle("personal", in: ref(state))
        await state.queues.pendingSave?.value
        XCTAssertEqual(files.all()["old"], AccountQueue(["/made-up/work", "/made-up/team", "/made-up/personal"]), "Team was put there by brow queue")
        XCTAssertEqual(state.queues.queues, files.all())
        files.set(AccountQueue(["/made-up/work", "/made-up/personal"]), for: "old")
        state.queues.refresh()
        await wait("read again") { state.queues.queues == files.all() }
    }

    func testAReadingDuringAChangeDoesNotBringTheOldQueueBack() async {
        let state = state(), files = Files(["old": AccountQueue(["/made-up/work", "/made-up/personal"])])
        state.queues.store = files
        await wait("read") { state.queues.isRead }
        files.slowness = 0.2
        state.queues.toggle("team", in: ref(state))
        state.queues.reload()
        for _ in 0..<40 {
            XCTAssertEqual(state.queues.queues["old"]?.accounts.count, 3)
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        // The change comes while the files are being read.
        (files.slowness, files.readingTakes) = (0, 0.2)
        state.queues.reload()
        try? await Task.sleep(nanoseconds: 50_000_000)
        state.queues.toggle("team", in: ref(state))
        for _ in 0..<40 {
            XCTAssertEqual(state.queues.queues["old"]?.accounts.count, 2)
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
    }

    func testOtherRunningSessionsAreCounted() {
        let state = state()
        state.queues.save(QueueOrder(["team", "personal"]), for: "other")
        let accounts = state.config.accounts
        XCTAssertEqual(state.queues.others(on: accounts[0], besides: "old"), .init(running: 0, queued: 0))
        XCTAssertEqual(state.queues.others(on: accounts[1], besides: "old"), .init(running: 0, queued: 1))
        XCTAssertEqual(state.queues.others(on: accounts[2], besides: "old"), .init(running: 1, queued: 0))
        state.queues.save(QueueOrder(["team", "personal"]), for: "closed long ago")
        XCTAssertEqual(state.queues.others(on: accounts[1], besides: "old").queued, 1)
    }

    func testTheKeysReachEveryRowOfTheEditor() {
        let state = state()
        state.queues.save(QueueOrder(["work", "personal"]), for: "old")
        state.route = .queue("old")
        XCTAssertTrue(state.queueKey(.down))
        XCTAssertEqual(state.queues.focus, "work")
        _ = state.queueKey(.down)
        _ = state.queueKey(.raise)
        XCTAssertEqual(state.queues.order(of: "old", runningAs: "work").accounts, ["personal", "work"])
        XCTAssertEqual(state.queues.focus, "personal", "the ring goes with the account")
        for _ in 0..<9 { _ = state.queueKey(.down) }
        XCTAssertEqual(state.queues.focus, QueueListRow.credits)
        _ = state.queueKey(.toggle)
        XCTAssertTrue(state.queues.order(of: "old", runningAs: "work").endsOnCredits)
        state.route = .projects
        XCTAssertFalse(state.queueKey(.down))
    }

    /// The launch form is worked by the keyboard alone too: a session goes on elsewhere without the mouse.
    func testTheKeysChooseTheAccountsOfTheLaunchForm() {
        let state = state()
        state.beginResume(SessionRef(sessionId: "s1", cwd: "/ws", accountName: "work", title: "t", isLive: false, lastActivity: Date()))
        XCTAssertFalse(state.queueKey(.toggle), "nothing has the focus yet")
        XCTAssertTrue(state.queueKey(.down))
        XCTAssertEqual(state.queues.focus, "work")
        XCTAssertTrue(state.queueKey(.toggle))
        XCTAssertEqual(state.launchRequest?.order.accounts, [], "clicked away: the next one is where it starts")
        for _ in 0..<9 { _ = state.queueKey(.down) }
        XCTAssertEqual(state.queues.focus, "team", "the step on credits is not shown here")
        _ = state.queueKey(.toggle)
        XCTAssertEqual(state.launchRequest?.account, "team")
        _ = state.queueKey(.down)
        _ = state.queueKey(.toggle)
        _ = state.queueKey(.raise)
        XCTAssertEqual(state.launchRequest?.order.accounts, ["work", "team"])
        XCTAssertEqual(state.launchRequest?.hasNewOrder, true)
        state.cancelLaunch()
        XCTAssertFalse(state.queueKey(.down))
        state.beginResume(SessionRef(sessionId: "s1", cwd: "/ws", accountName: "work", title: "t", isLive: false, lastActivity: Date()))
        XCTAssertNil(state.queues.focus)
        XCTAssertEqual(state.launchRequest?.order.accounts, ["work"])
    }

    // MARK: - The move

    func testAMoveShowsItsStepsAndKeepsTheCard() async {
        let state = state()
        let engine = Engine([.step(.checking), .session("new"), .step(.ending), .step(.starting)],
                            end: .moved(session: "new", pause: 3, note: nil))
        state.queues.mover = engine
        state.queues.save(QueueOrder(["work", "personal"]), for: "old")
        let card = rows(state)[0].id
        state.queues.move(ref(state), to: "personal")
        await wait("the last step") { state.queues.moves["old"]?.phase == .running(.starting) }
        XCTAssertEqual(said, ["Moving to personal", "End on work", "Start on personal"], "the steps are said aloud")
        // The index finds the copy while the old session is still in the list.
        XCTAssertEqual(state.queues.followed([row("new", "personal"), row("old", "work", .closed)]).map(\.sessionId), ["old"], "one card")
        engine.gate.signal()
        await wait("done") { state.queues.moves["old"]?.isMoved == true }
        XCTAssertEqual(rows(state).map(\.sessionId), ["new"], "the card goes on as the copy at once")
        XCTAssertEqual(rows(state).map(\.id), [card], "and is the same card")
        XCTAssertEqual(rows(state)[0].accountName, "personal")
        XCTAssertEqual(state.queues.current(of: "old"), "new", "a page open on it follows")
        XCTAssertEqual(state.queues.queues["new"]?.accounts, ["/made-up/work", "/made-up/personal"])
        let later = state.queues.followed([row("new", "personal"), row("old", "work", .closed)])
        XCTAssertEqual(later.map(\.sessionId), ["new"])
        XCTAssertEqual(later.map(\.id), [card])
    }

    /// What really happens: the old process ends, and then the index knows only the copy.
    func testTheCardStandsStillWhileTheOldProcessIsGoneAndTheListHasOnlyTheCopy() async {
        let state = state(.working)
        let engine = Engine([.session("new"), .step(.ending), .step(.starting)], end: .moved(session: "new", pause: 3, note: nil))
        state.queues.mover = engine
        let project = state.config.projects[0].id
        state.recentSessionsByProject[project]!.insert(row("above", "team"), at: 0)
        state.recentSessionsByProject[project]!.append(row("below", "team"))
        let before = rows(state)
        state.queues.move(SessionRef(row: before[1]), to: "personal")
        state.queues.confirm("old")
        await wait("the last step") { state.queues.moves["old"]?.phase == .running(.starting) }
        state.applyLive([])
        XCTAssertEqual(rows(state).map(\.id), before.map(\.id))
        XCTAssertEqual(rows(state)[1].state, .working, "neither closed nor anything else")
        func index(_ list: [ProjectSessionRow]) -> SessionIndex {
            SessionIndex(rows: [project: list], counts: [:], byProject: [:], other: [], otherFolders: [], live: [])
        }
        state.apply(index([row("above", "team"), row("new", "personal", .closed), row("below", "team")]))
        XCTAssertEqual(rows(state).map(\.id), before.map(\.id), "one card, in its place")
        XCTAssertEqual(rows(state)[1], before[1])
        state.apply(index([row("above", "team"), row("below", "team")]))
        XCTAssertEqual(rows(state).map(\.id), before.map(\.id), "also when the list has neither")
        XCTAssertEqual(SessionMenu.items(for: SessionRef(row: rows(state)[1]), state: state, onAskDelete: {}).map(\.id), ["copy-id", "reveal"])
        XCTAssertEqual(state.queues.card(of: "new", isLive: false, lastActivity: .distantPast, among: ["new"]), "old", "a list that is not the index's shows the copy on it")
        XCTAssertNotNil(state.pageHead(of: "old")?.ref)
        engine.gate.signal()
        await wait("done") { state.queues.moves["old"]?.isMoved == true }
        XCTAssertEqual(rows(state).map(\.sessionId), ["above", "new", "below"])
        XCTAssertEqual(rows(state).map(\.id), before.map(\.id))
    }

    /// The page was opened on the first id, and stays with the conversation through the next move.
    func testASecondMoveFromTheSamePageKeepsThePage() async {
        for end in [MoveEnd.moved(session: "third", pause: 1, note: nil), .returned("It did not start.")] {
            let state = state(.working)
            let first = Engine([.session("new")], end: .moved(session: "new", pause: 3, note: nil))
            first.gate.signal()
            state.queues.mover = first
            state.queues.move(ref(state), to: "personal")
            state.queues.confirm("old")
            await wait("moved") { state.queues.current(of: "old") == "new" }
            let second = Engine([.session("third")], end: end)
            state.queues.mover = second
            state.queues.move(ref(state), to: "team")
            XCTAssertEqual(state.queues.current(of: "old"), "new", "while it asks")
            XCTAssertEqual(state.pageHead(of: "old")?.ref.sessionId, "new")
            state.queues.dismiss("old")
            XCTAssertEqual(state.queues.current(of: "old"), "new", "after Cancel")
            XCTAssertEqual(state.queues.followed([row("new", "personal"), row("old", "work", .closed)]).map(\.sessionId), ["new"], "one card still")
            state.queues.move(ref(state), to: "team")
            state.queues.confirm("old")
            await wait("under way") { state.queues.moves["old"]?.newSession == "third" }
            XCTAssertEqual(state.pageHead(of: "old")?.ref.sessionId, "new")
            second.gate.signal()
            await wait("over") { state.queues.moves["old"]?.isUnderWay == false }
            let isMoved = state.queues.moves["old"]?.isMoved == true
            XCTAssertEqual(state.queues.current(of: "old"), isMoved ? "third" : "new")
            XCTAssertEqual(rows(state).map(\.id), ["/ws\u{0}old"])
        }
    }

    func testAnOldSessionOpenedByHandHasItsOwnCard() async {
        let state = state()
        let engine = Engine([.session("new")], end: .moved(session: "new", pause: 3, note: nil))
        engine.gate.signal()
        state.queues.mover = engine
        state.queues.move(ref(state), to: "personal")
        await wait("done") { state.queues.moves["old"]?.isMoved == true }
        let both = state.queues.followed([row("new", "personal"), row("old", "work")])
        XCTAssertEqual(both.map(\.sessionId), ["new", "old"])
        XCTAssertEqual(Set(both.map(\.id)).count, 2)
        // Closed again, it is a conversation of its own, and the only one with what was said in it.
        let closed = state.queues.followed([row("new", "personal"), row("old", "work", .closed, at: Date().addingTimeInterval(60))])
        XCTAssertEqual(closed.map(\.id), both.map(\.id))
        XCTAssertEqual(state.queues.followed([row("new", "personal"), row("old", "work", .closed)]).map(\.sessionId), ["new"])
    }

    /// The engine takes the queue along before the copy is up.
    func testAQueueChangedWhileItsSessionMovesIsTheSameQueue() async {
        let state = state()
        let files = Files(["old": AccountQueue(["/made-up/work", "/made-up/personal"])])
        state.queues.store = files
        await wait("read") { state.queues.isRead }
        let engine = Engine([.session("new"), .step(.starting)], end: .moved(session: "new", pause: 3, note: nil))
        state.queues.mover = engine
        state.queues.move(ref(state), to: "personal")
        await wait("starting") { state.queues.moves["old"]?.phase == .running(.starting) }
        files.follow(from: "old", to: "new")
        state.queues.toggle("team", in: ref(state))
        await state.queues.pendingSave?.value
        let three = ["/made-up/work", "/made-up/personal", "/made-up/team"]
        XCTAssertEqual(files.all(), ["new": AccountQueue(three)], "the click before the queues are read again")
        state.queues.reload()
        await wait("read again") { state.queues.queues["new"]?.accounts == three }
        XCTAssertEqual(state.queues.order(of: "old", runningAs: "work").accounts, ["work", "personal", "team"])
        state.queues.toggle("personal", in: ref(state))
        await state.queues.pendingSave?.value
        XCTAssertEqual(files.all(), ["new": AccountQueue(["/made-up/work", "/made-up/team"])], "and the one after")
        engine.gate.signal()
        await wait("done") { state.queues.moves["old"]?.isMoved == true }
        XCTAssertEqual(state.queues.queues["new"]?.accounts, ["/made-up/work", "/made-up/team"])
    }

    /// What is under way in a session is still being read when its card has gone on to something else.
    func testAReadingThatComesLateMovesNothing() async {
        for opensInstead in [false, true] {
            let state = state(.working), read = DispatchSemaphore(value: 0)
            let engine = Engine(end: .kept("It did not open."))
            state.queues.mover = engine
            state.queues.work = { _, _, _, _ in read.wait(); return StoppedWork() }
            state.queues.move(ref(state), to: "personal")
            guard case .asking? = state.queues.moves["old"]?.phase else { return XCTFail("it asks first") }
            if opensInstead {
                state.queues.resume(ref(state), on: "team", options: ResumeOptions(), saying: nil, opening: { _, _, _ in })
            } else {
                state.queues.refuse(ref(state), to: "team", because: "Team is signed out.")
            }
            let said = state.queues.moves["old"]
            read.signal()
            try? await Task.sleep(for: .milliseconds(300))
            XCTAssertEqual(state.queues.moves["old"], said)
            XCTAssertEqual(engine.asked.map(\.account), opensInstead ? ["team"] : [])
            engine.gate.signal()
        }
    }

    /// Its reasons are read on the card and its words in the terminal. In Grove's config an account
    /// is called by its login's email.
    func testTheEngineCallsTheAccountsWhatTheirUserCallsThem() async {
        let names: Set = ["Work", "Personal", "Team"]
        for isLive in [true, false] {
            let engine = Engine(end: .kept("Personal is signed out."))
            engine.gate.signal()
            let (state, limits) = isLive ? (state(), Limits([:])) : closedState(engine, ["work": 20])
            limits.isNamed = true
            state.limitsProvider = limits
            state.queues.mover = engine
            if isLive { state.queues.move(ref(state), to: "personal") } else { await state.resume(closed, on: state.config.accounts[1]) }
            await wait("over") { state.queues.moves["old"].map { !$0.isUnderWay } == true }
            XCTAssertEqual(engine.asked.map(\.account), ["Personal"])
            XCTAssertEqual(engine.named, names)
            guard !isLive else { continue }
            engine.gate.signal()
            await state.resume(closed, on: state.config.accounts[0])
            XCTAssertEqual(engine.asked.map(\.account), ["Personal", "Work"], "as itself too")
            XCTAssertEqual(engine.named, names)
        }
    }

    func testAMoveToAnAccountThatWentWhileItAskedSaysSo() async {
        let state = state(.working)
        state.queues.mover = Engine(end: .kept(""))
        state.queues.move(ref(state), to: "personal")
        state.config.accounts.removeAll { $0.name == "personal" }
        state.queues.confirm("old")
        guard case .failed(let words, false)? = state.queues.moves["old"]?.phase else { return XCTFail("the button did nothing") }
        XCTAssertEqual(words, "personal is not set up here any more. Nothing was changed.")
    }

    /// `brow move`, ended in the middle while Brow runs.
    func testAMoveSomebodyElseLeftIsSettledWhenThePanelOpens() async {
        let state = state()
        let engine = Engine([.session("new")], end: .moved(session: "new", pause: 3, note: nil))
        engine.gate.signal()
        state.queues.mover = engine
        state.queues.move(ref(state), to: "personal")
        await wait("done") { state.queues.moves["old"]?.isMoved == true }
        engine.left = [("new", "/made-up/personal", "/made-up/team", "/ws", .returned("It was stopped.", note: nil))]
        state.queues.refresh()
        state.queues.refresh()
        await wait("settled") { state.queues.moves["old"]?.phase == .failed("It was stopped. It is back on personal, where it was.", inNewTab: false) }
        XCTAssertEqual(engine.recoveries, 1, "one at a time")
        XCTAssertNil(state.queues.moves["new"], "on the card the conversation has")
    }

    func testASessionAtWorkIsAskedAboutFirst() async {
        let state = state(.working)
        let engine = Engine(end: .moved(session: "new", pause: nil, note: nil))
        state.queues.mover = engine
        state.queues.move(ref(state), to: "team")
        guard case .asking? = state.queues.moves["old"]?.phase else { return XCTFail("not asked") }
        XCTAssertTrue(engine.asked.isEmpty)
        state.queues.dismiss("old")
        XCTAssertNil(state.queues.moves["old"])
        state.queues.move(ref(state), to: "team")
        state.queues.confirm("old")
        await wait("begun") { engine.asked.count == 1 }
        XCTAssertEqual(engine.asked[0].account, "team")
        engine.gate.signal()
        await wait("done") { state.queues.moves["old"]?.isMoved == true }
    }

    /// Its turn is over, and its agents would stop without a word.
    /// A Claude Code that loses something is not found out by the session that is moved.
    func testAClaudeCodeThatLosesThingsIsAskedAboutFirst() async {
        let state = state(), engine = Engine(end: .moved(session: "new", pause: nil, note: nil))
        engine.warning = "Claude Code 2.1.360 is new. Brow's test copy lost: the goal."
        state.queues.mover = engine
        // Nobody has opened the panel or asked before: the click itself waits for the answer.
        state.queues.move(ref(state), to: "personal")
        await wait("asked") { state.queues.moves["old"]?.phase == .asking("Claude Code 2.1.360 is new. Brow's test copy lost: the goal. Move it all the same?") }
        XCTAssertEqual(engine.asked.count, 0)
        state.queues.confirm("old")
        await wait("moved by hand all the same") { engine.asked.count == 1 }
        engine.gate.signal()
        await wait("done") { state.queues.moves["old"]?.isMoved == true }
    }

    func testClaudeCodeIsLookedAtWhereAMoveIsNear() async {
        let state = state(), engine = Engine(end: .kept("")), files = Files()
        state.queues.mover = engine
        state.queues.store = files
        await wait("read") { state.queues.isRead }
        state.queues.refresh()
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(engine.looks, 0, "the panel is closed, and nobody has a queue")
        files.set(AccountQueue(["/made-up/work", "/made-up/personal"]), for: "old")
        state.queues.reload()
        await wait("the queue") { !state.queues.queues.isEmpty }
        state.queues.refresh()
        await wait("looked") { engine.looks == 1 }
        state.config.accounts = [state.config.accounts[0]]
        XCTAssertNil(state.queues.rehearse(), "with one account nothing is moved")
    }

    func testWhatRunsBehindATurnIsAskedAbout() async {
        let state = state()
        let engine = Engine(end: .moved(session: "new", pause: nil, note: nil))
        state.queues.mover = engine
        state.queues.work = { _, _, _, _ in StoppedWork(agents: 2, commands: ["npm test"]) }
        state.queues.move(ref(state), to: "personal")
        await wait("asked") { if case .asking? = state.queues.moves["old"]?.phase { true } else { false } }
        XCTAssertEqual(state.queues.moves["old"]?.phase,
                       .asking("Its turn is over, but this stops 2 agents and “npm test”. Claude takes this up again on personal."))
        XCTAssertTrue(engine.asked.isEmpty)
        state.route = .session("old")
        XCTAssertTrue(state.answerMove(false), "Esc")
        XCTAssertNil(state.queues.moves["old"])
        XCTAssertFalse(state.answerMove(false), "the next Esc goes back")
    }

    /// What a move takes for good is said before it, also of a session that does nothing.
    func testWhatOnlyItsUserCanBringBackIsAskedAbout() async {
        let command = "Your command “make run” stops. Start it again yourself."
        for (work, text) in [(StoppedWork(), command),
                             (StoppedWork(agents: 1), "Its turn is over, but this stops 1 agent. Claude takes this up again on personal. " + command)] {
            let state = state()
            let engine = Engine(end: .moved(session: "new", pause: nil, note: nil))
            engine.losses = [command]
            state.queues.mover = engine
            state.queues.work = { _, _, _, _ in work }
            state.queues.move(ref(state), to: "personal")
            await wait("asked") { state.queues.moves["old"]?.phase == .asking(text) }
            XCTAssertTrue(engine.asked.isEmpty)
            state.queues.confirm("old")
            await wait("begun") { engine.asked.count == 1 }
            engine.gate.signal()
            await wait("done") { state.queues.moves["old"]?.isMoved == true }
        }
    }

    /// A card is one element for VoiceOver, and the keys go to the one with the focus: what is
    /// drawn as buttons under the accounts has to be reachable both ways.
    func testTheKeysAndVoiceOverReachWhatTheCardOffers() async {
        let state = state(.working)
        let limits = Limits(["work": AccountLimits(fiveHour: nil, weekly: 97, stale: false, weeklyResetsAt: Date().addingTimeInterval(7_200)),
                             "personal": AccountLimits(fiveHour: nil, weekly: 20, stale: false)])
        state.limitsProvider = limits
        let engine = Engine([.session("new"), .step(.ending)], end: .kept("It did not end."))
        state.queues.mover = engine
        state.route = .session("old")
        let ref = ref(state)
        func actions() -> [String] { QueueSpeech.actions(for: ref, state: state).map(\.title) }
        XCTAssertEqual(actions(), ["Move to personal", "Accounts for this session"])
        XCTAssertEqual(QueueSpeech.line(for: ref, state: state, models: []), "Nearly full, and personal has room")
        XCTAssertFalse(state.answerMove(true), "↩ is not the button's: it goes to the session")
        XCTAssertTrue(state.moveKey())
        XCTAssertEqual(actions(), ["Move to personal", "Cancel", "Accounts for this session"])
        XCTAssertTrue(state.answerMove(true))
        await wait("under way") { state.queues.moves["old"]?.phase == .running(.ending) }
        XCTAssertEqual(actions(), [])
        XCTAssertEqual(state.queues.headline(for: ref, state: .closed, models: []), .moving(to: "personal"))
        XCTAssertFalse(state.answerMove(false), "nothing to answer")
        XCTAssertTrue(state.moveKey(), "the key is the card's, and does nothing")
        XCTAssertEqual(engine.asked.count, 1)
        engine.gate.signal()
        await wait("over") { state.queues.moves["old"]?.isUnderWay == false }
        XCTAssertEqual(QueueSpeech.line(for: ref, state: state, models: []), "It did not end. Nothing was changed.")
        XCTAssertEqual(actions().first, "Dismiss")
        withExtendedLifetime(limits) {}
    }

    func testAFullAccountIsAskedAboutAndASignedOutOneIsNotOffered() async {
        let state = state()
        let reset = Date().addingTimeInterval(7_200)
        func used(_ week: Double) -> AccountLimits { AccountLimits(fiveHour: nil, weekly: week, stale: false, weeklyResetsAt: reset) }
        let limits = Limits(["work": used(97), "personal": used(30), "team": used(100)])
        state.limitsProvider = limits
        let engine = Engine(end: .kept(""))
        state.queues.mover = engine
        state.queues.obstacles[ws] = ["personal": .untrusted(folder: "/ws")]
        let move = SessionMenu.items(for: ref(state), state: state, onAskDelete: {}).first { $0.id == "move-to" }
        guard case .submenu(let accounts)? = move?.kind else { return XCTFail("no menu") }
        XCTAssertEqual(accounts.map(\.enabled), [false, true])
        XCTAssertEqual(accounts[0].detail, "open this folder once as personal")
        XCTAssertTrue(accounts[1].detail?.hasPrefix("full until") == true)
        XCTAssertNotEqual(state.queues.advice(for: ref(state)), .move(to: "personal"), "the card follows the same rule")
        state.queues.move(ref(state), to: "team")
        guard case .asking(let question)? = state.queues.moves["old"]?.phase else { return XCTFail("not asked") }
        XCTAssertTrue(question.hasPrefix("team is full until") && question.hasSuffix("Move it all the same?"), question)
        state.queues.obstacles[ws] = nil
        state.queues.readiness = { _, _, _, _ in nil }
        XCTAssertEqual(state.queues.advice(for: ref(state)), .none, "not offered before the folder has been looked at")
        await wait("looked at") { state.queues.obstacles[ws] != nil }
        XCTAssertEqual(state.queues.advice(for: ref(state)), .move(to: "personal"))
        withExtendedLifetime(limits) {}
    }

    func testAFailureSaysWhatHappenedAndThatNothingIsLost() async {
        for (end, phase) in [
            (MoveEnd.kept("Personal is signed out. Sign in and try again."),
             SessionMove.Phase.failed("Personal is signed out. Sign in and try again. Nothing was changed.", inNewTab: false)),
            (.returned("The session did not start."), .failed("The session did not start. It is back on work, where it was.", inNewTab: false)),
            (.returned("The session did not start.", note: "A command you had started with ! was stopped. Start it again."),
             .failed("The session did not start. It is back on work, where it was. A command you had started with ! was stopped. Start it again.", inNewTab: false)),
            (.keptUnlessInNewTab("It can open in a new tab."), .failed("It can open in a new tab.", inNewTab: true)),
            (.lost("There was no terminal."), .lost("There was no terminal.")),
        ] {
            let state = state()
            let engine = Engine([.session("new"), .returning], end: end)
            engine.gate.signal()
            state.queues.mover = engine
            state.queues.move(ref(state), to: "personal")
            await wait("over") { state.queues.moves["old"]?.isUnderWay == false }
            XCTAssertEqual(state.queues.moves["old"]?.phase, phase)
            XCTAssertEqual(rows(state).map(\.sessionId), ["old"])
            XCTAssertEqual(state.queues.current(of: "old"), "old")
            state.queues.dismiss("old")
            XCTAssertNil(state.queues.moves["old"])
        }
    }

    func testWhatAMoveHasCostIsReadToVoiceOverUntilItIsDismissed() async {
        let state = state(), ref = ref(state), note = "The scheduled jobs did not come along. Have Claude create them again."
        let engine = Engine([.session("new")], end: .moved(session: "new", pause: 3, note: note))
        engine.gate.signal()
        state.queues.mover = engine
        state.queues.move(ref, to: "personal")
        await wait("over") { state.queues.moves["old"]?.isMoved == true }
        XCTAssertEqual(QueueSpeech.line(for: ref, state: state, models: []), note)
        XCTAssertEqual(QueueSpeech.actions(for: ref, state: state).first?.title, "Dismiss")
        state.queues.dismiss("old")
        XCTAssertNil(QueueSpeech.line(for: ref, state: state, models: []))
    }

    func testTheMenuOffersTheMoveOnlyWhileTheSessionRuns() {
        let state = state()
        func ids(_ ref: SessionRef) -> [String] { SessionMenu.items(for: ref, state: state, onAskDelete: {}).map(\.id) }
        XCTAssertFalse(ids(ref(state)).contains("move-to"), "there is no engine")
        state.queues.mover = Engine(end: .kept(""))
        XCTAssertTrue(ids(ref(state)).contains("move-to"))
        XCTAssertFalse(ids(SessionRef(row: row("old", "work", .closed))).contains("move-to"))
    }

    // MARK: - A closed session

    private var closed: SessionRef { SessionRef(row: row("old", "work", .closed)) }

    private func closedState(_ engine: Engine, _ used: [String: Double]) -> (AppState, Limits) {
        let state = state(.closed)
        state.liveSessions = []
        state.allLiveProcessesOverride = []
        state.fileExists = { _ in true }
        state.queues.readiness = { _, _, _, _ in nil }
        state.queues.mover = engine
        let limits = Limits(used.mapValues { AccountLimits(fiveHour: nil, weekly: $0, stale: false, weeklyResetsAt: Date().addingTimeInterval(7_200)) })
        state.limitsProvider = limits
        return (state, limits)
    }

    func testTheButtonNamesTheAccountBeforeTheClick() async {
        let engine = Engine(end: .kept(""))
        let (state, limits) = closedState(engine, ["work": 97, "personal": 30, "team": 12])
        XCTAssertEqual(state.queues.offer(for: closed), ResumeOffer(account: "team", title: "Resume on team", used: 12))
        XCTAssertEqual(SessionMenu.items(for: closed, state: state, onAskDelete: {}).first?.title, "Resume on team")
        // ⌘↩: the form, with the same account chosen.
        state.beginResume(closed)
        XCTAssertEqual(state.launchRequest?.account, "team")
        XCTAssertEqual(state.launchRequest?.originAccount, "work")
        state.cancelLaunch()

        state.queues.save(QueueOrder(["work", "personal", "team"]), for: "old")
        XCTAssertEqual(state.queues.offer(for: closed).account, "personal", "the next of its queue")
        state.beginResume(closed)
        XCTAssertEqual(state.launchRequest?.account, "personal")
        XCTAssertEqual(state.launchRequest?.nextAccounts, ["team", "work"])
        state.cancelLaunch()

        state.queues.readiness = { dir, _, _, _ in dir.hasSuffix("personal") ? .neverOpened : nil }
        await state.queues.lookForObstacles(in: "/ws", skipsPermissions: false)
        XCTAssertEqual(state.queues.offer(for: closed).account, "team")
        withExtendedLifetime(limits) {}
    }

    func testAClosedSessionWithRoomSaysResumeAndNothingMore() {
        let (state, limits) = closedState(Engine(end: .kept("")), ["work": 60, "personal": 0])
        XCTAssertEqual(state.queues.offer(for: closed), ResumeOffer(account: "work", title: "Resume"))
        withExtendedLifetime(limits) {}
    }

    func testOneClickOpensItWhereTheButtonSaysAndItsCardFollows() async {
        let engine = Engine([.step(.checking), .session("new"), .step(.starting)], end: .moved(session: "new", pause: nil, note: nil))
        let (state, limits) = closedState(engine, ["work": 97, "personal": 30])
        await state.resume(closed)
        await wait("asked") { state.queues.moves["old"]?.phase == .running(.starting) }
        XCTAssertEqual(engine.asked.map(\.account), ["personal"])
        XCTAssertEqual(state.queues.moves["old"]?.steps, [.checking, .starting, .going], "nothing is ended")
        await state.resume(closed)
        XCTAssertEqual(engine.asked.count, 1, "a second click does nothing")
        engine.gate.signal()
        await wait("done") { state.queues.moves["old"]?.isMoved == true }
        XCTAssertEqual(rows(state).map(\.sessionId), ["new"])
        withExtendedLifetime(limits) {}
    }

    /// The queue is what the user made it: a click on Resume is no change of it, or somebody
    /// else would pay with usage credits.
    func testAResumeLeavesTheQueueAsItIs() async {
        let files = Files(["old": AccountQueue(["/made-up/personal", "/made-up/work", "/made-up/team"], endsOnCredits: true)])
        let before = files.all()
        for (used, account) in [(20.0, "work"), (97, "team")] {
            let engine = Engine(end: .moved(session: "old", pause: nil, note: nil))
            let (state, limits) = closedState(engine, ["work": used, "personal": 30, "team": 30])
            state.queues.store = files
            await wait("read") { !state.queues.queues.isEmpty }
            engine.gate.signal()
            await state.resume(closed)
            await wait("asked") { engine.asked.map(\.account) == [account] }
            await state.queues.pendingSave?.value
            XCTAssertEqual(files.all(), before)
            withExtendedLifetime(limits) {}
        }
        // The form shows it from the account it opens on. Started as it is, nothing changes.
        let (state, limits) = closedState(Engine(end: .kept("")), ["work": 20, "personal": 30, "team": 30])
        state.queues.store = files
        await wait("read") { !state.queues.queues.isEmpty }
        state.beginResume(closed)
        let request = state.launchRequest!
        XCTAssertEqual([request.account] + request.nextAccounts, ["work", "team", "personal"])
        _ = state.queueLaunch(request)
        await state.queues.pendingSave?.value
        XCTAssertEqual(files.all(), before)
        withExtendedLifetime(limits) {}
    }

    /// Under its own account it is the same engine, which sees to it that it opens once.
    func testItsOwnAccountIsOpenedByTheEngineOnce() async {
        let engine = Engine(end: .kept("There was no terminal to start the session in."))
        let (state, limits) = closedState(engine, ["work": 20, "personal": 30])
        async let first: Void = state.resume(closed)
        await wait("asked") { engine.asked.count == 1 }
        await state.resume(closed)
        await state.resume(closed, on: state.config.accounts[1])
        XCTAssertEqual(engine.asked.map(\.account), ["work"], "neither again nor elsewhere before it is up")
        XCTAssertNil(state.queues.moves["old"], "it does not go anywhere")
        engine.gate.signal()
        await first
        XCTAssertEqual(state.actionError, "There was no terminal to start the session in.")

        // The other way round: on its way to another account.
        await state.resume(closed, on: state.config.accounts[1])
        await wait("asked") { engine.asked.count == 2 }
        await state.resume(closed, on: state.config.accounts[0])
        XCTAssertEqual(engine.asked.map(\.account), ["work", "personal"])
        engine.gate.signal()
        await wait("over") { state.queues.moves["old"]?.isUnderWay == false }
        withExtendedLifetime(limits) {}
    }

    /// The engine needs a tool of its own in place. A session opens as itself without it.
    func testWithoutItsEngineASessionStillOpensAsItself() async {
        let engine = Engine(end: .kept(""))
        engine.works = false
        let (state, limits) = closedState(engine, ["work": 20])
        let runner = ScriptedRunner(responses: ["ping": .ok("PONG")])
        state.cmuxOverride = stubbedCmux(runner)
        async let first: Void = state.resume(closed)
        async let second: Void = state.resume(closed)
        _ = await (first, second)
        await state.resume(closed)
        XCTAssertEqual(runner.calls(startingWith: "new-workspace").count, 1, "a click before it is up does nothing")
        XCTAssertTrue(engine.asked.isEmpty)
        withExtendedLifetime(limits) {}
    }

    /// The click is for what the button said. What is found out after it changes the button.
    func testAClickNeverOpensItElsewhereThanTheButtonSaid() async {
        let engine = Engine(end: .kept(""))
        let (state, limits) = closedState(engine, ["work": 97, "personal": 30])
        let offer = state.queues.offer(for: closed)
        XCTAssertEqual(offer.account, "personal")
        state.queues.readiness = { dir, _, _, _ in dir.hasSuffix("personal") ? .neverOpened : nil }
        await state.resume(closed, offered: offer)
        XCTAssertTrue(engine.asked.isEmpty)
        XCTAssertEqual(state.queues.offer(for: closed).title, "Resume")
        withExtendedLifetime(limits) {}
    }

    /// The form can ask for other permissions than the project has: its questions are not the button's.
    func testWhatStandsInTheWayIsKnownForEachPermission() async {
        let (state, limits) = closedState(Engine(end: .kept("")), ["work": 97, "personal": 30])
        state.queues.readiness = { _, _, skips, _ in skips ? .bypassNotAccepted : nil }
        await state.queues.lookForObstacles(in: "/ws", skipsPermissions: false)
        await state.queues.lookForObstacles(in: "/ws", skipsPermissions: true)
        XCTAssertNil(state.queues.offer(for: closed).question)
        let personal = state.workspacesAccount(named: "personal")!
        func standing(_ skips: Bool, _ opens: Bool) -> AccountStanding {
            state.queues.standing(of: personal, for: "old", runningAs: nil, folder: "/ws", models: [], skipsPermissions: skips, opensTerminal: opens)
        }
        XCTAssertEqual(standing(true, true).asks, .bypassNotAccepted)
        XCTAssertEqual(standing(true, true).place, .ready, "the user is there to answer")
        XCTAssertEqual(standing(true, false).place, .blocked(.bypassNotAccepted))
        XCTAssertNil(standing(false, true).asks)
        withExtendedLifetime(limits) {}
    }

    func testTheButtonSaysWhatClaudeCodeAsksThere() async {
        let (state, limits) = closedState(Engine(end: .kept("")), ["work": 97, "personal": 30, "team": 60])
        state.queues.readiness = { dir, _, _, _ in dir.hasSuffix("personal") ? .untrusted(folder: "/ws") : nil }
        await state.queues.lookForObstacles(in: "/ws", skipsPermissions: false)
        XCTAssertEqual(state.queues.offer(for: closed).account, "team", "one that asks nothing comes first")
        state.queues.readiness = { _, _, _, _ in .untrusted(folder: "/ws") }
        await state.queues.lookForObstacles(in: "/ws", skipsPermissions: false)
        let offer = state.queues.offer(for: closed)
        XCTAssertEqual(offer.title(sending: true), "Resume on personal and send")
        XCTAssertTrue(offer.help(sending: false).hasSuffix("Claude Code asks first if you trust this folder."), offer.help(sending: false))
        withExtendedLifetime(limits) {}
    }

    /// The user's answers go to the account it opens on, and stay unread for the engine to say so.
    func testItsAnswersGoAlongToTheAccountItOpensOn() async throws {
        let engine = Engine([.step(.starting)], end: .kept("There was no terminal."))
        let (state, limits) = closedState(engine, ["work": 97, "personal": 30])
        state.folders.home = try FixtureLite.tempDir("answers").path
        let store = try HarnessStore(folder: state.harness), long = Date().addingTimeInterval(-600)
        let asked = try store.ask([NewQuestion(title: "Which colour?", why: "Both fit.", parts: [.init(options: [.init(key: "1", text: "Blue"), .init(key: "2", text: "Green")])])],
                                  from: Asker(id: "old"), now: long)
        try store.answer(asked[0].id, with: Reply(.picks([.option("2")])), now: long)
        for count in 1...2 {
            await state.resume(closed, sending: true)
            await wait("asked") { engine.prompts.count == count }
            await state.resume(closed, sending: true)
            engine.gate.signal()
            await wait("done") { if case .failed = state.queues.moves["old"]?.phase { true } else { false } }
        }
        XCTAssertEqual(engine.prompts.map { $0?.contains("Green") }, [true, true], "a second click takes nothing along, a second try does")
        withExtendedLifetime(limits) {}
    }

    // MARK: - The launch form

    func testALaunchWithAQueueKeepsItUnderTheSessionsOwnID() throws {
        let state = state()
        XCTAssertEqual(state.queueLaunch(LaunchRequest(sessionId: nil, cwd: "/ws", title: "t", account: "work")), [])
        XCTAssertTrue(state.queues.queues.isEmpty)
        let arguments = state.queueLaunch(LaunchRequest(sessionId: nil, cwd: "/ws", title: "t", account: "work", nextAccounts: ["team"]))
        XCTAssertEqual(arguments.first, "--session-id")
        let id = try XCTUnwrap(arguments.dropFirst().first)
        XCTAssertNotNil(UUID(uuidString: id))
        XCTAssertEqual(state.queues.queues[id]?.accounts, ["/made-up/work", "/made-up/team"])
        let resumed = state.queueLaunch(LaunchRequest(sessionId: "old", cwd: "/ws", title: "t", account: "work", nextAccounts: ["team"]))
        XCTAssertFalse(resumed.contains("--session-id"))
        XCTAssertNotNil(state.queues.queues["old"])
    }

    func testAResumeThatChangesNothingLeavesTheQueueAlone() throws {
        let state = state()
        let stored = QueueOrder(["work", "personal", "team"], endsOnCredits: true)
        state.queues.save(stored, for: "s1")
        let queue = state.queues.queues["s1"]
        state.beginResume(SessionRef(sessionId: "s1", cwd: "/ws", accountName: "personal", title: "t", isLive: false, lastActivity: Date()))
        var request = try XCTUnwrap(state.launchRequest)
        XCTAssertEqual([request.account] + request.nextAccounts, ["personal", "team", "work"])
        XCTAssertTrue(request.endsOnCredits)
        XCTAssertEqual(state.queueLaunch(request), [])
        XCTAssertEqual(state.queues.queues["s1"], queue, "Team keeps the last place, and its credits")
        request.nextAccounts = ["work"]
        request.hasNewOrder = true
        _ = state.queueLaunch(request)
        XCTAssertEqual(state.queues.queues["s1"], AccountQueue(["/made-up/personal", "/made-up/work"], endsOnCredits: true))
    }

    func testASessionWithAQueueStartsUnderTheSupervisorHoweverItIsStarted() async throws {
        let state = state(), account = state.config.accounts[0]
        func command(resume: String?, _ arguments: [String] = []) async -> String {
            await state.launchCommand(cwd: "/ws", account: account, resume: resume, model: nil, effort: nil, skipPermissions: false, arguments: arguments)
        }
        state.queues.supervise = { "supervised " + $0 }
        let plain = await command(resume: "s1")
        XCTAssertFalse(plain.contains("supervised") || plain.contains("--settings"))
        state.queues.save(QueueOrder(["work", "team"]), for: "s1")
        let resumed = await command(resume: "s1")
        XCTAssertTrue(resumed.hasPrefix("supervised ") && resumed.contains("askUserQuestionTimeout"), resumed)
        let new = await command(resume: nil, state.queueLaunch(LaunchRequest(sessionId: nil, cwd: "/ws", title: "t", account: "work", nextAccounts: ["team"])))
        XCTAssertTrue(new.hasPrefix("supervised ") && new.contains("--session-id") && new.contains("askUserQuestionTimeout"), new)
        struct NoTool: Error {}
        state.queues.supervise = { _ in throw NoTool() }
        let unsupervised = await command(resume: "s1")
        XCTAssertEqual("supervised " + unsupervised, resumed, "it starts all the same")
    }

    func testAdviceIsInTheAccountsNames() {
        let state = state()
        let reset = Date().addingTimeInterval(7_200)
        let limits = Limits(["work": AccountLimits(fiveHour: nil, weekly: 97, stale: false, weeklyResetsAt: reset),
                                               "personal": AccountLimits(fiveHour: nil, weekly: 30, stale: false, weeklyResetsAt: reset)])
        state.limitsProvider = limits
        XCTAssertEqual(state.queues.advice(for: ref(state)), .none, "nothing can move it here")
        state.queues.mover = Engine(end: .kept(""))
        XCTAssertEqual(state.queues.advice(for: ref(state)), .move(to: "personal"))
        withExtendedLifetime(limits) {}
    }
}
