// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import AppKit
import Combine
import GroveAppKit

/// What the Agents section shows: the things sessions share, and what they write to each other.
///
/// It shows what was last read and does at once what the user asks; the reading that follows
/// puts right whatever turned out otherwise. It looks when the panel opens, when the bus says so
/// while it is open, and once a minute while the section is in front. A closed panel costs one
/// look per change of the bus, and nothing at all when no notice is wanted.
@MainActor
public final class AgentsModel: ObservableObject {
    /// A light on its way along the thread between two sessions: their newest message.
    struct Flight: Equatable {
        let message: String
        let fromA: Bool
    }

    /// Whether the section is in the switch: sessions may write to each other, or this is where
    /// it is turned on.
    @Published public var isShown = false { didSet { watch() } }
    /// Whether sessions may write to each other and take turns. While they may not, the section
    /// says what it is for and has the switch.
    @Published public var isOn = true {
        didSet {
            watch()
            onChange?()
        }
    }
    @Published private(set) var reading = AgentsReading()
    /// The bus has answered at least once.
    @Published private(set) var isRead = false
    /// Why the last look brought nothing. `reading` is then the one before it.
    @Published private(set) var problem: String?
    /// When `reading` was read.
    private(set) var readAt: Date?
    /// The minute the strips stand at: they take one step with each, however often the bus says
    /// something in between.
    @Published private(set) var now: Date
    /// By the pair of sessions.
    @Published private(set) var flights: [String: Flight] = [:]
    /// The footer's words for what the user just did.
    @Published private(set) var note: String?
    @Published private(set) var refusal: AgentsRefusal?

    /// Turns the bus on; the switch itself is in Settings (`Let Claude use Brow`).
    public var onTurnOn: (() -> Void)?
    /// Told after every reading, what the user did, and the panel's opening and closing: the notices.
    var onChange: (() -> Void)?
    /// Somebody tells the user what waits for him while the panel is closed.
    var isFollowed = false { didSet { watch() } }

    private let clock: () -> Date
    private let worker: AgentsWorker?
    /// The last answer of the bus, and what the user has asked for since.
    private var truth = AgentsReading()
    private var pending: [(number: Int, change: AgentsChange, at: Date)] = []
    private var actions = 0
    private(set) var isPanelOpen = false
    private var pace: AgentsWorker.Pace?
    private var minute: DispatchSourceTimer?
    /// The moments after which the clock says something else than one minute more.
    private var jumps: [AnyCancellable] = []
    private var noteEnd: DispatchWorkItem?
    private var landing: DispatchWorkItem?

    static let noteTime: TimeInterval = 6
    /// How long a light and the glow after it take (`TalkThread`).
    static let flightTime: TimeInterval = 3

    /// Without a source it reads nothing: for a view that is only drawn.
    public init(source: AgentsSource? = nil, clock: @escaping () -> Date = { Date() }) {
        self.clock = clock
        now = Self.minute(of: clock())
        worker = source.map(AgentsWorker.init)
    }

    /// Yellow: what waits for the user. Quiet: the things in use.
    var mark: NotchMark { NotchMark(needsYou: reading.held.count, quiet: reading.inUse) }

    // MARK: - Looking

    /// Puts a reading in front, as the worker does.
    public func show(_ reading: AgentsReading) { took(AgentsWorker.Look(reading: reading)) }

    func show(problem: String) { took(AgentsWorker.Look(problem: problem)) }

    func refresh() {
        follow()
        worker?.look { [weak self] in self?.took($0) }
    }

    /// The whole minute, as a clock on the wall shows it.
    private static func minute(of date: Date) -> Date {
        Date(timeIntervalSinceReferenceDate: (date.timeIntervalSinceReferenceDate / 60).rounded(.down) * 60)
    }

    private func follow() {
        let minute = Self.minute(of: clock())
        if now != minute { now = minute }
    }

