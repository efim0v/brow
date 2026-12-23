// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import XCTest
@testable import GroveCore

final class AccountQueueTests: XCTestCase {
    private typealias Reading = AccountQueue.Reading
    private let now = Date(timeIntervalSince1970: 1_792_000_000)
    private let fable = ModelFamily("fable")!
    private let queue = AccountQueue(["/a", "/b", "/c"])

    private func at(_ hours: Double) -> Date { now.addingTimeInterval(hours * 3600) }

    private func reading(week: Double, resets: Double? = 100, fiveHours: (Double, Double?)? = nil,
                         model: (String, Double, Double?)? = nil, signedIn: Bool = true,
                         credits: Reading.Credits? = nil) -> Reading {
        var windows = [Reading.Window(.week, used: week, resetsAt: resets.map(at))]
        if let fiveHours { windows.append(.init(.fiveHour, used: fiveHours.0, resetsAt: fiveHours.1.map(at))) }
        if let model { windows.append(.init(.model(ModelFamily(model.0)!), used: model.1, resetsAt: model.2.map(at))) }
        return Reading(isSignedIn: signedIn, windows: windows, credits: credits)
    }

    private func next(_ current: String, _ readings: [String: Reading], models: Set<ModelFamily> = [],
                      queue: AccountQueue? = nil) -> AccountQueue.Decision {
        AccountQueue.next(for: queue ?? self.queue, current: current, readings: readings, models: models, now: now)
    }

    // MARK: - One name for one folder

    func testAFolderHasOneSpelling() {
        let home = NSHomeDirectory()
        for dir in ["~/.claude-accounts/work", "~/.claude-accounts/work/", " \(home)/.claude-accounts/work// \n", "~//.claude-accounts/work"] {
            XCTAssertEqual(AccountQueue.key(dir), home + "/.claude-accounts/work", dir)
        }
        XCTAssertEqual(AccountQueue.key("/"), "/")
        XCTAssertEqual(AccountQueue.key(""), "")
    }

    /// One drawing of the Projects list asks for thousands: a key costs what expanding the `~`
    /// costs, and hardly more. In processor time of this thread, the best of many, so that a
    /// busy Mac does not matter.
    func testAKeyCostsWhatExpandingItsTildeCosts() {
        func cost(_ body: () -> Int) -> UInt64 {
            (0..<40).map { _ in
                let start = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
                var bytes = 0
                for _ in 0..<500 { bytes += body() }
                XCTAssertGreaterThan(bytes, 0)
                return clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - start
            }.min()!
        }
        let dir = "~/.claude-accounts/field-notes"
        let expanding = cost { expandTilde(dir).utf8.count }, key = cost { AccountQueue.key(dir).utf8.count }
        XCTAssertLessThan(Double(key), 2.2 * Double(expanding), "\(key) ns for 500 against \(expanding) ns")
    }

    // MARK: - Down the list, then from the top

    func testTheNextOneDownTheListIsTaken() {
        let all = ["/a": reading(week: 10), "/b": reading(week: 60), "/c": reading(week: 0)]
        XCTAssertEqual(next("/a", all), .move("/b"), "the order decides, not who has most left")
        XCTAssertEqual(next("/b", all), .move("/c"))
        XCTAssertEqual(next("/c", all), .move("/a"), "and from the top again")
    }

    func testAFullOneIsPassedOver() {
        XCTAssertEqual(next("/a", ["/a": reading(week: 99), "/b": reading(week: 95), "/c": reading(week: 94.9)]), .move("/c"))
    }

    func testOneThatIsUnreadOrSignedOutIsPassedOver() {
        XCTAssertEqual(next("/a", ["/b": reading(week: 1, signedIn: false), "/c": reading(week: 1)]), .move("/c"))
        XCTAssertEqual(next("/a", ["/c": reading(week: 1)]), .move("/c"))
        XCTAssertEqual(next("/a", ["/b": Reading(windows: []), "/c": reading(week: 1)]), .move("/c"))
    }

    func testAnAccountOutsideTheQueueStartsAtItsTop() {
        XCTAssertEqual(next("/z", ["/a": reading(week: 1), "/b": reading(week: 1)]), .move("/a"))
    }

