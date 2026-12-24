// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import AppKit
import GroveCore
import SwiftUI

/// The account queues of the sessions and the moves between accounts: what the strip on a
/// card, the queue's editor, the launch form and the host's notices share. Files and processes
/// are read off the main actor; what is on screen is what was last known.
@MainActor
public final class SessionQueues: ObservableObject {
    /// Every queue there is, by the session its conversation goes on as.
    @Published public private(set) var queues: [String: AccountQueue] = [:]
    /// Moves since the launch, by the card each belongs to (`SessionMove.card`).
    @Published public private(set) var moves: [String: SessionMove] = [:]
    /// Each account's limits as the host last read them, by its name in Grove's config.
    @Published public private(set) var limits: [String: AccountLimits] = [:]
    /// What stands in an account's way in a folder, by the place, then the account's name.
    /// A place that is not here has not been looked at.
    @Published public internal(set) var obstacles: [Place: [String: AccountReadiness.Obstacle]] = [:]
    /// Without permission prompts Claude Code asks other questions.
    public struct Place: Hashable {
        let folder: String
        let skipsPermissions: Bool
    }
    /// What the user has to know of the installed Claude Code before a session is moved; nil when
    /// it takes everything along.
    @Published public private(set) var alarm: String?
    /// Sessions that are being opened again as themselves.
    var reopening: Set<String> = []

    /// nil — a render, a test, an engine without one — keeps the queues in memory only.
    public var store: (any QueueStoring)? { didSet { reload() } }
    /// nil: sessions cannot be moved here, and nothing offers it.
    public var mover: (any SessionMoving)?
    /// Wraps the command that starts a session in the supervisor (`SupervisorTool`). Reads files.
    public var supervise: (@Sendable (String) throws -> String)?
    /// Told once a session has its first queue: the host may have to ask for something, like
    /// leave to notify.
    public var onFirstQueue: (() -> Void)?
    /// Whether macOS shows no notices of Brow.
    public var noticesAreOff: (() async -> Bool)?
    /// Then only a session's card says that its account is full, and the page of its queue says that.
    @Published private(set) var isSilent = false
    func askAboutNotices() async {
        let isSilent = await noticesAreOff?() ?? false
        if isSilent != self.isSilent { self.isSilent = isSilent }
    }
    /// Says a step of a move aloud, where VoiceOver runs: its card may not have the focus.
    var announce: (String) -> Void = { AccessibilityNotification.Announcement($0).post() }
    var now: () -> Date = { Date() }
    /// What would stop a start of Claude Code in a folder first.
    var readiness: @Sendable (_ configDir: String, _ folder: String, _ skipsPermissions: Bool, _ home: String) -> AccountReadiness.Obstacle? = {
        let obstacles = AccountReadiness.of(configDir: $0, folder: $1, skipsPermissions: $2, home: $3).obstacles
        return obstacles.first { !$0.isAsked } ?? obstacles.first
    }
    /// What a session has under way that would end with it.
    var work: @Sendable (_ session: String, _ cwd: String, _ configDirs: [String], _ pid: Int32) -> StoppedWork = StoppedWork.read
    /// How long the light stands on the account a session has come to, before the names change
    /// places. Nobody waits for it while the panel is closed.
    var arrival: TimeInterval?
    /// Has the lists read again once a move is over; a test has no sessions on disk.
    var readLists: (AppState) async -> Void = { await $0.refreshSessionIndex() }

    private(set) weak var state: AppState?
    /// The card a session made by a move is shown on.
    private var cards: [String: String] = [:]
    /// Where the conversations Brow has moved go on, by card: whatever the next move of one does.
    private var trails: [String: Trail] = [:]
    private struct Trail {
        /// The session it goes on as, and the one it was before.
        var session: String
        var previous: String
        var account: String
        var at: Date
    }
    /// Changes on their way to the disk; a reading taken meanwhile is older than what is shown.
    private var saves = 0
    /// The queues on disk have been read since the launch.
    @Published public private(set) var isRead = false

    init(state: AppState) { self.state = state }

