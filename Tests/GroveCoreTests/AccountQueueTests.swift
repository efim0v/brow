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
                         model: (String, Double, Double?)? = nil, signedIn: Bool = true) -> Reading {
        var windows = [Reading.Window(.week, used: week, resetsAt: resets.map(at))]
        if let fiveHours { windows.append(.init(.fiveHour, used: fiveHours.0, resetsAt: fiveHours.1.map(at))) }
        if let model { windows.append(.init(.model(ModelFamily(model.0)!), used: model.1, resetsAt: model.2.map(at))) }
        return Reading(isSignedIn: signedIn, windows: windows)
    }

    private func next(_ current: String, _ readings: [String: Reading], models: Set<ModelFamily> = [],
                      queue: AccountQueue? = nil) -> AccountQueue.Decision {
        AccountQueue.next(for: queue ?? self.queue, current: current, readings: readings, models: models, now: now)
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

    // MARK: - On disk

    private func store() throws -> (AccountQueueStore, URL) {
        let root = try Fixture.tempDir("queues")
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let folders = SessionFolders(root: root.appendingPathComponent("sessions"))
        return (AccountQueueStore(folders: folders), folders.queues)
    }

    func testAQueueFollowsItsConversationThroughEveryMove() throws {
        let (store, file) = try store()
        try store.set(queue, for: SessionLineage(sessionId: "A", ancestors: []))
        let moved = SessionLineage(sessionId: "C", ancestors: [.init(id: "A", via: "fork"), .init(id: "B", via: "fork")])
        XCTAssertEqual(store.queue(for: moved), queue)
        try store.set(AccountQueue(["/c", "/a"]), for: moved)
        XCTAssertEqual(store.all(), ["A": AccountQueue(["/c", "/a"])])
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int, 0o600)
        try store.set(nil, for: moved)
        XCTAssertNil(store.queue(for: moved))
    }

    func testAQueueNobodyUsesGoesInTimeAndOneInUseStays() throws {
        let (store, _) = try store()
        let (old, used) = (SessionLineage(sessionId: "A", ancestors: []), SessionLineage(sessionId: "B", ancestors: []))
        try store.set(queue, for: old, now: now)
        try store.set(queue, for: used, now: now)
        try store.touch(used, now: at(100 * 24))
        try store.set(queue, for: SessionLineage(sessionId: "C", ancestors: []), now: at(190 * 24))
        XCTAssertEqual(Set(store.all().keys), ["B", "C"])
    }
}
