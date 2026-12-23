// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Foundation
import GroveCore

/// The one thread that touches the store, the trees' files and the sessions' records for the
/// question pages. A call may wait for another process for seconds, so nothing of it happens on
/// the main thread; what it has read arrives there as one value.
///
/// It reads when something says so: the store's signal file, a watched folder, the next due
/// moment, an action of the user. With none of them it sleeps.
final class QuestionsWorker: @unchecked Sendable {
    // Everything below is touched on `queue` only.
    private let queue = DispatchQueue(label: "brow.questions", qos: .userInitiated)
    private let folder: HarnessFolder
    private let sessions: AskingSessions
    private let clock: @Sendable () -> Date
    private var desk: QuestionDesk?
    private var around = QuestionSurroundings()
    /// The pages are in view: what sessions do is followed too.
    private var isWatched = false
    private var actions = 0
    private var watch: (paths: [String], watch: HarnessWatch)?
    private var timer: DispatchSourceTimer?
    private var isDue = false
    private var isStopped = false
    private var last = QuestionsReading()
    /// What was last known of the sessions the tree names.
    private var inTree: [String: SessionFacts] = [:]
    private var problem: String?
    /// For tests: how often everything was read.
    private(set) var reads = 0
    /// Called on `queue` with what is new.
    private let onReading: @Sendable (QuestionsReading) -> Void

    /// A burst of changes is one reading.
    static let settle: TimeInterval = 0.15

    init(folder: HarnessFolder, isLive: @escaping (RegisteredSession) -> Bool, clock: @escaping @Sendable () -> Date,
         onReading: @escaping @Sendable (QuestionsReading) -> Void) {
        self.folder = folder
        sessions = AskingSessions(isLive: isLive)
        self.clock = clock
        self.onReading = onReading
    }

    // MARK: - From the main thread

    func look(around: QuestionSurroundings? = nil, isWatched: Bool? = nil) {
        queue.async { [self] in
            if let around { self.around = around }
            if let isWatched { self.isWatched = isWatched }
            read()
        }
    }

    /// Does one thing for the user, then reads. An action that fails says why, and nothing of it
    /// is done. `then` runs on the queue, after the reading was handed over.
    func act(_ action: @escaping @Sendable (QuestionDesk, Date) throws -> Void, then: (@Sendable () -> Void)? = nil) {
        queue.async { [self] in
            actions += 1
            do {
                try action(try open(), clock())
                problem = nil
            } catch { problem = Self.words(for: error) }
            read()
            then?()
        }
    }

    /// The same, waited for at most `timeout`: Brow quits.
    func finish(timeout: TimeInterval, _ action: @escaping @Sendable (QuestionDesk, Date) throws -> Void) {
        let done = DispatchSemaphore(value: 0)
        queue.async { [self] in
            stopWaking()
            if desk != nil || FileManager.default.fileExists(atPath: folder.database.path) { try? action(open(), clock()) }
            done.signal()
        }
        _ = done.wait(timeout: .now() + timeout)
    }

    /// Runs `block` after everything asked for so far.
    func after(_ block: @escaping @Sendable () -> Void) { queue.async(execute: block) }

    func stop() { queue.async { [self] in stopWaking() } }

    // MARK: - On the queue

    private func stopWaking() {
        isStopped = true
        watch = nil
        timer?.cancel()
        timer = nil
    }

    private func open() throws -> QuestionDesk {
        if let desk { return desk }
        let desk = try QuestionDesk(folder: folder)
        self.desk = desk
        return desk
    }

    private func read() {
        guard !isStopped else { return }
        reads += 1
        let now = clock()
        var next = QuestionsReading()
        next.actions = actions
        next.problem = problem
        // Nobody has asked anything yet: no database is made only to find it empty.
        if desk != nil || FileManager.default.fileExists(atPath: folder.database.path) {
            do {
                next.state = try open().read(now: now)
            } catch {
                next.state = last.state
                next.problem = Self.words(for: error)
            }
        }
        let state = next.state
        var ids = Set(state.open.compactMap(\.session) + state.leaving.compactMap(\.question.session)
            + state.sent.map(\.session) + state.decided.compactMap(\.question.session))
        // Of a session that is only in the tree its name is enough until somebody looks.
        ids.formUnion(isWatched ? state.inTree : state.inTree.subtracting(inTree.keys))
        if !ids.isEmpty || isWatched {
            let found = sessions.read(ids, places: state.places, around: around,
                                      withLive: state.trees.questions.contains { $0.session == nil }, withWork: isWatched)
            next.facts = found.asked
            for id in (try? desk?.store.hearingSessions()) ?? [] { next.facts[id]?.hears = true }
            next.home = QuestionsHome.make(state, facts: found.asked, inTerminal: found.inTerminal, working: found.working, now: now)
            next.home.candidates = found.live
            next.home.inWork = found.inWork
        } else {
            next.home = QuestionsHome.make(state, facts: [:], inTerminal: [], working: 0, now: now)
        }
        next.byID = Dictionary(state.open.map { ($0.id, $0) }) { first, _ in first }
        inTree = inTree.merging(next.facts) { _, new in new }.filter { state.inTree.contains($0.key) }
        next.parts = QuestionTree.Parts(state, facts: inTree, around: around)
        rewatch(state)
        reschedule(next, now: now)
        last = next
        onReading(next)
    }

    /// The signal file and the trees, always. What sessions do, only while somebody looks or a
    /// question holds one up: that is what the yellow number and the notification are about.
    private func rewatch(_ state: QuestionsState) {
        var paths = desk == nil ? [folder.root.path] : [folder.signal.path]
        paths += (try? desk?.trees.watchedPaths()) ?? []
        if isWatched || state.open.contains(where: \.holds) { paths += AskingSessions.folders(places: state.places, around: around) }
        guard paths != watch?.paths else { return }
        watch = (paths, HarnessWatch(paths: paths, queue: queue) { [weak self] in self?.soon() })
    }

    private func soon() {
        guard !isDue else { return }
        isDue = true
        queue.asyncAfter(deadline: .now() + Self.settle) { [weak self] in
            self?.isDue = false
            self?.read()
        }
    }

    private func reschedule(_ reading: QuestionsReading, now: Date) {
        timer?.cancel()
        timer = nil
        let resets = reading.facts.values.compactMap(\.standing.fullUntil).filter { $0 > now }
        guard let next = (resets + [reading.state.next].compactMap { $0 }).min() else { return }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        // By the clock on the wall: "tomorrow at 9" is that after a night asleep too.
        timer.schedule(wallDeadline: .now() + max(0.05, next.timeIntervalSince(now)), leeway: .milliseconds(100))
        timer.setEventHandler { [weak self] in self?.read() }
        timer.resume()
        self.timer = timer
    }

    private static func words(for error: Error) -> String {
        switch error as? QuestionError {
        case .changed?: return "This question has changed. Look at it again."
        case .notFound?, .withdrawn?: return "This question is not open any more."
        default: return (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }
}
