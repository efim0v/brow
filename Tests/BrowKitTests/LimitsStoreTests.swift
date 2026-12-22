// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Combine
import XCTest
import GroveCore
@testable import BrowKit

@MainActor
final class LimitsStoreTests: XCTestCase {
    func testTokenStatusNamesAWithheldKeychainItem() {
        let account = DiscoveredAccount(organizationUuid: "o", email: "e", tier: nil, configDir: "/d",
                                        aliasDirs: [], tokenExpiresAt: nil, keychainLocked: true)
        XCTAssertEqual(LimitsStore.tokenStatus(account, outcome: nil, keychain: .denied, now: Date()),
                       "Keychain access needed")
    }

    /// `sink` cannot mutate a captured local, and the count has to survive the closure.
    private final class Counter { var value = 0 }

    private var home: URL!
    private var appDir: String!
    private let t0 = Date(timeIntervalSince1970: 1_700_000_000)
    /// The test's clock lives in a box, not in `self`: the injected `now` closure is
    /// `@Sendable` and must not capture this @MainActor test case. `now` still reads
    /// and writes like a plain stored property.
    private final class Clock: @unchecked Sendable {
        var date: Date
        init(_ date: Date) { self.date = date }
    }
    private let clock = Clock(Date(timeIntervalSince1970: 1_700_000_000))
    private var now: Date {
        get { clock.date }
        set { clock.date = newValue }
    }

    /// Scripted fetcher keyed by bearer: each configDir's token is "tok-<dir>".
    ///
    /// Lock-guarded, like `MockRunnerBK` below. `UsageFetching.fetch` is a nonisolated
    /// async requirement, so `OAuthUsageClient` releases its executor at the await and
    /// this body runs off-actor — and `LimitsStore.refresh` runs one child task per
    /// account, so two accounts would otherwise mutate the same Array on two threads.
    private final class Fetcher: UsageFetching, @unchecked Sendable {
        private let lock = NSLock()
        private var scripted: [String: (Data, Int)] = [:]   // bearer → response
        private var recorded: [String] = []
        /// Bearers whose NEXT request parks until `releaseAll()`. One account's fetch is
        /// held while the other lands (per-account publication), and a whole cycle is
        /// hung on it for the watchdog.
        private var heldBearers: Set<String> = []
        private var parked: [CheckedContinuation<Void, Never>] = []
        var responses: [String: (Data, Int)] {
            get { lock.withLock { scripted } }
            set { lock.withLock { scripted = newValue } }
        }
        var calls: [String] { lock.withLock { recorded } }
        /// Requests sitting in the gate right now — what a test waits on before it
        /// asserts "this cycle is still out".
        var parkedCalls: Int { lock.withLock { parked.count } }

        func holdNextCall(for bearer: String) { lock.withLock { _ = heldBearers.insert(bearer) } }

        /// Lets every parked request through and disarms the gate. Every test that holds
        /// one calls this: a continuation destroyed without a resume prints a runtime
        /// "leaked its continuation" warning and the output stops being pristine.
        func releaseAll() {
            let waiting = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
                heldBearers.removeAll()
                let all = parked
                parked = []
                return all
            }
            waiting.forEach { $0.resume() }
        }