    // MARK: - Reading

    /// Reads the queues again: the command-line tool, and a move, change them as well.
    public func reload() {
        guard let store else { return }
        let before = saves, last = pendingSave
        Task {
            await last?.value
            let read = await Task.detached(priority: .utility) { store.all() }.value
            // Changed again meanwhile: that change is newer than what was read.
            guard saves == before else { return reload() }
            if read != queues { queues = read }
            if !isRead { isRead = true }
        }
    }

    /// The panel opens, or a while has passed: what others may have changed is read again.
    public func refresh() {
        reload()
        Task { await recover() }
        guard let state else { return }
        // Whoever has a queue may have to move while the panel is closed.
        if !queues.isEmpty { rehearse() }
        // Where a session needs another account now; the other folders are looked at when somebody asks.
        for folder in Set(state.liveRefs.filter { isFull($0.accountName, for: state.models(of: $0.sessionId)) }.map(\.cwd)) { readObstacles(in: folder, skipsPermissions: state.effectiveSkipPermissions(cwd: folder)) }
    }

    /// Asks the engine about the installed Claude Code. It tries out one it has not seen, and
    /// answers at once for any other, so whoever opens the panel may ask each time.
    @discardableResult
    public func rehearse() -> Task<Void, Never>? {
        guard let mover, let state, state.config.accounts.count > 1 else { return nil }
        if let asking { return asking }
        let task = Task {
            let found = await Task.detached(priority: .utility) { await mover.alarm() }.value
            asking = nil
            if alarm != found { alarm = found }
        }
        asking = task
        return task
    }
    private var asking: Task<Void, Never>?

    /// Takes the host's limits as they are now.
    public func refreshLimits() {
        guard let state else { return }
        let accounts = state.accounts.map(\.config)
        let read = Dictionary(accounts.compactMap { account in state.limits(for: account).map { (account.name, $0) } }) { first, _ in first }
        if read != limits { limits = read }
    }

    /// Looks whether each account could start in the folder at once.
    func readObstacles(in folder: String, skipsPermissions: Bool) {
        Task { await lookForObstacles(in: folder, skipsPermissions: skipsPermissions) }
    }

    func lookForObstacles(in folder: String, skipsPermissions: Bool) async {
        guard let state else { return }
        let accounts = state.config.accounts
        let home = state.folders.home, readiness = readiness
        let place = Place(folder: folder, skipsPermissions: skipsPermissions)
        looking.insert(place)
        let read = await Task.detached(priority: .userInitiated) {
            accounts.reduce(into: [String: AccountReadiness.Obstacle]()) { found, account in
                found[account.name] = readiness(account.configDir, folder, skipsPermissions, home)
            }
        }.value
        looking.remove(place)
        if obstacles[place] != read { obstacles[place] = read }
    }
    /// Reads what stands in the accounts' way in a folder nobody has looked at yet.
    public func lookOnce(in folder: String) {
        guard mover != nil, obstacles[place(folder)] == nil, !looking.contains(place(folder)) else { return }
        readObstacles(in: folder, skipsPermissions: place(folder).skipsPermissions)
    }
    /// Places that are being looked at.
    private var looking: Set<Place> = []
    /// The folder with the permissions its project has. Which project that is has to be looked up
    /// on the disk, and a list asks for each account of each card: kept until the projects change.
    public func place(_ folder: String) -> Place {
        let projects = state?.config.projects ?? []
        if keptPlaces.projects != projects { keptPlaces = (projects, [:]) }
        if let place = keptPlaces.found[folder] { return place }
        let place = Place(folder: folder, skipsPermissions: state?.effectiveSkipPermissions(cwd: folder) ?? false)
        keptPlaces.found[folder] = place
        return place
    }
    private var keptPlaces: (projects: [ProjectConfig], found: [String: Place]) = ([], [:])

    // MARK: - A session's queue

    /// The session a page opened on `id` is about by now.
    public func current(of id: String) -> String { trails[card(of: id)]?.session ?? id }

    /// The card a session is shown on: its own, or the one of the session it was moved from.
    func card(of session: String) -> String { cards[session] ?? session }

