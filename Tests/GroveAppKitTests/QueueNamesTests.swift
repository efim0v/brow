// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import GroveCore
import SwiftUI
import XCTest
@testable import GroveAppKit

/// The accounts of a queue by their folders, for a list with many cards.
@MainActor
final class QueueNamesTests: XCTestCase {
    private static let now = ISO8601DateFormatter().date(from: "2026-12-23T23:40:00Z")!
    private let names = ["work", "personal", "team", "spare", "lab"]

    private final class Limits: AccountLimitsProviding {
        func limits(forConfigDirs dirs: [String]) -> AccountLimits? { AccountLimits(fiveHour: 5, weekly: 40, stale: false) }
    }
    private let limits = Limits()

    /// `count` sessions, each with a queue through all five accounts; the first fourteen run.
    private func world(cards count: Int) -> (state: AppState, cards: [SessionRef]) {
        let state = SnapshotMode.fixtureState()
        state.mayWrite = { false }
        state.queues.readLists = { _ in }
        state.queues.now = { Self.now }
        state.config.accounts = names.map { AccountConfig(name: $0, configDir: "/made-up/" + $0) }
        state.config.projects = (0..<8).map { ProjectConfig(name: "project \($0)", path: "/made-up/project \($0)") }
        state.limitsProvider = limits
        state.queues.refreshLimits()
        let cards = (0..<count).map { index in
            SessionRef(sessionId: "s\(index)", cwd: "/ws", accountName: names[index % names.count], title: "Address step", isLive: index < 14, lastActivity: Self.now)
        }
        state.liveSessions = cards.prefix(14).enumerated().map {
            LiveProcess(pid: Int32($0 + 1), sessionId: $1.sessionId, cwd: $1.cwd, status: "idle", accountName: $1.accountName)
        }
        for card in cards { state.queues.save(QueueOrder(names.reversed()), for: card.sessionId) }
        return (state, cards)
    }

    func testTheyAreWorkedOutOnceUntilTheAccountsChange() {
        let (state, cards) = world(cards: 1)
        let first = state.queues.names
        XCTAssertEqual(state.queues.order(of: cards[0].sessionId, runningAs: "work").accounts, names.reversed())
        state.liveSessions = []
        XCTAssertTrue(state.queues.names === first, "kept while the accounts are the same")
        state.config.accounts[1].name = "home"
        XCTAssertFalse(state.queues.names === first)
        XCTAssertEqual(state.queues.order(of: cards[0].sessionId, runningAs: "work").accounts, ["lab", "spare", "team", "home", "work"])
        state.config.accounts.remove(at: 1)
        XCTAssertEqual(state.queues.order(of: cards[0].sessionId, runningAs: "work").accounts, ["lab", "spare", "team", "work"])
    }

    func testAnAccountIsFoundByEachOfItsFolders() {
        let names = QueueNames(accounts: [AccountConfig(name: "work", configDir: "/made-up/work/", aliasDirs: ["/made-up/work again"]),
                                          AccountConfig(name: "copy", configDir: "/made-up/work")])
        XCTAssertEqual(names.name(ofFolder: "/made-up/work"), "work", "of two with one folder it is the first")
        XCTAssertEqual(names.name(ofFolder: "/made-up/work again"), "work")
        XCTAssertNil(names.name(ofFolder: "/made-up/nowhere"))
    }

    /// Whose project a folder is depends on where the links on the disk lead: looked up once for
    /// a folder, and not for each account of each card.
    func testTheProjectOfAFolderIsLookedUpOnceUntilTheProjectsChange() throws {
        let files = FileManager.default, root = files.temporaryDirectory.appendingPathComponent("places-" + UUID().uuidString)
        defer { try? files.removeItem(at: root) }
        let shop = root.appendingPathComponent("acme-shop"), notes = root.appendingPathComponent("field-notes"), link = root.appendingPathComponent("link")
        for folder in [shop, notes] { try files.createDirectory(at: folder, withIntermediateDirectories: true) }
        let state = world(cards: 1).state
        state.config.projects = [ProjectConfig(name: "acme-shop", path: shop.path)]
        state.config.projects[0].dangerouslySkipPermissions = true
        try files.createSymbolicLink(at: link, withDestinationURL: shop)
        XCTAssertTrue(state.queues.place(link.path).skipsPermissions)
        try files.removeItem(at: link)
        try files.createSymbolicLink(at: link, withDestinationURL: notes)
        XCTAssertTrue(state.queues.place(link.path).skipsPermissions, "nobody has looked at the disk again")
        state.config.projects[0].name = "Acme"
        XCTAssertFalse(state.queues.place(link.path).skipsPermissions, "looked up again, the projects have changed")
        state.config.projects = []
        XCTAssertFalse(state.queues.place(shop.path).skipsPermissions)
    }

    /// The line, its tooltip and what VoiceOver reads say the same of an account: it is looked
    /// at once for a drawing, and not once for each of them.
    func testACardLooksAtEachAccountOnceForADrawing() {
        let (state, cards) = world(cards: 1)
        var looks = 0
        // Asked once for each account, and once for the words.
        state.queues.now = { looks += 1; return Self.now }
        let renderer = ImageRenderer(content: AccountQueueStrip(state: state, ref: cards[0], models: []).environment(\.colorScheme, .dark))
        XCTAssertNotNil(renderer.cgImage)
        XCTAssertGreaterThan(looks, 0)
        XCTAssertEqual(looks % (names.count + 1), 0, "\(looks)")
        XCTAssertLessThanOrEqual(looks, 2 * (names.count + 1), "two layouts at most")
    }

    /// Forty cards and five accounts. `QUEUE_TIMES=1` prints how long the lines of such a list
    /// take, told and drawn; the machine's load decides that, so nothing is held to it here.
    func testAListOfFortyCards() {
        let (state, cards) = world(cards: 40)
        let strips = cards.map { AccountQueueStrip(state: state, ref: $0, models: []) }
        XCTAssertEqual(strips[0].help, "Runs on work, week 40%; then lab, week 40%; then spare, week 40%; then team, week 40%; then personal, week 40%")
        guard ProcessInfo.processInfo.environment["QUEUE_TIMES"] != nil else { return }
        func time(_ what: String, _ work: () -> Void) {
            let times = (0..<21).map { _ in
                let start = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
                work()
                return Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - start) / 1e6
            }.sorted()
            print(String(format: "QUEUE_TIMES 40 cards, 5 accounts, %@: %.2f ms at best, %.2f ms in the middle", what, times[0], times[10]))
        }
        time("told") { for strip in strips { _ = strip.help } }
        time("drawn") {
            let list = VStack { ForEach(strips.indices, id: \.self) { strips[$0] } }.environment(\.colorScheme, .dark)
            XCTAssertNotNil(ImageRenderer(content: list).cgImage)
        }
    }
}
