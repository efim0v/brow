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
        func all() -> [String: AccountQueue] { lock.withLock { queues } }
        func save(_ queue: AccountQueue?, for session: String) throws {
            try lock.withLock {
                if let failure { throw failure }
                queues[session] = queue
            }
        }
    }

    /// Goes through the steps it is given, one each time `go` is called.
    private final class Engine: SessionMoving, @unchecked Sendable {
        let gate = DispatchSemaphore(value: 0)
        let news: [MoveNews]
        let end: MoveEnd
        private(set) var asked: [(session: String, account: String, newTab: Bool)] = []
        private(set) var prompts: [String?] = []
        init(_ news: [MoveNews] = [], end: MoveEnd) { (self.news, self.end) = (news, end) }

        func move(_ session: String, to account: AccountConfig, accounts: [AccountConfig], newTab: Bool,
                  news tell: @escaping @Sendable (MoveNews) -> Void) async -> MoveEnd {
            asked.append((session, account.name, newTab))
            for item in news { tell(item) }
            await withCheckedContinuation { done in DispatchQueue.global().async { self.gate.wait(); done.resume() } }
            return end
        }
        func resume(_ session: String, cwd: String, on account: AccountConfig, accounts: [AccountConfig], options: ResumeOptions,
                    opening: @escaping SessionMover.Opening, news: @escaping @Sendable (MoveNews) -> Void) async -> MoveEnd {
            prompts.append(options.prompt)
            return await move(session, to: account, accounts: accounts, newTab: false, news: news)
        }
        func recover() async -> [(session: String, from: String, to: String, cwd: String, end: MoveEnd)] { [] }
    }

    private final class Limits: AccountLimitsProviding {
        let byName: [String: AccountLimits]
        init(_ byName: [String: AccountLimits]) { self.byName = byName }
        func limits(forConfigDirs dirs: [String]) -> AccountLimits? { dirs.compactMap { byName[($0 as NSString).lastPathComponent] }.first }
    }

    private func state(_ sessionState: SessionState = .yourTurn) -> AppState {
        let state = SnapshotMode.fixtureState()
        state.mayWrite = { false }
        state.queues.readLists = { _ in }
        state.config.accounts = ["work", "personal", "team"].map { AccountConfig(name: $0, configDir: "/made-up/" + $0) }
        state.recentSessionsByProject = [state.config.projects[0].id: [row("old", "work", sessionState)]]
        state.liveSessions = [LiveProcess(pid: 1, sessionId: "old", cwd: "/ws", status: "idle", accountName: "work"),
                              LiveProcess(pid: 2, sessionId: "other", cwd: "/ws2", status: "idle", accountName: "team")]
        return state
    }

    private func row(_ id: String, _ account: String, _ state: SessionState = .yourTurn) -> ProjectSessionRow {
        ProjectSessionRow(sessionId: id, title: "Address step", cwd: "/ws", location: "checkout-redesign", accountName: account,
                          lastActivity: Date(timeIntervalSince1970: 1_000), state: state, cmuxWorkspaceId: nil)
    }

    private func rows(_ state: AppState) -> [ProjectSessionRow] { state.recentSessionsByProject.values.joined().map { $0 } }
    private func ref(_ state: AppState) -> SessionRef { SessionRef(row: rows(state)[0]) }
    private func wait(_ what: String, _ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async {
        let end = Date().addingTimeInterval(20)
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

    func testAFailureSaysWhatHappenedAndThatNothingIsLost() async {
        for (end, phase) in [
            (MoveEnd.kept("Personal is signed out. Sign in and try again."),
             SessionMove.Phase.failed("Personal is signed out. Sign in and try again. Nothing was changed.", inNewTab: false)),
            (.returned("The session did not start."), .failed("The session did not start. It is back on work, where it was.", inNewTab: false)),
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

    /// The user's answers go to the account it opens on, and only with a start that takes them.
    func testItsAnswersGoAlongToTheAccountItOpensOn() async {
        let engine = Engine([.step(.starting)], end: .moved(session: "new", pause: nil, note: nil))
        let (state, limits) = closedState(engine, ["work": 97, "personal": 30])
        let answers = Answers()
        let saying: @Sendable (AccountConfig) async -> StartWords? = { await answers.words(for: $0.name) }
        await state.resume(closed, saying: saying)
        await wait("asked") { state.queues.moves["old"]?.phase == .running(.starting) }
        await state.resume(closed, saying: saying)
        XCTAssertEqual(engine.prompts, ["Green."])
        let takenFor = await answers.takenFor
        XCTAssertEqual(takenFor, ["personal"])
        let early = await answers.read
        XCTAssertEqual(early, 0, "it is not open yet")
        engine.gate.signal()
        await wait("done") { state.queues.moves["old"]?.isMoved == true }
        let read = await answers.read
        XCTAssertEqual(read, 1)
        withExtendedLifetime(limits) {}
    }

    /// It did not open on the other account: the answers wait for the next try.
    func testItsAnswersWaitWhenItDoesNotOpen() async {
        let engine = Engine(end: .kept("There was no terminal."))
        let (state, limits) = closedState(engine, ["work": 97, "personal": 30])
        let answers = Answers()
        await state.resume(closed, saying: { await answers.words(for: $0.name) })
        engine.gate.signal()
        await wait("done") { if case .failed = state.queues.moves["old"]?.phase { true } else { false } }
        XCTAssertEqual(engine.prompts, ["Green."])
        let read = await answers.read
        XCTAssertEqual(read, 0)
        withExtendedLifetime(limits) {}
    }

    private actor Answers {
        private(set) var takenFor: [String] = []
        private(set) var read = 0
        func words(for account: String) -> StartWords {
            takenFor.append(account)
            return StartWords(text: "Green.") { await self.wereRead() }
        }
        private func wereRead() { read += 1 }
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
        XCTAssertTrue(arguments.contains("--settings"), "a question nobody answers must not hold it up")
        let resumed = state.queueLaunch(LaunchRequest(sessionId: "old", cwd: "/ws", title: "t", account: "work", nextAccounts: ["team"]))
        XCTAssertFalse(resumed.contains("--session-id"))
        XCTAssertNotNil(state.queues.queues["old"])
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