    /// Made anew only when the accounts have changed.
    var names: QueueNames {
        let accounts = state?.config.accounts ?? []
        if let keptNames, keptNames.accounts == accounts { return keptNames }
        let names = QueueNames(accounts: accounts)
        keptNames = names
        return names
    }
    private var keptNames: QueueNames?

    public func order(of session: String, runningAs account: String?) -> QueueOrder { names.order(queues[keeper(of: session)], current: account) }

    /// The session its queue stands under. The engine takes the queue along before the copy is up,
    /// while the card is still the old session's.
    private func keeper(of session: String) -> String {
        guard queues[session] == nil, let copy = moveUnderWay(of: session)?.newSession, queues[copy] != nil else { return session }
        return copy
    }

    /// Keeps the order as the session's queue; one account alone is none.
    public func save(_ order: QueueOrder, for session: String) { edit(.set(order), of: session, runningAs: order.current) }

    /// Shown at once, and made on the queue as it is on disk by then.
    func edit(_ edit: QueueEdit, of session: String, runningAs account: String?) {
        let names = names, shown = keeper(of: session), copy = moveUnderWay(of: session)?.newSession
        let queue = names.changed(queues[shown], by: edit, runningAs: account)
        guard queue != queues[shown] else { return }
        let isFirst = queues.isEmpty
        queues[shown] = queue
        if isFirst, queue != nil { onFirstQueue?() }
        guard let store else { return }
        saves += 1
        let number = saves, previous = pendingSave
        pendingSave = Task { [weak self] in
            await previous?.value
            let result = await Task.detached(priority: .userInitiated) {
                Result {
                    // The engine may have taken it along since it was read.
                    let kept = copy.flatMap { store.all()[$0] == nil ? nil : $0 } ?? session
                    return try store.change(kept) { names.changed($0, by: edit, runningAs: account) }
                }
            }.value
            guard let self else { return }
            switch result {
            case .success(let kept): if saves == number, queues[shown] != kept { queues[shown] = kept }
            case .failure(let error):
                state?.actionError = "The account queue was not saved: \(error)"
                reload()
            }
        }
    }
    /// One after another, in the order they were made.
    private(set) var pendingSave: Task<Void, Never>?

    // MARK: - Changing it, from the editor

    /// The row of the editor the keys are at: an account's name, or `QueueListRow.credits`.
    @Published var focus: String?

    /// A click on a row, or ↩ on the one in focus.
    func toggle(_ row: String, in ref: SessionRef) {
        edit(row == QueueListRow.credits ? .toggleCredits : .toggle(row), of: ref.sessionId, runningAs: ref.accountName)
    }

    func shift(_ account: String, by step: Int, in ref: SessionRef) {
        guard let index = order(of: ref.sessionId, runningAs: ref.accountName).accounts.firstIndex(of: account) else { return }
        edit(.move(account, to: index + step), of: ref.sessionId, runningAs: ref.accountName)
    }

    /// ↑ and ↓ in a list of accounts: the editor's, which always ends on the credits, or the form's.
    func moveFocus(by step: Int, in order: QueueOrder, showsCredits: Bool = true) {
        guard let state else { return }
        let credits = showsCredits ? [QueueListRow.credits] : []
        let unused = state.accounts.map(\.config.name).filter { !order.accounts.contains($0) }
        let rows = order.endsOnCredits ? order.accounts + credits + unused : order.accounts + unused + credits
        guard let index = focus.flatMap({ rows.firstIndex(of: $0) }) else {
            focus = step > 0 ? rows.first : rows.last
            return
        }
        focus = rows[min(max(index + step, 0), rows.count - 1)]
    }

    /// The launch form shows the step on credits only of a queue that has it: it is added in the editor.
    func showsCredits(in request: LaunchRequest) -> Bool {
        request.sessionId.map { order(of: $0, runningAs: nil).endsOnCredits } ?? false
    }

    func name(ofFolder folder: String) -> String? { names.name(ofFolder: folder) }

