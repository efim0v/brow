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
    /// Why the last thing the user asked for was not done, or why there is nothing newer to show.
    @Published public internal(set) var problem: String?
    /// Answers that did not go where the user believes they went. Each stays until the user has
    /// looked at its question again or put the line away: whatever else succeeds says nothing about it.
    @Published private(set) var troubles: [QuestionTrouble] = []
    /// What the user has ticked of the suggestions, by the review's id.
    @Published private(set) var reviews: [String: ReviewChoice] = [:]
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
    /// Drafts not in the store yet, each with the question it was written to, and the moment they go there.
    private var unsaved: [String: (question: Question, draft: ReplyDraft)] = [:]
    private var saving: DispatchWorkItem?
    /// How many actions were asked for, and the questions they have closed: a reading that does
    /// not have the action in it yet must not bring them back.
    private var actions = 0
    private var closing: [String: Int] = [:]
    /// The session whose cards are in front: its answers wait for each other.
    private var inFront: String?
    /// Answers that are out and are to be others: the question of each can be answered once more.
    private var given: [String: (question: Question, taken: AnswerFormModel.Taken, reply: Reply?)] = [:]
    private var failed: String?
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

    /// The tab is in front, on the card of `id` or on another page; or not any more.
    func isInView(_ visible: Bool, at id: String? = nil) {
        moveOn(to: visible ? id.flatMap(question)?.groupID : nil)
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
        drafts = reading.state.drafts.merging(unsaved.mapValues(\.draft)) { _, mine in mine }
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
        if let words = reading.failed { failed = words }
        set(\.problem, reading.problem ?? failed)
        for (id, words) in reading.refused {
            guard let question = question(id) ?? forms[id]?.question else { continue }
            say(QuestionTrouble(id: id, text: "Your answer to “\(Self.short(question.title))” did not go out. \(words)", action: isOpen(id) ? "Look again" : nil))
        }
        for id in reviews.keys where reviewed(id).isEmpty { reviews[id] = nil }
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
    func hasUnsaved(_ id: String) -> Bool { unsaved[id] != nil }

    /// The open questions of a session, as its cards go through them.
    func questions(of session: String) -> [String] {
        let row = (home.standing + home.canWait + home.fromClosed).first { $0.id == session }?.questions ?? []
        return row + open.filter { $0.session == session && !row.contains($0.id) }.map(\.id)
    }

    /// What a card in Projects says.
    var questionsBySession: [String: SessionQuestionCount] {
        Dictionary(uniqueKeysWithValues: Set(open.compactMap(\.session)).map { id in
            (id, SessionQuestionCount(count: questions(of: id).count, holdsUp: home.standing.contains { $0.id == id }))
        })
    }

    // MARK: - Cards

    func question(_ id: String) -> Question? {
        questions[id] ?? open.first { $0.id == id } ?? decided.first { $0.question.id == id }?.question ?? given[id]?.question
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
        failed = nil
        problem = nil
        if let id { forget(id) }
        if let id, !deck.contains(id) {
            let row = (home.standing + home.canWait + home.fromClosed).first { $0.questions.contains(id) }?.questions
                ?? home.checks.first { $0.questions.contains(id) }?.questions
            deck = row ?? [id]
        }
        moveOn(to: id.flatMap(question)?.groupID)
    }

    /// Questions the user has dealt with and the last reading still calls open.
    var onTheirWay: Set<String> { Set(closing.keys) }

    func isOpen(_ id: String) -> Bool { questions[id]?.state == .open && closing[id] == nil }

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
        var taken = decided.first { $0.question.id == id }.map {
            AnswerFormModel.Taken(at: $0.answer.givenAt, words: $0.answer.words.map(\.answer).joined(separator: "; "))
        }
        var draft = drafts[id]
        if let out = given[id], questions[id] == nil {
            taken = out.taken
            draft = draft ?? out.reply.map(ReplyDraft.init)
        }
        let form = AnswerFormModel(question: question, draft: draft, taken: taken, onDraft: { [weak self] in self?.keep($0, for: id) }) { [weak self] reply in
            // Once: a second ↩ comes while the answered card is still there.
            guard let self, self.closing[id] == nil, let question = self.forms[id]?.question else { return }
            self.answer(question, with: reply)
            onReply(question)
        }
        forms[id] = form
        return form
    }

    /// Half an answer: kept, and never sent.
    private func keep(_ draft: ReplyDraft, for id: String) {
        // An answered card still slides away: what is typed into it now is meant for the next one.
        guard closing[id] == nil, let question = forms[id]?.question ?? question(id) else { return }
        drafts[id] = draft
        unsaved[id] = (question, draft)
        saving?.cancel()
        let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.saveDrafts() } }
        saving = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.draftRest, execute: work)
    }

    private func saveDrafts() {
        guard let save = takeUnsaved() else { return }
        act(byItself: true, save)
    }

    private func takeUnsaved() -> (@Sendable (QuestionDesk, Date) throws -> Void)? {
        saving?.cancel()
        saving = nil
        let now = Array(unsaved.values)
        unsaved = [:]
        guard !now.isEmpty else { return nil }
        return { desk, date in for (question, draft) in now { try desk.keep(draft, for: question, now: date) } }
    }

    // MARK: - Answers

    /// The one way every action takes: an answer, a "later", a session named. `answering`: should it
    /// fail, each question says so on a line of its own. `byItself`: the user did not ask for it, so
    /// it ends nothing they have not read yet.
    private func act(closing ids: [String] = [], answering: Bool = false, byItself: Bool = false, _ action: @escaping @Sendable (QuestionDesk, Date) throws -> Void) {
        if !byItself {
            failed = nil
            problem = nil
        }
        for id in ids { forget(id) }
        actions += 1
        for id in ids { closing[id] = actions }
        if !ids.isEmpty {
            let gone = Set(ids)
            open.removeAll { gone.contains($0.id) }
            home = home.without(gone)
            standing = home.standing.count
        }
        worker?.act(about: answering ? ids : [], action)
    }

    /// A title inside a line that has more to say than the title.
    private static func short(_ title: String) -> String { title.count > 50 ? title.prefix(48).trimmingCharacters(in: .whitespaces) + "…" : title }

    private func say(_ trouble: QuestionTrouble) { troubles = troubles.filter { $0.id != trouble.id } + [trouble] }

    /// The user has read what became of their answer.
    func forget(_ id: String) { if troubles.contains(where: { $0.id == id }) { troubles.removeAll { $0.id == id } } }

    /// The user's answer. It is stored now. While other questions of the same session are in
    /// front of him it waits for them; otherwise it can be undone for ten seconds.
    func answer(_ question: Question, with reply: Reply) {
        let draft = drafts[question.id]
        unsaved[question.id] = nil
        drafts[question.id] = nil
        given[question.id] = nil
        let pause = inFront == question.groupID && deck.contains { $0 != question.id && isOpen($0) && self.question($0)?.groupID == inFront }
            ? QuestionDesk.inHand : HarnessStore.pause
        act(closing: [question.id], answering: true) { desk, now in
            // Should the answer be refused, the words are not lost.
            if let draft { try desk.keep(draft, for: question, now: now) }
            try desk.answer(question, with: reply, pause: pause, now: now)
        }
    }

    /// Accepts what Claude suggests to each of them.
    func acceptAdvice(_ ids: [String]) {
        let taken = ids.compactMap(question).filter(\.canBeAcceptedAsAdvised)
        act(closing: taken.map(\.id), answering: true) { desk, now in
            var refused: [String: Error] = [:]
            // One that changed meanwhile does not keep the others back.
            for question in taken { do { try desk.answer(question, with: .advised(for: question), now: now) } catch { refused[question.id] = error } }
            if !refused.isEmpty { throw RefusedAnswers(byID: refused) }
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
        letGo(old, byItself: true) { $0.addingTimeInterval(hold) }
    }

    /// The answers to one session, or all: now.
    func sendNow(_ group: String? = nil) { letGo(group, force: true) { $0 } }

    private func letGo(_ group: String?, force: Bool = false, byItself: Bool = false, at time: @escaping @Sendable (Date) -> Date) {
        act(byItself: byItself) { desk, now in
            let due = time(now)
            let state = try desk.read(now: now)
            // An answer that goes sooner anyway keeps its time.
            guard state.leaving.contains(where: { (group == nil || $0.question.groupID == group) && (force || $0.releaseAt > due) }) else { return }
            try desk.letGo(group, at: due, now: now)
        }
    }

    /// Takes back the answers to one session that have not left. Its questions are open again,
    /// each with its answer as a draft; returns the first. One that has just left is said so.
    func undo(_ group: String) async -> String? {
        let own = leaving.filter { $0.question.groupID == group }
        guard !own.isEmpty else { return nil }
        let back = Undone()
        act { desk, now in for answer in own where try desk.undo(answer.question, now: now) { back.ids.insert(answer.question.id) } }
        await caughtUp()
        // It failed: the line above says why, and nothing is known about the answers.
        guard failed == nil else { return nil }
        for answer in own {
            let id = answer.question.id
            forms[id] = nil
            guard !back.ids.contains(id) else { continue }
            given[id] = (answer.question, .init(at: answer.releaseAt, words: answer.words, isYours: true), answer.reply)
            say(QuestionTrouble(id: id, text: "Too late: \(name(of: answer.question)) has your answer to “\(Self.short(answer.question.title))”.", action: "Correct it"))
        }
        return own.map(\.question.id).first(where: isOpen)
    }

    /// The answer to a question of the tree is to be another one, whether it was given here or on the
    /// tree's own page: its form opens once more, with the answer in it.
    func change(_ question: Question, _ answer: LeafAnswer) {
        let id = question.id
        guard questions[id] == nil, closing[id] == nil else { return }
        // Only Brow's own can be answered by nobody: then there is no reply.
        let isYours = answer.reply != nil || question.origin != .brow
        given[id] = (question, .init(at: nil, words: answer.words.map(\.answer).joined(separator: "; "), isYours: isYours), answer.reply)
        forms[id] = nil
        // What is gone through keeps its form while the store is read.
        if !deck.contains(id) { deck = [id] }
    }

    /// Written on the store's queue, read after it has caught up.
    private final class Undone: @unchecked Sendable { var ids: Set<String> = [] }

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

    // MARK: - Connected folders

    /// Connects a folder of published trees. Returns what speaks against it: that is for whoever asked,
    /// in Settings, and not for the tab.
    func connect(_ path: String) async -> String? { await changeFolders { try $0.trees.connect(path) } }
    func disconnect(_ folder: String) async -> String? { await changeFolders { try $0.trees.disconnect(folder) } }

    private func changeFolders(_ change: @escaping @Sendable (QuestionDesk) throws -> Void) async -> String? {
        act { desk, _ in try change(desk) }
        await caughtUp()
        guard let why = failed else { return nil }
        failed = nil
        if problem == why { problem = nil }
        return why
    }

    // MARK: - Suggestions to take together

    /// The review is opened: everything it offers now is ticked. What comes later is not, and what
    /// the user has unticked stays so however often the page is made again.
    func beginReview(_ id: String) {
        guard reviews[id] == nil, let review = home.reviews.first(where: { $0.id == id }) else { return }
        let offered = Dictionary(review.questions.compactMap(question).map { ($0.id, $0.revision) }) { first, _ in first }
        reviews[id] = ReviewChoice(name: review.name, order: review.questions, offered: offered, taken: offered)
    }

    /// What there is left to say yes to in it, down to the last one: `home` lists a review from two on.
    func reviewed(_ id: String) -> [Question] {
        let now = home.reviews.first { $0.id == id }?.questions ?? []
        let rest = (reviews[id]?.order ?? []).filter { !now.contains($0) }
        return now.compactMap(question) + rest.filter(isOpen).compactMap(question).filter(\.canBeAcceptedAsAdvised)
    }

    func tick(_ question: Question, in id: String) {
        guard var choice = reviews[id] else { return }
        choice.taken[question.id] = choice.takes(question) ? nil : question.revision
        reviews[id] = choice
    }

    /// Accepts what is ticked.
    func acceptReview(_ id: String) {
        guard let choice = reviews[id] else { return }
        let taken = reviewed(id).filter(choice.takes).map(\.id)
        guard !taken.isEmpty else { return }
        reviews[id] = nil
        acceptAdvice(taken)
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
        act(byItself: true) { desk, now in try desk.letGo(at: now.addingTimeInterval(HarnessStore.pauseWhenClosed), now: now) }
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

/// An answer that is not where the user believes it is, in one line.
struct QuestionTrouble: Equatable, Identifiable {
    /// The question.
    let id: String
    let text: String
    /// What opens it; nil when nothing can be done about it.
    let action: String?
}

/// What the user has made of one review so far.
struct ReviewChoice: Equatable {
    let name: String
    let order: [String]
    /// What it offered when it was opened, and what is ticked: by id, with the revision that was read.
    let offered: [String: String]
    var taken: [String: String]

    func takes(_ question: Question) -> Bool { taken[question.id] == question.revision }
    /// It came, or was rewritten, while the page was there.
    func isNew(_ question: Question) -> Bool { offered[question.id] != question.revision && !takes(question) }
}

private extension LeavingAnswer {
    var words: String {
        guard case .picks(let picks) = reply.verdict else { return reply.verdict.plain }
        return zip(question.parts, picks).compactMap { part, pick in
            switch pick {
            case .option(let key): return part.options.first { $0.key == key }?.text
            case .text(let text): return text
            case .advised: return part.adviceText ?? question.advice
            }
        }.joined(separator: "; ")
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
