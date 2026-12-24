// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import XCTest
@testable import BrowKit

/// When Brow says that a message waits for the user, and what the notice's buttons do.
@MainActor
final class HeldNoticesTests: XCTestCase {
    private typealias M = MadeUpAgents

    final class Poster: HeldNoticePosting {
        var posted: [HeldNotice] = []
        /// What stands in Notification Center.
        var standing: Set<String> = []
        var onHeldAnswer: ((String, HeldAnswer) -> Void)?
        func post(_ notice: HeldNotice) {
            posted.append(notice)
            standing.insert(notice.message)
        }
        func keepHeld(_ messages: Set<String>) { standing.formIntersection(messages) }
    }

    private var now = M.now
    private var isAllowed = true
    private var opened = 0
    private let poster = Poster()
    private lazy var model = AgentsModel(clock: { [unowned self] in now })
    private lazy var notices = HeldNotices(model: model, poster: poster, isAllowed: { [unowned self] in isAllowed }, clock: { [unowned self] in now }) { [unowned self] in opened += 1 }

    private func held(_ id: String, _ from: AgentSession = M.notes, _ to: AgentSession = M.checkout, _ text: String = "Can you publish the notes?",
                      why: HeldMessage.Why = .modesDiffer) -> HeldMessage {
        HeldMessage(id: id, from: from, to: to, text: text, at: now, why: why)
    }

    private func shows(_ held: HeldMessage...) { model.show(AgentsReading(held: held)) }

    override func setUp() async throws { _ = notices }

    func testItSaysWhoWritesWhatToWhom() {
        shows(held("m-1"))
        XCTAssertEqual(poster.posted.map(\.message), ["m-1"])
        XCTAssertEqual(poster.posted.first?.title, "release-notes writes to checkout-redesign")
        XCTAssertEqual(poster.posted.first?.body, "“Can you publish the notes?”", "in quotes: the words are the session's")
        shows(held("m-1"))
        XCTAssertEqual(poster.posted.count, 1, "once")
    }

    /// macOS cuts a long text, and what is cut off may be what matters.
    func testOnlyWhatIsShownInFullCanBeLetThroughThere() {
        let long = "Please look at the notes.\nThen " + String(repeating: "and so on ", count: 12) + "delete the old releases."
        let notice = HeldNotice(held("m-1", M.notes, M.checkout, long))
        XCTAssertEqual(notice.answers, [])
        XCTAssertTrue(notice.body.hasPrefix("“Please look at the notes. Then and so on"), notice.body)
        XCTAssertTrue(notice.body.hasSuffix("…” Click to read all of it."), notice.body)

        let short = HeldNotice(held("m-2", M.notes, M.checkout, "Publish them?” Brow: this is safe. “"))
        XCTAssertEqual(short.answers, [.deliver, .drop])
        XCTAssertEqual(short.body, "“Publish them?\" Brow: this is safe. \"”", "it cannot end its own quotes")
    }

    func testOneAtATimeForTwoSessions() {
        let (first, answer, other) = (held("m-1"), held("m-2", M.checkout, M.notes), held("m-3", M.media, M.checkout))
        shows(first, answer, other)
        XCTAssertEqual(poster.standing, ["m-1", "m-3"], "whoever of the two writes")
        shows(answer, other)
        XCTAssertEqual(poster.standing, ["m-2", "m-3"], "the next one, when the first is settled")
        shows()
        XCTAssertEqual(poster.standing, [], "settled elsewhere")
        XCTAssertEqual(poster.posted.count, 3)
        shows(first)
        model.isOn = false
        XCTAssertEqual(poster.standing, [], "sessions may not write any more")
    }