    func testTheSameFolderSpeltAnotherWayIsTheSameAccount() {
        XCTAssertEqual(next("/a/", ["/b/": reading(week: 1)]), .move("/b"))
        XCTAssertEqual(AccountQueue(["/a/", "/a", " /b"]).accounts, ["/a", "/b"])
        XCTAssertEqual(AccountQueue(["~/.claude"]).accounts, [NSHomeDirectory() + "/.claude"])
    }

    // MARK: - Which windows count

    func testAFiveHourWindowCountsWhereThereIsOne() {
        let full = reading(week: 10, fiveHours: (97, 2))
        XCTAssertEqual(next("/a", ["/b": full, "/c": reading(week: 10)]), .move("/c"))
        XCTAssertEqual(next("/a", ["/b": reading(week: 10, fiveHours: (20, 2))]), .move("/b"))
    }

    func testAFamilysWeekCountsOnlyForASessionThatUsesIt() {
        let readings = ["/b": reading(week: 40, model: ("Fable", 100, 90)), "/c": reading(week: 40, model: ("Fable", 30, 90))]
        XCTAssertEqual(next("/a", readings, models: [fable]), .move("/c"))
        XCTAssertEqual(next("/a", readings, models: [ModelFamily("claude-opus-5-5")!]), .move("/b"))
    }

    func testAWindowWhoseResetHasPassedIsEmpty() {
        XCTAssertEqual(next("/a", ["/b": reading(week: 100, resets: -1)]), .move("/b"))
    }

    // MARK: - Nowhere to go

    func testWithAllFullItWaitsForTheFirstToHaveRoom() {
        let readings = ["/a": reading(week: 100, resets: 40), "/b": reading(week: 100, resets: 30), "/c": reading(week: 98, resets: 50)]
        XCTAssertEqual(next("/a", readings), .wait(until: at(30), account: "/b"))
    }

    /// The five hours are over in two, the week in thirty: there is room in thirty.
    func testAnAccountHasRoomOnlyWhenItsLastFullWindowIsOver() {
        let readings = ["/b": reading(week: 100, resets: 30, fiveHours: (100, 2)), "/c": reading(week: 100, resets: 20)]
        XCTAssertEqual(next("/a", readings), .wait(until: at(20), account: "/c"))
    }

    func testTheAccountItIsUnderMayBeTheFirstToHaveRoom() {
        let readings = ["/a": reading(week: 50, fiveHours: (100, 1)), "/b": reading(week: 100, resets: 30)]
        XCTAssertEqual(next("/a", readings), .wait(until: at(1), account: "/a"))
    }

    func testNobodySaysWhy() {
        XCTAssertEqual(next("/a", [:], queue: AccountQueue([])), .nobody(.noQueue))
        XCTAssertEqual(next("/a", ["/a": reading(week: 1)], queue: AccountQueue(["/a"])), .nobody(.onlyThisAccount))
        XCTAssertEqual(next("/a", ["/a": reading(week: 1)]), .nobody(.unknown), "its own room is no reason to wait")
        XCTAssertEqual(next("/a", ["/b": reading(week: 1, signedIn: false)]), .nobody(.unknown))
        XCTAssertEqual(next("/a", ["/b": reading(week: 100, resets: nil)]), .nobody(.noResetKnown))
    }

    // MARK: - Usage credits as the last step

    private let paying = AccountQueue(["/a", "/b", "/c"], endsOnCredits: true)

    func testOnTheLastAccountTheConversationStaysForItsCredits() {
        let full = reading(week: 100, resets: 30)
        for credits in [Reading.Credits.on, nil] {
            let readings = ["/a": full, "/b": full, "/c": reading(week: 97, resets: 40, credits: credits)]
            XCTAssertEqual(next("/c", readings, queue: paying), .spendCredits)
            let room = ["/a": full, "/b": reading(week: 5), "/c": reading(week: 97, resets: 40, credits: credits)]
            XCTAssertEqual(next("/c", room, queue: paying), credits == nil ? .move("/b") : .spendCredits, "free before a guess")
        }
        XCTAssertEqual(next("/c", ["/a": full, "/b": full, "/c": full]), .wait(until: at(30), account: "/c"), "not without the step")
        XCTAssertEqual(next("/a", ["/a": full], queue: AccountQueue(["/a"], endsOnCredits: true)), .spendCredits)
    }