    // MARK: - How the accounts stand

    /// `session` nil: one that is not started yet. `skipsPermissions` nil: as its project has it.
    /// `opensTerminal`: it is about to open in a terminal of its own, where a question of Claude
    /// Code's can be answered.
    func standing(of account: WorkspacesAccount, for session: String?, runningAs current: String?, folder: String,
                  models: Set<ModelFamily>, skipsPermissions: Bool? = nil, opensTerminal: Bool = false) -> AccountStanding {
        let isCurrent = account.config.name == current
        let place = skipsPermissions.map { Place(folder: folder, skipsPermissions: $0) } ?? place(folder)
        return AccountStanding.of(limits: limits[account.config.name] ?? state?.limits(for: account.config),
                                  isSignedOut: state?.isSignedOut(account.config) ?? false,
                                  // It runs there: whatever was asked has been answered.
                                  obstacle: isCurrent ? nil : obstacles[place]?[account.config.name], opensTerminal: opensTerminal,
                                  models: models, others: others(on: account.config, besides: session), now: now())
    }

    /// The other running sessions that use an account: a closed one spends nothing.
    func others(on account: AccountConfig, besides session: String?) -> AccountStanding.Others {
        guard let state else { return .init() }
        let names = names
        var others = AccountStanding.Others()
        var seen: Set<String> = []
        for process in state.liveSessions where !process.isAutomated && !process.sessionId.isEmpty
            && process.sessionId != session && seen.insert(process.sessionId).inserted {
            if process.accountName == account.name { others.running += 1 }
            else if queues[process.sessionId]?.accounts.contains(where: { names.name(ofFolder: $0) == account.name }) == true { others.queued += 1 }
        }
        return others
    }

    /// How every account stands with its limits. `folder`: without the ones where Claude Code
    /// would stop at a question first.
    func readings(in folder: String? = nil, besides current: String? = nil) -> [String: AccountQueue.Reading] {
        guard let state else { return [:] }
        let blocked = folder.flatMap { obstacles[place($0)] } ?? [:]
        return state.accounts.reduce(into: [:]) { readings, account in
            let name = account.config.name, isSignedOut = state.isSignedOut(account.config)
            guard name == current || blocked[name] == nil else { return }
            guard let reading = (limits[name] ?? state.limits(for: account.config))?
                .reading(isSignedOut: isSignedOut, credits: state.credits(for: account.config))
                ?? (isSignedOut ? AccountQueue.Reading(isSignedIn: false, windows: []) : nil) else { return }
            for dir in account.config.allConfigDirs { readings[AccountQueue.key(dir)] = reading }
        }
    }

    /// The accounts of `order` whose usage credits are on before the queue comes to its end.
    func spendsEarly(_ order: QueueOrder) -> [String] {
        AccountQueue(names.folders(order.accounts), endsOnCredits: order.endsOnCredits).spendsCreditsEarly(readings()).compactMap(name(ofFolder:))
    }

    /// What there is to say about a session's accounts now, in Grove's names. The card, the
    /// notice and the click on it all ask here.
    public func advice(for ref: SessionRef) -> QueueAdvice {
        guard let state else { return .none }
        return advice(for: ref, models: state.models(of: ref.sessionId))
    }

    func advice(for ref: SessionRef, models: Set<ModelFamily>) -> QueueAdvice {
        guard ref.isLive, mover != nil, let state, let current = state.config.accounts.first(where: { $0.name == ref.accountName }),
              // Every card asks at every change; hardly one has a full account.
              isFull(ref.accountName, for: models) else { return .none }
        let readings = readings(in: ref.cwd, besides: ref.accountName)
        // Nothing is offered before it is known whether Claude Code would start there.
        guard obstacles[place(ref.cwd)] != nil else {
            lookOnce(in: ref.cwd)
            return .none
        }
        return QueueAdvice.of(queue: queues[ref.sessionId], offered: state.accounts.map(\.config.configDir),
                              current: current.configDir, isLive: true, readings: readings, models: models, now: now())
            .named(name(ofFolder:))
    }

