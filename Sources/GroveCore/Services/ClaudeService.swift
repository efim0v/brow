// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Foundation
import os

public struct AccountIdentity: Sendable, Equatable {
    public let email: String?
    public let organization: String?
    public let tier: String?
    /// FIX I2: the CANONICAL tier namespace `RateLimitModel.capacities` keys on
    /// (e.g. `default_claude_max_20x`) — distinct from `tier`'s `userRateLimitTier`
    /// namespace (e.g. `max_20x`). The accounts card surfaces this one.
    public let organizationRateLimitTier: String?

    public init(email: String?, organization: String?, tier: String?,
                organizationRateLimitTier: String? = nil) {
        self.email = email
        self.organization = organization
        self.tier = tier
        self.organizationRateLimitTier = organizationRateLimitTier
    }
}

public struct ClaudeSession: Sendable, Equatable, Codable {
    public let id: String
    public let cwd: String
    public let title: String?
    public let lastActivity: Date
    public let accountName: String
    public let gitBranch: String?
    /// Session creation moment (first transcript timestamp); survives resumes.
    public let createdAt: Date?
    /// Human-prompt count ("N turns").
    public let turnCount: Int
    /// Last model the session was driven with (e.g. "claude-opus-4-8").
    public let model: String?
    /// The newest prompt, Claude's newest line, and how the transcript ends (`TranscriptTail`);
    /// nil when nothing there says.
    public let preview: SessionPreview?
    /// The transcript the session was read from; nil for a session made up in memory.
    public let transcriptPath: String?

    public init(id: String, cwd: String, title: String?, lastActivity: Date,
                accountName: String, gitBranch: String?,
                createdAt: Date? = nil, turnCount: Int = 0, model: String? = nil,
                preview: SessionPreview? = nil, transcriptPath: String? = nil) {
        self.id = id
        self.cwd = cwd
        self.title = title
        self.lastActivity = lastActivity
        self.accountName = accountName
        self.gitBranch = gitBranch
        self.createdAt = createdAt
        self.turnCount = turnCount
        self.model = model
        self.preview = preview
        self.transcriptPath = transcriptPath
    }
}

/// One running Claude Code session: its own record (`<config dir>/sessions/<pid>.json`),
/// or — for a process that keeps none — what the host's process table says about it.
public struct LiveProcess: Sendable, Equatable {
    public let pid: Int32
    /// The session it runs: the record's, the one its command line resumes, or the
    /// transcript it is writing. Empty while none of them can be told: a session that has
    /// not written a word yet. Such a process stands for no listed session.
    public let sessionId: String
    public let cwd: String
    /// Claude Code's own word for what it does: "busy", "waiting", "idle", "shell". Empty
    /// when it has not said (no record, or a record without one yet): the transcript's
    /// last turn says it then (`SessionState.of`).
    public let status: String
    public let accountName: String
    /// When the process started: the record's `startedAt` (milliseconds since 1970, or an
    /// ISO 8601 string), or the kernel's. nil when unknown.
    public let startedAt: Date?
    /// With "waiting": "permission prompt", "input needed", "sandbox request", …
    public let waitingFor: String?
    /// The session's name in Claude Code's own list (`/rename`, `--name`, or derived).
    public let name: String?
    /// "interactive", "bg", "daemon" or "daemon-worker".
    public let kind: String?
    /// What started it: "cli", an editor, the desktop app, an SDK ("sdk-ts", …).
    public let entrypoint: String?
    /// The config folder it runs in, which need not be an account's; nil when not known.
    public let configDir: String?

    public init(pid: Int32, sessionId: String, cwd: String, status: String,
                accountName: String, startedAt: Date? = nil, waitingFor: String? = nil,
                name: String? = nil, kind: String? = nil, entrypoint: String? = nil, configDir: String? = nil) {
        self.pid = pid
        self.sessionId = sessionId
        self.cwd = cwd
        self.status = status
        self.accountName = accountName
        self.startedAt = startedAt
        self.waitingFor = waitingFor
        self.name = name
        self.kind = kind
        self.entrypoint = entrypoint
        self.configDir = configDir
    }

    /// A record, as the session wrote it, under the account it was found in.
    public init(record: RegisteredSession, accountName: String) {
        self.init(pid: record.pid, sessionId: record.sessionId, cwd: record.cwd,
                  status: record.status?.rawValue ?? "", accountName: accountName,
                  startedAt: record.startedAt, waitingFor: record.waitingFor, name: record.name,
                  kind: record.kind, entrypoint: record.entrypoint, configDir: record.configDir)
    }

    /// Run by a program rather than a person: an SDK, or a background job or daemon.
    /// Suggestions and the "needs you" count leave these out.
    public var isAutomated: Bool {
        (entrypoint?.hasPrefix("sdk") ?? false) || kind == "bg" || kind == "daemon" || kind == "daemon-worker"
    }
}

public extension Array where Element == LiveProcess {
    /// The live process backing a session: the one running it, by its id. A process
    /// whose session could not be told (`sessionId` empty) stands for none: a folder can
    /// hold many sessions, and a plain `claude` running in it runs at most one of them —
    /// marking every session there live is what put "live under a running session" on
    /// sessions nothing ran. `cwd` is kept for the call sites; it decides nothing.
    func liveProcess(forSessionId id: String, cwd: String) -> LiveProcess? {
        guard !id.isEmpty else { return nil }
        return first { $0.sessionId == id }
    }
}

public extension ClaudeService {
    /// Whether a session runs now, under any account: the safety guard of deleting its
    /// transcript. By its id only — a process is
    /// joined to the one session it runs (`allLiveProcesses`). An empty id runs nothing.
    static func isSessionLive(among live: [LiveProcess], sessionId: String) -> Bool {
        !sessionId.isEmpty && live.contains { $0.sessionId == sessionId }
    }
}

