// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Foundation
import GroveCore

/// What the session page asks of the disk. Everything here is slow, or may be, and runs off
/// the main thread; the page itself reads nothing. Tests and renders have their own.
public protocol SessionPageReading: Sendable {
    /// The session's last messages and how its transcript ends; nil when it has no transcript.
    func talk() async -> SessionTalk?
    /// Its open questions, and how many answers of the user it has not had; nil when that could
    /// not be read now: what is shown stays.
    func questions() async -> SessionQuestions?
    /// What it has used. `runningSince`: when its process started, nil for a closed one. `outline`
    /// gets what is known before the count is over. Throws when it was cancelled or there is
    /// nothing to count.
    func usage(runningSince: Date?, outline: (@Sendable (SessionOutline) -> Void)?, progress: @escaping @Sendable (Double) -> Void) async throws -> SessionUsage
    /// The files whose change means other questions. The transcript is in `talk`.
    func questionFiles() async -> [String]
    /// The page is gone: what was counted is kept for the next time.
    func close() async
}

public struct SessionTalk: Sendable, Equatable {
    public var messages: SessionMessages
    public var preview: SessionPreview?
    /// The transcript it was read from.
    public var path: String

    public init(messages: SessionMessages, preview: SessionPreview? = nil, path: String) {
        self.messages = messages
        self.preview = preview
        self.path = path
    }
}

public struct SessionQuestions: Sendable, Equatable {
    public var open: [Question]
    public var answersWaiting: Int

    public init(open: [Question] = [], answersWaiting: Int = 0) {
        self.open = open
        self.answersWaiting = answersWaiting
    }

    /// The order to answer them in: what holds up work, then the oldest; what the user has put
    /// off comes last.
    static func ordered(_ questions: [Question], now: Date) -> [Question] {
        func rank(_ question: Question) -> Int {
            if let later = question.laterUntil, later > now { return 2 }
            return question.holds ? 0 : 1
        }
        return questions.enumerated().sorted { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }.map(\.element)
    }
}

/// The page's reader in the app: the transcripts (`TranscriptMessages`, `SessionUsageCounter`)
/// and the questions (`HarnessStore`, `WorkTrees`).
final class SessionPageReader: SessionPageReading, @unchecked Sendable {
    private let id: String
    private let cwd: String?
    private let accounts: [AccountConfig]
    /// The folder its process runs in, when that is known.
    private let configDir: String?
    private let claude: ClaudeService
    private let folder: HarnessFolder
    private let lock = NSLock()
    private var path: String?
    private var counter: (dirs: [String], it: SessionUsageCounter)?
    /// Its own: opening the store may wait ten seconds for another process.
    private let storeLock = NSLock()
    private var store: HarnessStore?

    init(id: String, cwd: String?, transcript: String?, configDir: String? = nil, accounts: [AccountConfig], claude: ClaudeService,
         folder: HarnessFolder) {
        self.id = id
        self.cwd = cwd
        self.configDir = configDir
        self.accounts = accounts
        self.claude = claude
        self.folder = folder
        path = transcript
    }

    /// Where everything of the session lies: the accounts' folders and its own, which may be of an
    /// account Brow does not know. That one is told by where the transcript lies in it:
    /// <folder>/projects/<project>/<session>.jsonl.
    private func configDirs(transcript: String?) -> [String] {
        var dirs = accounts.flatMap(\.allConfigDirs) + [configDir].compactMap { $0 }
        if let transcript {
            let projects = (((transcript as NSString).deletingLastPathComponent) as NSString).deletingLastPathComponent as NSString
            if projects.lastPathComponent == "projects" { dirs.append(projects.deletingLastPathComponent) }
        }
        var seen: Set<String> = []
        return dirs.map(AccountQueue.key).filter { seen.insert($0).inserted }
    }

    func talk() async -> SessionTalk? {
        await Self.away(.userInitiated) { [self] in
            guard let path = transcript() else { return nil }
            return SessionTalk(messages: claude.messages(ofTranscriptAt: path), preview: claude.preview(ofTranscriptAt: path), path: path)
        }
    }

    /// The transcript the list knew, while it is there; else it is looked for. A session that
    /// was opened before its first message gets its file later.
    private func transcript() -> String? {
        if let known = lock.withLock({ path }), FileManager.default.fileExists(atPath: known) { return known }
        let found = search()?.transcriptPath
        lock.withLock { path = found }
        return found
    }

    /// Under every account, in the folder its process runs in, and at last in the folders it was
    /// in when it last spoke to Brow.
    private func search() -> ClaudeSession? {
        func look(in accounts: [AccountConfig]) -> ClaudeSession? {
            accounts.isEmpty ? nil : claude.session(id: id, cwd: cwd, accounts: accounts)
        }
        func unnamed(_ dirs: [String]) -> [AccountConfig] {
            let known = Set(accounts.flatMap(\.allConfigDirs).map(AccountQueue.key))
            return dirs.map(AccountQueue.key).filter { !known.contains($0) }.map { AccountConfig(name: "", configDir: $0) }
        }
        return look(in: accounts + unnamed([configDir].compactMap { $0 }))
            ?? look(in: unnamed((try? openStore()?.configDirs(of: id)) ?? []))
    }

