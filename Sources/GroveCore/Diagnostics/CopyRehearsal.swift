// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Foundation

/// Tries out whether the installed Claude Code still copies a conversation whole. What it leaves
/// out it leaves out without an error, and it updates itself, twice on some days: the first to
/// notice must not be the user, by the goal a session has lost.
///
/// A made-up conversation goes from one made-up account to another in a folder of Brow's own, by
/// the steps of a real move, and is compared as after one. That takes two seconds, no login, no
/// network and no tokens, and it is done once for each version.
public struct CopyRehearsal: Sendable {
    /// What came of it for one Claude Code.
    public struct Outcome: Codable, Sendable, Equatable {
        /// Its program's file, which tells a new version from one that was tried.
        let size: Int64
        let changed: Double
        /// nil when the file's path does not say.
        public let version: String?
        /// In seconds since 1970.
        public let at: Double
        /// What the copy lacked. A part leaves the list when a real move has brought it along.
        public internal(set) var lost: [ConversationPart]

        /// "the goal, the scheduled jobs"; nil when nothing was lost.
        public var loss: String? { lost.isEmpty ? nil : lost.map(\.words).joined(separator: ", ") }

        /// No copy came of it. The version need not be the reason: the Mac may have been busy, or
        /// asleep in the middle of it.
        var hasFailed: Bool { lost == [.conversation] }

        /// For the user, where a session is moved. nil when all is well.
        public var alarm: String? {
            let new = "\(version.map { "Claude Code \($0)" } ?? "This Claude Code") is new"
            return hasFailed ? new + ", and Brow could not try it out." : loss.map { "\(new). Brow's test copy lost: \($0)." }
        }
    }

    let folders: SessionFolders
    let claude: String
    let runner: any CommandRunning
    /// How long the copy may take. Then it is ended, and counts as failed.
    var limit: TimeInterval = 30
    /// Copies the conversation from where it lies, outside the account it goes to, as Brow did
    /// before 0.6. For a test: Claude Code then leaves things out, and that has to be noticed.
    var isLent = true
    /// One that has failed is tried again after this long.
    var patience: TimeInterval = 300

    /// Versions kept on file: people go back to an earlier one.
    private static let keep = 10

    public init(folders: SessionFolders, claude: String = ClaudeService.claudeExecutable(), runner: any CommandRunning = ProcessRunner()) {
        self.folders = folders
        self.claude = claude
        self.runner = runner
    }

    // MARK: - What is asked

    /// Whether a move may start without its user, as far as Claude Code goes: not with a version
    /// that has lost something, until a real move has brought that along; nor with one that cannot
    /// be tried. Brow itself only offers a move: this is for whoever goes further.
    public func allowsMovesByThemselves() async -> Bool { await outcome()?.lost.isEmpty == true }

    /// What the user has to know before a session is moved. nil: nothing.
    public func alarm() async -> String? { await outcome()?.alarm }

    /// What is on file for the installed version. nil: it has not been tried.
    public func known() -> Outcome? {
        guard let file = program() else { return nil }
        return all().first { $0.isOf(file) }
    }

    /// The same, after trying the version if nobody has. nil: there is nothing to try, or no room.
    public func outcome() async -> Outcome? {
        if let known = settled() {
            // Left there by a run that was cut off.
            if access(folders.rehearsal.path, F_OK) == 0, let lock = try? lock() { withExtendedLifetime(lock) { clean() } }
            return known
        }
        return await run { settled() }
    }

    private func settled() -> Outcome? {
        known().flatMap { $0.hasFailed && Date().timeIntervalSince1970 - $0.at > patience ? nil : $0 }
    }

    /// Tries the installed version again, whatever is on file.
    public func again() async -> Outcome? { await run { nil } }

    /// A real move has gone well, and has brought `kept` along.
    func learn(kept: Set<ConversationPart>, by version: String?) {
        guard let known = known(), !known.lost.isEmpty, known.version == version, let lock = try? lock() else { return }
        withExtendedLifetime(lock) { note(known) { $0.lost.removeAll(where: kept.contains) } }
    }

    // MARK: - The file

    private func all() -> [Outcome] { PrivateFile.read([Outcome].self, from: folders.rehearsals) ?? [] }

    private func note(_ outcome: Outcome, _ change: (inout Outcome) -> Void = { _ in }) {
        var outcome = outcome
        change(&outcome)
        let others = all().filter { $0.size != outcome.size || $0.changed != outcome.changed }
        try? PrivateFile.write(Array(([outcome] + others).prefix(Self.keep)), to: folders.rehearsals)
    }

    private func lock() throws -> FileLock? { try FileLock(folders.root.appendingPathComponent("rehearsal.lock")) }