    private func isFull(_ account: String, for models: Set<ModelFamily>) -> Bool {
        let known = limits[account] ?? state?.config.accounts.first { $0.name == account }.flatMap { state?.limits(for: $0) }
        return known?.reading(isSignedOut: false, credits: nil).isFull(for: models, now: now()) ?? false
    }

    /// "Work is at 97% of its week.": the number its card shows.
    public func says(of ref: SessionRef) -> String? {
        guard let state, let own = state.workspacesAccount(named: ref.accountName) else { return nil }
        return standing(of: own, for: ref.sessionId, runningAs: ref.accountName, folder: ref.cwd, models: state.models(of: ref.sessionId)).says(own.name)
    }

    /// The queues and an engine are there: a click can be carried out.
    public var isReady: Bool { mover != nil && (store == nil || isRead) && !limits.isEmpty }

    /// Why a session cannot, or should not, go on as an account now; nil: it has room there.
    public func reason(against account: String, for ref: SessionRef) -> (words: String, isFull: Bool)? {
        guard let state, let target = state.workspacesAccount(named: account) else {
            return ("\(state?.displayName(forAccountNamed: account) ?? account) is not set up here any more", false)
        }
        let standing = standing(of: target, for: ref.sessionId, runningAs: ref.accountName, folder: ref.cwd, models: state.models(of: ref.sessionId))
        guard !standing.canTake, let reason = standing.reason(name: target.name, now: now()) else { return nil }
        switch standing.place {
        case .ready, .free, .unread: return nil
        case .full: return (reason, true)
        case .signedOut, .blocked: return (reason, false)
        }
    }

    // MARK: - Moving

    /// The one click: moves the session at once, or asks on its card first, while it has
    /// something under way or the account is full. `onCredits`: the click was on a button that
    /// says so.
    public func move(_ ref: SessionRef, to account: String, newTab: Bool = false, onCredits: Bool = false) {
        guard let mover, let state, account != ref.accountName else { return }
        let card = card(of: ref.sessionId)
        guard moves[card]?.isUnderWay != true else { return }
        let process = state.liveSessions.first { $0.sessionId == ref.sessionId }
        let row = state.recentSessionsByProject.values.joined().first { $0.sessionId == ref.sessionId }
        let sessionState = row?.state ?? (process.map { SessionState.of($0) } ?? .closed)
        var move = SessionMove(card: card, session: ref.sessionId, from: ref.accountName, to: account, title: ref.title,
                               cwd: ref.cwd, phase: .running(.checking), state: sessionState)
        let accounts = state.config.accounts
        guard let target = accounts.first(where: { $0.name == account }) else { return refuse(ref, to: account) }
        let name = state.displayName(forAccountNamed: account)
        let full = onCredits ? nil : reason(against: account, for: ref).flatMap { $0.isFull ? "\(name) is \($0.words)" : nil }
        func question(_ work: StoppedWork, _ losses: [String] = []) -> String? {
            SessionMove.question(state: sessionState, preview: row?.preview, work: work, losses: losses,
                                 hasBackgroundCommand: process?.status == "shell", full: full, alarm: alarm, to: name)
        }
        // Asked and answered already.
        if newTab { return begin(move, newTab: true) }
        if let question = question(StoppedWork()) { move.phase = .asking(question) }
        looks[card]?.cancel()
        show(move, on: card)
        guard let process else {
            if move.isUnderWay { begin(move, newTab: false) }
            return
        }
        // What runs behind its turn stands in its files, what would be lost also in its terminal.
        let dirs = accounts.sorted { ($0.name == ref.accountName ? 0 : 1) < ($1.name == ref.accountName ? 0 : 1) }.flatMap(\.allConfigDirs)
        let read = work, trial = rehearse(), named = (target: called(target), accounts: accounts.map { called($0) })
        looks[card] = Task { [weak self] in
            async let losses = mover.losses(ref.sessionId, to: named.target, accounts: named.accounts)
            async let work = Task.detached(priority: .userInitiated) { read(ref.sessionId, ref.cwd, dirs, process.pid) }.value
            let found = await (work, losses)
            await trial?.value
            guard let self, !Task.isCancelled, var asked = moves[card] else { return }
            looks[card] = nil
            if let question = question(found.0, found.1) {
                asked.phase = .asking(question)
                if moves[card] != asked { show(asked, on: card) }
            } else {
                begin(asked, newTab: false)
            }
        }
    }
    /// Sessions whose open work is being read, by card.
    private var looks: [String: Task<Void, Never>] = [:]