/// Reads Claude Code account identity, session transcripts and live sessions from a
/// `CLAUDE_CONFIG_DIR`. A class (not a struct) so it can keep its caches: a transcript's
/// preview is read from its end again only when the file changed (its inode, size or
/// modification date), and its folder (its first record's `cwd`) never twice.
///
/// `@unchecked Sendable`: the caches and the closures are guarded by `cacheLock`, so one
/// instance can be kept on AppState (so the caches survive across scans) and used from the
/// background scan.
public final class ClaudeService: @unchecked Sendable {
    /// A transcript as a cache knows it: changed when any of these did.
    struct TranscriptStamp: Equatable {
        let inode: UInt64
        let size: Int64
        let mtime: Date
    }

    private let cacheLock = NSLock()
    private var previewCache: [String: (stamp: TranscriptStamp, preview: SessionPreview?)] = [:]
    /// The newest prompts and replies of the transcripts, and where they were found.
    private let messages = TranscriptMessages()
    private var loginCache: [String: (stamp: TranscriptStamp, login: SessionLogin?)] = [:]
    /// How many transcripts' ends were read: tests see the cache at work.
    private var tailReads = 0

    public init() {}

    // MARK: - cwd mangling

    /// The longest folder name Claude Code gives a working directory under `projects/`.
    static let maxFolderName = 200

    /// The folder Claude Code keeps a working directory's transcripts in, under
    /// `projects/`, named as Claude Code names it: every UTF-16 unit of the path that is
    /// not an ASCII letter or digit becomes "-" — "/a/b.c" is "-a-b-c", an emoji two
    /// dashes. A name longer than 200 is cut to 200, then "-" and the path's hash in base
    /// 36: Java's `String.hashCode` over the same units, an Int32, without its sign. Lossy:
    /// a transcript's own `cwd` says which folder it really is.
    public static func mangle(_ absolutePath: String) -> String {
        var name = String(decoding: absolutePath.utf16.map { unit -> UInt8 in
            let isAsciiAlnum = (unit >= 0x30 && unit <= 0x39)   // 0-9
                || (unit >= 0x41 && unit <= 0x5A)                // A-Z
                || (unit >= 0x61 && unit <= 0x7A)                // a-z
            return isAsciiAlnum ? UInt8(unit) : UInt8(ascii: "-")
        }, as: UTF8.self)
        guard name.utf8.count > maxFolderName else { return name }
        name = String(name.prefix(maxFolderName))
        var hash: Int32 = 0
        for unit in absolutePath.utf16 { hash = hash &* 31 &+ Int32(unit) }
        return name + "-" + String(abs(Int64(hash)), radix: 36)
    }

    // MARK: - Account identity

    /// Default account (configDir == $HOME/.claude) keeps its identity in $HOME/.claude.json;
    /// custom accounts keep it in <configDir>/.claude.json. nil = not logged in / unreadable.
    /// Never reads tokens (those live in the Keychain — not our business).
    public func identity(account: AccountConfig) -> AccountIdentity? {
        Self.identity(claudeJSONPath: Self.claudeJSONPath(expandTilde(account.configDir)))
    }

    private static func claudeJSONPath(_ dir: String) -> String {
        let home = NSHomeDirectory()
        return (dir == home + "/.claude") ? home + "/.claude.json" : dir + "/.claude.json"
    }

    /// Path-based variant so the `.claude.json` read can run OFF the main actor and be
    /// cached (the account-based version must not be called from a view body).
    public static func identity(claudeJSONPath: String) -> AccountIdentity? {
        guard
            let data = FileManager.default.contents(atPath: claudeJSONPath),
            let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
            let oauth = object["oauthAccount"] as? [String: Any]
        else { return nil }
        return AccountIdentity(
            email: oauth["emailAddress"] as? String,
            organization: oauth["organizationName"] as? String,
            tier: oauth["userRateLimitTier"] as? String,
            organizationRateLimitTier: oauth["organizationRateLimitTier"] as? String
        )
    }


    // MARK: - Sessions

