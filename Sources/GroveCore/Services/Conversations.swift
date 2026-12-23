// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Foundation

/// Which sessions are one conversation: a session and the ones Brow moved it to, one account
/// after another. For a list they are one row, for statistics one conversation.
///
/// Nothing else joins sessions. A branch or a fork the user made is a conversation of its own,
/// though Claude Code writes the same words into its transcript.
public struct Conversations: Sendable, Equatable {
    /// By the session that was moved.
    public let moves: [String: RecordedMove]
    /// The sessions moves made, also of a move taken back since.
    private let copies: Set<String>
    private let origins: [String: String]

    public init(moves: [String: RecordedMove] = [:], copies: Set<String> = []) {
        self.moves = moves
        self.copies = copies.union(moves.values.map(\.to))
        origins = Dictionary(moves.map { ($0.value.to, $0.key) }) { first, _ in first }
    }

    /// The conversation's name for good: its first session, the same after every move.
    public func root(of id: String) -> String { last(from: id) { origins[$0] } }

    /// The session the conversation goes on as today.
    public func current(of id: String) -> String { last(from: id) { moves[$0]?.to } }

    private func last(from id: String, _ step: (String) -> String?) -> String {
        var current = id
        var seen: Set<String> = [id]
        while let next = step(current), seen.insert(next).inserted { current = next }
        return current
    }

    /// The sessions of one conversation together, under the id of its first: for statistics,
    /// where a conversation counts once.
    public func grouped(_ ids: some Sequence<String>) -> [String: [String]] { Dictionary(grouping: ids, by: root) }

    /// Brow had this session made. Claude Code copies a conversation without a terminal, and the
    /// copy's first entries say so: by them it would pass for a program's session.
    public func isCopy(_ id: String) -> Bool { copies.contains(id) }

    /// Whether a list leaves this session out, because a later one of its conversation is in it.
    ///
    /// Not when something was said in it after it was moved: the user has opened the old one by
    /// hand, and the two have gone different ways since.
    public func isSuperseded(_ id: String, lastActivity: Date, isListed: (String) -> Bool) -> Bool {
        guard let move = moves[id], lastActivity <= move.at else { return false }
        var seen: Set<String> = [id]
        var next = move.to
        while seen.insert(next).inserted {
            if isListed(next) { return true }
            guard let further = moves[next]?.to else { return false }
            next = further
        }
        return false
    }

    /// The sessions `id` was before it changed accounts, the newest first, as far back as nobody
    /// has gone on with one of them since. `lastActivity` nil: it is not there any more.
    public func earlier(of id: String, lastActivity: (String) -> Date?) -> [String] {
        var found: [String] = []
        var seen: Set<String> = [id]
        while let earlier = origins[found.last ?? id], let move = moves[earlier], seen.insert(earlier).inserted,
              lastActivity(earlier).map({ $0 <= move.at }) ?? true { found.append(earlier) }
        return found
    }

    // MARK: - From Brow's own record

    /// Reads the moves anew each time it is called: other processes move sessions too. Without a
    /// record there are none, and asking does not make one.
    public static func reader(folder: HarnessFolder = .live()) -> @Sendable () -> Conversations {
        let source = Source(folder: folder)
        return { source.read() }
    }

    private final class Source: @unchecked Sendable {
        private let folder: HarnessFolder
        private let lock = NSLock()
        private var store: HarnessStore?

        init(folder: HarnessFolder) { self.folder = folder }

        func read() -> Conversations {
            lock.withLock {
                if store?.isGone == true { store = nil }
                if store == nil, access(folder.database.path, F_OK) == 0 { store = try? HarnessStore(folder: folder) }
                return (try? store?.conversations()) ?? Conversations()
            }
        }
    }
}