    /// The answer to a click that asks for what cannot be, on the session's card.
    public func refuse(_ ref: SessionRef, to account: String, because words: String? = nil) {
        let card = card(of: ref.sessionId)
        guard moves[card]?.isUnderWay != true else { return }
        looks.removeValue(forKey: card)?.cancel()
        let name = state?.displayName(forAccountNamed: account) ?? account
        let why = words ?? reason(against: account, for: ref).map { $0.isFull ? "\(name) is \($0.words)." : "\($0.words.prefix(1).uppercased())\($0.words.dropFirst())." }
            ?? "It does not run any more."
        show(SessionMove(card: card, session: ref.sessionId, from: ref.accountName, to: account, title: ref.title, cwd: ref.cwd,
                         phase: .failed("\(why) Nothing was changed.", inNewTab: false)), on: card)
        announce(why)
    }

    /// Yes to the question.
    public func confirm(_ card: String) {
        guard var move = moves[card], case .asking = move.phase else { return }
        looks.removeValue(forKey: card)?.cancel()
        move.phase = .running(.checking)
        begin(move, newTab: false)
    }

    /// Takes what a move has to say off the card. One that is under way stays.
    public func dismiss(_ card: String) {
        guard let move = moves[card], !move.isUnderWay else { return }
        looks.removeValue(forKey: card)?.cancel()
        // The card itself stays the session's: only the line goes.
        if move.isMoved { withAnimation(Self.motion) { _ = hiddenNotes.insert(card) } } else { show(nil, on: card) }
    }
    /// Cards whose "Moved from …" has been read.
    @Published private(set) var hiddenNotes: Set<String> = []

    /// The engine works on, whatever the panel does; tests wait for it.
    private(set) var running: [String: Task<Void, Never>] = [:]

    /// A card grows and shrinks with what it has to say, and the ones below it follow: both are
    /// laid out by views that know nothing of a move, so the change itself carries the motion.
    private func show(_ move: SessionMove?, on card: String) {
        withAnimation(Self.motion) { moves[card] = move }
    }
    private static var motion: Animation { QueueStyle.motion(reduced: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion) }

    private func begin(_ move: SessionMove, newTab: Bool) {
        carryOut(move) { await $0.move(move.session, to: $1, accounts: $2, newTab: newTab, news: $3) }
    }

    /// Has the engine do `work`, and shows on the move's card how it goes.
    func carryOut(_ move: SessionMove, _ work: @escaping @Sendable (_ mover: any SessionMoving, _ target: AccountConfig, _ accounts: [AccountConfig],
                                                                    _ news: @escaping @Sendable (MoveNews) -> Void) async -> MoveEnd) {
        guard let mover, let state else { return }
        // Whatever was read for another move of this card comes too late.
        looks.removeValue(forKey: move.card)?.cancel()
        guard let target = state.config.accounts.first(where: { $0.name == move.to }).map({ called($0) }) else {
            var gone = move
            gone.phase = .failed("\(name(of: move.to)) is not set up here any more. Nothing was changed.", inNewTab: false)
            return show(gone, on: move.card)
        }
        show(move, on: move.card)
        hiddenNotes.remove(move.card)
        announce("\(move.wasClosed ? "Opening on" : "Moving to") \(target.name)")
        let accounts = state.config.accounts.map { called($0) }
        // The engine reads the queue from the disk.
        let saved = pendingSave
        let (news, sink) = AsyncStream.makeStream(of: MoveNews.self)
        running[move.card] = Task { [weak self] in
            await saved?.value
            async let end: MoveEnd = {
                let end = await work(mover, target, accounts) { sink.yield($0) }
                sink.finish()
                return end
            }()
            for await item in news { self?.take(item, on: move.card) }
            await self?.finish(move.card, with: end)
        }
    }

