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
    /// What it has used. `runningSince`: when its process started, nil for a closed one.
    /// Throws when it was cancelled or there is nothing to count.
    func usage(runningSince: Date?, progress: @escaping @Sendable (Double) -> Void) async throws -> SessionUsage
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
    private let claude: ClaudeService
    private let counter: SessionUsageCounter
    private let folder: HarnessFolder
    private let lock = NSLock()
    private var path: String?
    /// Its own: opening the store may wait ten seconds for another process.
    private let storeLock = NSLock()
    private var store: HarnessStore?

    init(id: String, cwd: String?, transcript: String?, accounts: [AccountConfig], claude: ClaudeService,
         folder: HarnessFolder = .live()) {
        self.id = id
        self.cwd = cwd
        self.accounts = accounts
        self.claude = claude
        self.folder = folder
        path = transcript
        var dirs = accounts.flatMap(\.allConfigDirs).map(expandTilde)
        // The folder of an account Brow does not know, by where the transcript lies in it:
        // <folder>/projects/<project>/<session>.jsonl.
        if let transcript {
            let projects = (((transcript as NSString).deletingLastPathComponent) as NSString).deletingLastPathComponent as NSString
            let own = projects.deletingLastPathComponent
            if projects.lastPathComponent == "projects", !dirs.contains(own) { dirs.append(own) }
        }
        counter = SessionUsageCounter(sessionId: id, configDirs: dirs, folder: folder.root.appendingPathComponent("usage", isDirectory: true),
                                      qos: .utility)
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
        let found = claude.session(id: id, cwd: cwd, accounts: accounts)?.transcriptPath
        lock.withLock { path = found }
        return found
    }

    func usage(runningSince: Date?, progress: @escaping @Sendable (Double) -> Void) async throws -> SessionUsage {
        try await counter.count(runningSince: runningSince) { progress($0.fraction) }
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
                return SessionQuestions(open: SessionQuestions.ordered(open, now: Date()),
                                        answersWaiting: try store.waitingAnswers(for: id))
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
            if let store { return store }
            guard FileManager.default.fileExists(atPath: folder.database.path) else { return nil }
            store = try HarnessStore(folder: folder)
            return store
        }
    }

    func close() async { await counter.save() }

    /// The prompt a closed session is resumed with, so that the user's answers come along; nil
    /// when none wait any more. Whoever has Brow's tools fetches them itself, and still can when
    /// this start fails.
    static func answers(for id: String, account: AccountConfig, folder: HarnessFolder = .live()) async -> String? {
        await away(.userInitiated) {
            guard FileManager.default.fileExists(atPath: folder.database.path) else { return nil }
            let configDir = expandTilde(account.configDir)
            let hasTools = switch McpInstaller(command: "").state(configDir: configDir) {
            case .installed, .otherVersion: true
            default: false
            }
            do { return try HarnessStore(folder: folder).startPrompt(for: Asker(id: id, configDir: configDir), hasTools: hasTools) } catch {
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
