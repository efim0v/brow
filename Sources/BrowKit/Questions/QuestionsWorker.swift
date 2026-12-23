// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Foundation
import GroveCore

/// The one thread that touches the store, the trees' files and the sessions' records for the
/// question pages. A call may wait for another process for seconds, so nothing of it happens on
/// the main thread; what it has read arrives there as one value.
///
/// It reads when something says so: the store's signal file, a watched file or folder, the next due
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
    private typealias Watch = (marks: [String], watch: HarnessWatch)
    private var storeWatch: Watch?
    private var sessionWatch: Watch?
    /// The sessions that are watched; nil: all of them.
    private var followed: Set<String>? = []
    private var timer: DispatchSourceTimer?
    private var isDue = false
    private var isLookDue = false
    private var readAt = DispatchTime(uptimeNanoseconds: 0)
    private var lookedAt = DispatchTime(uptimeNanoseconds: 0)
    /// How often in a row the store could not be read.
    private var failures = 0
    private var isStopped = false
    private var last = QuestionsReading()
    /// What was last known of the sessions the tree names.
    private var inTree: [String: SessionFacts] = [:]
    /// For tests: how often everything was read.
    private(set) var reads = 0
    /// Called on `queue` with what is new.
    private let onReading: @Sendable (QuestionsReading) -> Void

    /// A burst of changes is one reading.
    static let settle: TimeInterval = 0.15
    /// The least there is between two readings that nobody waits for: the panel is closed.
    static let quiet: TimeInterval = 3
    /// The least between two looks at what sessions do while it is open.
    static let pace: TimeInterval = 1
    /// How soon a store that cannot be read is tried again by itself, twice as long each time.
    static let retry: TimeInterval = 30
    static let longestRetry: TimeInterval = 1800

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
            if let around { self.around = around.resolved }
            if let isWatched { self.isWatched = isWatched }
            read()
        }
    }

    /// Does one thing for the user, then reads. An action that fails says why, and nothing of it
    /// is done. `ids`: the questions it is about. `then` runs on the queue, after the reading was
    /// handed over.
    func act(about ids: [String] = [], _ action: @escaping @Sendable (QuestionDesk, Date) throws -> Void, then: (@Sendable () -> Void)? = nil) {
        queue.async { [self] in
            actions += 1
            var failed: String?
            var refused: [String: String] = [:]
            do {
                try action(try open(), clock())
            } catch let error as RefusedAnswers {
                refused = error.byID.mapValues(Self.words)
            } catch {
                if ids.isEmpty { failed = Self.words(for: error) }
                for id in ids { refused[id] = Self.words(for: error) }
            }
            read(failed: failed, refused: refused)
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
        storeWatch = nil
        sessionWatch = nil
        timer?.cancel()
        timer = nil
    }

    private func open() throws -> QuestionDesk {
        leaveWhatIsGone()
        if let desk { return desk }
        let desk = try QuestionDesk(folder: folder)
        self.desk = desk
        return desk
    }

    /// The user may have deleted the store under the running app.
    private func leaveWhatIsGone() { if desk?.store.isGone == true { desk = nil } }

    private func read(failed: String? = nil, refused: [String: String] = [:]) {
        guard !isStopped else { return }
        leaveWhatIsGone()
        reads += 1
        readAt = .now()
        let now = clock()
        var next = QuestionsReading()
        next.actions = actions
        next.failed = failed
        next.refused = refused
        // Nobody has asked anything yet: no database is made only to find it empty.
        if desk != nil || FileManager.default.fileExists(atPath: folder.database.path) {
            do {
                next.state = try open().read(now: now)
                failures = 0
            } catch {
                failures += 1
                next.state = last.state
                next.problem = "Your questions can't be read now. " + Self.words(for: error)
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

    /// The signal file and the trees, always. What sessions do, only while somebody looks, all of
    /// them, or while a question holds one up, that one: this is what the yellow number and the
    /// notification are about.
    private func rewatch(_ state: QuestionsState) {
        let paths = (desk == nil ? [folder.root.path] : [folder.signal.path]) + ((try? desk?.trees.watchedPaths()) ?? [])
        renew(&storeWatch, paths) { [weak self] in self?.storeChanged() }
        followed = isWatched ? nil : Set(state.open.filter { $0.holds && $0.state == .open }.compactMap(\.session))
        rewatchSessions(state)
    }

    private func rewatchSessions(_ state: QuestionsState) {
        let paths = followed?.isEmpty == true ? [] : sessions.watched(followed, places: state.places, around: around)
        // What was written between the reading and this moment, nobody has said.
        if renew(&sessionWatch, paths, { [weak self] in self?.sessionsChanged() }), !paths.isEmpty { sessionsChanged() }
    }

    /// True when there is something else to watch than before.
    @discardableResult
    private func renew(_ watch: inout Watch?, _ paths: [String], _ onChange: @escaping @Sendable () -> Void) -> Bool {
        let marks = paths.map(HarnessWatch.mark)
        guard marks != watch?.marks ?? [] else { return false }
        watch = paths.isEmpty ? nil : (marks, HarnessWatch(paths: paths, queue: queue, onChange: onChange))
        return true
    }

    private func storeChanged() {
        guard !isDue else { return }
        isDue = true
        queue.asyncAfter(deadline: later(than: readAt, by: isWatched ? 0 : Self.quiet)) { [weak self] in
            self?.isDue = false
            self?.read()
        }
    }

    /// A session wrote its record. It may be any of them, for they share a folder: everything is read
    /// only when one that matters does something else now.
    private func sessionsChanged() {
        guard !isLookDue else { return }
        isLookDue = true
        queue.asyncAfter(deadline: later(than: lookedAt, by: isWatched ? Self.pace : Self.quiet)) { [weak self] in
            guard let self else { return }
            isLookDue = false
            lookedAt = .now()
            guard !isStopped, followed?.isEmpty != true else { return }
            if sessions.haveMoved(followed, places: last.state.places, around: around) { read() } else { rewatchSessions(last.state) }
        }
    }

    private func later(than last: DispatchTime, by gap: TimeInterval) -> DispatchTime { max(.now() + Self.settle, last + gap) }

    private func reschedule(_ reading: QuestionsReading, now: Date) {
        timer?.cancel()
        timer = nil
        let resets = reading.facts.values.compactMap(\.standing.fullUntil).filter { $0 > now }
        // What was due when the store could not be read is still due, and trying at once does not help.
        let retry = failures == 0 ? nil : now.addingTimeInterval(min(Self.longestRetry, Self.retry * pow(2, Double(failures - 1))))
        guard let next = (resets + [failures == 0 ? reading.state.next : nil, retry].compactMap { $0 }).min() else { return }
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

/// Of several answers given together, those that could not be: by question. The others are given.
struct RefusedAnswers: Error { let byID: [String: Error] }

private extension QuestionSurroundings {
    /// With the projects' folders as sessions name them. It looks at the disk.
    var resolved: QuestionSurroundings {
        var around = self
        around.projects = Dictionary(projects.map { (canonicalPath($0.key), $0.value) }) { first, _ in first }
        return around
    }
}