    private func take(_ news: MoveNews, on card: String) {
        guard var move = moves[card], move.isUnderWay else { return }
        switch news {
        case .step(let step):
            if move.phase != .running(step), step != .checking { announce(SessionMove.words(step, from: name(of: move.from), to: name(of: move.to))) }
            move.phase = .running(step)
        case .returning: move.phase = .returning
        case .session(let id):
            move.newSession = id
            cards[id] = card
        }
        show(move, on: card)
    }

    private func name(of account: String) -> String { state?.displayName(forAccountNamed: account) ?? account }

    /// The account as the engine is given it. That finds it by its folder, and says its name to the
    /// user: in the terminal, and in a reason on the card.
    func called(_ account: AccountConfig) -> AccountConfig {
        var account = account
        account.name = name(of: account.name)
        return account
    }

    private func finish(_ card: String, with end: MoveEnd) async {
        guard var move = moves[card] else { return }
        if case .moved = end, let wait = arrival ?? (state?.isPanelOpen == true ? Self.arrival : nil) {
            moves[card]?.phase = .arrived
            try? await Task.sleep(for: .seconds(wait))
        }
        running[card] = nil
        let account = state?.displayName(forAccountNamed: move.from) ?? move.from
        switch end {
        case .moved(let session, let pause, let note):
            move.newSession = session
            cards[session] = card
            trails[card] = Trail(session: session, previous: move.session, account: move.to, at: now())
            move.phase = .moved(at: now(), pause: pause, note: note)
            // The engine has taken the queue along on disk.
            if let queue = queues.removeValue(forKey: move.session), queues[session] == nil { queues[session] = queue }
        case .kept(let reason): move.phase = .failed("\(reason) Nothing was changed.", inNewTab: false)
        case .keptUnlessInNewTab(let reason): move.phase = .failed(reason, inNewTab: true)
        case .returned(let reason, let note):
            move.phase = .failed("\(reason) It is back on \(account), where it was." + (note.map { " " + $0 } ?? ""), inNewTab: false)
        case .lost(let reason): move.phase = .lost(reason)
        }
        if !move.isMoved, let copy = move.newSession {
            cards[copy] = nil
            move.newSession = nil
        }
        show(move, on: card)
        switch move.phase {
        case .moved(_, _, let note): announce("\(move.wasClosed ? "Opened on" : "Moved to") \(name(of: move.to))" + (note.map { ". \($0)" } ?? ""))
        case .failed(let reason, _), .lost(let reason): announce(reason)
        case .asking, .running, .returning, .arrived: break
        }
        state?.followMoves()
        reload()
        Task { if let state { await readLists(state) } }
    }

    private static let arrival: TimeInterval = 0.55

    /// At the start of the engine, and whenever the panel opens: `brow move` can be ended in the
    /// middle as well.
    public func recover() async {
        guard let mover, !isRecovering else { return }
        isRecovering = true
        defer { isRecovering = false }
        for (session, from, to, cwd, end) in await mover.recover() {
            guard let from = name(ofFolder: from), let to = name(ofFolder: to) else { continue }
            let card = card(of: session)
            // Settled, and moved on by its user since.
            guard moves[card]?.isUnderWay != true else { continue }
            moves[card] = SessionMove(card: card, session: session, from: from, to: to,
                                      title: (cwd as NSString).lastPathComponent, cwd: cwd, phase: .returning)
            await finish(card, with: end)
        }
    }
    private var isRecovering = false

    // MARK: - One card for one conversation

    private var underWay: [SessionMove] { moves.values.filter(\.isUnderWay) }

    /// The move a session is in: its old process ends and its copy is not up yet, and neither
    /// says anything about the session. nil: it is in none.
    func moveUnderWay(of session: String) -> SessionMove? {
        moves[card(of: session)].flatMap { $0.isUnderWay && ($0.session == session || $0.newSession == session) ? $0 : nil }
    }

