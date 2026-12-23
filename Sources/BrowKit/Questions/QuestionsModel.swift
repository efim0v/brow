// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Combine
import Foundation
import GroveAppKit
import GroveCore

/// Everything about the questions of agents that the app shows: the tab with its number, the
/// cards, the canvas, the row in Projects, the notification. One object, so they never disagree.
///
/// It shows what was last read and does at once what the user asks; the reading that follows
/// puts right whatever turned out otherwise. An answer is in the store the moment it is given.
/// What Undo has is time (`Answer.releaseAt`), kept there too: Brow can quit at any point, and
/// the answer goes out.
@MainActor
public final class QuestionsModel: ObservableObject {
    /// Whether there is anything to show at all: agents may ask, or a folder of theirs is
    /// connected. The section is in the switch exactly while this is true.
    @Published public var isOn = false
    /// The open questions of every session, those put off left out.
    @Published public var open: [Question] = []
    /// How many sessions stand still until a question is answered.
    @Published public var standing = 0
    /// The trees the canvas draws.
    @Published public var trees: [WorkTree] = []
    /// What the home lists.
    @Published public internal(set) var home = QuestionsHome()
    /// The sessions that asked, by id.
    @Published public internal(set) var sessions: [String: SessionFacts] = [:]
    /// Answers that can still be taken back.
    @Published public internal(set) var leaving: [LeavingAnswer] = []
    /// Answers that have left and are worth a line.
    @Published public internal(set) var sent: [SentAnswers] = []
    @Published public internal(set) var decided: [DeliveredAnswer] = []
    /// Since when nobody has worked on a tree's source (`WorkTrees.State.unchangedSince`).
    @Published public internal(set) var unchangedSince: [String: Date] = [:]
    @Published public internal(set) var progress: [HarnessStore.Progress] = []
    /// What the tree is made of.
    @Published private(set) var parts = QuestionTree.Parts()
    /// Why the last thing the user asked for was not done.
    @Published public internal(set) var problem: String?
    /// The store has been read at least once.
    @Published public internal(set) var isRead = false
    /// The cards being gone through, in order. Answered ones stay in it: "2 of 3".
    @Published public private(set) var deck: [String] = []

    /// Told after every reading: the notification, the badge.
    var onChange: (() -> Void)?

    /// Where the questions are kept; nil: nowhere.
    let folder: HarnessFolder?
    private var worker: QuestionsWorker!
    private let clock: @Sendable () -> Date
    private var questions: [String: Question] = [:]
    private var drafts: [String: ReplyDraft] = [:]
    private var forms: [String: AnswerFormModel] = [:]
    /// Drafts not in the store yet, and the moment they go there.
    private var unsaved: [String: ReplyDraft] = [:]
    private var saving: DispatchWorkItem?
    /// How many actions were asked for, and the questions they have closed: a reading that does
    /// not have the action in it yet must not bring them back.
    private var actions = 0
    private var closing: [String: Int] = [:]
    /// The session whose cards are in front: its answers wait for each other.
    private var inFront: String?
    private var isStarted = false

    /// How long typing rests before the draft is written.
    static let draftRest: TimeInterval = 0.4
    /// How long quitting waits for the answers.
    static let quitPatience: TimeInterval = 2