    /// The file `claude` really is: the name it is run by is a link, and stays as it was.
    private func program() -> FileStat? {
        let paths = claude.contains("/") ? [claude]
            : (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map { "\($0)/\(claude)" }
        return paths.first { access($0, X_OK) == 0 }.flatMap { FileStat(AccountReadiness.realPath($0)) }
    }

    // MARK: - The copy

    private func run(unless settled: () -> Outcome?) async -> Outcome? {
        // Another part of Brow may be at it, or `brow` in a terminal: its result is as good.
        let deadline = Date().addingTimeInterval(limit + 10)
        var held: FileLock?
        while held == nil {
            guard Date() < deadline, !Task.isCancelled else { return nil }
            do { held = try lock() } catch { return nil }
            if held == nil { try? await Task.sleep(nanoseconds: 50_000_000) }
        }
        defer { withExtendedLifetime(held) {} }
        if let settled = settled() { return settled }
        guard let file = program() else { return nil }
        clean()
        defer { clean() }
        let version = ClaudeService.version(of: claude)
        // Cut off with the plan it belongs to, it says nothing of this version.
        guard let lost = try? await copy(version ?? KnownRecords.asOf), !Task.isCancelled else { return nil }
        let outcome = Outcome(size: file.size, changed: file.mtime.timeIntervalSince1970, version: version, at: Date().timeIntervalSince1970, lost: lost)
        // The folder first: one that is still there says that this was not finished.
        clean()
        note(outcome)
        return outcome
    }

    private func clean() { try? FileManager.default.removeItem(at: folders.rehearsal) }

    /// Takes the made-up conversation from one account to the other. Returns what was lost; throws
    /// when it could not be written.
    private func copy(_ version: String) async throws -> [ConversationPart] {
        try PrivateFile.makeFolder(folders.rehearsal)
        // As a process that is started there sees it.
        let root = AccountReadiness.realPath(folders.rehearsal.path)
        let (from, to, cwd) = (root + "/one", root + "/two", root + "/harbor")
        for folder in [to, cwd, root + "/tmp"] { try PrivateFile.makeFolder(URL(fileURLWithPath: folder)) }
        let made = try MadeUpConversation(in: from, cwd: cwd, version: version)

        var mover = SessionMover(.init(folders: SessionFolders(root: URL(fileURLWithPath: root + "/state")),
                                       store: try HarnessStore(folder: HarnessFolder(root: URL(fileURLWithPath: root + "/state"))),
                                       claude: claude, tool: folders.bin, home: root, runner: runner))
        mover.patience.copy = limit
        let session = RegisteredSession(pid: 0, sessionId: MadeUpConversation.session, cwd: cwd, status: nil, configDir: from)
        let plan = SessionMover.Plan(
            session: session, from: AccountConfig(name: "One", configDir: from), to: AccountConfig(name: "Two", configDir: to),
            root: session.sessionId, process: .current, transcript: made.transcript, cwd: cwd, flags: ClaudeLaunchFlags(arguments: []),
            title: MadeUpConversation.title, place: nil, run: nil,
            // Nothing is left outside the folder, and nothing is asked of the network.
            carried: ["CLAUDE_CODE_TMPDIR": root + "/tmp", "CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC": "1", "DISABLE_AUTOUPDATER": "1"],
            hasCmuxHooks: false, asksAboutChrome: false, isQueued: false, app: nil)
        var journal = MoveJournal(
            id: UUID().uuidString.lowercased(), step: .planned, at: 0, times: [:], mover: .current, root: session.sessionId,
            oldSession: session.sessionId, newSession: UUID().uuidString.lowercased(), old: .current, from: from, to: to, cwd: cwd,
            transcript: made.transcript, place: nil, run: "rehearsal", wasWorking: false)
        journal.lent = mover.placeInAccount(journal)

        let failure = await mover.copy(plan, from: isLent ? mover.lend(journal) : nil, as: journal.newSession)
        mover.takeBack(&journal)
        guard failure == nil else { return [.conversation] }
        mover.takeAlong(&journal)
        return CopiedConversation.compare(original: made.transcript, copy: mover.copyPath(journal)).lost
    }
}

private extension CopyRehearsal.Outcome {
    func isOf(_ file: FileStat) -> Bool { size == file.size && changed == file.mtime.timeIntervalSince1970 }
}

extension SessionMover {
    /// What a move that has gone through says about this Claude Code. Its user has the session back
    /// by now, and does not wait for it.
    func learn(from journal: inout MoveJournal) {
        let copy = copyPath(journal)
        let unknown = KnownRecords.unknown(in: journal.transcript).merging(KnownRecords.unknown(in: copy), uniquingKeysWith: max)
        if !unknown.isEmpty {
            journal.unknown = unknown
            try? journals.write(journal)
        }
        guard trial.known()?.lost.isEmpty == false else { return }
        trial.learn(kept: CopiedConversation.compare(original: journal.transcript, copy: copy).kept, by: journal.claude)
    }
}
