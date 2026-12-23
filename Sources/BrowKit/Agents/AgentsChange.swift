// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Foundation
import GroveCore

/// Something the user does in the Agents section. The bus does it (`AgentsSource`); `apply` shows
/// it until the bus has answered. It changes nothing when what it was about is not there any more.
enum AgentsChange: Equatable {
    case deliver(HeldMessage)
    case drop(HeldMessage)
    /// From whoever had it when the user clicked. One that was offered it and has not started
    /// lets the next one go first.
    case free(String, SharedThing.Hold)
    case give(String, SharedThing.Hold?, to: AgentSession)
    case keep(String, SharedThing.Hold?)
    case forget(String)

    /// How long the bus keeps a free thing for the next in line.
    static let offer = TimeInterval(BusRules.offer)
    /// What a session gets that did not ask.
    static let givenMinutes = BusRules.extraMinutes

    func apply(to reading: inout AgentsReading, at now: Date) {
        switch self {
        case .deliver(let message):
            guard let index = reading.held.firstIndex(where: { $0.id == message.id }) else { return }
            reading.held.remove(at: index)
            let id = AgentTalk.id(message.from, message.to)
            var talk = reading.talks.first { $0.id == id } ?? AgentTalk(message.from, message.to, [])
            talk.messages.append(.init(id: message.id, fromA: talk.a.id == message.from.id, text: message.text, at: now, state: .unread))
            reading.talks.removeAll { $0.id == id }
            reading.talks.insert(talk, at: 0)
        case .drop(let message):
            reading.held.removeAll { $0.id == message.id }
        case .free(let name, let hold):
            // Alone in line there is nobody to go first.
            guard hold.state == .held || reading.thing(name)?.canSkip == true else { return }
            Self.change(name, from: hold, in: &reading, at: now) { thing in
                // Skipped, it stands first in line again (`change`), and the one behind it goes.
                let index = hold.state == .offered && !hold.purpose.isEmpty ? 1 : 0
                guard index < thing.line.count else { return }
                let next = thing.line.remove(at: index)
                thing.hold = Self.offered(to: next.who, purpose: next.purpose, minutes: next.minutes, at: now)
            }
        case .give(let name, let hold, let session):
            Self.change(name, from: hold, in: &reading, at: now) { thing in
                let place = thing.line.firstIndex { $0.who.session?.id == session.id }.map { thing.line.remove(at: $0) }
                thing.hold = Self.offered(to: .session(session), purpose: place?.purpose ?? "", minutes: place?.minutes ?? Self.givenMinutes, at: now)
            }
        case .keep(let name, let hold):
            Self.change(name, from: hold, in: &reading, at: now) { thing in
                thing.hold = .init(who: .you, purpose: "", from: now, until: nil, isGuess: true)
            }
        case .forget(let name):
            reading.things.removeAll { $0.name == name && $0.canForget }
        }
    }

    private static func offered(to who: AgentParty, purpose: String, minutes: Int, at now: Date) -> SharedThing.Hold {
        .init(who: who, purpose: purpose, state: .offered, from: now, until: now.addingTimeInterval(offer), minutes: minutes, isGuess: true)
    }

    private static func change(_ name: String, from hold: SharedThing.Hold?, in reading: inout AgentsReading, at now: Date,
                               _ body: (inout SharedThing) -> Void) {
        guard let index = reading.things.firstIndex(where: { $0.name == name }) else { return }
        var thing = reading.things[index]
        switch (thing.hold, hold) {
        case (nil, nil): break
        case (let now?, let then?) where now.isSame(as: then): break
        default: return
        }
        // Nobody loses a turn that has not begun: it is first in line again.
        if let hold, hold.state == .offered, !hold.purpose.isEmpty {
            thing.line.insert(.init(id: (thing.line.map(\.id).min() ?? 1) - 1, who: hold.who, purpose: hold.purpose, minutes: hold.minutes), at: 0)
        }
        if let hold, hold.state == .held {
            thing.past.insert(.init(who: hold.who, purpose: hold.purpose, from: hold.from, to: now, how: .taken, mayStillRun: hold.who != .you), at: 0)
        }
        thing.hold = nil
        body(&thing)
        reading.things[index] = thing
    }

    /// Where a refusal is said.
    var place: AgentsRefusal.Place {
        switch self {
        case .deliver(let message), .drop(let message): return .message(message.id)
        case .free(let name, _), .give(let name, _, _), .keep(let name, _), .forget(let name): return .thing(name)
        }
    }

    /// The footer's words for it, once it is done.
    func note(in reading: AgentsReading) -> String {
        switch self {
        case .deliver(let message): return "Delivered to \(message.to.name)."
        case .drop(let message): return "Dropped. \(message.to.name) never sees it."
        case .free(let name, let hold):
            guard let next = reading.thing(name)?.line.first else { return "\(name) is free." }
            if hold.state == .offered { return "\(next.who.name) goes first." }
            return "\(next.who.name) is next."
        case .give(let name, _, let session): return "\(name) is kept for \(session.name)."
        case .keep(let name, _): return "\(name) is yours until you give it back."
        case .forget(let name): return "\(name) is forgotten."
        }
    }
}

/// Why something the user asked for was not done.
struct AgentsRefusal: Equatable {
    enum Place: Equatable {
        case message(String)
        case thing(String)
    }

    let place: Place
    let text: String
}