    /// Without `folder` it reads nothing: for a view that is only drawn.
    public init(folder: HarnessFolder? = nil, isLive: @escaping (RegisteredSession) -> Bool = SessionRegistry.isLive,
                clock: @escaping @Sendable () -> Date = { Date() }) {
        self.clock = clock
        self.folder = folder
        guard let folder else { return }
        worker = QuestionsWorker(folder: folder, isLive: isLive, clock: clock) { [weak self] reading in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.show(reading) } }
        }
    }

    /// Yellow is for sessions that stand still, and for nothing else.
    var mark: NotchMark { NotchMark(needsYou: standing, quiet: open.count) }

    // MARK: - Looking

    public var surroundings = QuestionSurroundings() {
        didSet {
            guard surroundings != oldValue else { return }
            if surroundings.mayAsk != oldValue.mayAsk { isOn = isWanted }
            if isStarted { worker?.look(around: surroundings) }
        }
    }

    private var hasFolders = false
    private var isWanted: Bool { surroundings.mayAsk || hasFolders || !open.isEmpty || !leaving.isEmpty }

    public func start() {
        isStarted = true
        worker?.look(around: surroundings)
    }

    /// The tab is in front, or not any more.
    func isInView(_ visible: Bool) {
        if !visible { moveOn(to: nil) }
        worker?.look(isWatched: visible)
    }

    func refresh() { worker?.look() }

    func show(_ reading: QuestionsReading) {
        func set<Value: Equatable>(_ path: ReferenceWritableKeyPath<QuestionsModel, Value>, _ value: Value) {
            if self[keyPath: path] != value { self[keyPath: path] = value }
        }
        let now = clock()
        closing = closing.filter { $0.value > reading.actions }
        questions = reading.byID
        drafts = reading.state.drafts.merging(unsaved) { _, mine in mine }
        for (id, form) in forms {
            if let question = questions[id] { form.update(question) } else if closing[id] == nil, !deck.contains(id) { forms[id] = nil }
        }
        set(\.trees, reading.state.trees.trees)
        set(\.parts, reading.parts)
        set(\.unchangedSince, reading.state.trees.unchangedSince)
        set(\.sessions, reading.facts)
        set(\.home, closing.isEmpty ? reading.home : reading.home.without(Set(closing.keys)))
        set(\.standing, home.standing.count)
        set(\.open, reading.state.open.filter { $0.state == .open && closing[$0.id] == nil && ($0.laterUntil ?? .distantPast) <= now })
        set(\.leaving, reading.state.leaving)
        set(\.sent, reading.state.sent)
        set(\.decided, reading.state.decided)
        set(\.progress, reading.state.progress)
        set(\.problem, reading.problem)
        hasFolders = reading.state.hasFolders
        set(\.isOn, isWanted)
        set(\.isRead, true)
        onChange?()
    }

    /// Returns when everything asked for so far is done and shown.
    func caughtUp() async {
        guard let worker else { return }
        await withCheckedContinuation { done in worker.after { DispatchQueue.main.async { done.resume() } } }
    }

    /// For tests: how often it read, and an end without a goodbye.
    var reads: Int { worker?.reads ?? 0 }
    func kill() { worker?.stop() }

    /// The open questions of a session, as its cards go through them.
    func questions(of session: String) -> [String] {
        (home.standing + home.canWait + home.fromClosed).first { $0.id == session }?.questions
            ?? open.filter { $0.session == session }.map(\.id)
    }

    /// What a card in Projects says.
    var questionsBySession: [String: SessionQuestionCount] {
        let counts = Dictionary(grouping: open.compactMap(\.session)) { $0 }.mapValues(\.count)
        return Dictionary(uniqueKeysWithValues: counts.map { id, count in
            (id, SessionQuestionCount(count: count, holdsUp: home.standing.contains { $0.id == id }))
        })
    }

    // MARK: - Cards

    func question(_ id: String) -> Question? {
        questions[id] ?? open.first { $0.id == id } ?? decided.first { $0.question.id == id }?.question
    }

    /// What it is shown under: a session's name, or a tree's title.
    func name(of question: Question) -> String {
        if let session = question.session, let known = sessions[session] { return known.name }
        if case .tree(let folder, let source, _) = question.origin,
           let title = trees.first(where: { $0.folder == folder })?.sources.first(where: { $0.name == source })?.title { return title }
        return question.path.first ?? "A session"
    }

    /// Goes through `ids`, one card after the other. Returns the first that is still open.
    @discardableResult
    func begin(_ ids: [String]) -> String? {
        deck = ids
        // An answered card keeps its form while it slides away; here nothing slides any more.
        forms = forms.filter { isOpen($0.key) }
        return ids.first { question($0) != nil && closing[$0] == nil }
    }

    /// A card opened from somewhere else: its session's others come with it.
    func turned(to id: String?) {
        problem = nil
        if let id, !deck.contains(id) {
            let row = (home.standing + home.canWait + home.fromClosed).first { $0.questions.contains(id) }?.questions
                ?? home.checks.first { $0.questions.contains(id) }?.questions
            deck = row ?? [id]
        }
        moveOn(to: id.flatMap(question)?.groupID)
    }

    /// Questions the user has dealt with and the last reading still calls open.
    var onTheirWay: Set<String> { Set(closing.keys) }

    private func isOpen(_ id: String) -> Bool { questions[id]?.state == .open && closing[id] == nil }

    /// The card after `id`, or before it; nil at the end. Only those still open.
    func neighbour(of id: String, _ step: Int) -> String? {
        guard let index = deck.firstIndex(of: id) else { return nil }
        let rest = step > 0 ? Array(deck[(index + 1)...]) : deck[..<index].reversed()
        return rest.first(where: isOpen)
    }

    /// The next card once `id` is answered: what follows, else what was left out before it.
    func next(after id: String) -> String? {
        neighbour(of: id, 1) ?? deck.first { $0 != id && isOpen($0) }
    }

    /// "1 of 3".
    func place(of id: String) -> (number: Int, of: Int)? { deck.firstIndex(of: id).map { ($0 + 1, deck.count) } }

    /// The form of a question: one, however often its card is drawn again. `onReply` runs once
    /// the answer is on its way.
    func form(for question: Question, onReply: @escaping (Question) -> Void) -> AnswerFormModel {
        if let form = forms[question.id] { return form }
        let id = question.id
        let taken = decided.first { $0.question.id == id }.map {
            AnswerFormModel.Taken(at: $0.answer.givenAt, words: $0.answer.words.map(\.answer).joined(separator: "; "))
        }
        let form = AnswerFormModel(question: question, draft: drafts[id], taken: taken, onDraft: { [weak self] in self?.keep($0, for: id) }) { [weak self] reply in
            guard let self, let question = self.forms[id]?.question else { return }
            self.answer(question, with: reply)
            onReply(question)
        }
        forms[id] = form
        return form
    }

    /// Half an answer: kept, and never sent.
    private func keep(_ draft: ReplyDraft, for id: String) {
        drafts[id] = draft
        unsaved[id] = draft
        saving?.cancel()
        let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.saveDrafts() } }
        saving = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.draftRest, execute: work)
    }

    private func saveDrafts() {
        guard let save = takeUnsaved() else { return }
        act(save)
    }

    private func takeUnsaved() -> (@Sendable (QuestionDesk, Date) throws -> Void)? {
        saving?.cancel()
        saving = nil
        let now = unsaved.compactMap { id, draft in question(id).map { ($0, draft) } }
        unsaved = [:]
        guard !now.isEmpty else { return nil }
        return { desk, date in for (question, draft) in now { try desk.keep(draft, for: question, now: date) } }
    }

    // MARK: - Answers

    /// The one way every action takes: an answer, a "later", a session named.
    private func act(closing ids: [String] = [], _ action: @escaping @Sendable (QuestionDesk, Date) throws -> Void) {
        problem = nil
        actions += 1
        for id in ids { closing[id] = actions }
        if !ids.isEmpty {
            let gone = Set(ids)
            open.removeAll { gone.contains($0.id) }
            home = home.without(gone)
            standing = home.standing.count
        }
        worker?.act(action)
    }

    /// The user's answer. It is stored now. While other questions of the same session are in
    /// front of him it waits for them; otherwise it can be undone for ten seconds.
    func answer(_ question: Question, with reply: Reply) {
        let draft = drafts[question.id]
        unsaved[question.id] = nil
        drafts[question.id] = nil
        let pause = inFront == question.groupID && deck.contains { $0 != question.id && isOpen($0) && self.question($0)?.groupID == inFront }
            ? QuestionDesk.inHand : HarnessStore.pause
        act(closing: [question.id]) { desk, now in
            // Should the answer be refused, the words are not lost.
            if let draft { try desk.keep(draft, for: question, now: now) }
            try desk.answer(question, with: reply, pause: pause, now: now)
        }
    }

    /// Accepts what Claude suggests to each of them.
    func acceptAdvice(_ ids: [String]) {
        let taken = ids.compactMap(question).filter(\.canBeAcceptedAsAdvised)
        act(closing: taken.map(\.id)) { desk, now in
            var refused: Error?
            // One that changed meanwhile does not keep the others back.
            for question in taken { do { try desk.answer(question, with: .advised(for: question), now: now) } catch { refused = error } }
            if let refused { throw refused }
        }
        for question in taken { forms[question.id] = nil }
    }

    /// The user turns to another session's questions, or away: what he has answered goes, in
    /// ten seconds.
    private func moveOn(to group: String?) {
        guard let old = inFront, old != group else { inFront = group; return }
        inFront = group
        saveDrafts()
        let hold = HarnessStore.pause
        letGo(old) { $0.addingTimeInterval(hold) }
    }

    /// The answers to one session, or all: now.
    func sendNow(_ group: String? = nil) { letGo(group, force: true) { $0 } }

    private func letGo(_ group: String?, force: Bool = false, at time: @escaping @Sendable (Date) -> Date) {
        act { desk, now in
            let due = time(now)
            let state = try desk.read(now: now)
            // An answer that goes sooner anyway keeps its time.
            guard state.leaving.contains(where: { (group == nil || $0.question.groupID == group) && (force || $0.releaseAt > due) }) else { return }
            try desk.letGo(group, at: due, now: now)
        }
    }

    /// Takes back the answers to one session that have not left. Its questions are open again,
    /// each with its answer as a draft; returns the first.
    func undo(_ group: String) async -> String? {
        let own = leaving.filter { $0.question.groupID == group }.map(\.question)
        guard !own.isEmpty else { return nil }
        for question in own { forms[question.id] = nil }
        act { desk, now in for question in own { _ = try desk.undo(question, now: now) } }
        await caughtUp()
        return own.map(\.id).first(where: isOpen)
    }

    /// Not an answer: the agent is not told.
    func putOff(_ ids: [String], until date: Date) {
        act(closing: ids) { desk, now in try desk.store.putOff(ids, until: date, now: now) }
    }

    func fine(_ ids: [String]) {
        let gone = Set(ids)
        decided.removeAll { gone.contains($0.question.id) }
        act { desk, now in for id in ids { try desk.store.fine(id, now: now) } }
    }

    /// Deletes the open questions of a closed session.
    func clear(_ row: QuestionsHome.Row) {
        act(closing: row.questions) { desk, _ in try desk.store.clear(session: row.id) }
    }

    /// Which session keeps a tree's source.
    func assign(_ source: QuestionsHome.Keeperless, to session: String) {
        act { desk, _ in try desk.trees.assign(source.source, in: source.folder, to: session) }
    }

    // MARK: - Closing and quitting

    private(set) var isPanelOpen = false

    func panelChanged(open: Bool) {
        guard open != isPanelOpen else { return }
        isPanelOpen = open
        if !open { panelClosed() }
        onChange?()
    }

    /// The panel closed: answers get a minute, because a click elsewhere closes it too.
    func panelClosed() {
        inFront = nil
        saveDrafts()
        guard !leaving.isEmpty || !closing.isEmpty else { return }
        act { desk, now in try desk.letGo(at: now.addingTimeInterval(HarnessStore.pauseWhenClosed), now: now) }
    }

    /// Brow quits: what was answered goes now, since a tree's file is written by nobody else. If
    /// even that does not happen, the time is in the store, and the next start writes it.
    public func finish() {
        let save = takeUnsaved()
        worker?.finish(timeout: Self.quitPatience) { desk, now in
            try? save?(desk, now)
            try desk.letGo(at: now, now: now)
        }
    }
}

