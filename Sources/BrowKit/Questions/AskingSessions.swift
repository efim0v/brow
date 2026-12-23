// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Foundation
import GroveCore

/// A session as the question pages name it.
public struct SessionFacts: Sendable, Equatable, Identifiable {
    /// What the order of the questions is made from.
    public var standing: AskingSession
    public var name: String
    public var project: String?
    public var cwd: String?
    public var configDir: String?
    /// Since when it does what it does.
    public var since: Date?
    /// What it stopped on, in Claude Code's words.
    public var waitingFor: String?
    public var prompt: String?
    public var reply: String?
    /// While it works: "Bash · npm test".
    public var step: String?
    /// Brow can tell it that answers wait: somebody sits by it (`BusWaiter`).
    public var hears = false

    public var id: String { standing.id }
    public var state: SessionState? { standing.state }

    public init(_ standing: AskingSession, name: String, project: String? = nil, cwd: String? = nil, configDir: String? = nil,
                since: Date? = nil, waitingFor: String? = nil, prompt: String? = nil, reply: String? = nil,
                step: String? = nil) {
        self.standing = standing
        self.name = name
        self.project = project
        self.cwd = cwd
        self.configDir = configDir
        self.since = since
        self.waitingFor = waitingFor
        self.prompt = prompt
        self.reply = reply
        self.step = step
    }
}

/// What the rest of Brow knows that the questions need: where accounts live, what projects are
/// called, which account is full.
public struct QuestionSurroundings: Sendable, Equatable {
    public var configDirs: [String] = []
    /// Project names by folder, as the user wrote it.
    public var projects: [String: String] = [:]
    /// Until when an account has nothing left, by its config folder.
    public var fullUntil: [String: Date] = [:]
    /// Claude may leave questions here: then the section is there while it is empty, too.
    public var mayAsk = false
    /// The accounts' places in Brow's colours, by their config folders (`AccountQueue.key`).
    public var colors: [String: Int] = [:]
    /// The names of the sessions that Projects already knows.
    public var names: [String: String] = [:]

    /// The words of a session may be on the screen: the user's own setting for Projects.
    public var showsMessages = true

    public init() {}
}

/// Reads, for the few sessions that asked something, what they are called and what they do now:
/// from their records (`SessionRegistry`) and the ends of their transcripts. Not for the main
/// thread. Used by one queue at a time.
final class AskingSessions {
    private let claude = ClaudeService()
    private let isLive: (RegisteredSession) -> Bool
    /// Where a transcript was found.
    private var paths: [String: String] = [:]
    /// The records of the sessions that run, as last read, by the session's id.
    private var records: [String: RegisteredSession] = [:]

    init(isLive: @escaping (RegisteredSession) -> Bool = SessionRegistry.isLive) { self.isLive = isLive }

    struct Found {
        var asked: [String: SessionFacts] = [:]
        /// Stopped on a dialog of their own, whether they asked something here or not.
        var inTerminal: [SessionFacts] = []
        var working = 0
        /// Those that work, by name, while somebody looks.
        var inWork: [SessionFacts] = []
        /// Every session that runs, when a tree has to be given to one.
        var live: [SessionFacts] = []
    }

    func read(_ ids: Set<String>, places: [String: Asker], around: QuestionSurroundings, withLive: Bool = false, withWork: Bool = false) -> Found {
        let dirs = Self.dirs(places: places, around: around)
        records = running(in: dirs)
        let full = Dictionary(around.fullUntil.map { (AccountQueue.key($0.key), $0.value) }) { max($0, $1) }
        func facts(_ id: String) -> SessionFacts {
            let (record, place) = (records[id], places[id])
            let cwd = record?.cwd ?? place?.cwd
            let configDir = record?.configDir ?? place?.configDir
            let path = transcript(of: id, cwd: cwd, dirs: dirs)
            let preview = path.flatMap { claude.preview(ofTranscriptAt: $0) }
            let live = record.map { LiveProcess(pid: $0.pid, sessionId: id, cwd: $0.cwd, status: $0.status?.rawValue ?? "", accountName: "", waitingFor: $0.waitingFor) }
            let state = SessionState.of(live, turn: preview?.turn)
            let ended = preview?.at ?? path.flatMap(Self.changed)
            let standing = AskingSession(id: id, state: state, worksInBackground: record?.status == .shell,
                                         closedSince: state == .closed ? ended : nil,
                                         fullUntil: configDir.flatMap { full[AccountQueue.key($0)] })
            return SessionFacts(standing, name: around.names[id] ?? preview?.title ?? record?.name ?? cwd.map { ($0 as NSString).lastPathComponent } ?? "A session",
                                project: cwd.map { Self.project(of: $0, in: around.projects) }, cwd: cwd, configDir: configDir,
                                since: state == .closed ? ended : record?.statusUpdatedAt ?? ended, waitingFor: record?.waitingFor,
                                prompt: around.showsMessages ? preview?.prompt : nil, reply: around.showsMessages ? preview?.reply : nil,
                                step: preview?.turn == .tool ? [preview?.tool, preview?.pendingInput].compactMap { $0 }.joined(separator: " · ") : nil)
        }
        var found = Found()
        for id in ids { found.asked[id] = facts(id) }
        let people = records.values.filter { $0.kind == nil || $0.kind == "interactive" }
        found.inTerminal = people.filter { $0.status == .waiting }.map { found.asked[$0.sessionId] ?? facts($0.sessionId) }
            .sorted { ($0.since ?? .distantPast, $0.id) < ($1.since ?? .distantPast, $1.id) }
        let busy = people.filter { $0.status == .busy }
        found.working = busy.count
        if withWork {
            found.inWork = busy.map { found.asked[$0.sessionId] ?? facts($0.sessionId) }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        }
        if withLive {
            found.live = people.map { found.asked[$0.sessionId] ?? facts($0.sessionId) }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        }
        return found
    }