    /// The file at `path` as a cache knows it; nil for anything but a regular file.
    static func stamp(_ path: String) -> TranscriptStamp? {
        var info = stat()
        guard stat(path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { return nil }
        let mtime = Date(timeIntervalSince1970: TimeInterval(info.st_mtimespec.tv_sec)
                         + TimeInterval(info.st_mtimespec.tv_nsec) / 1_000_000_000)
        return TranscriptStamp(inode: UInt64(info.st_ino), size: Int64(info.st_size), mtime: mtime)
    }

    /// The preview of the transcript at `path` (`TranscriptTail`), read again only when the file
    /// changed since the last read; nil when its end says nothing. Its prompt and reply are
    /// searched for until they are found, once for a file: not for the main thread.
    public func preview(ofTranscriptAt path: String) -> SessionPreview? {
        guard let stamp = Self.stamp(path) else { return nil }
        return preview(path: path, stamp: stamp, reach: .far)
    }

    /// A `.near` one is there at once, and may not have the newest prompt yet
    /// (`SessionPreview.isSettled`): `settlePreviews` finds the rest.
    private func preview(path: String, stamp: TranscriptStamp,
                         reach: TranscriptMessages.Reach = .near) -> SessionPreview? {
        if let cached = cacheLock.withLock({ previewCache[path] }), cached.stamp == stamp,
           reach == .near || cached.preview?.isSettled != false { return cached.preview }
        let preview = TranscriptTail.preview(path: path, messages: messages, reach: reach)
        return cacheLock.withLock {
            tailReads += 1
            // Another thread has searched the same file to the end meanwhile.
            if preview?.isSettled == false, let cached = previewCache[path], cached.stamp == stamp,
               cached.preview?.isSettled != false { return cached.preview }
            previewCache[path] = (stamp, preview)
            return preview
        }
    }

    /// Searches the transcripts at `paths`, listed with previews that are not settled, a few at
    /// a time, and says whether any is settled by now: then the lists are read again, from the
    /// cache. Stops when its task is cancelled; the next call goes on from there.
    public func settlePreviews(ofTranscriptsAt paths: [String]) async -> Bool {
        var open = paths[...]
        return await withTaskGroup(of: Bool.self) { group in
            func next() {
                guard let path = open.popFirst() else { return }
                group.addTask(priority: .utility) { self.preview(ofTranscriptAt: path)?.isSettled != false }
            }
            for _ in 0..<3 { next() }
            var isAnySettled = false
            for await isSettled in group {
                isAnySettled = isAnySettled || isSettled
                if !Task.isCancelled { next() }
            }
            return isAnySettled && !Task.isCancelled
        }
    }

    /// `session` with what is known of its transcript by now, or itself when that is nothing new:
    /// for a list that is kept while others are read. Reads nothing.
    public func newest(_ session: ClaudeSession) -> ClaudeSession {
        guard let path = session.transcriptPath, let known = cacheLock.withLock({ previewCache[path] }),
              case let preview = known.preview?.keeping(session.preview), preview != session.preview else { return session }
        return ClaudeSession(id: session.id, cwd: session.cwd, title: preview?.title,
                             lastActivity: Self.lastActivity(preview, modified: known.stamp.mtime),
                             accountName: session.accountName, gitBranch: preview?.gitBranch, createdAt: session.createdAt,
                             turnCount: session.turnCount, model: preview?.model, preview: preview, transcriptPath: path)
    }

    /// The last messages of the transcript at `path`: up to `SessionMessages.kept` of the user's
    /// prompts, with what Claude ended each turn with. Goes on from what the preview's search
    /// has read. Blocks while it reads: not for the main thread.
    public func messages(ofTranscriptAt path: String) -> SessionMessages {
        messages.read(path, prompts: SessionMessages.kept, reach: .far)?.messages ?? SessionMessages()
    }

    /// Reads the heads of `transcripts`, and the ends of the first `previews` of them, on every
    /// core at once, for the loop that then goes through them in order: after a launch none
    /// is known, and one after another they take most of a second. Costs a lookup each once
    /// they are known.
    private func readAhead(_ transcripts: [(path: String, stamp: TranscriptStamp)], previews: Int, among moved: Conversations) {
        guard transcripts.count > 1 else { return }
        DispatchQueue.concurrentPerform(iterations: transcripts.count) { index in
            let (path, stamp) = transcripts[index]
            guard let head = TranscriptCwds.head(ofTranscriptAt: path), index < previews,
                  Self.isUsers(path, entrypoint: head.entrypoint, among: moved) else { return }
            _ = preview(path: path, stamp: stamp)
        }
    }

    /// Test observability: how many transcript ends were read.
    var transcriptTailReads: Int { cacheLock.withLock { tailReads } }

    private static func id(ofTranscriptAt path: String) -> String {
        String((path as NSString).lastPathComponent.dropLast(".jsonl".count))
    }

    /// Whether the session in this transcript is someone's: typed in, or made by a move from one
    /// that was. Not one a program started (`claude -p`, the Agent SDK:
    /// `TranscriptCwds.isAutomated`).
    private static func isUsers(_ path: String, entrypoint: String?, among moved: Conversations) -> Bool {
        !TranscriptCwds.isAutomated(entrypoint: entrypoint) || moved.isCopy(id(ofTranscriptAt: path))
    }

    /// The session in the transcript at `path`, under `account`: its id is the file's name
    /// (what `--resume` takes), its folder its first record's `cwd` (read from its head, once),
    /// its name, branch and model those of its end (`preview`). nil for a transcript with no
    /// `cwd` yet. Never the whole file.
    /// A session a program started is no one's to resume or read through: nil, as for a
    /// transcript with no `cwd`.
    func session(at path: String, stamp: TranscriptStamp, account: String, reach: TranscriptMessages.Reach = .near,
                 among moved: Conversations? = nil) -> ClaudeSession? {
        guard path.hasSuffix(".jsonl"), let head = TranscriptCwds.head(ofTranscriptAt: path),
              Self.isUsers(path, entrypoint: head.entrypoint, among: moved ?? conversations?() ?? Conversations()) else { return nil }
        let cwd = head.cwd
        let id = Self.id(ofTranscriptAt: path)
        let preview = preview(path: path, stamp: stamp, reach: reach)
        return ClaudeSession(id: id, cwd: cwd, title: preview?.title,
                             lastActivity: Self.lastActivity(preview, modified: stamp.mtime),
                             accountName: account, gitBranch: preview?.gitBranch, model: preview?.model,
                             preview: preview, transcriptPath: path)
    }

    /// When a session was last active: its newest message, or the file's date when its end
    /// holds none. Not the file's date by itself: Claude Code also writes to a transcript
    /// when it only opens or closes the session, which made a week-old one look like today's.
    public static func lastActivity(_ preview: SessionPreview?, modified: Date) -> Date {
        preview?.at.map { min($0, modified) } ?? modified
    }

    /// `Conversations.isSuperseded` for a transcript whose end may not have been read: it is read
    /// only when the file was written to after the move, which opening the session alone does.
    private func isSuperseded(_ path: String, stamp: TranscriptStamp, among moved: Conversations,
                              isListed: (String) -> Bool) -> Bool {
        let id = Self.id(ofTranscriptAt: path)
        guard let move = moved.moves[id] else { return false }
        let at = stamp.mtime <= move.at ? stamp.mtime
            : Self.lastActivity(preview(path: path, stamp: stamp), modified: stamp.mtime)
        return moved.isSuperseded(id, lastActivity: at, isListed: isListed)
    }

    /// Which account each login is, read from the accounts' `.claude.json` files, each again
    /// only when it changed.
    private func accountsByLogin(_ accounts: [AccountConfig]) -> [(login: SessionLogin, account: AccountConfig)] {
        accounts.compactMap { account in
            let dir = Self.normalizedConfigDir(account.configDir)
            let path = Self.claudeJSONPath(dir)
            guard let stamp = Self.stamp(path) else { return nil }
            if let known = cacheLock.withLock({ loginCache[path] }), known.stamp == stamp {
                return known.login.map { ($0, account) }
            }
            let object = FileManager.default.contents(atPath: path)
                .flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] }
            let login = (object?["oauthAccount"] as? [String: Any]).flatMap { SessionLogin($0) }
            // Caught mid-write it does not parse: asked again next time.
            if object != nil { cacheLock.withLock { loginCache[path] = (stamp, login) } }
            return login.map { ($0, account) }
        }
    }

    /// `session` under the account it belongs to. A shared workspace's transcript is reached
    /// from every linked account, so the folder it was found in does not say whose it is; its
    /// `session-owner` does. As it was found when it names no login, one that is no account
    /// here, or an account that does not reach this transcript and so could not resume it.
    private func attributed(_ session: ClaudeSession,
                            to logins: [(login: SessionLogin, account: AccountConfig)]) -> ClaudeSession {
        guard let owner = session.preview?.owner, let path = session.transcriptPath, let found = Self.stamp(path) else {
            return session
        }
        let suffix = path.split(separator: "/").suffix(2).joined(separator: "/")
        let account = logins.first { entry in
            entry.login == owner
                && Self.stamp(expandTilde(entry.account.configDir) + "/projects/" + suffix)?.inode == found.inode
        }?.account
        guard let account, account.name != session.accountName else { return session }
        return ClaudeSession(id: session.id, cwd: session.cwd, title: session.title, lastActivity: session.lastActivity,
                             accountName: account.name, gitBranch: session.gitBranch, createdAt: session.createdAt,
                             turnCount: session.turnCount, model: session.model, preview: session.preview,
                             transcriptPath: path)
    }

    /// Whether `rows` already hold the `limit` newest sessions there are, when every
    /// candidate left was last written at `mtime` or before: no session is newer than its file.
    private static func isFull(_ rows: [ClaudeSession], limit: Int, before mtime: Date) -> Bool {
        rows.count >= limit && rows.lazy.filter { $0.lastActivity >= mtime }.count >= limit
    }

    private static func newest(_ rows: [ClaudeSession], _ limit: Int) -> [ClaudeSession] {
        Array(rows.sorted { $0.lastActivity > $1.lastActivity }.prefix(limit))
    }

    /// The sessions that ran in `cwd` under any of `accounts`, each one once, under the
    /// account it belongs to. Newest first. Their previews are settled: a project's scan keeps
    /// them, and `brow sessions` prints them, with no second reading.
    public func sessions(for cwd: String, accounts: [AccountConfig]) -> [ClaudeSession] {
        let logins = accountsByLogin(accounts.flatMap(\.dirVariants))
        let moved = conversations?() ?? Conversations()
        let all = Self.dedupe(accounts.flatMap { sessions(for: cwd, account: $0, among: moved) })
        let ids = Set(all.map(\.id))
        return all.filter { !moved.isSuperseded($0.id, lastActivity: $0.lastActivity, isListed: ids.contains) }
            .map { attributed($0, to: logins) }
            .sorted { $0.lastActivity > $1.lastActivity }
    }

    /// The session a file in a project's folder is the transcript of. Claude Code sets one it
    /// cannot go on with aside as `<id>.orphaned-….jsonl`, and that is no session: no id has a dot.
    public static func sessionID(ofFile name: String) -> String? {
        guard name.hasSuffix(".jsonl") else { return nil }
        let id = name.dropLast(".jsonl".count)
        return id.isEmpty || id.contains(".") ? nil : String(id)
    }

    /// The transcripts directly in `dir` (subdirectories — a session's subagents, its tool
    /// results — skipped), with their stamps.
    private static func transcripts(in dir: String) -> [(path: String, stamp: TranscriptStamp)] {
        ((try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []).compactMap { name in
            guard Self.sessionID(ofFile: name) != nil else { return nil }
            let path = dir + "/" + name
            return stamp(path).map { (path, $0) }
        }
    }

    /// Sessions of `account` whose transcript belongs to `cwd`:
    /// `<configDir>/projects/<mangle(cwd)>/*.jsonl`, regular files only (subdirectories
    /// skipped), verified by the first record carrying a "cwd" key (mangling is lossy).
    /// Sorted newest first by file mtime. Of a conversation Brow has moved, the sessions it was
    /// here as are all in it: where it went is not this account's to know.
    public func sessions(for cwd: String, account: AccountConfig) -> [ClaudeSession] {
        sessions(for: cwd, account: account, among: conversations?() ?? Conversations())
    }

    private func sessions(for cwd: String, account: AccountConfig, among moved: Conversations) -> [ClaudeSession] {
        if !account.aliasDirs.isEmpty {
            return Self.dedupe(account.dirVariants.flatMap { sessions(for: cwd, account: $0, among: moved) })
        }
        let dir = expandTilde(account.configDir) + "/projects/" + ClaudeService.mangle(cwd)
        return Self.transcripts(in: dir)
            .compactMap { session(at: $0.path, stamp: $0.stamp, account: account.name, reach: .far, among: moved) }
            .filter { $0.cwd == cwd }
            .sorted { $0.lastActivity > $1.lastActivity }
    }

    /// Recent sessions whose real cwd is under any of `roots` (expanded absolute
    /// paths), across all `accounts`, newest first by file mtime, capped at
    /// `limit`. Deliberately CHEAP: it lists transcript files, prefilters
    /// directories by the mangled-root prefix, and reads only the head (the cwd) and
    /// the end (the preview) of a bounded buffer of the newest candidates — never a
    /// whole transcript, and no git/cmux.
    public func recentSessions(underRoots roots: [String], accounts: [AccountConfig],
                               limit: Int) -> [ClaudeSession] {
        sessionListing(underRoots: roots, accounts: accounts, limit: limit).sessions
    }

    /// `recentSessions`, with how many sessions there are under the roots in all: what a
    /// list says is left ("5 more sessions"). The count is of the transcripts whose folder
    /// is really under a root.
    public func sessionListing(underRoots roots: [String], accounts: [AccountConfig],
                               limit: Int) -> (sessions: [ClaudeSession], total: Int) {
        let accounts = accounts.flatMap(\.dirVariants)
        let logins = accountsByLogin(accounts)
        guard limit > 0, !roots.isEmpty else { return ([], 0) }
        let fm = FileManager.default
        let canonRoots = roots.map { canonicalPath($0) }
        let mangledPrefixes = Set(roots.map { ClaudeService.mangle($0) }
            + canonRoots.map { ClaudeService.mangle($0) })

        struct Candidate { let path: String; let stamp: TranscriptStamp; let account: String }
        var candidates: [Candidate] = []
        for account in accounts {
            let projectsDir = expandTilde(account.configDir) + "/projects"
            guard let dirs = try? fm.contentsOfDirectory(atPath: projectsDir) else { continue }
            for dir in dirs where mangledPrefixes.contains(where: { dir.hasPrefix($0) }) {
                for transcript in Self.transcripts(in: projectsDir + "/" + dir) {
                    candidates.append(Candidate(path: transcript.path, stamp: transcript.stamp, account: account.name))
                }
            }
        }
        candidates.sort { $0.stamp.mtime > $1.stamp.mtime }

        let moved = conversations?() ?? Conversations()
        let ids = moved.moves.isEmpty ? [] : Set(candidates.map { Self.id(ofTranscriptAt: $0.path) })
        readAhead(candidates.map { ($0.path, $0.stamp) }, previews: limit, among: moved)

        func underRoot(_ cwd: String) -> Bool {
            let canon = canonicalPath(cwd)
            return canonRoots.contains { canon == $0 || canon.hasPrefix($0 + "/") }
        }
        var rows: [ClaudeSession] = []
        var seen = Set<String>()
        var total = 0
        var counted = Set<String>()
        let budget = limit * 4 + 8   // bounded: only the newest candidates get their end read
        for (index, cand) in candidates.enumerated() {
            // The head alone (cached for good) says whether a candidate counts.
            guard let head = TranscriptCwds.head(ofTranscriptAt: cand.path), underRoot(head.cwd),
                  Self.isUsers(cand.path, entrypoint: head.entrypoint, among: moved) else { continue }
            let cwd = head.cwd
            let id = Self.id(ofTranscriptAt: cand.path)
            if isSuperseded(cand.path, stamp: cand.stamp, among: moved, isListed: ids.contains) { continue }
            guard counted.insert(cwd + "\u{0}" + id).inserted else { continue }
            total += 1
            guard !Self.isFull(rows, limit: limit, before: cand.stamp.mtime), index < budget,
                  let session = session(at: cand.path, stamp: cand.stamp, account: cand.account, among: moved),
                  seen.insert(session.cwd + "\u{0}" + session.id).inserted else { continue }
            rows.append(attributed(session, to: logins))
        }
        return (Self.newest(rows, limit), total)
    }

    /// All recent sessions across ALL accounts with NO project/root filter — the
    /// disk-wide scanner that makes every recently-used Claude session discoverable
    /// regardless of whether it was opened through grove.
    ///
    /// Unlike `recentSessions(underRoots:accounts:limit:)`, this method:
    ///   - Does NOT filter by project root — every `projects/<dir>` is scanned.
    ///   - Applies a recency cap: only transcripts whose mtime >= now - sinceDays*86400
    ///     are considered (bounds the scan to the recent window).
    ///   - Still sorts newest-first, deduplicates by (cwd, sessionId), and caps at
    ///     `limit` exactly like the sibling method.
    ///   - Reads the same head and end, through the same caches.
    ///
    /// The injected `now` keeps the method pure/deterministic — no `Date()` inside.
    public func allRecentSessions(accounts: [AccountConfig], limit: Int,
                                  sinceDays: Int, now: Date) -> [ClaudeSession] {
        let accounts = accounts.flatMap(\.dirVariants)
        let logins = accountsByLogin(accounts)
        guard limit > 0 else { return [] }
        let fm = FileManager.default
        let cutoff = now.addingTimeInterval(-Double(sinceDays) * 86400)

        struct Candidate { let path: String; let stamp: TranscriptStamp; let account: String }
        var candidates: [Candidate] = []
        for account in accounts {
            let projectsDir = expandTilde(account.configDir) + "/projects"
            guard let dirs = try? fm.contentsOfDirectory(atPath: projectsDir) else { continue }
            for dir in dirs {
                // Recency cap: skip transcripts older than the cutoff.
                for transcript in Self.transcripts(in: projectsDir + "/" + dir) where transcript.stamp.mtime >= cutoff {
                    candidates.append(Candidate(path: transcript.path, stamp: transcript.stamp, account: account.name))
                }
            }
        }
        candidates.sort { $0.stamp.mtime > $1.stamp.mtime }

        var rows: [ClaudeSession] = []
        var seen = Set<String>()
        let budget = limit * 4 + 8
        let moved = conversations?() ?? Conversations()
        let ids = moved.moves.isEmpty ? [] : Set(candidates.map { Self.id(ofTranscriptAt: $0.path) })
        readAhead(candidates.prefix(limit).map { ($0.path, $0.stamp) }, previews: limit, among: moved)
        for cand in candidates.prefix(budget) {
            if Self.isFull(rows, limit: limit, before: cand.stamp.mtime) { break }
            guard !isSuperseded(cand.path, stamp: cand.stamp, among: moved, isListed: ids.contains),
                  let session = session(at: cand.path, stamp: cand.stamp, account: cand.account, among: moved),
                  session.lastActivity >= cutoff,
                  seen.insert(session.cwd + "\u{0}" + session.id).inserted else { continue }
            rows.append(attributed(session, to: logins))
        }
        return Self.newest(rows, limit)
    }

    /// The transcript of `sessionId` under any of `accounts`: in its folder's place first
    /// (`cwd`), then in every folder of `projects/` — a session that moved into a worktree
    /// keeps writing where it started. nil when none holds it.
    public func session(id sessionId: String, cwd: String?, accounts: [AccountConfig]) -> ClaudeSession? {
        let name = sessionId + ".jsonl"
        for account in accounts.flatMap(\.dirVariants) {
            let projects = expandTilde(account.configDir) + "/projects"
            var folders = cwd.map { [ClaudeService.mangle($0), ClaudeService.mangle(canonicalPath($0))] } ?? []
            folders += (try? FileManager.default.contentsOfDirectory(atPath: projects)) ?? []
            var tried = Set<String>()
            for folder in folders where tried.insert(folder).inserted {
                let path = projects + "/" + folder + "/" + name
                if let stamp = Self.stamp(path), let session = session(at: path, stamp: stamp, account: account.name) {
                    return attributed(session, to: accountsByLogin(accounts.flatMap(\.dirVariants)))
                }
            }
        }
        return nil
    }

    // MARK: - Live sessions

    /// Test seam: whether a record's process still runs and is the one that wrote it. nil:
    /// the kernel says (`SessionRegistry.isLive`: the pid runs, and started when the record
    /// says). Tests make a fixture's made-up pids count.
    internal var processValidator: ((Int32) -> Bool)? {
        get { cacheLock.withLock { validator } }
        set { cacheLock.withLock { validator = newValue } }
    }
    private var validator: ((Int32) -> Bool)?

    /// The host's look at the Claude Code processes that run (Brow reads them from the
    /// kernel, with libproc). It finds the sessions that keep no record of their own. nil
    /// — the command-line tool, a test — leaves the records alone to say what runs.
    /// GroveCore never runs `ps` or `lsof`, nor looks at another process itself.
    public var runningProcesses: (@Sendable () -> [RunningClaude])? {
        get { cacheLock.withLock { processSource } }
        set { cacheLock.withLock { processSource = newValue } }
    }
    private var processSource: (@Sendable () -> [RunningClaude])?

    /// The moves between accounts Brow has made (`Conversations.reader`): a list shows a
    /// conversation once, as the session it goes on as. nil: every session is one by itself.
    public var conversations: (@Sendable () -> Conversations)? {
        get { cacheLock.withLock { moveSource } }
        set { cacheLock.withLock { moveSource = newValue } }
    }
    private var moveSource: (@Sendable () -> Conversations)?

    /// The live sessions `account` has records of (`<configDir>/sessions/<pid>.json`), each
    /// checked against the kernel: a record whose process is gone, or is another process
    /// now, is left out. Sorted by pid.
    public func liveProcesses(account: AccountConfig) -> [LiveProcess] {
        if !account.aliasDirs.isEmpty {
            return account.dirVariants.flatMap { liveProcesses(account: $0) }
        }
        let validator = processValidator
        let records = SessionRegistry.sessions(configDir: expandTilde(account.configDir),
                                               isLive: validator.map { check in { check($0.pid) } } ?? SessionRegistry.isLive)
        return records.map { LiveProcess(record: $0, accountName: account.name) }
    }

    /// THE live sessions across `accounts`, one per process: every record (the session's
    /// own words for what it does), then each process the host found that keeps none,
    /// joined to the one session it runs (`RunningClaude.sessionId`, else its transcript:
    /// `attribute`). Every screen reads liveness from here, so none can disagree.
    public func allLiveProcesses(accounts: [AccountConfig]) -> [LiveProcess] {
        var result: [LiveProcess] = []
        var pids = Set<Int32>()
        for record in accounts.flatMap({ liveProcesses(account: $0) }) where pids.insert(record.pid).inserted {
            result.append(record)
        }
        let others = (runningProcesses?() ?? []).filter { !pids.contains($0.pid) }
        if !others.isEmpty {
            let claimed = Set(result.map(\.sessionId).filter { !$0.isEmpty })
            result += Self.attribute(others, accounts: accounts, claimed: claimed, home: NSHomeDirectory())
        }
        return result.sorted { $0.pid < $1.pid }
    }

    /// Processes that keep no record of their own, each joined to exactly one session:
    /// the one its command line names (`--resume`, `--session-id`), else the newest
    /// transcript in its folder written since it started that no other session holds —
    /// the newest process first, so two in one folder take two transcripts. One that
    /// has written nothing yet stays without a session: it runs none of those listed.
    /// Never every session in the folder. The account is the one whose folder the
    /// process's `CLAUDE_CONFIG_DIR` names (unset: `~/.claude` under `home`).
    static func attribute(_ processes: [RunningClaude], accounts: [AccountConfig], claimed: Set<String>,
                          home: String) -> [LiveProcess] {
        var taken = claimed
        var result: [LiveProcess] = []
        let fm = FileManager.default
        let newestFirst = processes.sorted { ($0.startedAt ?? .distantPast) > ($1.startedAt ?? .distantPast) }
        for process in newestFirst {
            let dir = normalizedConfigDir(process.configDir ?? home + "/.claude")
            let account = accounts.first { $0.allConfigDirs.map(normalizedConfigDir).contains(dir) }
            var sessionId = process.sessionId ?? ""
            if sessionId.isEmpty {
                // Claude Code may spell the folder as the kernel does (/private/var/…) or
                // without the /private: look under both.
                let spellings = Set([process.cwd, canonicalPath(process.cwd)]).map { dir + "/projects/" + mangle($0) }
                let since = (process.startedAt ?? .distantPast).addingTimeInterval(-2)
                var best: (id: String, mtime: Date)?
                for folder in spellings {
                    for name in (try? fm.contentsOfDirectory(atPath: folder)) ?? [] {
                        guard let id = sessionID(ofFile: name), !taken.contains(id),
                              let mtime = (try? fm.attributesOfItem(atPath: folder + "/" + name))?[.modificationDate] as? Date,
                              mtime >= since, mtime > (best?.mtime ?? .distantPast) else { continue }
                        best = (id, mtime)
                    }
                }
                sessionId = best?.id ?? ""
            }
            if !sessionId.isEmpty { taken.insert(sessionId) }
            result.append(LiveProcess(pid: process.pid, sessionId: sessionId, cwd: process.cwd, status: "",
                                      accountName: account?.name ?? "", startedAt: process.startedAt, configDir: dir))
        }
        return result
    }

    /// `~/x/` → `/Users/me/x`: one spelling of a config folder to compare.
    static func normalizedConfigDir(_ dir: String) -> String {
        var path = expandTilde(dir)
        while path.count > 1 && path.hasSuffix("/") { path.removeLast() }
        return path
    }

    /// The controlling terminal (`/dev/ttys025`) of the live process running `sessionId`,
    /// for focusing its Terminal.app tab; nil when none runs it or it has no terminal.
    /// From the kernel: no `ps`.
    public func ttyForSession(_ sessionId: String, accounts: [AccountConfig]) -> String? {
        guard let process = allLiveProcesses(accounts: accounts).first(where: { $0.sessionId == sessionId }) else {
            return nil
        }
        return SessionRegistry.terminal(of: process.pid)
    }

    /// Extracts the session id from a `claude --resume <uuid>` or `claude --session-id
    /// <uuid>` command line (cmux launches with `--session-id`). nil for processes
    /// carrying neither flag (a truly bare new session can't be mapped to an id) and
    /// for the cmux wrapper scripts (whose path mentions claude but lacks either flag).
    public static func sessionId(in command: String) -> String? {
        // Accept `--resume <id>`/`--resume=<id>` AND `--session-id <id>`/`--session-id=<id>`
        // (cmux launches Claude with `--session-id`). The equals form would otherwise
        // leave the session unmatchable (read as fresh).
        guard let range = command.range(of: "--resume ") ?? command.range(of: "--resume=")
            ?? command.range(of: "--session-id ") ?? command.range(of: "--session-id=")
        else { return nil }
        let token = command[range.upperBound...].prefix { !$0.isWhitespace }
        let id = String(token)
        return id.count == 36 && id.allSatisfy { $0.isHexDigit || $0 == "-" } ? id : nil
    }

    /// Public seam so callers (AppState's concurrency guard) can inject a liveness
    /// predicate without reaching the internal `processValidator`. Returns a
    /// configured instance, with this one's host processes.
    public func withProcessValidator(_ validator: @escaping (Int32) -> Bool) -> ClaudeService {
        let copy = ClaudeService()
        copy.processValidator = validator
        copy.runningProcesses = runningProcesses
        copy.conversations = conversations
        return copy
    }

    // MARK: - Launch commands

    /// Effort levels accepted by `claude --effort` — the full set per `claude
    /// --help` (low, medium, high, xhigh, max), lowest first. Which of them a model takes
    /// is `ModelCatalog`'s.
    public static let effortLevels = ["low", "medium", "high", "xhigh", "max"]

    /// Candidate install locations for the claude CLI, checked in order.
    /// Injectable for tests.
    static var claudeCandidatePaths: [String] = [
        NSHomeDirectory() + "/.local/bin/claude",
        "/opt/homebrew/bin/claude",
        "/usr/local/bin/claude",
    ]

    /// Absolute path to the claude binary when one of the known install
    /// locations exists, else bare "claude" (PATH lookup). Resolving an
    /// absolute path makes launch commands immune to shells whose init files
    /// never add ~/.local/bin to PATH (fresh cmux workspaces, GUI-spawned
    /// shells) — the recurring "claude not found in PATH" failure.
    public static func claudeExecutable() -> String {
        let fm = FileManager.default
        for path in claudeCandidatePaths where fm.isExecutableFile(atPath: path) {
            return path
        }
        return "claude"
    }

    /// The installed Claude Code's version, from where the binary really is
    /// (`…/versions/2.1.355`, `…/versions/bundles/2.1.355@…/claude.app/…`): no process is
    /// run for it.
    public static func installedVersion() -> String? { version(of: claudeExecutable()) }

    /// The same for any `claude`; nil when its path does not say.
    static func version(of executable: String) -> String? {
        URL(fileURLWithPath: executable).resolvingSymlinksInPath().pathComponents
            .compactMap { $0.prefixMatch(of: #/\d+\.\d+\.\d+/#).map { String($0.output) } }.last
    }

    /// Shell command string for cmux `--command`. Default account (expanded configDir
    /// == $HOME/.claude) needs no env prefix; custom accounts get CLAUDE_CONFIG_DIR.
    /// Optional `model`/`effort` append `--model <id>` / `--effort <level>` (spec §C.6,
    /// applied at launch only — a running process can't be re-modeled, NG1).
    /// `skipPermissions` appends `--dangerously-skip-permissions` (per-project, for
    /// fully-autonomous agents). The binary path, config dir, resume id, model and
    /// effort are single-quote shell-quoted.
    /// One session per id: the same transcript can sit in two dirs of one account
    /// (a copy, a shared-store move); the newer activity wins.
    static func dedupe(_ sessions: [ClaudeSession]) -> [ClaudeSession] {
        var byId: [String: ClaudeSession] = [:]
        var order: [String] = []
        for session in sessions {
            if let existing = byId[session.id] {
                if session.lastActivity > existing.lastActivity { byId[session.id] = session }
            } else {
                byId[session.id] = session
                order.append(session.id)
            }
        }
        return order.compactMap { byId[$0] }
    }

    /// A config dir Claude Code has never run interactively in — the folders
    /// `claude auth login` leaves behind — carries an `oauthAccount` and nothing
    /// else, so the first `claude` in it opens the onboarding wizard as if nobody
    /// were signed in. Stamps `hasCompletedOnboarding` (and the theme, copied from
    /// the default account) into `<configDir>/.claude.json`, touching nothing else.
    /// Never for the default dir itself. Returns whether the file was written.
    ///
    /// The merge goes through `HotJSONFile`: under Claude Code's lock, through a
    /// symlink, keeping the file's mode, and no write for a dir already onboarded. A
    /// `.claude.json` that exists but doesn't parse (caught mid-write, or a bad hand
    /// edit) is left alone and logged, and this returns false: rewriting it with these
    /// two keys would drop the sign-in, the MCP servers and every project's trust.
    @discardableResult
    public static func ensureOnboarded(configDir: String, home: String = NSHomeDirectory()) -> Bool {
        let dir = expandTilde(configDir)
        guard dir != home + "/.claude" else { return false }
        let path = dir + "/.claude.json"
        let fm = FileManager.default
        do {
            let outcome = try HotJSONFile.update(path: path) { existing in
                guard existing["hasCompletedOnboarding"] as? Bool != true else { return existing }
                var object = existing
                object["hasCompletedOnboarding"] = true
                if object["theme"] == nil,
                   let canonical = fm.contents(atPath: home + "/.claude.json"),
                   let canonicalObject = (try? JSONSerialization.jsonObject(with: canonical)) as? [String: Any],
                   let theme = canonicalObject["theme"] {
                    object["theme"] = theme
                }
                return object
            }
            return outcome == .written
        } catch {
            log.error("onboarding not marked done: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }

    private static let log = Logger(subsystem: "dev.artemefimov.brow", category: "ClaudeService")

    /// `browser`: the executable `claude auth login` should open (`$BROWSER`) — Brow's
    /// per-account router, so a re-login from a Grove-launched session lands in
    /// that account's own browser profile instead of the default browser.
    /// `claude`: the binary to run — the host's Path to claude — or nil for the
    /// engine's own guesses (`claudeExecutable()`). `environment`: what the command starts
    /// with instead of the variables built here — the host's own prefix for the account,
    /// already quoted (Brow's `env -u CLAUDE_CONFIG_DIR …` for the default account).
    public static func launchCommand(account: AccountConfig, resume sessionId: String? = nil,
                                     model: String? = nil, effort: String? = nil,
                                     skipPermissions: Bool = false, browser: String? = nil,
                                     claude path: String? = nil, environment: String? = nil,
                                     arguments: [String] = []) -> String {
        let dir = expandTilde(account.configDir)
        let isDefaultAccount = dir == NSHomeDirectory() + "/.claude"
        let chosen = path?.trimmingCharacters(in: .whitespaces)
        let claude = shellQuote(chosen.flatMap { $0.isEmpty ? nil : $0 } ?? claudeExecutable())
        var env: [String] = []
        if let environment, !environment.trimmingCharacters(in: .whitespaces).isEmpty {
            env.append(environment)
        } else {
            if !isDefaultAccount { env.append("CLAUDE_CONFIG_DIR=\(shellQuote(dir))") }
            if let browser, !browser.isEmpty { env.append("BROWSER=\(shellQuote(browser))") }
        }
        var command = env.isEmpty ? claude : env.joined(separator: " ") + " " + claude
        // Guard on non-empty so an empty value (e.g. a hand-edited config with
        // model: "") is treated like nil instead of emitting `--model ''`.
        if let sessionId, !sessionId.isEmpty { command += " --resume \(shellQuote(sessionId))" }
        if let model, !model.isEmpty { command += " --model \(shellQuote(model))" }
        if let effort, !effort.isEmpty { command += " --effort \(shellQuote(effort))" }
        for argument in arguments { command += " " + shellQuote(argument) }
        // A literal flag (no value) — append last so it reads naturally in logs.
        if skipPermissions { command += " --dangerously-skip-permissions" }
        return command
    }
}
