// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Foundation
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
    /// What stands in an account's way in a folder, by the folder, then the account's name.
    @Published private(set) var obstacles: [Place: [String: AccountReadiness.Obstacle]] = [:]
    /// Without permission prompts Claude Code asks other questions.
    struct Place: Hashable {
        let folder: String
        let skipsPermissions: Bool
    }
    /// Sessions that are being opened again as themselves.
    var reopening: Set<String> = []

    /// nil — a render, a test, an engine without one — keeps the queues in memory only.
    public var store: (any QueueStoring)? { didSet { reload() } }
    /// nil: sessions cannot be moved here, and nothing offers it.
    public var mover: (any SessionMoving)?
    /// Told once a session has its first queue: the host may have to ask for something, like
    /// leave to notify.
    public var onFirstQueue: (() -> Void)?
    var now: () -> Date = { Date() }
    /// What would stop a start of Claude Code in a folder first.
    var readiness: @Sendable (_ configDir: String, _ folder: String, _ skipsPermissions: Bool, _ home: String) -> AccountReadiness.Obstacle? = {
        let obstacles = AccountReadiness.of(configDir: $0, folder: $1, skipsPermissions: $2, home: $3).obstacles
        return obstacles.first { !$0.isAsked } ?? obstacles.first
    }
    /// Has the lists read again once a move is over; a test has no sessions on disk.
    var readLists: (AppState) async -> Void = { await $0.refreshSessionIndex() }

    private(set) weak var state: AppState?
    /// The card a session made by a move is shown on.
    private var cards: [String: String] = [:]
    /// Changes on their way to the disk; a reading taken meanwhile is older than what is shown.
    private var saves = 0

    init(state: AppState) { self.state = state }

    // MARK: - Reading

    /// Reads the queues again: the command-line tool, and a move, change them as well.
    public func reload() {
        guard let store else { return }
        let before = saves
        Task {
            let read = await Task.detached(priority: .utility) { store.all() }.value
            if saves == before, read != queues { queues = read }
        }
    }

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
        let read = await Task.detached(priority: .userInitiated) {
            accounts.reduce(into: [String: AccountReadiness.Obstacle]()) { found, account in
                found[account.name] = readiness(account.configDir, folder, skipsPermissions, home)
            }
        }.value
        let place = Place(folder: folder, skipsPermissions: skipsPermissions)
        if obstacles[place] != read { obstacles[place] = read }
    }

    // MARK: - A session's queue

    /// The session a page opened on `id` is about by now.
    public func current(of id: String) -> String { moves[card(of: id)].flatMap { $0.isMoved ? $0.newSession : nil } ?? id }

    /// The card a session is shown on: its own, or the one of the session it was moved from.
    func card(of session: String) -> String { cards[session] ?? session }

    public func order(of session: String, runningAs account: String?) -> QueueOrder {
        guard let queue = queues[session] else { return QueueOrder([], current: account) }
        return QueueOrder(queue.accounts.compactMap(name(ofFolder:)), endsOnCredits: queue.endsOnCredits, current: account)
    }

    /// Keeps the order as the session's queue; one account alone is none.
    public func save(_ order: QueueOrder, for session: String) {
        guard let state else { return }
        let folders = order.accounts.compactMap { name in state.config.accounts.first { $0.name == name }?.configDir }
        let queue = order.isQueue ? AccountQueue(folders, endsOnCredits: order.endsOnCredits) : nil
        guard queue != queues[session] else { return }
        let isFirst = queues.isEmpty
        queues[session] = queue
        if isFirst, queue != nil { onFirstQueue?() }
        guard let store else { return }
        saves += 1
        let previous = pendingSave
        pendingSave = Task { [weak self] in
            await previous?.value
            let failure = await Task.detached(priority: .userInitiated) { () -> String? in
                do { try store.save(queue, for: session) } catch { return String(describing: error) }
                return nil
            }.value
            if let failure { self?.state?.actionError = "The account queue was not saved: \(failure)" }
        }
    }
    /// One after another, in the order they were made.
    private(set) var pendingSave: Task<Void, Never>?

    // MARK: - Changing it, from the editor

    /// The row of the editor the keys are at: an account's name, or `QueueListRow.credits`.
    @Published var focus: String?

    /// A click on a row, or ↩ on the one in focus.
    func toggle(_ row: String, in ref: SessionRef) {
        var order = order(of: ref.sessionId, runningAs: ref.accountName)
        if row == QueueListRow.credits { order.toggleCredits() } else { order.toggle(row) }
        save(order, for: ref.sessionId)
    }

    func shift(_ account: String, by step: Int, in ref: SessionRef) {
        var order = order(of: ref.sessionId, runningAs: ref.accountName)
        guard let index = order.accounts.firstIndex(of: account) else { return }
        order.move(account, to: index + step)
        save(order, for: ref.sessionId)
    }

    /// ↑ and ↓ in the editor.
    func moveFocus(by step: Int, in ref: SessionRef) {
        guard let state else { return }
        let order = order(of: ref.sessionId, runningAs: ref.accountName)
        let unused = state.accounts.map(\.config.name).filter { !order.accounts.contains($0) }
        let rows = order.endsOnCredits ? order.accounts + [QueueListRow.credits] + unused : order.accounts + unused + [QueueListRow.credits]
        guard let index = focus.flatMap({ rows.firstIndex(of: $0) }) else {
            focus = step > 0 ? rows.first : rows.last
            return
        }
        focus = rows[min(max(index + step, 0), rows.count - 1)]
    }

    func name(ofFolder folder: String) -> String? {
        state?.config.accounts.first { $0.allConfigDirs.map(AccountQueue.key).contains(folder) }?.name
    }

    // MARK: - How the accounts stand

    /// `session` nil: one that is not started yet. `skipsPermissions` nil: as its project has it.
    /// `opensTerminal`: it is about to open in a terminal of its own, where a question of Claude
    /// Code's can be answered.
    func standing(of account: WorkspacesAccount, for session: String?, runningAs current: String?, folder: String,
                  models: Set<ModelFamily>, skipsPermissions: Bool? = nil, opensTerminal: Bool = false) -> AccountStanding {
        let isCurrent = account.config.name == current
        let place = Place(folder: folder, skipsPermissions: skipsPermissions ?? state?.effectiveSkipPermissions(cwd: folder) ?? false)
        return AccountStanding.of(limits: limits[account.config.name] ?? state?.limits(for: account.config),
                                  isSignedOut: state?.isSignedOut(account.config) ?? false,
                                  // It runs there: whatever was asked has been answered.
                                  obstacle: isCurrent ? nil : obstacles[place]?[account.config.name], opensTerminal: opensTerminal,
                                  models: models, others: others(on: account.config, besides: session), now: now())
    }

    /// The other running sessions that use an account: a closed one spends nothing.
    func others(on account: AccountConfig, besides session: String?) -> AccountStanding.Others {
        guard let state else { return .init() }
        let folders = Set(account.allConfigDirs.map(AccountQueue.key))
        var others = AccountStanding.Others()
        var seen: Set<String> = []
        for process in state.liveSessions where !process.isAutomated && !process.sessionId.isEmpty
            && process.sessionId != session && seen.insert(process.sessionId).inserted {
            if process.accountName == account.name { others.running += 1 }
            else if queues[process.sessionId]?.accounts.contains(where: folders.contains) == true { others.queued += 1 }
        }
        return others
    }

    func readings() -> [String: AccountQueue.Reading] {
        guard let state else { return [:] }
        return state.accounts.reduce(into: [:]) { readings, account in
            let isSignedOut = state.isSignedOut(account.config)
            guard let reading = (limits[account.config.name] ?? state.limits(for: account.config))?
                .reading(isSignedOut: isSignedOut, credits: state.credits(for: account.config))
                ?? (isSignedOut ? AccountQueue.Reading(isSignedIn: false, windows: []) : nil) else { return }
            for dir in account.config.allConfigDirs { readings[AccountQueue.key(dir)] = reading }
        }
    }

    /// The accounts of `order` whose usage credits are on before the queue comes to its end.
    func spendsEarly(_ order: QueueOrder) -> [String] {
        guard let state else { return [] }
        let folders = order.accounts.compactMap { name in state.config.accounts.first { $0.name == name }?.configDir }
        return AccountQueue(folders, endsOnCredits: order.endsOnCredits).spendsCreditsEarly(readings()).compactMap(name(ofFolder:))
    }

    /// What there is to say about a session's accounts now, in Grove's names.
    func advice(for session: String, runningAs account: String, isLive: Bool, models: Set<ModelFamily>) -> QueueAdvice {
        guard isLive, mover != nil, let state, let current = state.config.accounts.first(where: { $0.name == account }),
              // Every card asks at every change; hardly one has a full account.
              limits[account]?.reading(isSignedOut: false, credits: nil).isFull(for: models, now: now()) ?? true else { return .none }
        let advice = QueueAdvice.of(queue: queues[session], offered: state.accounts.map(\.config.configDir),
                                    current: current.configDir, isLive: isLive, readings: readings(), models: models, now: now())
        switch advice {
        case .move(let folder): return name(ofFolder: folder).map { .move(to: $0) } ?? .stuck
        case .waits(let folder, let until): return name(ofFolder: folder).map { .waits(for: $0, until: until) } ?? .stuck
        case .none, .spendsCredits, .stuck: return advice
        }
    }

    public func advice(for ref: SessionRef) -> QueueAdvice {
        guard let state else { return .none }
        return advice(for: ref.sessionId, runningAs: ref.accountName, isLive: ref.isLive, models: state.models(of: ref.sessionId))
    }

    // MARK: - Moving

    /// The one click: moves the session at once, or, while it is in the middle of something,
    /// asks on its card first.
    public func move(_ ref: SessionRef, to account: String, newTab: Bool = false) {
        guard mover != nil, let state, account != ref.accountName else { return }
        let card = card(of: ref.sessionId)
        guard moves[card]?.isUnderWay != true else { return }
        let process = state.liveSessions.first { $0.sessionId == ref.sessionId }
        let row = state.recentSessionsByProject.values.joined().first { $0.sessionId == ref.sessionId }
        let sessionState = row?.state ?? (process.map { SessionState.of($0) } ?? .closed)
        var move = SessionMove(card: card, session: ref.sessionId, from: ref.accountName, to: account, title: ref.title,
                               cwd: ref.cwd, phase: .running(.checking))
        let question = SessionMove.question(state: sessionState, preview: row?.preview,
                                            hasBackgroundCommand: process?.status == "shell", to: state.displayName(forAccountNamed: account))
        if let question, !newTab { move.phase = .asking(question) }
        moves[card] = move
        if move.isUnderWay { carryOut(move, newTab: newTab) }
    }

    /// Yes to the question.
    public func confirm(_ card: String) {
        guard var move = moves[card], case .asking = move.phase else { return }
        move.phase = .running(.checking)
        moves[card] = move
        carryOut(move, newTab: false)
    }

    /// Takes what a move has to say off the card. One that is under way stays.
    public func dismiss(_ card: String) {
        guard let move = moves[card], !move.isUnderWay else { return }
        // The card itself stays the session's: only the line goes.
        if move.isMoved { hiddenNotes.insert(card) } else { moves[card] = nil }
    }
    /// Cards whose "Moved from …" has been read.
    @Published private(set) var hiddenNotes: Set<String> = []

    /// The engine works on, whatever the panel does; tests wait for it.
    private(set) var running: [String: Task<Void, Never>] = [:]

    private func carryOut(_ move: SessionMove, newTab: Bool) {
        carryOut(move) { await $0.move(move.session, to: $1, accounts: $2, newTab: newTab, news: $3) }
    }

    /// Has the engine do `work`, and shows on the move's card how it goes.
    func carryOut(_ move: SessionMove, _ work: @escaping @Sendable (_ mover: any SessionMoving, _ target: AccountConfig, _ accounts: [AccountConfig],
                                                                    _ news: @escaping @Sendable (MoveNews) -> Void) async -> MoveEnd) {
        guard let mover, let state, let target = state.config.accounts.first(where: { $0.name == move.to }) else { return }
        moves[move.card] = move
        hiddenNotes.remove(move.card)
        let accounts = state.config.accounts
        let (news, sink) = AsyncStream.makeStream(of: MoveNews.self)
        running[move.card] = Task { [weak self] in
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
        case .step(let step): move.phase = .running(step)
        case .returning: move.phase = .returning
        case .session(let id):
            move.newSession = id
            cards[id] = card
        }
        moves[card] = move
    }

    private func finish(_ card: String, with end: MoveEnd) {
        running[card] = nil
        guard var move = moves[card] else { return }
        let account = state?.displayName(forAccountNamed: move.from) ?? move.from
        switch end {
        case .moved(let session, let pause, let note):
            move.newSession = session
            cards[session] = card
            move.phase = .moved(at: now(), pause: pause, note: note)
            // The engine has taken the queue along on disk.
            if let queue = queues.removeValue(forKey: move.session), queues[session] == nil { queues[session] = queue }
        case .kept(let reason): move.phase = .failed("\(reason) Nothing was changed.", inNewTab: false)
        case .keptUnlessInNewTab(let reason): move.phase = .failed(reason, inNewTab: true)
        case .returned(let reason): move.phase = .failed("\(reason) It is back on \(account), where it was.", inNewTab: false)
        case .lost(let reason): move.phase = .lost(reason)
        }
        if !move.isMoved, let copy = move.newSession {
            cards[copy] = nil
            move.newSession = nil
        }
        moves[card] = move
        state?.followMoves()
        reload()
        Task { if let state { await readLists(state) } }
    }

    /// At the start of the engine, before anything else is moved.
    public func recover() async {
        guard let mover else { return }
        for (session, from, to, cwd, end) in await mover.recover() {
            guard let from = name(ofFolder: from), let to = name(ofFolder: to) else { continue }
            moves[session] = SessionMove(card: session, session: session, from: from, to: to,
                                         title: (cwd as NSString).lastPathComponent, cwd: cwd, phase: .returning)
            finish(session, with: end)
        }
    }

    // MARK: - One card for one conversation

    /// The card a listed session is drawn on; nil: on none, its conversation has one already.
    /// While a session moves, its copy is left out; afterwards the copy has the card. An old
    /// session somebody opened again gets one of its own. `listed`: every session of the list.
    func card(of session: String, isLive: Bool, among listed: Set<String>) -> String? {
        guard let move = moves[card(of: session)] else { return card(of: session) }
        let shown = move.isMoved ? move.newSession ?? move.session : move.session
        if session == shown { return move.card }
        if session == move.newSession { return nil }
        // Until the list has the copy, the old one holds its place, however old its state is.
        guard listed.contains(shown) else { return session == move.session ? move.card : nil }
        return isLive ? session + " again" : nil
    }

    /// The rows, each on its card, and a session that has just moved shown as its copy, account
    /// and all, whether or not the index has found it yet.
    func followed(_ rows: [ProjectSessionRow]) -> [ProjectSessionRow] {
        guard !cards.isEmpty else { return rows }
        let listed = Set(rows.map(\.sessionId))
        return rows.compactMap { row in
            guard let card = card(of: row.sessionId, isLive: row.isLive, among: listed) else { return nil }
            // The index has had its time after a minute: what it does not find is not there.
            if let move = moves[card], case .moved(let at, _, _) = move.phase, row.sessionId == move.session,
               let copy = move.newSession, now().timeIntervalSince(at) < 60 {
                let process = state?.liveSessions.liveProcess(forSessionId: copy, cwd: row.cwd)
                return row.continued(as: copy, card: card, account: move.to, state: process.map { SessionState.of($0, turn: row.preview?.turn) })
            }
            return card == row.sessionId ? row : row.on(card: card)
        }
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
