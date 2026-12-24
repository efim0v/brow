// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Foundation
@testable import BrowKit

/// Invented things that invented sessions share, and what they write to each other, for the tests
/// and the renders of the Agents section: one evening at ten past seven.
@MainActor
enum MadeUpAgents {
    nonisolated static let first = "test-box"

    nonisolated static let work = AgentSession.Account(name: "Work", colorIndex: 1)
    nonisolated static let personal = AgentSession.Account(name: "Personal", colorIndex: 0)
    nonisolated static let spare = AgentSession.Account(name: "Spare", colorIndex: 5)
    nonisolated static let team = AgentSession.Account(name: "Team", colorIndex: 2)
    nonisolated static let checkout = AgentSession(id: "s-checkout", name: "checkout-redesign", account: work)
    nonisolated static let media = AgentSession(id: "s-media", name: "media-upload", account: spare)
    nonisolated static let sync = AgentSession(id: "s-sync", name: "offline-sync", account: personal)
    nonisolated static let notes = AgentSession(id: "s-notes", name: "release-notes", account: team)

    nonisolated static func at(_ hour: Int, _ minute: Int) -> Date {
        Calendar(identifier: .gregorian).date(from: DateComponents(year: 2026, month: 12, day: 22, hour: hour, minute: minute))!
    }
    nonisolated static let now = at(19, 10)

    nonisolated static func thing(_ name: String, held who: AgentSession, for purpose: String = "full test run") -> SharedThing {
        SharedThing(name: name, about: "the test server, one test run at a time",
                    hold: .init(who: .session(who), purpose: purpose, from: at(18, 46), until: at(19, 34)))
    }

    nonisolated static var evening: AgentsReading {
        var box = thing(first, held: checkout)
        box.line = [.init(id: 1, who: .session(media), purpose: "check the upload", minutes: 10),
                    .init(id: 2, who: .session(sync), purpose: "try the migration", minutes: 30)]
        box.past = [.init(who: .session(sync), purpose: "merge tests", from: at(18, 18), to: at(18, 41), how: .returned),
                    .init(who: .session(media), purpose: "load test", from: at(15, 10), to: at(16, 10), how: .ranOut),
                    .init(who: .session(checkout), purpose: "quick check", from: at(11, 2), to: at(11, 40), how: .taken)]
        let staging = SharedThing(name: "staging", about: "the staging server, one deploy at a time",
                                  hold: .init(who: .session(sync), purpose: "trial deploy", from: at(18, 55), until: at(19, 14)),
                                  past: [.init(who: .session(checkout), purpose: "deploy", from: at(17, 20), to: at(17, 42), how: .returned)])
        let builds = SharedThing(name: "mac-builds", about: "heavy builds on this Mac, one at a time",
                                 hold: .init(who: .you, purpose: "", from: at(18, 58), until: nil),
                                 past: [.init(who: .session(media), purpose: "app build", from: at(18, 30), to: at(18, 52), how: .returned)])
        return AgentsReading(
            things: [box, staging, builds],
            talks: [
                AgentTalk(media, checkout, [
                    .init(id: "m-1", fromA: true, text: "How long do you still need test-box? My check takes 10 minutes.", at: at(19, 7)),
                    .init(id: "m-2", fromA: false, text: "Until 19:34, the full run is halfway. You are next in line.", at: at(19, 8))]),
                AgentTalk(checkout, sync, [
                    .init(id: "m-3", fromA: true, text: "The orders table has a new column. Run your migration after mine.", at: at(18, 58))]),
                AgentTalk(sync, notes, [
                    .init(id: "m-4", fromA: false, text: "Is sync merged? I am writing the changelog.", at: at(17, 51)),
                    .init(id: "m-5", fromA: true, text: "Sync is merged. You can write the entry.", at: at(18, 4))])],
            held: [HeldMessage(id: "m-6", from: notes, to: checkout, text: "Can you publish the notes once your tests pass?", at: at(19, 9))],
            sessions: [checkout, media, sync, notes])
    }

    static func model(_ reading: AgentsReading? = evening, source: AgentsSource? = nil, clock: @escaping () -> Date = { now }) -> AgentsModel {
        let model = AgentsModel(source: source, clock: clock)
        model.isShown = true
        if let reading { model.show(reading) }
        return model
    }
}

/// A bus that lives in memory: it does what the section shows, or refuses.
final class MadeUpBus: AgentsSource, @unchecked Sendable {
    struct Refused: LocalizedError { let errorDescription: String? }

    private let lock = NSLock()
    private var reading: AgentsReading
    private var refusal: String?
    private var problem: String?
    /// The next looks fail, the actions do not.
    var failingReads = 0
    private var changed: (@Sendable () -> Void)?
    private(set) var reads = 0
    private(set) var calls: [String] = []
    /// How long an action takes.
    var delay: TimeInterval = 0

    init(_ reading: AgentsReading = MadeUpAgents.evening) { self.reading = reading }

    func set(_ reading: AgentsReading? = nil, refusal: String? = nil, problem: String? = nil, tells: Bool = true) {
        let tell = lock.withLock {
            if let reading { self.reading = reading }
            self.refusal = refusal
            self.problem = problem
            return changed
        }
        if tells { tell?() }
    }

    func read() throws -> AgentsReading {
        try lock.withLock {
            reads += 1
            if let problem { throw Refused(errorDescription: problem) }
            if failingReads > 0 {
                failingReads -= 1
                throw Refused(errorDescription: "Another program keeps the store.")
            }
            return reading
        }
    }

    private final class Token {
        let end: () -> Void
        init(_ end: @escaping () -> Void) { self.end = end }
        deinit { end() }
    }

    var isWatched: Bool { lock.withLock { changed != nil } }

    func watch(_ onChange: @escaping @Sendable () -> Void) -> AnyObject? {
        lock.withLock { changed = onChange }
        return Token { [weak self] in self?.lock.withLock { self?.changed = nil } }
    }

    private func act(_ call: String, _ body: (inout AgentsReading) -> Void) throws {
        if delay > 0 { Thread.sleep(forTimeInterval: delay) }
        try lock.withLock {
            calls.append(call)
            if let refusal { throw Refused(errorDescription: refusal) }
            body(&reading)
        }
    }

    func deliver(_ message: String) throws {
        try act("deliver \(message)") { reading in
            if let held = reading.held.first(where: { $0.id == message }) { AgentsChange.deliver(held).apply(to: &reading, at: MadeUpAgents.now) }
        }
    }
    func drop(_ message: String) throws { try act("drop \(message)") { $0.held.removeAll { $0.id == message } } }
    func takeBack(_ thing: String, from hold: SharedThing.Hold) throws {
        try act("takeBack \(thing)") { AgentsChange.free(thing, hold).apply(to: &$0, at: MadeUpAgents.now) }
    }
    func give(_ thing: String, from hold: SharedThing.Hold?, to session: String) throws {
        try act("give \(thing) \(session)") { reading in
            guard let session = reading.sessions.first(where: { $0.id == session }) else { return }
            AgentsChange.give(thing, hold, to: session).apply(to: &reading, at: MadeUpAgents.now)
        }
    }
    func keepForUser(_ thing: String, from hold: SharedThing.Hold?) throws {
        try act("keep \(thing)") { AgentsChange.keep(thing, hold).apply(to: &$0, at: MadeUpAgents.now) }
    }
    func forget(_ thing: String) throws { try act("forget \(thing)") { AgentsChange.forget(thing).apply(to: &$0, at: MadeUpAgents.now) } }
}