    private func took(_ look: AgentsWorker.Look, after number: Int? = nil) {
        if let number, let index = pending.firstIndex(where: { $0.number == number }) {
            let done = pending.remove(at: index)
            if let refusal = look.refusal {
                self.refusal = AgentsRefusal(place: done.change.place, text: refusal)
                say(nil)
            } else if look.reading == nil {
                // It was done, and only the look after it failed: it stays done on the screen too.
                done.change.apply(to: &truth, at: done.at)
            }
        }
        if problem != look.problem { problem = look.problem }
        if let new = look.reading {
            truth = new
            readAt = clock()
        }
        settle(isFirst: !isRead)
        if look.reading != nil, !isRead { isRead = true }
        onChange?()
    }

    /// The bus's last answer with what the user did since on top of it.
    private func settle(isFirst: Bool = false) {
        var next = truth
        for item in pending { item.change.apply(to: &next, at: item.at) }
        next = next.following(reading)
        guard next != reading else { return }
        if !isFirst { fly(from: reading, to: next) }
        reading = next
    }

    private func fly(from old: AgentsReading, to new: AgentsReading) {
        var arrived: [String: Flight] = [:]
        for talk in new.talks {
            guard let last = talk.last, old.talks.first(where: { $0.id == talk.id })?.messages.contains(where: { $0.id == last.id }) != true else { continue }
            arrived[talk.id] = Flight(message: last.id, fromA: last.fromA)
        }
        guard !arrived.isEmpty else { return }
        flights.merge(arrived) { $1 }
        landing?.cancel()
        let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.flights = [:] } }
        landing = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.flightTime, execute: work)
    }

    // MARK: - Doing

    /// Shown at once, taken back when the bus refuses.
    func perform(_ change: AgentsChange) {
        refusal = nil
        follow()
        say(change.note(in: reading))
        actions += 1
        let number = actions
        pending.append((number, change, clock()))
        settle()
        onChange?()
        guard let worker else { return }
        worker.look(after: change) { [weak self] in self?.took($0, after: number) }
    }

    func turnOn() {
        isOn = true
        onTurnOn?()
        refresh()
    }

    func say(_ words: String?) {
        noteEnd?.cancel()
        noteEnd = nil
        if note != words { note = words }
        guard words != nil else { return }
        let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.note = nil } }
        noteEnd = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.noteTime, execute: work)
    }

    func forgetRefusal() { if refusal != nil { refusal = nil } }

    // MARK: - While it is looked at

    func panelChanged(open: Bool) {
        guard open != isPanelOpen else { return }
        isPanelOpen = open
        watch()
        if open { refresh() } else {
            say(nil)
            forgetRefusal()
        }
        onChange?()
    }

    private func watch() {
        let wanted: AgentsWorker.Pace? = isPanelOpen ? .atOnce : isFollowed && isOn && isShown ? .soon : nil
        guard wanted != pace else { return }
        // Nobody has looked since it was watched last.
        let isDue = pace == nil && !isPanelOpen
        pace = wanted
        worker?.watch(wanted) { [weak self] in self?.refresh() }
        if isDue { refresh() }
    }

    /// The strips take one step a minute, with the clock's own. After the Mac has slept, or its
    /// clock was set, they are put right at once.
    func isInView(_ visible: Bool) {
        minute?.cancel()
        minute = nil
        jumps = []
        guard visible else { return }
        follow()
        tick()
        let look = { [weak self] (_: Notification) in
            MainActor.assumeIsolated {
                self?.tick()
                self?.refresh()
            }
        }
        jumps = [NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didWakeNotification),
                 NotificationCenter.default.publisher(for: .NSSystemClockDidChange)]
            .map { $0.receive(on: DispatchQueue.main).sink(receiveValue: look) }
    }

    /// By the wall clock: a deadline in `DispatchTime` stands still while the Mac sleeps.
    private func tick() {
        minute?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: .main)
        let rest = 60 - clock().timeIntervalSince1970.truncatingRemainder(dividingBy: 60)
        timer.schedule(wallDeadline: .now() + rest, repeating: 60, leeway: .milliseconds(250))
        timer.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.refresh() } }
        timer.resume()
        minute = timer
    }

    var isTicking: Bool { minute != nil }
}