        func fetch(_ request: URLRequest) async throws -> (Data, Int) {
            let bearer = request.value(forHTTPHeaderField: "Authorization") ?? ""
            // The answer is picked the moment the request goes out, not when the gate
            // opens: a held call has to come back with what the server would have said
            // then, which is what makes "a late result must not overwrite a newer one"
            // observable at all.
            let (park, response) = lock.withLock { () -> (Bool, (Data, Int)) in
                recorded.append(bearer)
                return (heldBearers.remove(bearer) != nil, scripted[bearer] ?? (Data("{}".utf8), 500))
            }
            if park {
                await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                    lock.withLock { parked.append(continuation) }
                }
            }
            return response
        }
    }

    /// Drives `LimitsStore.Dependencies.sleep`: every sleeper parks until the test fires
    /// its exact interval, so the 240 s watchdog and the 5 s Keychain patience are
    /// reached in microseconds and no test depends on the wall clock.
    private final class Sleeper: @unchecked Sendable {
        private let lock = NSLock()
        private var waiters: [(seconds: TimeInterval, continuation: CheckedContinuation<Void, Never>)] = []

        var pending: [TimeInterval] { lock.withLock { waiters.map(\.seconds) } }

        var closure: @Sendable (TimeInterval) async -> Void {
            { [self] seconds in
                await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                    lock.withLock { waiters.append((seconds, continuation)) }
                }
            }
        }

        func fire(_ seconds: TimeInterval) { resume { $0.seconds == seconds } }
        /// Whatever the test did not fire — an unresumed continuation is a runtime
        /// warning in the test log.
        func drain() { resume { _ in true } }

        private func resume(_ matches: ((seconds: TimeInterval, continuation: CheckedContinuation<Void, Never>)) -> Bool) {
            let hit = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
                let matched = waiters.filter(matches).map(\.continuation)
                waiters.removeAll(where: matches)
                return matched
            }
            hit.forEach { $0.resume() }
        }
    }
    private final class Creds: CredentialsReading, @unchecked Sendable {
        private let lock = NSLock()
        private var expiries: [String: Date] = [:]
        private var reads = 0
        /// The real Keychain blocks the calling thread behind a modal prompt; `holdReads`
        /// reproduces exactly that, synchronously, for the scan's `Task.detached`.
        private let gate = NSCondition()
        private var closed = false
        private var waiting = 0
        /// Config dirs whose NEXT read parks, one-shot. `holdReads` stops every scan at
        /// once; this stops ONE scan at a known point and lets a second one run past it
        /// to completion — which is the only way to order two overlapping scans.
        private var heldDirs: Set<String> = []
        /// Bumped by `releaseReads`, so a one-shot hold knows its release has happened.
        private var releaseEpoch = 0
        var expiry: [String: Date] {
            get { lock.withLock { expiries } }
            set { lock.withLock { expiries = newValue } }
        }
        /// How many times the "Keychain" was really consulted — the count the panel's
        /// prompt behaviour depends on.
        var readCount: Int { lock.withLock { reads } }
        /// Reads blocked in the gate right now.
        var parkedReads: Int { gate.lock(); defer { gate.unlock() }; return waiting }

        func holdReads() { gate.lock(); closed = true; gate.unlock() }
        func holdNextRead(for dir: String) { gate.lock(); heldDirs.insert(dir); gate.unlock() }
        func releaseReads() {
            gate.lock(); closed = false; heldDirs.removeAll(); releaseEpoch += 1
            gate.broadcast(); gate.unlock()
        }

        func token(configDir: String) -> ClaudeToken? {
            gate.lock()
            let held = heldDirs.remove(configDir) != nil
            if closed || held {
                let epoch = releaseEpoch
                waiting += 1
                while closed || (held && epoch == releaseEpoch) { gate.wait() }
                waiting -= 1
            }
            gate.unlock()
            return lock.withLock {
                reads += 1
                return expiries[configDir].map { ClaudeToken(value: "tok-\(configDir)", expiresAt: $0) }
            }
        }
        /// Every dir `invalidate` was called for, in order — how a test sees that a
        /// forced cycle really does go back to the Keychain.
        var invalidated: [String] { lock.withLock { invalidations } }
        private var invalidations: [String] = []

        /// Stands in for the real CLI: re-reading after `claude doctor` sees a token
        /// whose expiry moved forward, which is how TokenKeeper judges success.
        func invalidate(configDir: String) {
            lock.withLock {
                invalidations.append(configDir)
                if refreshes, let current = expiries[configDir] {
                    expiries[configDir] = current.addingTimeInterval(8 * 3600)
                }
            }
        }
        /// Off: `invalidate` drops nothing but the cache, as the real reader's does, and
        /// a token moves only when the test moves it (a runner's `onRun`). Needed wherever
        /// a forced cycle, which invalidates every dir before the keeper reads, or the
        /// client's 401 retry must not read as a refresh nobody ran.
        var invalidateRefreshes: Bool {
            get { lock.withLock { refreshes } }
            set { lock.withLock { refreshes = newValue } }
        }
        private var refreshes = true
    }

    private func body(five: Int, seven: Int, scoped: Int? = nil) -> Data {
        var limits = ""
        if let scoped {
            limits = #","limits":[{"kind":"weekly_scoped","percent":\#(scoped),"is_active":true,"resets_at":"2026-09-22T00:00:00Z","scope":{"model":{"display_name":"Fable"}}}]"#
        }
        return Data(#"{"five_hour":{"utilization":\#(five),"resets_at":"2026-09-16T20:00:00Z"},"seven_day":{"utilization":\#(seven),"resets_at":"2026-09-22T00:00:00Z"}\#(limits)}"#.utf8)
    }

    private func makeAccount(_ rel: String, org: String, email: String) throws -> String {
        let dir = home.appendingPathComponent(rel)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let json = try JSONSerialization.data(withJSONObject: ["oauthAccount": ["organizationUuid": org, "emailAddress": email, "organizationRateLimitTier": "default_claude_max_20x"]])
        try json.write(to: dir.appendingPathComponent(".claude.json"))
        return dir.path
    }

    private final class Captures: StatuslineCaptures, @unchecked Sendable {
        private let lock = NSLock()
        private var byDir: [String: StatuslineReading] = [:]
        func set(_ reading: StatuslineReading?, for dir: String) { lock.withLock { byDir[dir] = reading } }
        func latest(configDirs: [String], newerThan date: Date?) -> StatuslineReading? {
            lock.withLock { configDirs.compactMap { byDir[$0] }.max { $0.readAt < $1.readAt } }
        }
    }

    /// Stands in for `ClaudeCodeActivity`: which dirs a session is using, and which dirs
    /// the store asked about.
    private final class FakeActivity: ClaudeCodeActivityProbing, @unchecked Sendable {
        private let lock = NSLock()
        private var busy: [String: ClaudeCodeUse] = [:]
        private var log: [String] = []
        var asked: [String] { lock.withLock { log } }
        func set(_ use: ClaudeCodeUse?, for dir: String) { lock.withLock { busy[dir] = use } }
        func use(configDir: String, now: Date) -> ClaudeCodeUse? {
            lock.withLock {
                log.append(configDir)
                return busy[configDir]
            }
        }
    }

    private func makeStore(fetcher: Fetcher, creds: Creds, runner: CommandRunning = MockRunnerBK(results: []),
                           sleeper: Sleeper? = nil, captures: Captures? = nil,
                           activity: FakeActivity? = nil,
                           displayAsleep: (@Sendable () -> Bool)? = nil, online: Bool = true) -> LimitsStore {
        let client = OAuthUsageClient(fetcher: fetcher, appVersion: "t", cacheSeconds: 30, backoffCap: 300,
                                      // No endpoint pacing here: these tests pin the CYCLE mechanics (one
                                      // cycle at a time, force vs cache vs backoff), not the 100 s refill.
                                      minInterval: 0, burstCapacity: 100, credentials: creds)
        let keeper = TokenKeeper(runner: runner, credentials: creds, claudePath: "/x/claude",
                                 allowPromptFallback: { true }, isOnline: { online }, now: { [clock] in clock.date })
        var deps = LimitsStore.Dependencies(directory: AccountDirectory(home: home.path, credentials: creds),
                                            keeper: keeper, client: client,
                                            snapshotStore: LimitSnapshotStore(directory: appDir),
                                            settingsStore: BrowSettingsStore(directory: appDir),
                                            now: { [clock] in clock.date })
        if let sleeper { deps.sleep = sleeper.closure }
        deps.statusline = captures
        deps.activity = activity
        if let displayAsleep { deps.displayAsleep = displayAsleep }
        return LimitsStore(deps: deps)
    }

    /// The account's own sessions know its limits before the endpoint will say — and
    /// while the endpoint says 429. A newer capture replaces the 5h and weekly bars,
    /// keeps Fable (dated on its own), and takes the rate-limit tag off the row.
    func testANewerStatuslineCaptureOutranksARateLimitedEndpoint() async throws {
        let a = try makeAccount(".claude-accounts/a", org: "org-a", email: "a@x")
        let creds = Creds(); creds.expiry[a] = t0.addingTimeInterval(36_000)
        let fetcher = Fetcher()
        fetcher.responses["Bearer tok-\(a)"] = (body(five: 40, seven: 60, scoped: 98), 200)
        let captures = Captures()
        let store = makeStore(fetcher: fetcher, creds: creds, captures: captures)
        await store.refresh(force: false)
        XCTAssertEqual(store.rows[0].snapshot?.fiveHour?.usedPercentage, 40)

        // Ten hours on: the endpoint refuses, the sessions have just written a capture.
        now = t0.addingTimeInterval(36_000)
        fetcher.responses["Bearer tok-\(a)"] = (Data(), 429)
        captures.set(StatuslineReading(readAt: t0.addingTimeInterval(35_990),
                                       fiveHour: CapturedWindow(usedPercentage: 16, resetsAt: nil),
                                       sevenDay: CapturedWindow(usedPercentage: 87, resetsAt: nil)), for: a)
        await store.refresh(force: true)
        let snap = try XCTUnwrap(store.rows[0].snapshot)
        XCTAssertEqual(snap.fiveHour?.usedPercentage, 16)
        XCTAssertEqual(snap.sevenDay?.usedPercentage, 87)
        XCTAssertEqual(snap.weeklyScoped?.usedPercentage, 98, "Fable stays: the statusline has no scoped window")
        XCTAssertEqual(snap.fetchedAt, t0.addingTimeInterval(35_990))
        XCTAssertEqual(snap.scopedFetchedAt, t0, "and keeps the date it was really read")
        XCTAssertTrue(snap.isScopedStale(now: now))
        XCTAssertFalse(snap.isStale(now: now))
        XCTAssertEqual(store.rows[0].status, .ok, "a ten-second-old number is not \"rate limited\"")
        XCTAssertNil(store.footerError)

        // An OLDER capture changes nothing.
        captures.set(StatuslineReading(readAt: t0.addingTimeInterval(100),
                                       fiveHour: CapturedWindow(usedPercentage: 1, resetsAt: nil), sevenDay: nil), for: a)
        await store.refresh(force: false)
        XCTAssertEqual(store.rows[0].snapshot?.fiveHour?.usedPercentage, 16)
        // Each change is a line of the history, and the unchanged readings are none.
        XCTAssertEqual(LimitsHistory.entries(directory: appDir).map(\.five), [40, 16])
    }

    /// Polls a main-actor condition on the REAL clock (the injected one is frozen by
    /// design) while the store's tasks run. Every wait has a reason, so a timeout names
    /// what never happened instead of failing on an assertion three lines later.
    private func waitUntil(_ what: String, timeout: TimeInterval = 10,
                           file: StaticString = #filePath, line: UInt = #line,
                           _ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() > deadline {
                XCTFail("timed out waiting for \(what)", file: file, line: line)
                return
            }
            try await Task.sleep(nanoseconds: 2_000_000)
        }
    }

    /// Gives an abandoned cycle every chance to write before asserting that it did not.
    private func settle() async {
        for _ in 0..<10 { await Task.yield() }
        try? await Task.sleep(nanoseconds: 30_000_000)
    }

    override func setUpWithError() throws {
        home = try Fixture.tempDir("home")
        appDir = try Fixture.tempDir("app").path
        now = t0
    }

    /// One bucket for every account (the endpoint's limit is per user, not per
    /// token), refilled at 1 per 100 s, and the store fetching accounts one after
    /// another, oldest reading first: the accounts take turns at the window instead
    /// of both firing at once and the second being refused.
    func testSharedBucketAlternatesAccountsAtTheRefillPeriod() async throws {
        let a = try makeAccount(".claude-accounts/a", org: "org-a", email: "a@x")
        let b = try makeAccount(".claude-accounts/b", org: "org-b", email: "b@x")
        let creds = Creds(); creds.expiry[a] = t0.addingTimeInterval(3600); creds.expiry[b] = t0.addingTimeInterval(3600)
        let fetcher = Fetcher()
        fetcher.responses["Bearer tok-\(a)"] = (body(five: 1, seven: 1), 200)
        fetcher.responses["Bearer tok-\(b)"] = (body(five: 2, seven: 2), 200)
        let client = OAuthUsageClient(fetcher: fetcher, appVersion: "t", cacheSeconds: 30, backoffCap: 300,
                                      minInterval: 100, burstCapacity: 5, sharedBucket: true, credentials: creds)
        let keeper = TokenKeeper(runner: MockRunnerBK(results: []), credentials: creds, claudePath: "/x/claude",
                                 allowPromptFallback: { true }, now: { [clock] in clock.date })
        let store = LimitsStore(deps: .init(directory: AccountDirectory(home: home.path, credentials: creds),
                                            keeper: keeper, client: client,
                                            snapshotStore: LimitSnapshotStore(directory: appDir),
                                            settingsStore: BrowSettingsStore(directory: appDir),
                                            now: { [clock] in clock.date }, sequentialFetch: true))
        await store.refresh(force: false)
        XCTAssertEqual(fetcher.calls.count, 1, "one shared window: the first account's success closes it for the second")
        XCTAssertEqual(fetcher.calls.last, "Bearer tok-\(a)")
        now = t0.addingTimeInterval(40)
        await store.refresh(force: false)
        XCTAssertEqual(fetcher.calls.count, 1, "inside the refill period nobody goes out")
        now = t0.addingTimeInterval(101)
        await store.refresh(force: false)
        XCTAssertEqual(fetcher.calls.count, 2, "one refill, one request — the account with no reading yet")
        XCTAssertEqual(fetcher.calls.last, "Bearer tok-\(b)")
        now = t0.addingTimeInterval(202)
        await store.refresh(force: false)
        XCTAssertEqual(fetcher.calls.count, 3)
        XCTAssertEqual(fetcher.calls.last, "Bearer tok-\(a)", "the other account takes the next turn")
        XCTAssertEqual(store.rows.first { $0.id == "org-a" }?.snapshot?.fetchedAt, t0.addingTimeInterval(202))
        XCTAssertEqual(store.rows.first { $0.id == "org-b" }?.snapshot?.fetchedAt, t0.addingTimeInterval(101))
    }

    func testFetchesEveryVisibleAccountAndAggregates() async throws {
        let a = try makeAccount(".claude-accounts/a", org: "org-a", email: "a@x")
        let b = try makeAccount(".claude-accounts/b", org: "org-b", email: "b@x")
        let creds = Creds(); creds.expiry[a] = t0.addingTimeInterval(3600); creds.expiry[b] = t0.addingTimeInterval(3600)
        let fetcher = Fetcher()
        fetcher.responses["Bearer tok-\(a)"] = (body(five: 40, seven: 60, scoped: 98), 200)
        fetcher.responses["Bearer tok-\(b)"] = (body(five: 0, seven: 20), 200)
        let store = makeStore(fetcher: fetcher, creds: creds)
        await store.refresh(force: false)
        XCTAssertEqual(store.rows.map(\.name), ["a@x", "b@x"])
        XCTAssertEqual(store.rows[0].snapshot?.fiveHour?.usedPercentage, 40)
        XCTAssertEqual(store.rows[0].status, .ok)
        XCTAssertEqual(store.aggregate.fiveHour ?? -1, 20, accuracy: 0.001)
        XCTAssertEqual(store.aggregate.rightEar?.modelInitial, "F")
        XCTAssertEqual(store.dataAsOf, t0)
        XCTAssertNil(store.footerError)
        XCTAssertEqual(store.rows[0].tokenStatus, "fresh · 1 h")
        // Persisted.
        XCTAssertEqual(LimitSnapshotStore(directory: appDir).load().count, 2)
    }

    func testFailureKeepsPreviousSnapshotAndSurfacesError() async throws {
        let a = try makeAccount(".claude-accounts/a", org: "org-a", email: "a@x")
        let creds = Creds(); creds.expiry[a] = t0.addingTimeInterval(3600)
        let fetcher = Fetcher()
        fetcher.responses["Bearer tok-\(a)"] = (body(five: 40, seven: 60), 200)
        let store = makeStore(fetcher: fetcher, creds: creds)
        await store.refresh(force: false)
        fetcher.responses["Bearer tok-\(a)"] = (Data(), 401)
        now = t0.addingTimeInterval(120)
        await store.refresh(force: true)
        XCTAssertEqual(store.rows[0].snapshot?.fiveHour?.usedPercentage, 40, "last good value retained")
        XCTAssertEqual(store.rows[0].status, .error("Anthropic rejected the token"))
        XCTAssertEqual(store.footerError, "Anthropic rejected the token", "no account succeeded → footer shows the error")
    }

    func testFooterErrorOnlyWhenNoAccountSucceeded() async throws {
        let a = try makeAccount(".claude-accounts/a", org: "org-a", email: "a@x")
        let b = try makeAccount(".claude-accounts/b", org: "org-b", email: "b@x")
        let creds = Creds(); creds.expiry[a] = t0.addingTimeInterval(3600); creds.expiry[b] = t0.addingTimeInterval(3600)
        let fetcher = Fetcher()
        fetcher.responses["Bearer tok-\(a)"] = (body(five: 1, seven: 1), 200)
        fetcher.responses["Bearer tok-\(b)"] = (Data(), 429)
        let store = makeStore(fetcher: fetcher, creds: creds)
        await store.refresh(force: false)
        XCTAssertNil(store.footerError)
        XCTAssertEqual(store.rows[1].status, .error("Rate limited — try again shortly"))
    }

    func testHiddenAccountIsExcludedFromRowsAndAggregate() async throws {
        let a = try makeAccount(".claude-accounts/a", org: "org-a", email: "a@x")
        let b = try makeAccount(".claude-accounts/b", org: "org-b", email: "b@x")
        let creds = Creds(); creds.expiry[a] = t0.addingTimeInterval(3600); creds.expiry[b] = t0.addingTimeInterval(3600)
        let fetcher = Fetcher()
        fetcher.responses["Bearer tok-\(a)"] = (body(five: 100, seven: 0), 200)
        fetcher.responses["Bearer tok-\(b)"] = (body(five: 0, seven: 0), 200)
        let store = makeStore(fetcher: fetcher, creds: creds)
        store.settings.accounts["org-b"] = AccountOverride(name: nil, hidden: true)
        await store.refresh(force: false)
        XCTAssertEqual(store.rows.map(\.id), ["org-a"])
        XCTAssertEqual(store.aggregate.fiveHour ?? -1, 100, accuracy: 0.001)
        XCTAssertEqual(fetcher.calls.count, 1, "hidden accounts are not fetched")
    }

    func testRefreshIfOlderThanRespectsAge() async throws {
        let a = try makeAccount(".claude-accounts/a", org: "org-a", email: "a@x")
        let creds = Creds(); creds.expiry[a] = t0.addingTimeInterval(3600)
        let fetcher = Fetcher()
        fetcher.responses["Bearer tok-\(a)"] = (body(five: 1, seven: 1), 200)
        let store = makeStore(fetcher: fetcher, creds: creds)
        await store.refreshIfOlderThan(60)               // nothing yet → fetch
        XCTAssertEqual(fetcher.calls.count, 1)
        now = t0.addingTimeInterval(30)
        await store.refreshIfOlderThan(60)               // 30 s old → skip
        XCTAssertEqual(fetcher.calls.count, 1)
        now = t0.addingTimeInterval(61)
        await store.refreshIfOlderThan(60)               // 61 s old → fetch (cache is 30 s, so it really fetches)
        XCTAssertEqual(fetcher.calls.count, 2)
    }

    /// The first frame shows last-known values with their real age — before any fetch,
    /// and (see `testInitTouchesNoCredentials`) before any Keychain read.
    func testBootstrapShowsPersistedSnapshotsBeforeAnyFetch() async throws {
        let a = try makeAccount(".claude-accounts/a", org: "org-a", email: "a@x")
        let creds = Creds(); creds.expiry[a] = t0.addingTimeInterval(3600)
        let old = LimitSnapshot(organizationUuid: "org-a", fetchedAt: t0.addingTimeInterval(-86400),
                                fiveHour: CapturedWindow(usedPercentage: 7, resetsAt: nil), sevenDay: nil, weeklyScoped: nil, weeklyScopedModel: nil)
        try LimitSnapshotStore(directory: appDir).save(["org-a": old])
        let fetcher = Fetcher()
        let store = makeStore(fetcher: fetcher, creds: creds)
        await store.bootstrap()
        XCTAssertEqual(store.rows.first?.snapshot?.fiveHour?.usedPercentage, 7)
        XCTAssertEqual(store.rows.first?.status, .stale)
        XCTAssertTrue(fetcher.calls.isEmpty, "bootstrap discovers accounts; it does not fetch")
    }

    /// The C2 freeze: `LimitsStore.init` used to run `AccountDirectory.scan` — one
    /// `SecItemCopyMatching` per config dir — synchronously on the main actor, inside
    /// `applicationDidFinishLaunching`, BEFORE the panel was ever shown. On a new
    /// bundle id macOS parks the main thread in a modal prompt per account, so nothing
    /// was drawn, nothing was logged and Cmd-Q was inert.
    func testInitTouchesNoCredentials() async throws {
        _ = try makeAccount(".claude-accounts/a", org: "org-a", email: "a@x")
        let creds = Creds(); creds.expiry["/anything"] = t0
        let store = makeStore(fetcher: Fetcher(), creds: creds)
        XCTAssertEqual(creds.readCount, 0, "no Keychain read before the panel is on screen")
        XCTAssertTrue(store.rows.isEmpty)
        await store.bootstrap()
        XCTAssertGreaterThan(creds.readCount, 0, "discovery happens in bootstrap, off the main actor")
        XCTAssertEqual(store.rows.map(\.id), ["org-a"])
    }

    /// Six triggers call `refresh`, a cycle can be in flight for 210 s (doctor 90 s +
    /// `-p` 120 s), and the 30 s poll timer keeps firing: overlap is the normal
    /// case. Overlapping cycles let an older capture overwrite a newer one and cleared
    /// the spinner while a fetch was still out.
    func testConcurrentRefreshesRunASingleCycle() async throws {
        let a = try makeAccount(".claude-accounts/a", org: "org-a", email: "a@x")
        let creds = Creds(); creds.expiry[a] = t0.addingTimeInterval(3600)   // fresh: keeper does one read
        let fetcher = Fetcher()
        fetcher.responses["Bearer tok-\(a)"] = (body(five: 1, seven: 1), 200)
        let store = makeStore(fetcher: fetcher, creds: creds)
        await store.bootstrap()

        // Measure one cycle (scan + TokenKeeper + the bearer read), then run two
        // callers at once and require the SAME cost.
        let baseline = creds.readCount
        await store.refresh(force: false)
        let perCycle = creds.readCount - baseline
        XCTAssertGreaterThan(perCycle, 0)
        let afterOne = creds.readCount
        now = t0.addingTimeInterval(60)          // past the client's 30 s cache

        async let first: Void = store.refresh(force: false)
        async let second: Void = store.refresh(force: false)
        _ = await (first, second)

        XCTAssertEqual(creds.readCount - afterOne, perCycle, "the second caller joins the running cycle")
        XCTAssertEqual(fetcher.calls.count, 2, "one request per cycle, not one per caller")
        XCTAssertFalse(store.isRefreshing)
        XCTAssertFalse(store.isForcing)
    }

    /// Spec, Testing: "force bypasses cache but not backoff" — at the store level,
    /// where the refresh button actually lives.
    func testForceBypassesTheCacheButNotTheBackoff() async throws {
        let a = try makeAccount(".claude-accounts/a", org: "org-a", email: "a@x")
        let creds = Creds(); creds.expiry[a] = t0.addingTimeInterval(3600)
        let fetcher = Fetcher()
        fetcher.responses["Bearer tok-\(a)"] = (body(five: 1, seven: 1), 200)
        let store = makeStore(fetcher: fetcher, creds: creds)
        await store.refresh(force: false)
        XCTAssertEqual(fetcher.calls.count, 1)
        now = t0.addingTimeInterval(5)                    // well inside the 30 s cache
        await store.refresh(force: false)
        XCTAssertEqual(fetcher.calls.count, 1, "a background poll is served from the cache")
        await store.refresh(force: true)
        XCTAssertEqual(fetcher.calls.count, 2, "force refetches inside the cache window")

        // Now a 429 puts the account in backoff; hammering ⟳ must not punch through it.
        fetcher.responses["Bearer tok-\(a)"] = (Data(), 429)
        now = t0.addingTimeInterval(60)
        await store.refresh(force: true)
        XCTAssertEqual(fetcher.calls.count, 3)
        let afterBackoff = fetcher.calls.count
        now = t0.addingTimeInterval(61)
        await store.refresh(force: true)
        XCTAssertEqual(fetcher.calls.count, afterBackoff, "force must not punch through the 429 backoff")
        XCTAssertEqual(store.rows[0].status, .error("Rate limited — waiting to retry"))
    }

    /// Spec: the spinner shows "while a FORCED fetch is in flight". A 120 s background
    /// poll (or AddAccountFlow's poll) must not take the ⟳ button off the screen.
    func testIsForcingIsSetOnlyByAForcedRefresh() async throws {
        let a = try makeAccount(".claude-accounts/a", org: "org-a", email: "a@x")
        let creds = Creds(); creds.expiry[a] = t0.addingTimeInterval(3600)
        let fetcher = Fetcher()
        fetcher.responses["Bearer tok-\(a)"] = (body(five: 1, seven: 1), 200)
        let store = makeStore(fetcher: fetcher, creds: creds)

        async let background: Void = store.refresh(force: false)
        XCTAssertFalse(store.isForcing, "a background poll never spins the footer")
        await background
        XCTAssertFalse(store.isForcing)
        XCTAssertFalse(store.isRefreshing)
    }

    func testConfigErrorIsPublishedForThePanelFooter() async throws {
        let store = makeStore(fetcher: Fetcher(), creds: Creds())
        XCTAssertNil(store.configError)
        store.setConfigError("`claude` not found — set the path in Settings › General")
        XCTAssertEqual(store.configError, "`claude` not found — set the path in Settings › General")
        store.setConfigError(nil)
        XCTAssertNil(store.configError)
    }

    /// The footer has room for ONE line, and while `claude` is missing that line is
    /// "`claude` not found": the cause, not the fetch failures it produces. Ranking the
    /// two errors by recency made the config error structurally unreachable — detection
    /// stamps it before the first refresh cycle can run, so any live fetch error was
    /// always newer and the user never saw the one thing they could act on. The config
    /// error can no longer go stale (BrowAppController.applyClaudeSettings clears it
    /// when a path is typed or detection lands late), so config-wins is safe.
    func testFooterShowsTheConfigErrorWhileItIsLiveAndTheFetchErrorOnceItClears() async throws {
        let a = try makeAccount(".claude-accounts/a", org: "org-a", email: "a@x")
        let creds = Creds(); creds.expiry[a] = t0.addingTimeInterval(3600)
        let fetcher = Fetcher()
        fetcher.responses["Bearer tok-\(a)"] = (Data(), 401)
        let store = makeStore(fetcher: fetcher, creds: creds)
        await store.refresh(force: false)
        XCTAssertEqual(store.footerError, "Anthropic rejected the token")
        XCTAssertEqual(store.panelError, "Anthropic rejected the token", "with no config error, the fetch error shows")

        let notFound = "`claude` not found — set the path in Settings › General"
        store.setConfigError(notFound)
        XCTAssertEqual(store.panelError, notFound, "the cause outranks the symptom")

        // A NEWER fetch error is still only the symptom: `claude` is missing, and that
        // is what the user has to fix.
        now = t0.addingTimeInterval(600)
        fetcher.responses["Bearer tok-\(a)"] = (Data(), 503)
        await store.refresh(force: true)
        XCTAssertEqual(store.footerError, "Anthropic returned HTTP 503")
        XCTAssertEqual(store.panelError, notFound, "a newer fetch error must not bury the config error")

        // Clearing the config error (a path typed in Settings, or a detection that
        // landed late) must leave the fetch error visible, not blank the footer.
        store.setConfigError(nil)
        XCTAssertNil(store.configError)
        XCTAssertEqual(store.panelError, "Anthropic returned HTTP 503")
        XCTAssertEqual(store.panelError, store.footerError)
    }

    /// `skippedRateLimited` is TokenKeeper's throttle, not a healthy token: falling
    /// through to the "fresh" branch made a long-dead token read "fresh · 0 min".
    func testTokenStatusNeverCallsADeadTokenFresh() {
        let account = DiscoveredAccount(organizationUuid: "org", email: nil, tier: nil,
                                        configDir: "/d", aliasDirs: [],
                                        tokenExpiresAt: t0.addingTimeInterval(-18 * 86400))
        XCTAssertEqual(LimitsStore.tokenStatus(account, outcome: .skippedRateLimited, now: t0),
                       "token refresh failed (retrying)")
        XCTAssertEqual(LimitsStore.tokenStatus(account, outcome: nil, now: t0),
                       "expired 18 d ago")
        let live = DiscoveredAccount(organizationUuid: "org", email: nil, tier: nil, configDir: "/d",
                                     aliasDirs: [], tokenExpiresAt: t0.addingTimeInterval(7200))
        XCTAssertEqual(LimitsStore.tokenStatus(live, outcome: nil, now: t0), "fresh · 2 h")
    }

    func testTokenKeeperRunsForExpiringAccount() async throws {
        let a = try makeAccount(".claude-accounts/a", org: "org-a", email: "a@x")
        let creds = Creds(); creds.expiry[a] = t0.addingTimeInterval(60)     // below 30 min threshold
        let runner = MockRunnerBK(results: [ProcessResult(exitCode: 0, stdout: "", stderr: "")])
        let fetcher = Fetcher()
        fetcher.responses["Bearer tok-\(a)"] = (body(five: 1, seven: 1), 200)
        let store = makeStore(fetcher: fetcher, creds: creds, runner: runner)
        await store.refresh(force: false)
        XCTAssertEqual(runner.invocations.map(\.args), [["doctor"]])
        XCTAssertEqual(store.rows[0].tokenStatus, "refreshing (doctor)")
    }

    // MARK: - a Claude Code session holding the account

    /// 0.3.1 left every account with a live session to that session, however long it had
    /// sat idle — and an idle session renews nothing: Claude Code refreshes a token only
    /// when it sends a request inside the token's last five minutes. With sessions left
    /// open for days no token was refreshed, and every account went red eight hours after
    /// its last refresh. With a minute left the keeper runs, session or not.
    func testASessionDoesNotStopARefreshInTheLastTwoMinutes() async throws {
        let a = try makeAccount(".claude-accounts/a", org: "org-a", email: "a@x")
        let creds = Creds(); creds.expiry[a] = t0.addingTimeInterval(60)
        let runner = MockRunnerBK(results: [ProcessResult(exitCode: 0, stdout: "", stderr: "")])
        let fetcher = Fetcher()
        fetcher.responses["Bearer tok-\(a)"] = (body(five: 12, seven: 34), 200)
        let activity = FakeActivity(); activity.set(.process(pid: 4242), for: a)
        let store = makeStore(fetcher: fetcher, creds: creds, runner: runner, activity: activity)

        await store.refresh(force: false)
        XCTAssertEqual(activity.asked, [a])
        XCTAssertEqual(runner.invocations.map(\.args), [["doctor"]], "a minute left: the session has had its chance")
        XCTAssertEqual(store.rows[0].tokenStatus, "refreshing (doctor)")
        XCTAssertEqual(store.rows[0].snapshot?.fiveHour?.usedPercentage, 12)
    }

    /// Between the keeper's threshold and the last two minutes a session gets the first
    /// go: one that is working renews the token itself with its next request. Nothing
    /// runs, the token line says who Brow is leaving it to — and once two minutes are not
    /// left, the keeper runs.
    func testASessionGetsTheFirstGoWhileMoreThanTwoMinutesAreLeft() async throws {
        let a = try makeAccount(".claude-accounts/a", org: "org-a", email: "a@x")
        let creds = Creds(); creds.expiry[a] = t0.addingTimeInterval(3 * 60)
        let runner = MockRunnerBK(results: [ProcessResult(exitCode: 0, stdout: "", stderr: "")])
        let fetcher = Fetcher()
        fetcher.responses["Bearer tok-\(a)"] = (body(five: 12, seven: 34), 200)
        let activity = FakeActivity(); activity.set(.process(pid: 4242), for: a)
        let store = makeStore(fetcher: fetcher, creds: creds, runner: runner, activity: activity)

        await store.refresh(force: false)
        XCTAssertTrue(runner.invocations.isEmpty, "no doctor, no -p yet")
        XCTAssertEqual(activity.asked, [a])
        XCTAssertEqual(store.rows[0].tokenStatus, "in use by Claude Code, waiting for it to refresh")
        XCTAssertEqual(store.rows[0].snapshot?.fiveHour?.usedPercentage, 12, "the token still works, so the reading lands")
        XCTAssertEqual(store.rows[0].status, .ok)

        // The session has not renewed it a minute and a half later: the keeper steps in.
        now = t0.addingTimeInterval(90)
        await store.refresh(force: false)
        XCTAssertEqual(runner.invocations.map(\.args), [["doctor"]])
        XCTAssertEqual(store.rows[0].tokenStatus, "refreshing (doctor)")
    }

    /// The usual ending of a first go: the session renews the token itself, and the
    /// keeper has nothing left to do.
    func testASessionThatRenewsItsTokenLeavesTheKeeperNothingToDo() async throws {
        let a = try makeAccount(".claude-accounts/a", org: "org-a", email: "a@x")
        let creds = Creds(); creds.expiry[a] = t0.addingTimeInterval(3 * 60)
        let runner = MockRunnerBK(results: [])
        let fetcher = Fetcher()
        fetcher.responses["Bearer tok-\(a)"] = (body(five: 9, seven: 9), 200)
        let activity = FakeActivity(); activity.set(.recentPrompt(at: t0), for: a)
        let store = makeStore(fetcher: fetcher, creds: creds, runner: runner, activity: activity)

        await store.refresh(force: false)
        XCTAssertEqual(store.rows[0].tokenStatus, "in use by Claude Code, waiting for it to refresh")

        now = t0.addingTimeInterval(120)
        creds.expiry[a] = now.addingTimeInterval(8 * 3600)                    // the session refreshed
        await store.refresh(force: false)
        XCTAssertTrue(runner.invocations.isEmpty)
        XCTAssertEqual(store.rows[0].status, .ok)
        XCTAssertEqual(store.rows[0].tokenStatus, "fresh · 8 h")
    }

    /// Twenty minutes out nothing is due, session or not: the keeper would run nothing,
    /// so nobody is asked and the process table is not walked.
    func testTwentyMinutesOutNothingRunsWhoeverHoldsTheAccount() async throws {
        let a = try makeAccount(".claude-accounts/a", org: "org-a", email: "a@x")
        let creds = Creds(); creds.expiry[a] = t0.addingTimeInterval(20 * 60)
        let runner = MockRunnerBK(results: [])
        let fetcher = Fetcher()
        fetcher.responses["Bearer tok-\(a)"] = (body(five: 1, seven: 1), 200)
        let activity = FakeActivity(); activity.set(.process(pid: 1), for: a)
        let store = makeStore(fetcher: fetcher, creds: creds, runner: runner, activity: activity)

        await store.refresh(force: false)
        XCTAssertTrue(runner.invocations.isEmpty)
        XCTAssertTrue(activity.asked.isEmpty)
        XCTAssertEqual(store.rows[0].tokenStatus, "fresh · 20 min", "a session in use does not change a healthy token's line")
    }

    /// What a Mac lived with: a token three hours dead, a session open on it for days.
    /// The keeper runs, and the account comes back without a new sign-in.
    func testATokenThatExpiredWithASessionOpenIsRefreshed() async throws {
        let a = try makeAccount(".claude-accounts/a", org: "org-a", email: "a@x")
        let creds = Creds(); creds.expiry[a] = t0.addingTimeInterval(-3 * 3600)
        let runner = MockRunnerBK(results: [ProcessResult(exitCode: 0, stdout: "", stderr: "")])
        let fetcher = Fetcher()
        fetcher.responses["Bearer tok-\(a)"] = (body(five: 9, seven: 9), 200)
        let activity = FakeActivity(); activity.set(.process(pid: 77), for: a)
        let store = makeStore(fetcher: fetcher, creds: creds, runner: runner, activity: activity)

        await store.refresh(force: false)
        XCTAssertEqual(runner.invocations.map(\.args), [["doctor"]])
        XCTAssertEqual(store.rows[0].tokenStatus, "refreshing (doctor)")
        XCTAssertEqual(store.rows[0].status, .ok)
        XCTAssertEqual(store.rows[0].snapshot?.fiveHour?.usedPercentage, 9)
        XCTAssertNil(store.footerError)
    }

    /// A token the keeper could not renew stays dead, and is not sent: the row says how
    /// long ago it died and, while a session holds the account, that the session has not
    /// renewed it either — not "rate limited", which is what a dead token sent every 30 s
    /// earned. Such a token is one the server would refuse, so once the keeper's attempt
    /// floor holds it back it gets the one forced attempt a 401 would have bought.
    func testAnExpiredTokenIsNotSentAndTheRowSaysSo() async throws {
        let a = try makeAccount(".claude-accounts/a", org: "org-a", email: "a@x")
        let creds = Creds(); creds.expiry[a] = t0.addingTimeInterval(-3 * 3600)
        creds.invalidateRefreshes = false                  // doctor and -p change nothing
        let runner = MockRunnerBK(results: [])
        let fetcher = Fetcher()
        fetcher.responses["Bearer tok-\(a)"] = (Data(), 401)
        let activity = FakeActivity(); activity.set(.process(pid: 77), for: a)
        let store = makeStore(fetcher: fetcher, creds: creds, runner: runner, activity: activity)

        await store.refresh(force: false)
        XCTAssertEqual(runner.invocations.first?.args, ["doctor"], "the keeper had its go")
        XCTAssertTrue(fetcher.calls.isEmpty, "a dead token is not sent")
        XCTAssertEqual(store.rows[0].status, .error("Token expired 3 h ago — Claude Code hasn't refreshed it"))
        XCTAssertEqual(store.footerError, "Token expired 3 h ago — Claude Code hasn't refreshed it")
        let ranFirst = runner.invocations.count

        // The session goes; the row stops naming it. The keeper's floor holds this cycle…
        now = t0.addingTimeInterval(60)
        activity.set(nil, for: a)
        await store.refresh(force: false)
        XCTAssertEqual(store.rows[0].status, .error("Token expired 3 h ago"))
        XCTAssertEqual(runner.invocations.count, ranFirst)

        // …so the next one spends the forced attempt on it, once: `doctor` and, the token
        // being past its expiry rather than refused, `-p`.
        now = t0.addingTimeInterval(120)
        await store.refresh(force: false)
        XCTAssertEqual(runner.invocations.dropFirst(ranFirst).map { $0.args.first }, ["doctor", "-p"])
        for minute in 3...5 {
            now = t0.addingTimeInterval(TimeInterval(minute * 60))
            await store.refresh(force: false)
        }
        XCTAssertEqual(runner.invocations.count, ranFirst + 2, "one forced attempt, not one per cycle")
        XCTAssertTrue(fetcher.calls.isEmpty)
    }

    /// Offline, a token that ran out reads "Offline", as any request would have said: the
    /// network is why nothing renewed it and why there is no reading, and the account is
    /// back as soon as the network is. Not a dead token that a session failed to renew.
    func testAnExpiredTokenWhileOfflineReadsOffline() async throws {
        let a = try makeAccount(".claude-accounts/a", org: "org-a", email: "a@x")
        let creds = Creds(); creds.expiry[a] = t0.addingTimeInterval(-2 * 3600)
        creds.invalidateRefreshes = false
        let runner = MockRunnerBK(results: [])
        let fetcher = Fetcher()
        let activity = FakeActivity(); activity.set(.process(pid: 77), for: a)
        let store = makeStore(fetcher: fetcher, creds: creds, runner: runner, activity: activity, online: false)
        store.markOnline(false)

        await store.refresh(force: false)
        XCTAssertEqual(store.rows[0].status, .error("Offline"))
        XCTAssertEqual(store.footerError, "Offline")
        XCTAssertEqual(store.rows[0].tokenStatus, "offline")
        XCTAssertTrue(runner.invocations.isEmpty)
        XCTAssertTrue(fetcher.calls.isEmpty, "still not sent")
    }

    /// A Mac that went to sleep still fires the poll in its dark wakes (Power Nap,
    /// maintenance), and a `claude doctor` frozen mid-refresh when it goes back to sleep
    /// can lose the one refresh token that works. Until it wakes for a person nothing is
    /// run; the reading still goes out.
    func testNoClaudeRunsInADarkWake() async throws {
        let a = try makeAccount(".claude-accounts/a", org: "org-a", email: "a@x")
        let creds = Creds(); creds.expiry[a] = t0.addingTimeInterval(60)
        let runner = MockRunnerBK(results: [ProcessResult(exitCode: 0, stdout: "", stderr: "")])
        let fetcher = Fetcher()
        fetcher.responses["Bearer tok-\(a)"] = (body(five: 7, seven: 7), 200)
        let store = makeStore(fetcher: fetcher, creds: creds, runner: runner, displayAsleep: { true })

        store.markAsleep(true)
        await store.refresh(force: false)
        XCTAssertTrue(runner.invocations.isEmpty, "no doctor and no -p in a dark wake")
        XCTAssertEqual(store.rows[0].snapshot?.fiveHour?.usedPercentage, 7)

        store.markAsleep(false)
        now = t0.addingTimeInterval(30)
        await store.refresh(force: false)
        XCTAssertEqual(runner.invocations.map(\.args), [["doctor"]], "awake again: the keeper runs")
    }

    /// The Mac's word counts only while the display agrees: a sleep that never ended in a
    /// wake notification must not hold the keeper off for someone at the screen.
    func testALitDisplayOverrulesASleepThatNeverEnded() async throws {
        let a = try makeAccount(".claude-accounts/a", org: "org-a", email: "a@x")
        let creds = Creds(); creds.expiry[a] = t0.addingTimeInterval(60)
        let runner = MockRunnerBK(results: [ProcessResult(exitCode: 0, stdout: "", stderr: "")])
        let fetcher = Fetcher()
        fetcher.responses["Bearer tok-\(a)"] = (body(five: 7, seven: 7), 200)
        let store = makeStore(fetcher: fetcher, creds: creds, runner: runner, displayAsleep: { false })

        store.markAsleep(true)
        await store.refresh(force: false)
        XCTAssertEqual(runner.invocations.map(\.args), [["doctor"]])
    }

    /// The sign-in button turns orange for a login that is really dead, and only then: the
    /// keeper's word for it, or no token at all where the Keychain answered.
    func testTheSignInKeyLightsOnlyForADeadLogin() {
        let live = DiscoveredAccount(organizationUuid: "o", email: nil, tier: nil, configDir: "/d", aliasDirs: [],
                                     tokenExpiresAt: t0.addingTimeInterval(3600))
        XCTAssertTrue(LimitsStore.needsSignIn(live, outcome: .signInRequired("doctor: Login expired · Please run /login"),
                                              keychain: .ok))
        for outcome: TokenRefreshOutcome? in [nil, .fresh, .failed("claude doctor did not refresh the token"),
                                              .skippedRateLimited, .refreshedByDoctor] {
            XCTAssertFalse(LimitsStore.needsSignIn(live, outcome: outcome, keychain: .ok), String(describing: outcome))
        }
        let none = DiscoveredAccount(organizationUuid: "o", email: nil, tier: nil, configDir: "/d", aliasDirs: [],
                                     tokenExpiresAt: nil)
        XCTAssertTrue(LimitsStore.needsSignIn(none, outcome: nil, keychain: .ok), "no token at all")
        XCTAssertFalse(LimitsStore.needsSignIn(none, outcome: nil, keychain: .denied), "the Keychain's to fix, not a sign-in")
        XCTAssertFalse(LimitsStore.needsSignIn(none, outcome: nil, keychain: .waiting))
        let locked = DiscoveredAccount(organizationUuid: "o", email: nil, tier: nil, configDir: "/d", aliasDirs: [],
                                       tokenExpiresAt: nil, keychainLocked: true)
        XCTAssertFalse(LimitsStore.needsSignIn(locked, outcome: nil, keychain: .ok), "the key on the row is for that")
    }

    /// The CLI saying "Please run /login" lights the button, keeps it lit through the
    /// keeper's floor and past the token's expiry, and a new sign-in puts it out.
    func testADeadLoginKeepsTheSignInKeyLitUntilANewSignIn() async throws {
        let a = try makeAccount(".claude-accounts/a", org: "org-a", email: "a@x")
        let creds = Creds(); creds.expiry[a] = t0.addingTimeInterval(60)
        creds.invalidateRefreshes = false
        let runner = MockRunnerBK(results: [ProcessResult(exitCode: 1, stdout: "",
                                                          stderr: "Login expired · Please run /login\n")])
        let fetcher = Fetcher()
        fetcher.responses["Bearer tok-\(a)"] = (body(five: 3, seven: 3), 200)
        let store = makeStore(fetcher: fetcher, creds: creds, runner: runner)

        await store.refresh(force: false)
        XCTAssertEqual(runner.invocations.map(\.args), [["doctor"]], "no -p for a login the CLI says is dead")
        XCTAssertTrue(store.rows[0].needsSignIn)
        XCTAssertEqual(store.rows[0].tokenStatus, "sign in again: doctor: Login expired · Please run /login")

        now = t0.addingTimeInterval(30)
        await store.refresh(force: false)
        XCTAssertTrue(store.rows[0].needsSignIn, "the keeper's floor does not put it out")

        now = t0.addingTimeInterval(180)
        await store.refresh(force: false)
        XCTAssertTrue(store.rows[0].needsSignIn, "nor does the token running out")
        XCTAssertEqual(store.rows[0].status, .error("Token expired 2 min ago"))
        XCTAssertEqual(runner.invocations.count, 1, "and nothing more runs for a dead login")

        now = t0.addingTimeInterval(240)
        creds.expiry[a] = now.addingTimeInterval(8 * 3600)                    // signed in again
        await store.refresh(force: true)
        XCTAssertFalse(store.rows[0].needsSignIn)
        XCTAssertEqual(store.rows[0].status, .ok)
        XCTAssertEqual(store.rows[0].tokenStatus, "fresh · 8 h")
    }

    /// A login that died with its token, a session still open on it, and a CLI that says
    /// nothing about it: nothing Brow runs renews it. Once the token has expired, every
    /// attempt the keeper makes is one the store forced, and those used to stop at
    /// `doctor` and never reach the breaker, so the sign-in key never lit.
    func testALoginThatDiedWithItsTokenLightsTheSignInKey() async throws {
        let a = try makeAccount(".claude-accounts/a", org: "org-a", email: "a@x")
        let creds = Creds(); creds.expiry[a] = t0.addingTimeInterval(60)
        creds.invalidateRefreshes = false
        let runner = MockRunnerBK(results: [])              // runs, says nothing, renews nothing
        let fetcher = Fetcher()
        fetcher.responses["Bearer tok-\(a)"] = (body(five: 3, seven: 3), 200)
        let activity = FakeActivity(); activity.set(.process(pid: 77), for: a)
        let store = makeStore(fetcher: fetcher, creds: creds, runner: runner, activity: activity)

        var litAt: Int?
        for minute in stride(from: 0, through: 4 * 60, by: 5) {
            now = t0.addingTimeInterval(TimeInterval(minute * 60))
            await store.refresh(force: false)
            if store.rows[0].needsSignIn { litAt = minute; break }
        }
        XCTAssertNotNil(litAt, "the sign-in key lights for a login nothing renews")
        XCTAssertEqual(store.rows[0].tokenStatus, "sign in again: 3 attempts in a row did not renew the token")
        XCTAssertEqual(runner.invocations.filter { $0.args.first == "-p" }.count, 3, "-p three times, as the breaker allows")
    }

    /// The same dead login with the CLI's real words: `-p` on the expired token says it
    /// cannot authenticate, and the key lights on the first attempt after the expiry.
    func testPromptsWordsForADeadLoginLightTheKeyAtOnce() async throws {
        let a = try makeAccount(".claude-accounts/a", org: "org-a", email: "a@x")
        let creds = Creds(); creds.expiry[a] = t0.addingTimeInterval(60)
        creds.invalidateRefreshes = false
        let quiet = ProcessResult(exitCode: 0, stdout: "", stderr: "")
        let dead = ProcessResult(exitCode: 1, stdout: "Failed to authenticate: OAuth session expired and could not be refreshed\n",
                                 stderr: "")
        // A minute before the expiry `-p` still has a live access token to answer with.
        let runner = MockRunnerBK(results: [quiet, quiet, quiet, dead])
        let fetcher = Fetcher()
        fetcher.responses["Bearer tok-\(a)"] = (body(five: 3, seven: 3), 200)
        let store = makeStore(fetcher: fetcher, creds: creds, runner: runner)

        var litAt: Int?
        for minute in stride(from: 0, through: 60, by: 5) {
            now = t0.addingTimeInterval(TimeInterval(minute * 60))
            await store.refresh(force: false)
            if store.rows[0].needsSignIn { litAt = minute; break }
        }
        XCTAssertEqual(litAt, 10, "the forced attempt after the expiry")
        XCTAssertEqual(store.rows[0].tokenStatus,
                       "sign in again: -p: Failed to authenticate: OAuth session expired and could not be refreshed")
    }

    /// A 401 for a token a session holds is no longer the session's to fix: the next cycle
    /// spends the rejection's one forced `doctor` on it, and the one after does not spend
    /// another.
    func testARejectedTokenGetsOneForcedDoctorWhoeverHoldsIt() async throws {
        let a = try makeAccount(".claude-accounts/a", org: "org-a", email: "a@x")
        let creds = Creds(); creds.expiry[a] = t0.addingTimeInterval(5 * 3600)
        creds.invalidateRefreshes = false                  // neither the 401 retry nor doctor fixes it
        let runner = MockRunnerBK(results: [])
        let fetcher = Fetcher()
        fetcher.responses["Bearer tok-\(a)"] = (Data(), 401)
        let activity = FakeActivity(); activity.set(.process(pid: 77), for: a)
        let store = makeStore(fetcher: fetcher, creds: creds, runner: runner, activity: activity)

        await store.refresh(force: false)
        XCTAssertTrue(runner.invocations.isEmpty, "five hours of nominal life: nothing runs on the 401 itself")

        now = t0.addingTimeInterval(60)
        await store.refresh(force: false)
        XCTAssertEqual(activity.asked, [a])
        XCTAssertEqual(runner.invocations.map(\.args), [["doctor"]], "the rejection's forced attempt, session or not")

        now = t0.addingTimeInterval(120)
        await store.refresh(force: false)
        XCTAssertEqual(runner.invocations.count, 1, "one doctor per rejection, not one per cycle")
    }

    /// The same inside the minutes a session would otherwise have to itself: Anthropic has
    /// refused the token, and waiting for the session does not change that.
    func testARejectedTokenIsNotLeftToASessionWhileItHasTheFirstGo() async throws {
        let a = try makeAccount(".claude-accounts/a", org: "org-a", email: "a@x")
        let creds = Creds(); creds.expiry[a] = t0.addingTimeInterval(4 * 60)
        creds.invalidateRefreshes = false                  // neither the 401 retry nor doctor fixes it
        let runner = MockRunnerBK(results: [])
        let fetcher = Fetcher()
        fetcher.responses["Bearer tok-\(a)"] = (Data(), 401)
        let activity = FakeActivity(); activity.set(.process(pid: 77), for: a)
        let store = makeStore(fetcher: fetcher, creds: creds, runner: runner, activity: activity)

        await store.refresh(force: false)
        XCTAssertTrue(runner.invocations.isEmpty, "four minutes left: the session's first go")

        now = t0.addingTimeInterval(30)                    // 3 ½ min left, still more than two
        await store.refresh(force: false)
        XCTAssertEqual(runner.invocations.map(\.args), [["doctor"]], "the rejection's forced attempt runs anyway")
    }

    /// Nor is a login the keeper found dead: no session renews it. The key stays lit, the
    /// row keeps the keeper's word, and the keeper's floor still holds.
    func testADeadLoginIsNotLeftToASession() async throws {
        let a = try makeAccount(".claude-accounts/a", org: "org-a", email: "a@x")
        let creds = Creds(); creds.expiry[a] = t0.addingTimeInterval(4 * 60)
        creds.invalidateRefreshes = false
        let runner = MockRunnerBK(results: [ProcessResult(exitCode: 1, stdout: "",
                                                          stderr: "Login expired · Please run /login\n")])
        let fetcher = Fetcher()
        fetcher.responses["Bearer tok-\(a)"] = (body(five: 3, seven: 3), 200)
        let activity = FakeActivity()
        let store = makeStore(fetcher: fetcher, creds: creds, runner: runner, activity: activity)

        await store.refresh(force: false)
        XCTAssertTrue(store.rows[0].needsSignIn)

        activity.set(.process(pid: 77), for: a)           // a session opens on the dead login
        now = t0.addingTimeInterval(30)                    // 3 ½ min left: a live login would be its
        await store.refresh(force: false)
        XCTAssertTrue(store.rows[0].needsSignIn, "the key stays lit")
        XCTAssertEqual(store.rows[0].tokenStatus, "sign in again: doctor: Login expired · Please run /login")
        XCTAssertEqual(runner.invocations.count, 1, "nothing more runs inside the floor")
    }

    /// ⟳ is someone asking: it runs the keeper even while a session would still have had
    /// the first go.
    func testTheRefreshButtonRunsTheKeeperDespiteASession() async throws {
        let a = try makeAccount(".claude-accounts/a", org: "org-a", email: "a@x")
        let creds = Creds(); creds.expiry[a] = t0.addingTimeInterval(3 * 60)
        creds.invalidateRefreshes = false                  // a forced cycle invalidates every dir first
        let renewed = t0.addingTimeInterval(8 * 3600)
        let runner = MockRunnerBK(results: [ProcessResult(exitCode: 0, stdout: "", stderr: "")],
                                  onRun: { _ in creds.expiry[a] = renewed })
        let fetcher = Fetcher()
        fetcher.responses["Bearer tok-\(a)"] = (body(five: 5, seven: 5), 200)
        let activity = FakeActivity(); activity.set(.process(pid: 4242), for: a)
        let store = makeStore(fetcher: fetcher, creds: creds, runner: runner, activity: activity)

        await store.refresh(force: false)
        XCTAssertTrue(runner.invocations.isEmpty, "the poll leaves it to the session")
        XCTAssertEqual(store.rows[0].tokenStatus, "in use by Claude Code, waiting for it to refresh")

        now = t0.addingTimeInterval(10)
        await store.refresh(force: true)
        XCTAssertEqual(runner.invocations.map(\.args), [["doctor"]], "⟳ runs it")
        XCTAssertEqual(store.rows[0].tokenStatus, "refreshing (doctor)")
    }

    /// When a session holding the account holds the keeper off, and why the keeper runs
    /// when it does not.
    func testWhenASessionHoldsTheKeeperOff() {
        func rule(_ left: TimeInterval?, force: Bool = false, rejected: Bool = false,
                  signedOut: Bool = false) -> LimitsStore.HolderRule {
            LimitsStore.holderRule(expiry: left.map { t0.addingTimeInterval($0) }, force: force,
                                   authRejected: rejected, signedOut: signedOut, now: t0)
        }
        XCTAssertEqual(rule(5 * 3600), .notDue)
        XCTAssertEqual(rule(TokenKeeper.threshold + 1), .notDue, "outside the keeper's window nothing runs anyway")
        XCTAssertEqual(rule(TokenKeeper.threshold), .postpone)
        XCTAssertEqual(rule(LimitsStore.holderGrace + 1), .postpone)
        XCTAssertEqual(rule(LimitsStore.holderGrace), .override(.expiring(LimitsStore.holderGrace)))
        XCTAssertEqual(rule(60), .override(.expiring(60)))
        XCTAssertEqual(rule(-3 * 3600), .override(.expired(3 * 3600)))
        XCTAssertEqual(rule(3 * 60, force: true), .override(.asked))
        XCTAssertEqual(rule(20 * 60, force: true), .notDue, "⟳ cannot make due a token the CLI would not refresh")
        XCTAssertEqual(rule(5 * 3600, rejected: true), .override(.rejected))
        XCTAssertEqual(rule(3 * 60, rejected: true), .override(.rejected))
        XCTAssertEqual(rule(3 * 60, signedOut: true), .override(.signedOut))
        XCTAssertEqual(rule(5 * 3600, signedOut: true), .notDue, "the keeper repeats its word without running anything")
        XCTAssertEqual(rule(nil), .override(.expiryUnknown))
        XCTAssertEqual(LimitsStore.holderGrace, 2 * 60)
        XCTAssertLessThan(LimitsStore.holderGrace, TokenKeeper.threshold)
    }

    /// The persisted log carries each stretch once: a cycle that says the same thing about
    /// the same session as the one before it says nothing.
    func testTheHolderLogLineNamesTheSessionTheReasonAndTheAnswer() throws {
        let override = try XCTUnwrap(LimitsStore.HolderEpisode(
            .override(.expiring(60)), holder: .process(pid: 77), configDir: "/d",
            expiry: t0.addingTimeInterval(60), token: .refreshedByDoctor, now: t0))
        XCTAssertEqual(override.text, """
            token refresh for /d run although Claude Code holds it (claude process 77): \
            its token has 1 min left; the keeper answered refreshedByDoctor
            """)
        let later = try XCTUnwrap(LimitsStore.HolderEpisode(
            .override(.expiring(30)), holder: .process(pid: 77), configDir: "/d",
            expiry: t0.addingTimeInterval(60), token: .refreshedByDoctor, now: t0.addingTimeInterval(30)))
        XCTAssertEqual(later.key, override.key, "the seconds left do not make a new episode")
        let postponed = try XCTUnwrap(LimitsStore.HolderEpisode(
            .postpone, holder: .process(pid: 77), configDir: "/d",
            expiry: t0.addingTimeInterval(200), token: nil, now: t0))
        XCTAssertEqual(postponed.text, """
            token refresh for /d left to Claude Code for now (claude process 77): \
            3 min 20 s left; Brow runs it itself from 2 min left
            """)
        XCTAssertNil(LimitsStore.HolderEpisode(.notDue, holder: .process(pid: 77), configDir: "/d",
                                               expiry: t0.addingTimeInterval(3600), token: .fresh, now: t0))
    }

    /// The store asks whenever the keeper MAY run the CLI: a rejection, an expiry the
    /// scan could not read, or one inside the threshold plus a margin for a scan that
    /// lags the keeper's own read.
    func testRefreshMayBeDueMirrorsTheKeeperWithAMargin() {
        func account(_ expiry: Date?) -> DiscoveredAccount {
            DiscoveredAccount(organizationUuid: "o", email: nil, tier: nil, configDir: "/d", aliasDirs: [], tokenExpiresAt: expiry)
        }
        let inside = TokenKeeper.threshold + LimitsStore.inUseCheckMargin
        XCTAssertTrue(LimitsStore.refreshMayBeDue(account(t0.addingTimeInterval(5 * 3600)), authRejected: true, now: t0))
        XCTAssertTrue(LimitsStore.refreshMayBeDue(account(nil), authRejected: false, now: t0))
        XCTAssertTrue(LimitsStore.refreshMayBeDue(account(t0.addingTimeInterval(inside)), authRejected: false, now: t0))
        XCTAssertFalse(LimitsStore.refreshMayBeDue(account(t0.addingTimeInterval(inside + 1)), authRejected: false, now: t0))
        XCTAssertTrue(LimitsStore.refreshMayBeDue(account(t0.addingTimeInterval(-3600)), authRejected: false, now: t0))
    }

    func testTokenStatusWhileASessionHasTheFirstGo() {
        let due = DiscoveredAccount(organizationUuid: "o", email: nil, tier: nil, configDir: "/d", aliasDirs: [],
                                    tokenExpiresAt: t0.addingTimeInterval(3 * 60))
        let waiting = "in use by Claude Code, waiting for it to refresh"
        XCTAssertEqual(LimitsStore.tokenStatus(due, outcome: nil, postponed: true, now: t0), waiting)
        XCTAssertEqual(LimitsStore.tokenStatus(due, outcome: .refreshedByDoctor, now: t0), "refreshing (doctor)",
                       "once the keeper has run, its answer is the line")
        XCTAssertEqual(LimitsStore.tokenStatus(due, outcome: nil, now: t0), "fresh · 3 min", "not held off: as before")
    }

    /// With nobody using the account, nothing changes: the keeper refreshes it.
    func testAnIdleAccountIsStillRefreshed() async throws {
        let a = try makeAccount(".claude-accounts/a", org: "org-a", email: "a@x")
        let creds = Creds(); creds.expiry[a] = t0.addingTimeInterval(60)
        let runner = MockRunnerBK(results: [ProcessResult(exitCode: 0, stdout: "", stderr: "")])
        let fetcher = Fetcher()
        fetcher.responses["Bearer tok-\(a)"] = (body(five: 1, seven: 1), 200)
        let activity = FakeActivity()
        let store = makeStore(fetcher: fetcher, creds: creds, runner: runner, activity: activity)

        await store.refresh(force: false)
        XCTAssertEqual(activity.asked, [a], "asked once, before the keeper")
        XCTAssertEqual(runner.invocations.map(\.args), [["doctor"]])
        XCTAssertEqual(store.rows[0].tokenStatus, "refreshing (doctor)")

        // A session comes back, with more than two minutes left: each cycle asks again,
        // and this one gives it the first go.
        now = t0.addingTimeInterval(31 * 60)
        activity.set(.recentPrompt(at: now), for: a)
        creds.expiry[a] = now.addingTimeInterval(3 * 60)
        await store.refresh(force: false)
        XCTAssertEqual(runner.invocations.count, 1, "busy again: left to it for now")
        XCTAssertEqual(store.rows[0].tokenStatus, "in use by Claude Code, waiting for it to refresh")
    }

    /// Spec, Error handling: an account whose token cannot be read at all reads
    /// "no token" — not the refresh failure that the missing token caused.
    func testAccountWithoutReadableTokenReadsNoToken() async throws {
        _ = try makeAccount(".claude-accounts/a", org: "org-a", email: "a@x")   // no Keychain entry
        let fetcher = Fetcher()
        let store = makeStore(fetcher: fetcher, creds: Creds())
        await store.refresh(force: false)
        XCTAssertEqual(store.rows[0].tokenStatus, "no token")
        XCTAssertEqual(store.rows[0].status, .error("No Claude credentials found"))
        XCTAssertTrue(fetcher.calls.isEmpty, "nothing is sent without a bearer")
    }

    /// Settings must be able to un-hide an account, so it lists `allRows` — every
    /// discovered account — while the ears and the panel keep using `rows`.
    func testAllRowsIncludesHiddenAccounts() async throws {
        let a = try makeAccount(".claude-accounts/a", org: "org-a", email: "a@x")
        let creds = Creds(); creds.expiry[a] = t0.addingTimeInterval(3600)
        let store = makeStore(fetcher: Fetcher(), creds: creds)
        await store.bootstrap()
        store.settings.accounts["org-a"] = AccountOverride(name: nil, hidden: true)
        XCTAssertEqual(store.rows.map(\.id), [])
        XCTAssertEqual(store.allRows.map(\.id), ["org-a"])
    }

    // MARK: - the bounded cycle

    /// A cycle that never comes back must not own the app. After `cycleWatchdog` the
    /// generation is retired, the flags clear, the footer says so — and the next trigger
    /// runs a clean cycle whose numbers the abandoned one can no longer overwrite.
    func testWatchdogAbandonsAHungCycleAndTheNextTriggerStartsFresh() async throws {
        let a = try makeAccount(".claude-accounts/a", org: "org-a", email: "a@x")
        let creds = Creds(); creds.expiry[a] = t0.addingTimeInterval(3600)
        let fetcher = Fetcher()
        let bearer = "Bearer tok-\(a)"
        fetcher.responses[bearer] = (body(five: 11, seven: 11), 200)
        let sleeper = Sleeper()
        addTeardownBlock { sleeper.drain(); fetcher.releaseAll() }
        let store = makeStore(fetcher: fetcher, creds: creds, sleeper: sleeper)

        fetcher.holdNextCall(for: bearer)
        let hung = Task { await store.refresh(force: true) }
        try await waitUntil("the cycle to park in the fetch") { fetcher.parkedCalls == 1 }
        XCTAssertTrue(store.isRefreshing)
        XCTAssertTrue(store.isForcing)
        try await waitUntil("the watchdog to be armed") { sleeper.pending.contains(LimitsStore.cycleWatchdog) }
        sleeper.fire(LimitsStore.cycleWatchdog)
        await hung.value

        XCTAssertEqual(store.footerError, "Refresh timed out")
        XCTAssertFalse(store.isRefreshing, "the abandoned cycle no longer holds the flags")
        XCTAssertFalse(store.isForcing)
        XCTAssertNil(store.rows.first?.snapshot, "it published nothing")

        // The next trigger is not queued behind the cycle that timed out.
        fetcher.responses[bearer] = (body(five: 77, seven: 77), 200)
        now = t0.addingTimeInterval(60)
        await store.refresh(force: false)
        XCTAssertEqual(store.rows.first?.snapshot?.fiveHour?.usedPercentage, 77)
        XCTAssertNil(store.footerError)

        // The abandoned fetch finally returns: its generation is retired, so its 11 must
        // not land on top of the 77 the live cycle published.
        fetcher.releaseAll()
        try await waitUntil("the abandoned fetch to unwind") { fetcher.parkedCalls == 0 }
        await settle()
        XCTAssertEqual(store.rows.first?.snapshot?.fiveHour?.usedPercentage, 77,
                       "a retired generation writes nothing")
        XCTAssertEqual(store.dataAsOf, t0.addingTimeInterval(60), "and the age does not walk backwards")
    }

    /// One account's `doctor`/`-p` can take 210 s; the other account's number must not
    /// wait for it. Each result is applied the moment it lands.
    func testResultsArePublishedPerAccountAsTheyLand() async throws {
        let a = try makeAccount(".claude-accounts/a", org: "org-a", email: "a@x")
        let b = try makeAccount(".claude-accounts/b", org: "org-b", email: "b@x")
        let creds = Creds(); creds.expiry[a] = t0.addingTimeInterval(3600); creds.expiry[b] = t0.addingTimeInterval(3600)
        let fetcher = Fetcher()
        fetcher.responses["Bearer tok-\(a)"] = (body(five: 40, seven: 60), 200)
        fetcher.responses["Bearer tok-\(b)"] = (body(five: 10, seven: 20), 200)
        addTeardownBlock { fetcher.releaseAll() }
        let store = makeStore(fetcher: fetcher, creds: creds)

        fetcher.holdNextCall(for: "Bearer tok-\(b)")
        let cycle = Task { await store.refresh(force: false) }
        try await waitUntil("account A's number to reach the panel") {
            store.rows.first { $0.id == "org-a" }?.snapshot != nil
        }
        XCTAssertTrue(store.isRefreshing, "B is still out")
        XCTAssertEqual(store.rows.first { $0.id == "org-a" }?.snapshot?.fiveHour?.usedPercentage, 40)
        XCTAssertNil(store.rows.first { $0.id == "org-b" }?.snapshot, "B has not landed yet")
        XCTAssertEqual(store.dataAsOf, t0, "the age counts from the result that DID land")

        fetcher.releaseAll()
        await cycle.value
        XCTAssertEqual(store.rows.first { $0.id == "org-b" }?.snapshot?.fiveHour?.usedPercentage, 10)
        XCTAssertFalse(store.isRefreshing)
    }

    /// The Keychain can park a scan behind a modal prompt for as long as it likes. After
    /// `keychainPatience` the cycle says so and carries on with the accounts it already
    /// knows; when the scan lands, its result is applied and the message goes.
    func testScanPatienceSurfacesWaitingAndContinuesWithLastAccounts() async throws {
        let a = try makeAccount(".claude-accounts/a", org: "org-a", email: "a@x")
        let creds = Creds(); creds.expiry[a] = t0.addingTimeInterval(3600)
        let fetcher = Fetcher()
        fetcher.responses["Bearer tok-\(a)"] = (body(five: 40, seven: 60), 200)
        let sleeper = Sleeper()
        addTeardownBlock { sleeper.drain(); creds.releaseReads() }
        let store = makeStore(fetcher: fetcher, creds: creds, sleeper: sleeper)
        await store.refresh(force: false)
        XCTAssertEqual(store.rows.first?.snapshot?.fiveHour?.usedPercentage, 40)
        XCTAssertEqual(store.keychainState, .ok)

        creds.holdReads()
        now = t0.addingTimeInterval(300)
        let blocked = Task { await store.refresh(force: false) }
        try await waitUntil("the scan to park in the Keychain") { creds.parkedReads > 0 }
        try await waitUntil("the patience timer to be armed") { sleeper.pending.contains(LimitsStore.keychainPatience) }
        sleeper.fire(LimitsStore.keychainPatience)
        try await waitUntil("the wait to reach the panel") { store.keychainState == .waiting }

        XCTAssertEqual(store.footerError, "Waiting for Keychain access…")
        XCTAssertEqual(store.rows.map(\.id), ["org-a"], "the cycle continues with the last known accounts")
        XCTAssertEqual(store.rows.first?.snapshot?.fiveHour?.usedPercentage, 40, "with their last numbers")

        creds.releaseReads()
        await blocked.value
        try await waitUntil("the late scan to be applied") { store.keychainState == .ok }
        XCTAssertNil(store.footerError, "the message clears when the scan returns")
        XCTAssertEqual(store.rows.first?.tokenStatus, "fresh · 55 min")
    }

    /// A scan that comes back with no token for every account that had one is the
    /// Keychain refusing us — not every account signing out at once. And the verdict
    /// has to SURVIVE the next cycle: the denial leaves the account list tokenless, so a
    /// verdict judged against the previous scan alone decays to `.ok` one poll later and
    /// takes the only actionable message off the screen while the denial is still live.
    func testAScanThatLosesEveryTokenReadsAsKeychainDenied() async throws {
        let a = try makeAccount(".claude-accounts/a", org: "org-a", email: "a@x")
        let creds = Creds(); creds.expiry[a] = t0.addingTimeInterval(3600)
        let fetcher = Fetcher()
        fetcher.responses["Bearer tok-\(a)"] = (body(five: 40, seven: 60), 200)
        let store = makeStore(fetcher: fetcher, creds: creds)
        await store.refresh(force: false)
        XCTAssertEqual(store.keychainState, .ok)

        creds.expiry = [:]                                  // every read now comes back empty
        now = t0.addingTimeInterval(300)
        await store.refresh(force: false)
        XCTAssertEqual(store.keychainState, .denied)
        XCTAssertEqual(store.rows.first?.tokenStatus, "Keychain access denied")
        XCTAssertEqual(store.footerError, "Keychain access needed — press the key on the account")
        XCTAssertEqual(store.rows.first?.snapshot?.fiveHour?.usedPercentage, 40, "the last numbers stay on screen")

        // The steady state, one cycle later: still denied, still saying so.
        now = t0.addingTimeInterval(600)
        await store.refresh(force: false)
        XCTAssertEqual(store.keychainState, .denied, "the verdict does not decay on the next cycle")
        XCTAssertEqual(store.rows.first?.tokenStatus, "Keychain access denied")
        XCTAssertEqual(store.footerError, "Keychain access needed — press the key on the account")

        // And it is not permanent: the first scan that gets a token back clears it.
        now = t0.addingTimeInterval(900)
        creds.expiry[a] = now.addingTimeInterval(3600)
        await store.refresh(force: false)
        XCTAssertEqual(store.keychainState, .ok)
        XCTAssertEqual(store.rows.first?.tokenStatus, "fresh · 1 h")
        XCTAssertNil(store.footerError)
    }

    /// A denial that is ALREADY in force when the process starts — the normal way a
    /// login-item app meets this state — never reached `.denied`: `everHadTokens` began
    /// empty each launch and only a scan that actually handed a token back could fill
    /// it, so the one actionable message the app has ("grant it in Keychain Access") was
    /// unreachable in the common case and the user saw "no token" plus a generic fetch
    /// error instead. The evidence therefore travels with the persisted accounts.
    func testAStandingKeychainDenialIsRecognisedOnTheVeryFirstScanAfterARelaunch() async throws {
        let a = try makeAccount(".claude-accounts/a", org: "org-a", email: "a@x")
        // What the last run wrote: an account we HAD a token for.
        let lastRun = DiscoveredAccount(organizationUuid: "org-a", email: "a@x", tier: nil,
                                        configDir: a, aliasDirs: [], tokenExpiresAt: t0)
        let snapshot = LimitSnapshot(organizationUuid: "org-a", fetchedAt: t0.addingTimeInterval(-600),
                                     fiveHour: CapturedWindow(usedPercentage: 40, resetsAt: nil),
                                     sevenDay: nil, weeklyScoped: nil, weeklyScopedModel: nil)
        try LimitSnapshotStore(directory: appDir).saveFile(
            LimitsFile(snapshots: ["org-a": snapshot], accounts: [PersistedAccount(from: lastRun, order: 0)]))

        // This run: the Keychain refuses every read from the very first one.
        let creds = Creds()
        let store = makeStore(fetcher: Fetcher(), creds: creds)
        await store.refresh(force: false)

        XCTAssertEqual(store.keychainState, .denied,
                       "the first scan of the process is the one that has to say so")
        XCTAssertEqual(store.rows.first?.tokenStatus, "Keychain access denied")
        XCTAssertEqual(store.footerError, "Keychain access needed — press the key on the account")
        XCTAssertEqual(store.rows.first?.snapshot?.fiveHour?.usedPercentage, 40,
                       "and the last numbers stay on screen, dated")
    }

    /// The seed is evidence, not a token: an account the last run could not read either
    /// is not proof of a denial, so it must not manufacture one.
    func testAPersistedAccountThatNeverHadATokenDoesNotFakeADenial() async throws {
        _ = try makeAccount(".claude-accounts/a", org: "org-a", email: "a@x")
        let never = DiscoveredAccount(organizationUuid: "org-a", email: "a@x", tier: nil,
                                      configDir: "/dir-a", aliasDirs: [], tokenExpiresAt: nil)
        try LimitSnapshotStore(directory: appDir).saveFile(
            LimitsFile(snapshots: [:], accounts: [PersistedAccount(from: never, order: 0)]))

        let store = makeStore(fetcher: Fetcher(), creds: Creds())
        await store.refresh(force: false)
        XCTAssertEqual(store.keychainState, .ok)
        XCTAssertEqual(store.rows.first?.tokenStatus, "no token")
    }

    /// "Refresh timed out" is the right sentence only when nothing better is known. A
    /// cycle parked behind an UNANSWERED Keychain dialog times out by construction, and
    /// telling that user their refresh timed out is both wrong and permanent — every
    /// later cycle times out the same way for as long as the dialog stands.
    func testTheWatchdogKeepsTheKeychainMessageRatherThanSayingTimedOut() async throws {
        let a = try makeAccount(".claude-accounts/a", org: "org-a", email: "a@x")
        // A seeded account, so the cycle has someone to fetch for after the patience
        // releases it — and every read that fetch needs is behind the same unanswered
        // dialog, which is how a real cycle reaches the watchdog in this state.
        let seed = DiscoveredAccount(organizationUuid: "org-a", email: "a@x", tier: nil,
                                     configDir: a, aliasDirs: [], tokenExpiresAt: t0)
        try LimitSnapshotStore(directory: appDir).saveFile(
            LimitsFile(snapshots: [:], accounts: [PersistedAccount(from: seed, order: 0)]))
        let creds = Creds(); creds.expiry[a] = t0.addingTimeInterval(60)
        let sleeper = Sleeper()
        addTeardownBlock { sleeper.drain(); creds.releaseReads() }
        let store = makeStore(fetcher: Fetcher(), creds: creds, sleeper: sleeper)

        creds.holdReads()
        let hung = Task { await store.refresh(force: false) }
        try await waitUntil("the scan to park in the Keychain") { creds.parkedReads > 0 }
        try await waitUntil("the patience timer to be armed") { sleeper.pending.contains(LimitsStore.keychainPatience) }
        sleeper.fire(LimitsStore.keychainPatience)
        try await waitUntil("the wait to reach the panel") { store.keychainState == .waiting }
        XCTAssertEqual(store.footerError, LimitsStore.waitingMessage)

        try await waitUntil("the cycle to park again in the fetch's own Keychain read") {
            creds.parkedReads > 1
        }
        try await waitUntil("the watchdog to be armed") { sleeper.pending.contains(LimitsStore.cycleWatchdog) }
        sleeper.fire(LimitsStore.cycleWatchdog)
        await hung.value

        XCTAssertEqual(store.footerError, LimitsStore.waitingMessage,
                       "the user is still waiting on a dialog; that is what the footer must say")
        XCTAssertFalse(store.isRefreshing, "the cycle is still abandoned")
        creds.releaseReads()
    }

    /// The watchdog has to OUTLAST every deadline one account's turn can legitimately
    /// spend, or a slow-but-working account is abandoned every cycle forever: the
    /// generation is retired, every result is dropped, and the panel shows "Refresh
    /// timed out" over ageing numbers with no way out. The spec's 240 s came from
    /// `doctor` 90 + `-p` 120 alone and left out the Keychain patience, the two
    /// SIGTERM→SIGKILL steps, the two drain graces and the usage request — which the
    /// client makes TWICE, retrying once on 401/403. Computed from the constants, so a
    /// later timeout change cannot quietly reintroduce the gap. The CLI's own grace
    /// between SIGTERM and SIGKILL is the keeper's, not the runner's default.
    func testTheCycleWatchdogOutlastsEveryDeadlineInsideIt() {
        let oneCommand = { (timeout: TimeInterval) in timeout + TokenKeeper.killGrace + ProcessRunner.drainGrace }
        let worstCase = LimitsStore.keychainPatience
            + oneCommand(TokenKeeper.doctorTimeout)
            + oneCommand(TokenKeeper.promptTimeout)
            + 2 * OAuthUsageClient.requestTimeout
        XCTAssertGreaterThan(LimitsStore.cycleWatchdog, worstCase,
                             "a cycle that can legitimately take \(worstCase) s must not be abandoned at \(LimitsStore.cycleWatchdog) s")
    }

    /// The nil-credential floor is ten minutes and is consulted BEFORE any request, so
    /// nothing downstream can clear it: `OAuthUsageClient` throws `noCredentials` before
    /// it fetches (no 401, no invalidate) and `TokenKeeper` returns "no readable token"
    /// before its post-CLI re-read. Granting Keychain access, or finishing `claude auth
    /// login`, therefore did nothing for up to 600 s — with a ⟳ that did nothing either.
    /// A forced cycle is by definition "the user just did something", so it is the one
    /// that goes back to the Keychain.
    func testAForcedCycleGoesBackToTheKeychainAndABackgroundOneDoesNot() async throws {
        let a = try makeAccount(".claude-accounts/a", org: "org-a", email: "a@x")
        let creds = Creds()                                  // nothing readable yet
        let store = makeStore(fetcher: Fetcher(), creds: creds)

        await store.refresh(force: false)
        XCTAssertTrue(creds.invalidated.isEmpty,
                      "the 30 s poll must never re-raise a prompt the user declined")

        now = t0.addingTimeInterval(60)
        await store.refresh(force: true)
        XCTAssertTrue(creds.invalidated.contains(a),
                      "⟳ / wake / sign-in clear the floor for every dir the scan will walk")
    }

    /// `BrowAppController` arms the poll timer BEFORE it calls `bootstrap`, so
    /// bootstrap's scan and the first cycle's scan overlap by design — and they must be
    /// ONE scan. Every scan reads one Keychain item per config dir, and on a new bundle
    /// id macOS puts a modal prompt in front of each read: a second scan issued while
    /// the first is parked on that prompt asks the user a second time for every account,
    /// which is exactly the first-run freeze the launch order exists to prevent.
    /// `CachingCredentialsReader` cannot prevent it either — it fills its cache when a
    /// read RETURNS, and a read parked on a prompt has not returned.
    func testBootstrapAndACycleShareOneAccountScan() async throws {
        let a = try makeAccount(".claude-accounts/a", org: "org-a", email: "a@x")
        let b = try makeAccount(".claude-accounts/b", org: "org-b", email: "b@x")
        let creds = Creds()
        creds.expiry[a] = t0.addingTimeInterval(3600)
        creds.expiry[b] = t0.addingTimeInterval(3600)
        let fetcher = Fetcher()
        fetcher.responses["Bearer tok-\(a)"] = (body(five: 40, seven: 60), 200)
        fetcher.responses["Bearer tok-\(b)"] = (body(five: 10, seven: 20), 200)
        let sleeper = Sleeper()
        addTeardownBlock { sleeper.drain(); creds.releaseReads() }
        let store = makeStore(fetcher: fetcher, creds: creds, sleeper: sleeper)

        // The first-run prompt, standing in front of the very first item the scan asks
        // for: every read parks until the user answers it.
        creds.holdReads()
        let boot = Task { await store.bootstrap() }
        try await waitUntil("bootstrap's scan to park in the Keychain") { creds.parkedReads == 1 }

        // The poll timer fires while the prompt is still up.
        let cycle = Task { await store.refresh(force: false) }
        try await waitUntil("the cycle to start") { store.isRefreshing }
        await settle()
        XCTAssertEqual(creds.parkedReads, 1, "the cycle joins the scan in flight instead of starting a second one")

        creds.releaseReads()
        await boot.value
        await cycle.value
        XCTAssertEqual(store.rows.map(\.id), ["org-a", "org-b"], "both callers get the one scan's answer")
        XCTAssertEqual(store.rows.first?.snapshot?.fiveHour?.usedPercentage, 40)
        XCTAssertEqual(store.keychainState, .ok)
        XCTAssertNil(store.footerError)
    }

    /// Two scans still overlap when the second asks about a DIFFERENT set of dirs — a
    /// path typed into Settings while the first scan is parked — because a scan can only
    /// answer for the dirs it looked at. Bootstrap's answer is then the OLDER one:
    /// applying it would restore a stale account list and judge the Keychain against a
    /// baseline the cycle has already replaced.
    func testBootstrapDropsItsScanWhenACycleHasMovedOn() async throws {
        let a = try makeAccount(".claude-accounts/a", org: "org-a", email: "a@x")
        let b = try makeAccount(".claude-accounts/b", org: "org-b", email: "b@x")
        let creds = Creds()
        creds.expiry[a] = t0.addingTimeInterval(3600)
        creds.expiry[b] = t0.addingTimeInterval(3600)
        let fetcher = Fetcher()
        fetcher.responses["Bearer tok-\(a)"] = (body(five: 40, seven: 60), 200)
        fetcher.responses["Bearer tok-\(b)"] = (body(five: 10, seven: 20), 200)
        // Never fired: the patience must not expire here, or bootstrap would take the
        // late-apply path instead of returning its own (stale) answer.
        let sleeper = Sleeper()
        addTeardownBlock { sleeper.drain(); creds.releaseReads() }
        let store = makeStore(fetcher: fetcher, creds: creds, sleeper: sleeper)

        // Dirs are read in name order: bootstrap's scan reads a's token (1 h), then
        // parks on b's for as long as the test likes.
        creds.holdNextRead(for: b)
        let boot = Task { await store.bootstrap() }
        try await waitUntil("bootstrap's scan to park in the Keychain") { creds.parkedReads == 1 }

        // A dir typed into Settings while bootstrap's scan is parked. `b` is already in
        // the scan set (dirs are deduped), so the accounts found do not change — what
        // changes is that the cycle is now asking a question bootstrap's scan cannot
        // answer, so it runs a second scan of its own instead of joining that one.
        store.settings.extraDirs = [b]

        // A whole cycle runs to completion while bootstrap is parked, and reads a's
        // token as it is NOW.
        creds.expiry[a] = t0.addingTimeInterval(9 * 3600)
        await store.refresh(force: false)
        XCTAssertEqual(store.rows.first?.tokenStatus, "fresh · 9 h")

        // Bootstrap's scan finally returns, carrying the 1 h it read before the cycle.
        creds.releaseReads()
        await boot.value
        await settle()
        XCTAssertEqual(store.rows.first?.tokenStatus, "fresh · 9 h", "the superseded scan writes nothing")
        XCTAssertEqual(store.rows.map(\.id), ["org-a", "org-b"])
        XCTAssertEqual(store.keychainState, .ok)
        XCTAssertNil(store.footerError)
    }

    /// The first scan is the one the first-run Keychain prompt parks, and until Task 6
    /// arms the poll timer nothing else would say so: bootstrap is bounded by the same
    /// patience as a cycle, and the late answer still lands when the prompt is answered.
    func testBootstrapSurfacesTheWaitOnTheFirstRun() async throws {
        let a = try makeAccount(".claude-accounts/a", org: "org-a", email: "a@x")
        let creds = Creds(); creds.expiry[a] = t0.addingTimeInterval(3600)
        let sleeper = Sleeper()
        addTeardownBlock { sleeper.drain(); creds.releaseReads() }
        let store = makeStore(fetcher: Fetcher(), creds: creds, sleeper: sleeper)

        creds.holdReads()
        let boot = Task { await store.bootstrap() }
        try await waitUntil("the scan to park in the Keychain") { creds.parkedReads > 0 }
        try await waitUntil("bootstrap's patience timer to be armed") {
            sleeper.pending.contains(LimitsStore.keychainPatience)
        }
        sleeper.fire(LimitsStore.keychainPatience)
        await boot.value
        XCTAssertEqual(store.keychainState, .waiting, "bootstrap does not wait silently")
        XCTAssertEqual(store.footerError, "Waiting for Keychain access…")

        creds.releaseReads()
        try await waitUntil("the late scan to be applied") { store.keychainState == .ok }
        XCTAssertEqual(store.rows.map(\.id), ["org-a"])
        XCTAssertEqual(store.rows.first?.tokenStatus, "fresh · 1 h")
        XCTAssertNil(store.footerError, "the message clears when the scan returns")
    }

    /// 401/403 is the server's word on the token and it outranks `expiresAt`: a token
    /// with five hours of nominal life left still gets one forced `doctor` on the cycle
    /// after the rejection.
    func testAuthRejectionForcesAKeeperAttemptNextCycle() async throws {
        let a = try makeAccount(".claude-accounts/a", org: "org-a", email: "a@x")
        let creds = Creds(); creds.expiry[a] = t0.addingTimeInterval(5 * 3600)
        let runner = MockRunnerBK(results: [ProcessResult(exitCode: 0, stdout: "", stderr: "")])
        let fetcher = Fetcher()
        fetcher.responses["Bearer tok-\(a)"] = (Data(), 401)
        let store = makeStore(fetcher: fetcher, creds: creds, runner: runner)

        await store.refresh(force: false)
        XCTAssertEqual(store.footerError, "Anthropic rejected the token")
        XCTAssertTrue(runner.invocations.isEmpty, "a token with 5 h of life is not refreshed on its own")
        XCTAssertEqual(store.rows.first?.needsSignIn, false, "a 401 alone is no dead login")

        now = t0.addingTimeInterval(60)
        await store.refresh(force: true)
        XCTAssertEqual(runner.invocations.map(\.args), [["doctor"]], "the rejection forced one attempt")
        XCTAssertEqual(store.rows.first?.tokenStatus, "refreshing (doctor)")
        XCTAssertEqual(store.rows.first?.needsSignIn, false)
    }

    /// The first frame after a relaunch shows the last real numbers, labelled with the
    /// right account and in the order the user last saw — before the scan's Keychain
    /// reads have returned anything.
    func testInitSeedsAccountsFromThePersistedFile() async throws {
        let old = LimitSnapshot(organizationUuid: "org-a", fetchedAt: t0.addingTimeInterval(-7200),
                                fiveHour: CapturedWindow(usedPercentage: 33, resetsAt: nil),
                                sevenDay: nil, weeklyScoped: nil, weeklyScopedModel: nil)
        let first = DiscoveredAccount(organizationUuid: "org-a", email: "a@x", tier: "default_claude_max_20x",
                                      configDir: "/dir-a", aliasDirs: [], tokenExpiresAt: t0)
        let second = DiscoveredAccount(organizationUuid: "org-b", email: "b@x", tier: nil,
                                       configDir: "/dir-b", aliasDirs: [], tokenExpiresAt: t0)
        try LimitSnapshotStore(directory: appDir).saveFile(
            LimitsFile(snapshots: ["org-a": old],
                       accounts: [PersistedAccount(from: second, order: 1), PersistedAccount(from: first, order: 0)]))

        let creds = Creds()
        let store = makeStore(fetcher: Fetcher(), creds: creds)
        XCTAssertEqual(store.rows.map(\.name), ["a@x", "b@x"], "seeded in the persisted display order")
        XCTAssertEqual(store.rows.first?.snapshot?.fiveHour?.usedPercentage, 33)
        XCTAssertEqual(store.rows.first?.status, .stale, "with their real age, not a pretend-fresh one")
        XCTAssertEqual(store.dataAsOf, t0.addingTimeInterval(-7200))
        XCTAssertEqual(creds.readCount, 0, "the seed costs no Keychain read")
        XCTAssertEqual(store.rows.first?.tokenStatus, "no token",
                       "the seed carries no token facts; the scan fills them in")
    }

    /// The 5 s ticker runs forever. A tick that changes nothing must publish nothing, or
    /// the panel re-renders twelve times a minute for no reason.
    func testTickPublishesOnlyOnChange() async throws {
        let a = try makeAccount(".claude-accounts/a", org: "org-a", email: "a@x")
        let creds = Creds(); creds.expiry[a] = t0.addingTimeInterval(3600)
        let fetcher = Fetcher()
        fetcher.responses["Bearer tok-\(a)"] = (body(five: 40, seven: 60), 200)
        let store = makeStore(fetcher: fetcher, creds: creds)
        await store.refresh(force: false)

        let counter = Counter()
        let subscription = store.objectWillChange.sink { _ in counter.value += 1 }
        defer { subscription.cancel() }

        store.tick(); store.tick(); store.tick()
        XCTAssertEqual(counter.value, 0, "a frozen clock changes nothing")

        now = t0.addingTimeInterval(LimitSnapshot.staleAfter + 1)
        store.tick()
        XCTAssertEqual(counter.value, 1, "the stale flip publishes once")
        XCTAssertEqual(store.rows.first?.status, .stale)
        XCTAssertTrue(store.aggregate.stale)

        store.tick()
        XCTAssertEqual(counter.value, 1, "and nothing more while nothing moves")
    }

    /// Spec: ⟳ is disabled only while a FORCED fetch is running. A background poll is in
    /// flight for most of every minute; it must never take the button away.
    func testIsForcingIsTheOnlyRefreshGate() async throws {
        let a = try makeAccount(".claude-accounts/a", org: "org-a", email: "a@x")
        let creds = Creds(); creds.expiry[a] = t0.addingTimeInterval(3600)
        let fetcher = Fetcher()
        let bearer = "Bearer tok-\(a)"
        fetcher.responses[bearer] = (body(five: 1, seven: 1), 200)
        addTeardownBlock { fetcher.releaseAll() }
        let store = makeStore(fetcher: fetcher, creds: creds)

        fetcher.holdNextCall(for: bearer)
        let background = Task { await store.refresh(force: false) }
        try await waitUntil("the background cycle to be out") { fetcher.parkedCalls == 1 }
        XCTAssertTrue(store.isRefreshing, "a cycle IS running")
        XCTAssertFalse(store.isForcing, "…and the ⟳ button stays live")
        fetcher.releaseAll()
        await background.value

        now = t0.addingTimeInterval(60)
        fetcher.holdNextCall(for: bearer)
        let forced = Task { await store.refresh(force: true) }
        try await waitUntil("the forced cycle to be out") { fetcher.parkedCalls == 1 }
        XCTAssertTrue(store.isForcing, "only the forced one gates the button")
        fetcher.releaseAll()
        await forced.value
        XCTAssertFalse(store.isForcing)
        XCTAssertFalse(store.isRefreshing)
    }

    func testErrorTextMapping() {
        XCTAssertEqual(LimitsStore.errorText(OAuthUsageError.http(401)), "Anthropic rejected the token")
        XCTAssertEqual(LimitsStore.errorText(OAuthUsageError.http(403)), "Anthropic rejected the token")
        XCTAssertEqual(LimitsStore.errorText(OAuthUsageError.expired(t0)), "Token expired")
        XCTAssertEqual(LimitsStore.errorText(OAuthUsageError.tooManyRequests), "Rate limited — try again shortly")
        XCTAssertEqual(LimitsStore.errorText(OAuthUsageError.backoff), "Rate limited — waiting to retry")
        XCTAssertEqual(LimitsStore.errorText(OAuthUsageError.noCredentials), "No Claude credentials found")
        XCTAssertEqual(LimitsStore.errorText(OAuthUsageError.malformed), "Unexpected response from Anthropic")
        XCTAssertEqual(LimitsStore.errorText(OAuthUsageError.http(503)), "Anthropic returned HTTP 503")
        XCTAssertEqual(LimitsStore.errorText(URLError(.notConnectedToInternet)), "Offline")
    }
}

