// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import XCTest
@testable import GroveCore

/// The day an account has to sign in again: read beside its token, looked at again while it is
/// near, and minded by the queue.
final class SignInEndTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_798_000_000)
    private func at(_ hours: Double) -> Date { now.addingTimeInterval(hours * 3600) }

    func testItStandsBesideTheToken() {
        func token(_ json: String) -> ClaudeToken? { KeychainCredentialsReader.parseClaudeToken(Data(json.utf8)) }
        let read = token(#"{"claudeAiOauth":{"accessToken":"made-up","expiresAt":1798020000000,"refreshTokenExpiresAt":1798600000000}}"#)
        XCTAssertEqual(read?.signInEndsAt, Date(timeIntervalSince1970: 1_798_600_000))
        XCTAssertEqual(read?.expiresAt, Date(timeIntervalSince1970: 1_798_020_000), "the token's own end is another")
        XCTAssertEqual(token(#"{"claudeAiOauth":{"accessToken":"made-up","expiresAt":1798020000000}}"#),
                       ClaudeToken(value: "made-up", expiresAt: Date(timeIntervalSince1970: 1_798_020_000)), "a file of an older Claude Code")
    }

    /// The Keychain, as it answers at the moment.
    private final class Keychain: CredentialsReading, @unchecked Sendable {
        var answers: [String: CredentialsAccess] = [:]
        private(set) var reads = 0
        func access(configDir: String) -> CredentialsAccess { reads += 1; return answers[configDir] ?? .missing }
        func token(configDir: String) -> ClaudeToken? { if case .token(let token) = access(configDir: configDir) { token } else { nil } }
    }

    /// A token is kept for the hours it lives. The one of an account that has to sign in again
    /// is looked at every ten minutes: "Sign in again" has to go away once that is done.
    func testANewSignInIsSeenWithinMinutes() {
        let keychain = Keychain(), clock = TestClock(now)
        let reader = CachingCredentialsReader(base: keychain, now: { clock.now })
        keychain.answers["/a"] = .token(ClaudeToken(value: "old", expiresAt: at(8), signInEndsAt: at(30)))
        XCTAssertEqual(reader.token(configDir: "/a")?.signInEndsAt, at(30))
        keychain.answers["/a"] = .token(ClaudeToken(value: "new", expiresAt: at(8), signInEndsAt: at(24 * 30)))
        clock.now += 300
        XCTAssertEqual(reader.token(configDir: "/a")?.value, "old", "not at every call")
        clock.now += 301
        XCTAssertEqual(reader.token(configDir: "/a")?.value, "new")
        XCTAssertEqual(keychain.reads, 2)
        clock.now += 4 * 3600
        XCTAssertEqual(reader.token(configDir: "/a")?.value, "new")
        XCTAssertEqual(keychain.reads, 2, "and it is left alone again")
    }

    /// The token at hand is good for hours: a Keychain that does not answer takes nothing away.
    func testALookThatGivesNothingCostsNothing() {
        let keychain = Keychain(), clock = TestClock(now)
        let reader = CachingCredentialsReader(base: keychain, now: { clock.now })
        let token = ClaudeToken(value: "old", expiresAt: at(8), signInEndsAt: at(30))
        for refusal in [CredentialsAccess.locked, .missing] {
            keychain.answers["/a"] = .token(token)
            reader.invalidate(configDir: "/a")
            _ = reader.access(configDir: "/a")
            keychain.answers["/a"] = refusal
            clock.now += 601
            XCTAssertEqual(reader.access(configDir: "/a"), .token(token))
            let reads = keychain.reads
            clock.now += 60
            XCTAssertEqual(reader.access(configDir: "/a"), .token(token))
            XCTAssertEqual(keychain.reads, reads, "it is asked again only after ten minutes more")
        }
    }

    /// Two folders of one account are two sign-ins.
    func testEveryFolderHasItsOwn() throws {
        let home = try Fixture.tempDir("sign-in")
        var dirs: [String] = []
        for name in ["work", "work-again"] {
            let dir = home.appendingPathComponent(".claude-accounts/" + name)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try Data(#"{"oauthAccount":{"organizationUuid":"org-work"}}"#.utf8).write(to: dir.appendingPathComponent(".claude.json"))
            dirs.append(dir.path)
        }
        let keychain = Keychain()
        keychain.answers = [dirs[0]: .token(ClaudeToken(value: "a", expiresAt: at(2), signInEndsAt: at(30))),
                            dirs[1]: .token(ClaudeToken(value: "b", expiresAt: at(3), signInEndsAt: at(900)))]
        let account = try XCTUnwrap(AccountDirectory(home: home.path, credentials: keychain).scan().first)
        XCTAssertEqual(account.configDir, dirs[1])
        XCTAssertEqual(account.signInEnds, [dirs[0]: at(30), dirs[1]: at(900)])
    }

    // MARK: - The queue

    private func next(_ readings: [String: AccountQueue.Reading]) -> AccountQueue.Decision {
        AccountQueue.next(for: AccountQueue(["/a", "/b", "/c"]), current: "/a", readings: readings, models: [], now: now)
    }
    private func reading(week: Double, signInEnds hours: Double? = nil) -> AccountQueue.Reading {
        AccountQueue.Reading(windows: [.init(.week, used: week, resetsAt: at(50))], signInEndsAt: hours.map(at))
    }

    func testAnAccountThatHasToSignInTonightComesAfterTheOthers() {
        XCTAssertEqual(next(["/b": reading(week: 5, signInEnds: 6), "/c": reading(week: 60)]), .move("/c"))
        XCTAssertEqual(next(["/b": reading(week: 5, signInEnds: -1), "/c": reading(week: 60)]), .move("/c"), "nor one that had to already")
        XCTAssertEqual(next(["/b": reading(week: 5, signInEnds: 13), "/c": reading(week: 60)]), .move("/b"), "the night is long enough for this one")
        XCTAssertEqual(next(["/b": reading(week: 5, signInEnds: 6), "/c": reading(week: 99)]), .move("/b"), "better than none")
        XCTAssertEqual(next(["/b": reading(week: 5, signInEnds: 6), "/c": reading(week: 60, signInEnds: 2)]), .move("/b"), "and among them the queue's order")
    }

    /// Without a queue a closed session goes where there is the most room.
    func testAClosedSessionOpensOnSuchAnAccountLast() {
        func pick(_ readings: [String: AccountQueue.Reading]) -> String {
            AccountQueue.toResume(own: "/a", queue: nil, offered: ["/a", "/b", "/c"], readings: readings, models: [], now: now)
        }
        XCTAssertEqual(pick(["/a": reading(week: 99), "/b": reading(week: 5, signInEnds: 6), "/c": reading(week: 60)]), "/c")
        XCTAssertEqual(pick(["/a": reading(week: 99), "/b": reading(week: 5, signInEnds: 6), "/c": reading(week: 97)]), "/b", "better than none")
        XCTAssertEqual(pick(["/a": reading(week: 60, signInEnds: 6), "/b": reading(week: 5)]), "/a", "it does not leave its own for that")
    }
}