    private static func dirs(places: [String: Asker], around: QuestionSurroundings) -> [String] {
        let dirs = unique(around.configDirs + places.values.compactMap(\.configDir))
        return dirs.isEmpty ? [NSHomeDirectory() + "/.claude"] : dirs
    }

    private func running(in dirs: [String]) -> [String: RegisteredSession] {
        Dictionary(dirs.flatMap { SessionRegistry.sessions(configDir: $0, isLive: isLive) }.map { ($0.sessionId, $0) }) { first, _ in first }
    }

    /// Whether these sessions, nil: any, have done something since they were last read. It costs a
    /// look at their records, a few hundred bytes each, and nothing else.
    func haveMoved(_ ids: Set<String>?, places: [String: Asker], around: QuestionSurroundings) -> Bool {
        func own(_ records: [String: RegisteredSession]) -> [String: RegisteredSession] { ids.map { ids in records.filter { ids.contains($0.key) } } ?? records }
        return own(running(in: Self.dirs(places: places, around: around))) != own(records)
    }

    /// What to watch to hear of that. Claude Code writes a new state into the record in place, which
    /// its folder does not say, so it is the files; and the folders for a session without a record, which
    /// may start again, or for all of them.
    func watched(_ ids: Set<String>?, places: [String: Asker], around: QuestionSurroundings) -> [String] {
        let own = ids.map { ids in records.filter { ids.contains($0.key) } } ?? records
        let files = own.values.map { expandTilde($0.configDir) + "/sessions/\($0.pid).json" }.sorted()
        guard ids.map({ $0.contains { records[$0] == nil } }) ?? true else { return files }
        return Self.dirs(places: places, around: around).map { expandTilde($0) + "/sessions" } + files
    }

    private static func unique(_ dirs: [String]) -> [String] {
        var seen = Set<String>()
        return dirs.filter { seen.insert(AccountQueue.key($0)).inserted }
    }

    /// The name of the project `cwd` lies in: the one the user gave it, else its folder's.
    static func project(of cwd: String, in projects: [String: String]) -> String {
        let root = projects.keys.filter { cwd == $0 || cwd.hasPrefix($0 + "/") }.max { $0.count < $1.count }
        return root.flatMap { projects[$0] } ?? (cwd as NSString).lastPathComponent
    }

    private static func changed(_ path: String) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date
    }

    /// The transcript, under the folder its session says it works in or, after it moved, any other.
    private func transcript(of id: String, cwd: String?, dirs: [String]) -> String? {
        let files = FileManager.default
        if let known = paths[id], files.fileExists(atPath: known) { return known }
        guard !id.isEmpty, !id.contains("/") else { return nil }
        let roots = dirs.map { expandTilde($0) + "/projects" }
        func newest(_ paths: [String]) -> String? {
            paths.filter { files.fileExists(atPath: $0) }.max { (Self.changed($0) ?? .distantPast) < (Self.changed($1) ?? .distantPast) }
        }
        let expected = cwd.map { cwd in newest(roots.map { "\($0)/\(ClaudeService.mangle(cwd))/\(id).jsonl" }) } ?? nil
        let path = expected ?? newest(roots.flatMap { root in ((try? files.contentsOfDirectory(atPath: root)) ?? []).map { "\(root)/\($0)/\(id).jsonl" } })
        if let path { paths[id] = path }
        return path
    }
}