/// `ClaudePathResolver` + `AddAccountFlow`'s pure parts. They live in this file
/// because Task 14's commit step names only `LimitsStoreTests.swift`.
@MainActor
final class ClaudePathAndAddAccountTests: XCTestCase {
    func testResolveAsksTheLoginShellAndTrimsThePath() async throws {
        let runner = MockRunnerBK(results: [ProcessResult(exitCode: 0, stdout: "/opt/homebrew/bin/claude \n", stderr: "")])
        let path = await ClaudePathResolver.resolve(runner: runner)
        XCTAssertEqual(path, "/opt/homebrew/bin/claude")
        XCTAssertEqual(runner.invocations.map(\.executable), ["/bin/zsh"])
        XCTAssertEqual(runner.invocations.map(\.args), [["-lic", "command -v claude"]])
        XCTAssertEqual(ClaudePathResolver.detectionCommand, "/bin/zsh -lic 'command -v claude'")
    }

    /// A login shell prints its own noise first; the path is the LAST line.
    func testResolveTakesTheLastLine() async throws {
        let runner = MockRunnerBK(results: [ProcessResult(exitCode: 0, stdout: "nvm: loaded\n/usr/local/bin/claude\n", stderr: "")])
        let path = await ClaudePathResolver.resolve(runner: runner)
        XCTAssertEqual(path, "/usr/local/bin/claude")
    }

