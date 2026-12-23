// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Foundation

/// What the home of the section lists, in its order: the same for the eye and for the keys.
struct AgentsHomeRows: Equatable {
    static let mostHeld = 2
    static let mostTalks = 12

    var held: [HeldMessage]
    var hiddenHeld: Int
    /// In use, waited for, or used within the time the strips show.
    var things: [SharedThing]
    /// Free for longer: names used once stay known for ever, so these are one row.
    var freeThings: [SharedThing]
    var talks: [AgentTalk]
    var hiddenTalks: Int
    let unfolded: Set<AgentsFold>

    init(_ reading: AgentsReading, at now: Date, unfolded: Set<AgentsFold>) {
        func first<Item>(_ items: [Item], _ most: Int, _ fold: AgentsFold) -> (shown: [Item], hidden: Int) {
            // One more is a row as well, so a fold hides two at least.
            guard items.count > most + 1 else { return (items, 0) }
            return (unfolded.contains(fold) ? items : Array(items.prefix(most)), items.count - most)
        }
        self.unfolded = unfolded
        (held, hiddenHeld) = first(reading.held, Self.mostHeld, .held)
        (talks, hiddenTalks) = first(reading.talks, Self.mostTalks, .talks)
        let start = TimeScale(now: now).start
        things = reading.things.filter { $0.hold != nil || !$0.line.isEmpty || $0.past.first.map { $0.to > start } ?? false }
        let shown = Set(things.map(\.name))
        freeThings = reading.things.filter { !shown.contains($0.name) }
    }

    var spots: [AgentsSpot] {
        var spots: [AgentsSpot] = held.flatMap { [.deliver($0.id), .drop($0.id)] }
        if hiddenHeld > 0 { spots.append(.more(.held)) }
        spots += things.map { .thing($0.name) }
        if !freeThings.isEmpty {
            spots.append(.more(.things))
            if unfolded.contains(.things) { spots += freeThings.map { .thing($0.name) } }
        }
        spots += talks.map { .talk($0.id) }
        if hiddenTalks > 0 { spots.append(.more(.talks)) }
        return spots
    }

    var moreHeld: String { unfolded.contains(.held) ? "Fewer" : "\(hiddenHeld) more wait for you" }
    var moreTalks: String { unfolded.contains(.talks) ? "Fewer" : "\(hiddenTalks) more" }
    var moreThings: String { freeThings.count == 1 ? "1 more is free" : "\(freeThings.count) \(things.isEmpty ? "things" : "more") are free" }
}