    /// The session itself, as its transcript tells it.
    func session() async -> ClaudeSession? { await Self.away(.userInitiated) { [self] in search() } }

    /// One for as long as the page is open, over the folders known by now.
    private func currentCounter() -> SessionUsageCounter {
        let dirs = configDirs(transcript: transcript())
        return lock.withLock {
            if let counter, counter.dirs == dirs { return counter.it }
            let it = SessionUsageCounter(sessionId: id, configDirs: dirs, folder: folder.root.appendingPathComponent("usage", isDirectory: true),
                                         qos: .utility)
            counter = (dirs, it)
            return it
        }
    }

    func usage(runningSince: Date?, outline: (@Sendable (SessionOutline) -> Void)?,
               progress: @escaping @Sendable (Double) -> Void) async throws -> SessionUsage {
        let counter = await Self.away(.utility) { [self] in currentCounter() }
        return try await counter.count(runningSince: runningSince, progress: { progress($0.fraction) }, outline: outline)
    }

    func questions() async -> SessionQuestions? {
        await Self.away(.userInitiated) { [self] in
            do {
                guard let store = try openStore() else { return SessionQuestions() }
                var open = try store.open(for: id)
                // A tree says which session keeps it; that one may have been moved since.
                let own = try store.currentSession(of: id)
                open += try WorkTrees(store: store).refresh().questions.filter { question in
                    try question.session.map { try $0 == id || store.currentSession(of: $0) == own } ?? false
                }
                // Also those the user can still take back: opening the session sends them.
                return SessionQuestions(open: SessionQuestions.ordered(open, now: Date()),
                                        answersWaiting: try store.waitingAnswers(for: id, now: .distantFuture))
            } catch {
                GroveLog.workspaces.error("the session page could not read its questions: \(String(describing: type(of: error)), privacy: .public)")
                return nil
            }
        }
    }

    func questionFiles() async -> [String] {
        await Self.away(.utility) { [self] in
            // Until somebody asks there is no store, and looking must not make one: its folder
            // says when it comes.
            guard let store = (try? openStore()) ?? nil else { return [folder.root.path] }
            return [folder.signal.path] + ((try? WorkTrees(store: store).watchedPaths()) ?? [])
        }
    }

    private func openStore() throws -> HarnessStore? {
        try storeLock.withLock {
            if let store, !store.isGone { return store }
            store = nil
            guard FileManager.default.fileExists(atPath: folder.database.path) else { return nil }
            store = try HarnessStore(folder: folder)
            return store
        }
    }

    func close() async { await lock.withLock({ counter?.it })?.save() }

    /// The prompt a closed session is resumed with, so that the user's answers come along; nil
    /// when none wait any more. Whoever has Brow's tools fetches them itself, and is told of them
    /// as soon as it is up: it needs a prompt only when the button has promised one (`sending`).
    /// They wait until `started` is called, so that a start that fails loses none.
    static func answers(for id: String, openingOn account: AccountConfig, folder: HarnessFolder, sending: Bool) async -> StartWords? {
        guard let prompt = await prompt(for: id, account: account, folder: folder, sending: sending) else { return nil }
        return StartWords(text: prompt.text) {
            await away(.userInitiated) {
                do {
                    try HarnessStore(folder: folder).started(with: prompt)
                } catch {
                    GroveLog.workspaces.error("the answers a session was started with are not marked as read: \(String(describing: type(of: error)), privacy: .public)")
                }
            }
        }
    }

    private static func prompt(for id: String, account: AccountConfig, folder: HarnessFolder, sending: Bool) async -> StartPrompt? {
        await away(.userInitiated) {
            guard FileManager.default.fileExists(atPath: folder.database.path) else { return nil }
            let configDir = AccountQueue.key(account.configDir), switches = McpSwitches(folder: folder.root.path)
            let hasTools = switches.isOn(.questions) && switches.letsIn(configDir) && ClaudePlugin.isOn(configDir: configDir)
            guard sending || !hasTools else { return nil }
            do {
                let store = try HarnessStore(folder: folder), now = Date()
                // The user has some seconds to take an answer back, and has opened the session instead.
                try store.release(id, at: now, now: now)
                return try store.startPrompt(for: Asker(id: id), hasTools: hasTools, now: now)
            } catch {
                GroveLog.workspaces.error("the answers for a session could not be read: \(String(describing: type(of: error)), privacy: .public)")
                return nil
            }
        }
    }

    /// Runs `body`, which blocks, away from the main thread, and tells it when nobody waits any
    /// more (`Task.isCancelled` in it).
    private static func away<T: Sendable>(_ priority: TaskPriority, _ body: @escaping @Sendable () -> T) async -> T {
        let work = Task.detached(priority: priority, operation: body)
        return await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
    }
}