extension QuestionsHome {
    /// Without the questions just answered, before the store has said so.
    func without(_ ids: Set<String>) -> QuestionsHome {
        func rest(_ questions: [String]) -> [String] { questions.filter { !ids.contains($0) } }
        func rows(_ rows: [Row]) -> [Row] {
            rows.compactMap { row in
                let left = rest(row.questions)
                guard !left.isEmpty else { return nil }
                guard left != row.questions else { return row }
                return Row(id: row.id, name: row.name, project: row.project, questions: left,
                           minutes: max(1, row.minutes * left.count / row.questions.count), state: row.state, works: row.works,
                           since: row.since, fullUntil: row.fullUntil, isTrees: row.isTrees)
            }
        }
        var home = self
        home.standing = rows(standing)
        home.canWait = rows(canWait)
        home.fromClosed = rows(fromClosed)
        home.checks = checks.compactMap { check in
            let left = rest(check.questions)
            return left.isEmpty ? nil : Checks(build: check.build, questions: left, minutes: max(1, check.minutes * left.count / check.questions.count))
        }
        home.reviews = reviews.compactMap { review in
            let left = rest(review.questions)
            return left.count > 1 ? Review(id: review.id, name: review.name, questions: left, own: rest(review.own)) : nil
        }
        home.all = rest(all)
        home.standingMinutes = home.standing.reduce(0) { $0 + $1.minutes }
        return home
    }
}
