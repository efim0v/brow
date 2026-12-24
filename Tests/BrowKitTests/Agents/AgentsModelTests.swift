// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import XCTest
@testable import BrowKit

/// The section's model: what the user does shows at once, and the bus has the last word.
@MainActor
final class AgentsModelTests: XCTestCase {
    private typealias M = MadeUpAgents

    private func settle(until condition: () -> Bool, within seconds: TimeInterval = 30) async {
        let deadline = Date().addingTimeInterval(seconds)
        while !condition(), Date() < deadline { try? await Task.sleep(for: .milliseconds(5)) }
    }

    private func open(_ bus: MadeUpBus) async -> AgentsModel {
        let model = M.model(nil, source: bus)
        model.panelChanged(open: true)
        await settle(until: { model.isRead })
        return model
    }

    func testDeliverLeavesAtOnceAndStaysGone() async {
        let bus = MadeUpBus()
        bus.delay = 0.1
        let model = await open(bus)
        XCTAssertEqual(model.mark, NotchMark(needsYou: 1, quiet: 3))
        model.perform(.deliver(model.reading.held[0]))
        XCTAssertTrue(model.reading.held.isEmpty)
        XCTAssertEqual(model.reading.talks.first?.last?.text, "Can you publish the notes once your tests pass?")
        XCTAssertEqual(model.flights.values.map(\.message), ["m-6"])
        XCTAssertEqual(model.note, "Delivered to checkout-redesign.")
        XCTAssertEqual(model.mark.needsYou, 0)
        let shown = model.reading
        await settle(until: { bus.calls == ["deliver m-6"] && bus.reads == 2 })
        await settle(until: { false }, within: 0.1)
        XCTAssertEqual(model.reading, shown)
        XCTAssertNil(model.refusal)
    }

    func testARefusalPutsItBackAndSaysWhy() async {
        let bus = MadeUpBus()
        let model = await open(bus)
        let before = model.reading
        bus.set(refusal: "Another program keeps the store.", tells: false)
        model.perform(.free("test-box", before.things[0].hold!))
        XCTAssertEqual(model.reading.things[0].hold?.who, .session(M.media))
        await settle(until: { model.refusal != nil })
        XCTAssertEqual(model.refusal, AgentsRefusal(place: .thing("test-box"), text: "Another program keeps the store."))
        XCTAssertEqual(model.reading.things[0].hold?.who, .session(M.checkout))
        XCTAssertEqual(model.reading.things[0].line.map(\.who), before.things[0].line.map(\.who))
        XCTAssertNil(model.note)
    }

    /// A look that began before the action does not bring the old state back.
    func testALookFromBeforeDoesNotUndoAnAction() async {
        let bus = MadeUpBus()
        bus.delay = 0.3
        let model = await open(bus)
        model.perform(.keep("staging", model.reading.things[1].hold))
        model.show(M.evening)
        XCTAssertEqual(model.reading.things[1].hold?.who, .you)
        await settle(until: { bus.reads == 2 })
        XCTAssertEqual(model.reading.things[1].hold?.who, .you)
    }

    func testAMessageThatComesWhileItIsOpenRunsAlongTheThread() async {
        let bus = MadeUpBus()
        let model = await open(bus)
        XCTAssertTrue(model.flights.isEmpty, "nothing is new on the first look")
        var reading = M.evening
        reading.talks[1].messages.append(.init(id: "m-9", fromA: false, text: "Done.", at: M.now))
        bus.set(reading)
        await settle(until: { !model.flights.isEmpty })
        XCTAssertEqual(model.flights, [reading.talks[1].id: .init(message: "m-9", fromA: false)])
    }

    /// It was done; only the look after it failed. Shown undone, it would be done a second time.
    func testAnActionStaysDoneWhenTheLookAfterItFails() async {
        let bus = MadeUpBus()
        let model = await open(bus)
        bus.failingReads = 1
        model.perform(.free("test-box", model.reading.things[0].hold!))
        await settle(until: { model.problem != nil })
        XCTAssertNil(model.refusal)
        XCTAssertEqual(model.reading.things[0].hold?.who, .session(M.media))
        XCTAssertEqual(model.reading.things[0].past.first?.how, .taken)
    }

    /// Every write of every session is a look. Nothing moves for it unless something is new: the
    /// strips step with the minute, and a time reckoned anew is the same time.
    func testALookThatBringsNothingNewMovesNothing() async {
        var clock = M.now.addingTimeInterval(5)
        let bus = MadeUpBus()
        let model = M.model(nil, source: bus) { clock }
        model.panelChanged(open: true)
        await settle(until: { model.isRead })
        XCTAssertEqual(model.now, M.now)
        var published = 0
        let watch = model.objectWillChange.sink { published += 1 }
        for step in 1...3 {
            clock += 9
            var again = M.evening
            let hold = again.things[0].hold!
            again.things[0].hold = .init(who: hold.who, purpose: hold.purpose, from: hold.from, until: hold.until! + Double(step) * 0.004)
            let reads = bus.reads
            bus.set(again)
            await settle(until: { bus.reads > reads })
            await settle(until: { false }, within: 0.05)
        }
        XCTAssertEqual(published, 0)
        clock = M.at(19, 11).addingTimeInterval(1)
        model.refresh()
        XCTAssertEqual(model.now, M.at(19, 11))
        withExtendedLifetime(watch) {}
    }

    /// The timer counts the minutes of a Mac that is awake. After sleep the clock is looked at again.
    func testAfterSleepItIsTheRightTimeAtOnce() async {
        var clock = M.now
        let model = M.model(source: MadeUpBus()) { clock }
        model.isInView(true)
        clock = M.at(23, 40)
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.didWakeNotification, object: nil)
        await settle(until: { model.now == M.at(23, 40) })
        XCTAssertEqual(model.now, M.at(23, 40))
        model.isInView(false)
        clock = M.at(23, 50)
        NotificationCenter.default.post(name: .NSSystemClockDidChange, object: nil)
        await settle(until: { model.now == clock }, within: 0.1)
        XCTAssertEqual(model.now, M.at(23, 40), "nobody looks")
    }

    func testAStoreThatCannotBeReadKeepsWhatWasShown() async {
        let bus = MadeUpBus()
        let model = await open(bus)
        bus.set(problem: "The file is damaged.")
        await settle(until: { model.problem != nil })
        XCTAssertEqual(model.reading.things.count, 3)
        bus.set()
        await settle(until: { model.problem == nil })
        XCTAssertNil(model.problem)
    }

    func testAClosedPanelLooksAtNothing() async {
        let bus = MadeUpBus()
        let model = M.model(nil, source: bus)
        await settle(until: { bus.reads > 0 }, within: 0.2)
        XCTAssertEqual(bus.reads, 0)
        model.panelChanged(open: true)
        model.isInView(true)
        XCTAssertTrue(model.isTicking)
        await settle(until: { bus.isWatched && model.isRead })
        model.isInView(false)
        model.panelChanged(open: false)
        await settle(until: { !bus.isWatched })
        XCTAssertFalse(model.isTicking)
        XCTAssertFalse(bus.isWatched)
        let reads = bus.reads
        bus.set(AgentsReading())
        await settle(until: { bus.reads > reads }, within: 0.3)
        XCTAssertEqual(bus.reads, reads)
    }
}
