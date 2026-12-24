// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Foundation

/// A move, as far as it has got, on disk before each step is taken. Whatever stops Brow in
/// the middle, the next start reads here what is left to put right.
///
/// It names sessions, folders, accounts and processes. It holds no text of the
/// conversation, no title, and once the move is over not the session's flags either.
public struct MoveJournal: Codable, Sendable, Equatable, Identifiable {
    public enum Step: String, Codable, Sendable, Equatable, CaseIterable {
        /// Checked; the session still runs.
        case planned
        /// The session has been asked to end.
        case ending
        /// Its process is gone.
        case ended
        /// The conversation has its copy under the other account.
        case copied
        /// The copy is being started.
        case starting
        /// Going back: the original is being started again.
        case returning

        // How it ended.
        /// The conversation goes on under the other account.
        case moved
        /// It goes on under the account it was under, started again.
        case returned
        /// It was never ended; or, a session that was closed, never opened.
        case kept
        /// It is not running anywhere. `resume` is how to open it.
        case lost

        public var isOver: Bool { [.moved, .returned, .kept, .lost].contains(self) }
    }

    public var v = 1
    public let id: String
    public var step: Step
    /// When the step was written, in seconds since 1970, and when each one before it was.
    public var at: Double
    public var times: [String: Double]
    public let mover: ProcessIdentity

    /// The first session of the conversation.
    public let root: String
    public let oldSession: String
    public let newSession: String
    /// `.nobody`: the session was closed.
    public let old: ProcessIdentity
    /// Config folders.
    public let from: String
    public let to: String
    public let cwd: String
    public let transcript: String
    /// Its place in a terminal; nil under a supervisor and for one that opens in a new tab.
    public let place: TerminalPlace?
    /// The supervisor's run the session is started under.
    public let run: String
    public let wasWorking: Bool
    /// How to start the original and the copy. Without a prompt; gone when the move is over.
    public var original: SupervisedCommand?
    public var copy: SupervisedCommand?
    /// Why it did not go as planned, in a sentence.
    public var problem: String?
    /// What did not come along though the move went through, each in a sentence.
    public var notes: [String]?
    /// Where the original has a second name while it is copied; to be taken away again.
    var lent: String?
    /// What the target account was given besides the copy itself, in the order it was made: the
    /// conversation's tasks, the project's notes. Gone when the move is over.
    var added: [Added]?

    /// `source` nil: a folder made to put things in.
    struct Added: Codable, Sendable, Equatable {
        var source: String?
        let path: String
    }

    /// The session was not running when this began: nothing was ended.
    public var wasClosed: Bool { old == .nobody }

    /// The version of the Claude Code that made the copy; nil when its program's file does not say.
    public var claude: String?
    /// What the conversation has that Brow has no word for, and how often (`KnownRecords`): names of
    /// Claude Code's own.
    public var unknown: [String: Int]?

    /// The names in `unknown`, in a sentence for whoever looks after Brow.
    public var news: String? { unknown.map { "Brow has no word yet for: \(KnownRecords.words(for: $0))." } }

    /// Settled by a later start of Brow, so the time of the last step says nothing.
    public var isRecovered: Bool?

    /// When the session was asked to end.
    var ending: Date? { times[Step.ending.rawValue].map(Date.init(timeIntervalSince1970:)) }

    /// Seconds from asking the session to end until it, or its copy, was running again.
    public var gap: TimeInterval? {
        guard step == .moved || step == .returned, isRecovered != true, let ending = times[Step.ending.rawValue] else { return nil }
        return at - ending
    }
}

/// What the moves on file say together, for `brow doctor`: the newest first, as they are read.
public extension [MoveJournal] {
    /// How many of the last ones went wrong, one after another, and the Claude Code the first of
    /// them ran with. nil: the last one went through.
    var failing: (moves: Int, since: String?)? {
        let failed = filter(\.step.isOver).prefix { $0.step != .moved }
        return failed.isEmpty ? nil : (failed.count, failed.last?.claude)
    }

    /// What their conversations had that Brow has no word for: "record tide-table (3)".
    var news: String? {
        let all = compactMap(\.unknown).reduce(into: [:]) { $0.merge($1, uniquingKeysWith: Swift.max) }
        return all.isEmpty ? nil : KnownRecords.words(for: all)
    }
}

/// The journal's files: one for each move, the user's own (600).
public struct MoveJournals: Sendable {
    private let folder: URL
    /// How long a finished move is kept, for whoever asks what happened.
    static let keep: TimeInterval = 7 * 24 * 3600

    public init(folders: SessionFolders) { folder = folders.moves }

    func write(_ journal: MoveJournal) throws {
        try PrivateFile.write(journal, to: folder.appendingPathComponent(journal.id + ".json"))
    }

    /// Every move on file, the newest first. Finished ones past `keep` are deleted.
    public func all(now: Date = Date()) -> [MoveJournal] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        for name in names where name.hasSuffix(".lock") {
            let file = folder.appendingPathComponent(name)
            // Its age says nothing of whether it is held: a lock is not written to.
            if let made = FileStat(file.path)?.mtime, now.timeIntervalSince(made) > Self.keep, let lock = try? FileLock(file) {
                withExtendedLifetime(lock) { PrivateFile.remove(file) }
            }
        }
        return names.filter { $0.hasSuffix(".json") && !$0.hasPrefix(".") }.compactMap { name in
            let file = folder.appendingPathComponent(name)
            guard let journal = PrivateFile.read(MoveJournal.self, from: file) else { return nil }
            if journal.step.isOver, now.timeIntervalSince1970 - journal.at > Self.keep {
                PrivateFile.remove(file)
                return nil
            }
            return journal
        }.sorted { $0.at > $1.at }
    }

    /// The journal as it is on file now.
    func latest(_ journal: MoveJournal) -> MoveJournal? {
        PrivateFile.read(MoveJournal.self, from: folder.appendingPathComponent(journal.id + ".json"))
    }

    /// Held for as long as a conversation is being moved; nil while somebody else moves it.
    func lock(_ root: String) throws -> FileLock? {
        try FileLock(folder.appendingPathComponent(root + ".lock"))
    }
}
