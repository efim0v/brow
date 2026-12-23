// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Foundation
import GroveCore

/// The queues on disk, as the engine and the command-line tool read them.
public struct QueueFiles: QueueStoring {
    private let store: AccountQueueStore

    public init(folders: SessionFolders) { store = AccountQueueStore(folders: folders) }

    public func all() -> [String: AccountQueue] { store.all() }
    public func change(_ session: String, _ body: @Sendable (AccountQueue?) -> AccountQueue?) throws -> AccountQueue? {
        try store.update(session, body)
    }
}

/// `SessionMover` for the screens: its steps and reasons in the few the user is shown.
public struct SessionEngine: SessionMoving {
    private let folders: SessionFolders
    /// The `claude` to run now.
    private let claude: @Sendable () async -> String
    /// Made for each move: the `claude` to run and the shipped tool may have changed since.
    private let make: @Sendable () async throws -> SessionMover

    public init(folders: SessionFolders, claude: @escaping @Sendable () async -> String = { ClaudeService.claudeExecutable() },
                make: @escaping @Sendable () async throws -> SessionMover) {
        self.folders = folders
        self.claude = claude
        self.make = make
    }

    public func alarm() async -> String? { await CopyRehearsal(folders: folders, claude: claude()).alarm() }
    public func isReady() async -> Bool { (try? await make()) != nil }

    public func move(_ session: String, to account: AccountConfig, accounts: [AccountConfig], newTab: Bool,
                     news: @escaping @Sendable (MoveNews) -> Void) async -> MoveEnd {
        do {
            let mover = try await make()
            guard let registered = Self.registered(session, accounts) else { return .kept("It does not run any more.") }
            news(.step(.checking))
            let plan = try await mover.plan(registered, to: account, accounts: accounts, newTab: newTab)
            let journals = MoveJournals(folders: folders)
            let journal = try await mover.move(plan) { step in
                if step == .ending { Self.tellCopy(of: session, journals, news) }
                Self.tell(step, news)
            }
            return Self.end(journal)
        } catch {
            return Self.end(error)
        }
    }

    public func losses(_ session: String, to account: AccountConfig, accounts: [AccountConfig]) async -> [String] {
        guard let mover = try? await make(), let registered = Self.registered(session, accounts) else { return [] }
        return await mover.losses(registered, to: account, accounts: accounts)
    }

    private static func registered(_ session: String, _ accounts: [AccountConfig]) -> RegisteredSession? {
        accounts.flatMap(\.allConfigDirs).lazy
            .flatMap { SessionRegistry.sessions(configDir: AccountQueue.key($0)) }.first { $0.sessionId == session }
    }

    public func resume(_ session: String, cwd: String, on account: AccountConfig, accounts: [AccountConfig], options: ResumeOptions, saying: SessionMover.Saying?,
                       opening: @escaping SessionMover.Opening, news: @escaping @Sendable (MoveNews) -> Void) async -> MoveEnd {
        do {
            let mover = try await make()
            news(.step(.checking))
            guard let closed = try mover.closedSession(session, cwd: cwd, accounts: accounts) else { throw MoveProblem.nothingToOpen }
            let plan = try await mover.plan(resuming: closed, as: account, accounts: accounts, options: options)
            if plan.isOwn {
                news(.step(.starting))
                return await mover.reopen(plan, saying: saying, opening: opening).map { .kept($0) } ?? .moved(session: closed.id, pause: nil, note: nil)
            }
            let journals = MoveJournals(folders: folders)
            let journal = try await mover.resume(plan, saying: saying, opening: opening) { step in
                if step == .planned {
                    Self.tellCopy(of: closed.id, journals, news)
                    news(.step(.starting))
                }
                Self.tell(step, news)
            }
            return Self.end(journal)
        } catch {
            return Self.end(error)
        }
    }

    private static func tell(_ step: MoveJournal.Step, _ news: (MoveNews) -> Void) {
        switch step {
        case .planned: break
        case .ending: news(.step(.ending))
        case .ended, .copied, .starting: news(.step(.starting))
        case .returning: news(.returning)
        case .moved: news(.step(.going))
        case .returned, .kept, .lost: break
        }
    }

    /// The copy's id is in the journal before the copy is: its card takes it at once.
    private static func tellCopy(of session: String, _ journals: MoveJournals, _ news: (MoveNews) -> Void) {
        if let journal = journals.all().first(where: { $0.oldSession == session && !$0.step.isOver }) { news(.session(journal.newSession)) }
    }

    private static func end(_ error: Error) -> MoveEnd {
        switch error as? MoveProblem {
        case .cannotStay?: return .keptUnlessInNewTab(sentence(error))
        case .lost(let reason, _)?: return .lost(reason)
        default: return .kept(sentence(error))
        }
    }

    public func recover() async -> [(session: String, from: String, to: String, cwd: String, end: MoveEnd)] {
        // Asked often, and hardly ever is there anything.
        guard MoveJournals(folders: folders).all().contains(where: { !$0.step.isOver }), let mover = try? await make() else { return [] }
        return await mover.recover().map { ($0.oldSession, $0.from, $0.to, $0.cwd, Self.end($0)) }
    }

    private static func end(_ journal: MoveJournal) -> MoveEnd {
        let problem = journal.problem ?? "The move was stopped.", note = journal.notes?.joined(separator: " ")
        switch journal.step {
        case .moved: return .moved(session: journal.newSession, pause: journal.gap, note: note)
        case .kept: return .kept(problem)
        case .lost: return .lost(problem)
        default: return .returned(problem, note: note)
        }
    }

    /// The engine's own reason, closed with a full stop: another sentence follows it.
    static func sentence(_ error: Error) -> String {
        let text = ((error as? LocalizedError)?.errorDescription ?? String(describing: error)).trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty || ".!?…".contains(text.last!) ? text : text + "."
    }
}