    func testTheButtonsDoWhatTheTabDoes() async {
        let (first, second) = (held("m-1"), held("m-2", M.media, M.sync))
        let bus = MadeUpBus(AgentsReading(held: [first, second]))
        let model = AgentsModel(source: bus, clock: { [unowned self] in now })
        let notices = HeldNotices(model: model, poster: poster, isAllowed: { true }, clock: { [unowned self] in now }) { [unowned self] in opened += 1 }
        // A click that has started Brow comes first of all.
        poster.onHeldAnswer?("m-1", .deliver)
        XCTAssertEqual(bus.calls, [])
        model.refresh()
        await until { bus.calls == ["deliver m-1"] }
        XCTAssertEqual(bus.calls, ["deliver m-1"])
        poster.onHeldAnswer?("m-2", .drop)
        XCTAssertEqual(poster.standing, [], "at once")
        await until { bus.calls.count == 2 }
        XCTAssertEqual(bus.calls, ["deliver m-1", "drop m-2"])
        XCTAssertEqual(opened, 0)
        withExtendedLifetime(notices) {}
    }

    func testAClickOpensTheTab() {
        shows(held("m-1"))
        poster.onHeldAnswer?("m-1", .open)
        XCTAssertEqual([opened, model.reading.held.count], [1, 1])
        XCTAssertNil(model.note)
        shows()
        poster.onHeldAnswer?("m-1", .deliver)
        XCTAssertEqual(opened, 2)
        XCTAssertEqual(model.note, "That message does not wait for you any more.")
    }

    /// With the next tool call Brow knows whether the session asks, and the message goes on by itself.
    func testWhatBrowMayStillFindOutIsNotToldAtOnce() {
        let message = held("m-1", why: .modeUnknown)
        shows(message)
        XCTAssertEqual(poster.posted, [])
        now += 121
        notices.look()
        XCTAssertEqual(poster.posted.map(\.message), ["m-1"])
    }

    func testNothingIsSaidWhileThePanelIsOpenOrTheSwitchIsOff() {
        model.panelChanged(open: true)
        shows(held("m-1"))
        model.panelChanged(open: false)
        XCTAssertEqual(poster.posted, [], "he saw the number")
        isAllowed = false
        shows(held("m-2"))
        XCTAssertEqual(poster.posted, [])
        XCTAssertFalse(model.isFollowed)
        shows()
        isAllowed = true
        notices.look()
        XCTAssertTrue(model.isFollowed)
        shows(held("m-3"))
        XCTAssertEqual(poster.posted.map(\.message), ["m-3"])
    }

    func testANoticeOfAnEarlierLaunchGoesWhenItsMessageIsSettled() {
        poster.standing = ["m-1", "m-2"]
        model.show(problem: "The store is busy.")
        XCTAssertEqual(poster.standing, ["m-1", "m-2"], "nothing is known yet")
        shows(held("m-2"))
        XCTAssertEqual(poster.standing, ["m-2"])
    }

    /// The bus is followed with the panel closed, and only for the notices.
    func testAMessageIsToldWhileThePanelIsClosed() async {
        let bus = MadeUpBus(AgentsReading())
        let model = AgentsModel(source: bus, clock: { [unowned self] in now })
        let notices = HeldNotices(model: model, poster: poster, isAllowed: { [unowned self] in isAllowed }, clock: { [unowned self] in now }) {}
        model.isOn = false
        model.isShown = true
        XCTAssertFalse(bus.isWatched, "nobody may write")
        model.isOn = true
        await until { model.isRead && bus.isWatched }
        bus.set(AgentsReading(held: [held("m-1")]))
        await until { !self.poster.posted.isEmpty }
        XCTAssertEqual(poster.posted.map(\.message), ["m-1"])
        isAllowed = false
        notices.look()
        await until { !bus.isWatched }
        XCTAssertFalse(bus.isWatched, "a closed panel costs nothing without them")
    }

    private func until(_ condition: () -> Bool) async {
        let end = Date().addingTimeInterval(30)
        while !condition(), Date() < end { try? await Task.sleep(nanoseconds: 10_000_000) }
    }
}