    func testWithTheCreditsSpentItWaitsForTheFirstReset() {
        let readings = ["/a": reading(week: 100, resets: 30), "/b": reading(week: 100, resets: 20),
                        "/c": reading(week: 100, resets: 40, credits: .spent(until: at(500)))]
        XCTAssertEqual(next("/c", readings, queue: paying), .wait(until: at(20), account: "/b"))
        var off = readings
        off["/c"] = reading(week: 100, resets: 10, credits: .off)
        XCTAssertEqual(next("/c", off, queue: paying), .wait(until: at(10), account: "/c"), "nor when they are not switched on")
        off["/a"] = reading(week: 5)
        XCTAssertEqual(next("/c", off, queue: paying), .move("/a"))
        off["/c"] = reading(week: 100, credits: .spent(until: at(-1)))
        XCTAssertEqual(next("/c", off, queue: paying), .spendCredits, "their own month has begun again")
    }

    func testCreditsComeAfterEveryAccountWithRoom() {
        let full = reading(week: 100, resets: 30)
        let last = reading(week: 100, resets: 40, credits: .on)
        XCTAssertEqual(next("/a", ["/a": full, "/b": full, "/c": last], queue: paying), .move("/c"), "for its credits")
        XCTAssertEqual(next("/b", ["/a": reading(week: 5), "/b": full, "/c": last], queue: paying), .move("/a"), "free before paid")
        XCTAssertEqual(next("/a", ["/a": full, "/b": full], queue: paying), .wait(until: at(30), account: "/a"), "the last was never read")
        // Were they off, it would stand still there, and nobody would look at the first reset.
        XCTAssertEqual(next("/a", ["/a": full, "/b": full, "/c": reading(week: 100, resets: 40)], queue: paying), .wait(until: at(30), account: "/a"))
    }

    func testCreditsThatAreOnTooEarlyAreNamed() {
        let readings = ["/a": reading(week: 5, credits: .on), "/b": reading(week: 5, credits: .off), "/c": reading(week: 5, credits: .on)]
        XCTAssertEqual(paying.spendsCreditsEarly(readings), ["/a"])
        XCTAssertEqual(queue.spendsCreditsEarly(readings), ["/a", "/c"])
        XCTAssertEqual(queue.spendsCreditsEarly(["/a": reading(week: 5)]), [], "not known is not on")
    }

    // MARK: - On disk

    private func store() throws -> (AccountQueueStore, URL) {
        let root = try Fixture.tempDir("queues")
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let folders = SessionFolders(root: root.appendingPathComponent("sessions"))
        return (AccountQueueStore(folders: folders), folders.queues)
    }

    func testAQueueFollowsAMoveAndNothingElse() throws {
        let (store, file) = try store()
        try store.set(paying, for: "A")
        XCTAssertNil(store.queue(for: "B"), "a branch made by hand starts without one")
        try store.follow(from: "A", to: "C")
        XCTAssertEqual(store.all(), ["C": paying])
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int, 0o600)
        try store.follow(from: "B", to: "D")
        XCTAssertEqual(store.all(), ["C": paying], "nothing to take along")
        try store.set(queue, for: "C")
        XCTAssertEqual(store.queue(for: "C"), queue)
        try store.set(nil, for: "C")
        XCTAssertEqual(store.all(), [:])
    }

    func testAQueueNobodyUsesGoesInTimeAndOneInUseStays() throws {
        let (store, _) = try store()
        try store.set(queue, for: "A", now: now)
        try store.set(queue, for: "B", now: now)
        try store.follow(from: "B", to: "B2", now: at(100 * 24))
        try store.set(queue, for: "C", now: at(190 * 24))
        XCTAssertEqual(Set(store.all().keys), ["B2", "C"])
    }

    func testAChangeIsMadeOnWhatIsOnDisk() throws {
        let root = try Fixture.tempDir("queue-update")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = AccountQueueStore(folders: SessionFolders(root: root))
        XCTAssertNil(try store.update("s") { $0 })
        try store.set(AccountQueue(["/a", "/b"], endsOnCredits: true), for: "s")
        let changed = try store.update("s") { old in old.map { AccountQueue($0.accounts + ["/c"], endsOnCredits: $0.endsOnCredits) } }
        XCTAssertEqual(changed, AccountQueue(["/a", "/b", "/c"], endsOnCredits: true))
        XCTAssertEqual(store.queue(for: "s"), changed)
        XCTAssertNil(try store.update("s") { _ in AccountQueue([]) })
        XCTAssertEqual(store.all(), [:])
    }
}