    /// The card a listed session is drawn on; nil: on none, its conversation has one already.
    /// While a session moves, the old one and its copy are one card, whichever the list has;
    /// afterwards the copy has it. An old session somebody opened again gets one of its own, and
    /// keeps it when it is closed: it has said something since. `listed`: every session of the list.
    func card(of session: String, isLive: Bool, lastActivity: Date, among listed: Set<String>) -> String? {
        let card = card(of: session)
        let moving = moveUnderWay(of: session).map { [$0.session, $0.newSession].compactMap { $0 } } ?? []
        let places = (moves[card]?.isUnderWay == true ? [moves[card]!.session, moves[card]!.newSession].compactMap { $0 } : [])
            + (trails[card].map { [$0.session, $0.previous] } ?? [])
        guard !places.isEmpty else { return card }
        // Until the list has the newest, the one before holds its place, however old its state is.
        if session == places.first(where: listed.contains) { return card }
        let hasGoneOn = trails[card].map { lastActivity > $0.at } ?? false
        return (isLive || hasGoneOn) && !moving.contains(session) ? session + " again" : nil
    }

    /// The rows, each on its card, and a session that has just moved shown as its copy, account
    /// and all, whether or not the index has found it yet.
    func followed(_ rows: [ProjectSessionRow]) -> [ProjectSessionRow] {
        guard !(cards.isEmpty && trails.isEmpty) else { return rows }
        let listed = Set(rows.map(\.sessionId))
        return rows.compactMap { row in
            guard let card = card(of: row.sessionId, isLive: row.isLive, lastActivity: row.lastActivity, among: listed) else { return nil }
            // The index has had its time after a minute: what it does not find is not there.
            if let trail = trails[card], row.sessionId == trail.previous, now().timeIntervalSince(trail.at) < 60 {
                let process = state?.liveSessions.liveProcess(forSessionId: trail.session, cwd: row.cwd)
                return row.continued(as: trail.session, card: card, account: trail.account,
                                     state: process.map { SessionState.of($0, turn: row.preview?.turn) })
            }
            return card == row.sessionId ? row : row.on(card: card)
        }
    }

    /// The same for every project's rows. A session that is being moved keeps the row it had when
    /// the move began (`shown`): its old process is gone and its copy not up yet, but it is not
    /// closed, and it does not leave its place.
    func followed(_ rows: [UUID: [ProjectSessionRow]], shown: [UUID: [ProjectSessionRow]]) -> [UUID: [ProjectSessionRow]] {
        var out = rows.mapValues(followed)
        for move in underWay {
            for (project, list) in shown where out[project] != nil {
                guard let place = list.firstIndex(where: { ($0.card ?? $0.sessionId) == move.card }) else { continue }
                out[project]!.removeAll { ($0.card ?? $0.sessionId) == move.card }
                let before = Set(list[..<place].map(\.id))
                let index = out[project]!.lastIndex { before.contains($0.id) }.map { $0 + 1 } ?? 0
                out[project]!.insert(list[place], at: index)
            }
        }
        return out
    }
}

extension ProjectSessionRow {
    /// The row on the card of the session it was moved from.
    func on(card: String) -> ProjectSessionRow {
        ProjectSessionRow(sessionId: sessionId, title: title, cwd: cwd, location: location, accountName: accountName,
                          lastActivity: lastActivity, state: state, cmuxWorkspaceId: cmuxWorkspaceId, preview: preview,
                          gitBranch: gitBranch, transcriptPath: transcriptPath, card: card)
    }

    /// The same conversation under another account, until the index has read it there.
    func continued(as session: String, card: String, account: String, state now: SessionState?) -> ProjectSessionRow {
        ProjectSessionRow(sessionId: session, title: title, cwd: cwd, location: location, accountName: account,
                          lastActivity: lastActivity, state: now ?? (state == .closed ? .yourTurn : state), cmuxWorkspaceId: nil,
                          preview: preview, gitBranch: gitBranch, transcriptPath: nil, card: card)
    }
}