    func testResolveIsNilWhenNotFound() async throws {
        let notFound = MockRunnerBK(results: [ProcessResult(exitCode: 1, stdout: "", stderr: "")])
        let nonPath = MockRunnerBK(results: [ProcessResult(exitCode: 0, stdout: "claude: aliased to foo\n", stderr: "")])
        let empty = MockRunnerBK(results: [ProcessResult(exitCode: 0, stdout: "", stderr: "")])
        let thrown = ThrowingRunnerBK()
        var results: [String?] = []
        for runner in [notFound, nonPath, empty] as [CommandRunning] { results.append(await ClaudePathResolver.resolve(runner: runner)) }
        results.append(await ClaudePathResolver.resolve(runner: thrown))
        XCTAssertEqual(results.compactMap { $0 }, [], "non-zero exit, non-path output, empty output and a thrown error all read as 'not found'")
    }

    func testTerminalCommandQuotesDirAndPath() {
        XCTAssertEqual(
            AddAccountFlow.terminalCommand(dir: "/Users/a/.claude-accounts/my work", claudePath: "/opt/homebrew/bin/claude", subcommand: "auth login"),
            "CLAUDE_CONFIG_DIR='/Users/a/.claude-accounts/my work' '/opt/homebrew/bin/claude' auth login")
        XCTAssertEqual(
            AddAccountFlow.terminalCommand(dir: "/Users/a/.claude", claudePath: "/bin/claude"),
            "CLAUDE_CONFIG_DIR='/Users/a/.claude' '/bin/claude'", "no subcommand → no trailing space")
    }

