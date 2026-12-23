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
    /// Made for each move: the `claude` to run and the shipped tool may have changed since.
    private let make: @Sendable () async throws -> SessionMover

    public init(folders: SessionFolders, make: @escaping @Sendable () async throws -> SessionMover) {
        self.folders = folders
        self.make = make
    }

    public func move(_ session: String, to account: AccountConfig, accounts: [AccountConfig], newTab: Bool,
                     news: @escaping @Sendable (MoveNews) -> Void) async -> MoveEnd {
        do {
            let mover = try await make()
            guard let registered = accounts.flatMap(\.allConfigDirs).lazy
                .flatMap({ SessionRegistry.sessions(configDir: AccountQueue.key($0)) }).first(where: { $0.sessionId == session }) else {
                return .kept("It does not run any more.")
            }
            news(.step(.checking))
            let plan = try await mover.plan(registered, to: account, accounts: accounts, newTab: newTab)
            let journals = MoveJournals(folders: folders)
            let journal = try await mover.move(plan) { step in
                switch step {
                case .planned: break
                case .ending:
                    // The copy's id is in the journal before the copy is: its card takes it at once.
                    if let journal = journals.all().first(where: { $0.oldSession == session && !$0.step.isOver }) { news(.session(journal.newSession)) }
                    news(.step(.ending))
                case .ended, .copied, .starting: news(.step(.starting))
                case .returning: news(.returning)
                case .moved: news(.step(.going))
                case .returned, .kept, .lost: break
                }
            }
            return Self.end(journal)
        } catch let problem as MoveProblem {
            switch problem {
            case .cannotStay: return .keptUnlessInNewTab(Self.sentence(problem))
            case .lost(let reason, _): return .lost(reason)
            default: return .kept(Self.sentence(problem))
            }
        } catch {
            return .kept(Self.sentence(error))
        }
    }

    public func recover() async -> [(session: String, from: String, to: String, cwd: String, end: MoveEnd)] {
        guard let mover = try? await make() else { return [] }
        return await mover.recover().map { ($0.oldSession, $0.from, $0.to, $0.cwd, Self.end($0)) }
    }

    private static func end(_ journal: MoveJournal) -> MoveEnd {
        let problem = journal.problem ?? "The move was stopped."
        switch journal.step {
        case .moved: return .moved(session: journal.newSession, pause: journal.gap, note: journal.notes?.first)
        case .kept: return .kept(problem)
        case .lost: return .lost(problem)
        default: return .returned(problem)
        }
    }

    /// The engine's own reason, closed with a full stop: another sentence follows it.
    static func sentence(_ error: Error) -> String {
        let text = ((error as? LocalizedError)?.errorDescription ?? String(describing: error)).trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty || ".!?…".contains(text.last!) ? text : text + "."
    }
}