    /// The default account is selected by the variable's absence — and the terminal the
    /// line lands in may have another account exported, so it is removed explicitly.
    func testTerminalCommandForTheDefaultDirRemovesTheVariable() {
        XCTAssertEqual(
            AddAccountFlow.terminalCommand(dir: NSHomeDirectory() + "/.claude", claudePath: "/bin/claude", subcommand: "auth login"),
            "env -u CLAUDE_CONFIG_DIR '/bin/claude' auth login")
    }

    func testAppleScriptQuoteEscapesQuotesAndBackslashes() {
        XCTAssertEqual(AddAccountFlow.appleScriptQuote(#"a"b\c"#), #""a\"b\\c""#)
    }

    /// A name with a path separator would escape ~/.claude-accounts; the flow
    /// must refuse it instead of creating a directory somewhere else.
    ///
    /// `.` and `..` are single path components and used to pass: `..` made the dir
    /// `$HOME`, `createDirectory` succeeded on it, and Terminal was handed
    /// `CLAUDE_CONFIG_DIR=$HOME claude auth login`. A dot-prefixed name passed too and
    /// then could never be discovered (`candidateDirs` skips dot-names), so a real
    /// sign-in reported "No sign-in detected in 10 minutes".
    func testBeginRejectsNamesThatAreNotASinglePathComponent() throws {
        let home = try Fixture.tempDir("addflow")
        let flow = AddAccountFlow(store: makeEmptyStore(home: home), home: home.path)
        for bad in ["", "   ", "../evil", "a/b", ".", "..", " .. ", ".work", "./x"] {
            flow.begin(folderName: bad, claudePath: "/bin/claude")
            XCTAssertEqual(flow.status, "Folder name must be a single path component and must not start with a dot",
                           "rejected: \(bad)")
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: home.path + "/.claude-accounts"),
                       "nothing is created for a rejected name")
    }

    /// The same guard, without going near Terminal: a rejected name resolves to no
    /// directory at all, and an accepted one always lands under ~/.claude-accounts.
    func testAccountDirResolvesOnlyUnderTheAccountsRoot() {
        for bad in ["", "   ", "..", ".", "../evil", "a/b", ".hidden", "/etc"] {
            XCTAssertNil(AddAccountFlow.accountDir(forName: bad, home: "/Users/x"), "rejected: \(bad)")
        }
        XCTAssertEqual(AddAccountFlow.accountDir(forName: " work ", home: "/Users/x"),
                       "/Users/x/.claude-accounts/work")
    }

    /// Detection is STATE, not a value captured when the settings window was built.
    /// `Cmd-,` and the panel's ⚙ are live from the first frame while detection runs a
    /// `/bin/zsh -lic` login shell (10 s timeout), and the window is built once and
    /// cached — so Settings opened during that window showed the orange "Not found.
    /// Ran: …" for the rest of the session even though detection succeeded.
    func testDetectedPathIsObservableStateAndClearsTheConfigError() throws {
        let home = try Fixture.tempDir("detect")
        let store = makeEmptyStore(home: home)
        let notFound = "`claude` not found — set the path in Settings › General"

        XCTAssertEqual(store.claudeDetection, .pending)
        XCTAssertNil(store.claudeDetected)
        XCTAssertNil(BrowAppController.configError(override: nil, detection: store.claudeDetection),
                     "nothing is claimed while the login shell is still running")

        store.setClaudeDetection(.notFound)
        XCTAssertEqual(BrowAppController.configError(override: nil, detection: store.claudeDetection), notFound)

        // Detection lands late: Settings and the footer both follow it.
        store.setClaudeDetection(.found("/opt/homebrew/bin/claude"))
        XCTAssertEqual(store.claudeDetected, "/opt/homebrew/bin/claude")
        XCTAssertNil(BrowAppController.configError(override: nil, detection: store.claudeDetection))

        // …or the user sets the path by hand, which also clears the banner.
        XCTAssertNil(BrowAppController.configError(override: "/usr/local/bin/claude", detection: .notFound))
        XCTAssertEqual(BrowAppController.configError(override: "   ", detection: .notFound), notFound,
                       "blank is not a path")
    }

    /// A rename typed and then "finished" by closing the settings window was silently
    /// discarded: the field committed on Return or focus loss only, and the window's
    /// SwiftUI tree — holding the typed text in `@State` — is torn down on close.
    func testPendingNameDraftSurvivesTheWindowTeardown() throws {
        let home = try Fixture.tempDir("drafts")
        let appDir = home.appendingPathComponent("app").path
        let store = makeEmptyStore(home: home)
        let drafts = SettingsDrafts()

        for keystroke in ["W", "Wo", "Wor", "Work"] { drafts.record(keystroke, for: "org-a") }
        XCTAssertNil(store.settings.accounts["org-a"]?.name, "nothing is written per keystroke")

        // What `windowWillClose` does before the teardown.
        XCTAssertTrue(drafts.flush(into: store))
        XCTAssertEqual(store.settings.accounts["org-a"]?.name, "Work")
        XCTAssertEqual(BrowSettingsStore(directory: appDir).load().accounts["org-a"]?.name, "Work",
                       "the persisted name is the last typed value")
        XCTAssertTrue(drafts.isEmpty)
        XCTAssertFalse(drafts.flush(into: store), "a second close writes nothing")

        // Clearing the field back to blank removes the override rather than storing "".
        drafts.record("  ", for: "org-a")
        XCTAssertTrue(drafts.flush(into: store))
        XCTAssertNil(store.settings.accounts["org-a"]?.name)
        XCTAssertNil(BrowSettingsStore(directory: appDir).load().accounts["org-a"]?.name)
    }

    private func makeEmptyStore(home: URL) -> LimitsStore {
        let creds = NoCredsBK()
        let appDir = home.appendingPathComponent("app").path
        return LimitsStore(deps: .init(directory: AccountDirectory(home: home.path, credentials: creds),
                                       keeper: TokenKeeper(runner: MockRunnerBK(results: []), credentials: creds,
                                                           claudePath: "/x/claude", allowPromptFallback: { false },
                                                           now: { Date() }),
                                       client: OAuthUsageClient(fetcher: NeverFetchBK(), appVersion: "t",
                                                                cacheSeconds: 30, backoffCap: 300, credentials: creds),
                                       snapshotStore: LimitSnapshotStore(directory: appDir),
                                       settingsStore: BrowSettingsStore(directory: appDir),
                                       now: { Date() }))
    }
}

private final class NoCredsBK: CredentialsReading, @unchecked Sendable {
    func token(configDir: String) -> ClaudeToken? { nil }
    func invalidate(configDir: String) {}
}

private final class NeverFetchBK: UsageFetching, @unchecked Sendable {
    func fetch(_ request: URLRequest) async throws -> (Data, Int) {
        XCTFail("no network in unit tests")
        return (Data(), 500)
    }
}

private final class ThrowingRunnerBK: CommandRunning, @unchecked Sendable {
    func run(_ executable: String, _ args: [String], cwd: String?, env: [String: String]?, timeout: TimeInterval) async throws -> ProcessResult {
        throw GroveError.processFailed(command: executable, exitCode: -1, stderr: "boom")
    }
}

/// Local copy of GroveCoreTests' MockRunner (test targets can't share support files).
final class MockRunnerBK: CommandRunning, @unchecked Sendable {
    private let lock = NSLock()
    private var script: [ProcessResult]
    private var recorded: [(executable: String, args: [String], env: [String: String]?)] = []
    /// What the CLI does to the Keychain while it runs: called with the arguments,
    /// before `run` returns, which is where the real CLI moves the expiry.
    private let onRun: (@Sendable ([String]) -> Void)?
    init(results: [ProcessResult], onRun: (@Sendable ([String]) -> Void)? = nil) {
        self.script = results
        self.onRun = onRun
    }
    var invocations: [(executable: String, args: [String], env: [String: String]?)] { lock.withLock { recorded } }
    func run(_ executable: String, _ args: [String], cwd: String?, env: [String: String]?, timeout: TimeInterval) async throws -> ProcessResult {
        let result = lock.withLock { () -> ProcessResult in
            recorded.append((executable, args, env))
            guard !script.isEmpty else { return ProcessResult(exitCode: 0, stdout: "", stderr: "") }
            return script.removeFirst()
        }
        onRun?(args)
        return result
    }
}
