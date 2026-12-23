// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Darwin
import Foundation

/// Counts what one conversation has used. The session page keeps one while it is open and asks
/// it again when the session has gone on:
///
///     let counter = SessionUsageCounter(sessionId: id, configDirs: dirs)
///     let usage = try await counter.count(runningSince: record.startedAt) { progress in … }
///
/// The first count of a conversation reads all of its files, which can be gigabytes; every
/// later one, also after a restart, what they gained (`UsageLedger`).
///
/// - Queue: call it from anywhere, the main actor too. Nothing is read on the caller's thread:
///   counting has a serial queue of its own at `qos`, and a few threads for the subagents.
///   `.utility` is right for a page; at `.background` a large first count takes minutes.
/// - How often: when the page opens, then when a transcript has grown, a subagent works or the
///   session started or stopped; one count at a time, and five seconds of rest after each: every
///   count looks at every file of every subagent, tenths of a second for thousands of them.
/// - Progress: comes on a background thread, first after a tenth of a second, so a count that
///   says nothing is a short one. Say "counting" when there are no numbers yet; keep the last
///   ones when there are.
/// - Before the numbers: `outline` gets what needs no count, once the files are found: how full
///   the context is, when the session began, its subagents. Ask for it while there are no
///   numbers to show.
/// - Cancelling: cancel the task that awaits `count`. It throws `CancellationError`, and what was
///   read stays counted, here and on disk. When the page closes, `save()` after that.
/// - Do not trust: with `isTrustworthy` false show no number that comes from usage: no tokens, no
///   models, no context, also none beside a working subagent. Say that this version cannot count
///   the session, not "0", and go on asking. How many subagents were started and which ones work
///   is known without usage.
/// - No transcript yet: `GroveError.io`. A session has none before its first message.
public final class SessionUsageCounter: @unchecked Sendable {
    /// A subagent that wrote nothing for this long is not taken for working, whatever its
    /// files say: Claude Code can go without marking the ones that went with it.
    static let quiet: TimeInterval = 15 * 60
    /// The state is written again at most this often: it is only there to save reading.
    static let saveInterval: TimeInterval = 30
    static let threads = max(1, min(4, ProcessInfo.processInfo.activeProcessorCount / 2))

    public let sessionId: String
    private let transcripts: SessionTranscripts
    private let folder: URL?
    private let queue: DispatchQueue

    // Everything below is touched on `queue` only, but for `ledger`, which its reading threads
    // share under `lock`.
    private let lock = NSLock()
    private var ledger: UsageLedger?
    private var savedAt: Date?
    private var hasUnsaved = false
    /// The parsed journals of workflow runs, by folder, as of a size.
    private var journals: [String: (stat: SessionTranscripts.Stat, over: Set<String>)] = [:]
    private var reads = 0

    /// `configDirs`: every account's folder. `folder` keeps the counts between runs; nil
    /// keeps nothing.
    public init(sessionId: String, configDirs: [String], folder: URL? = SessionUsageCounter.defaultFolder(),
                qos: DispatchQoS = .utility) {
        self.sessionId = sessionId.lowercased()
        transcripts = SessionTranscripts(configDirs: configDirs)
        self.folder = folder
        queue = DispatchQueue(label: "dev.artemefimov.brow.session-usage", qos: qos)
    }

    /// `~/Library/Application Support/Brow/usage`, or `usage` in the folder `BROW_STATE_DIR`
    /// names: for a test, or a script that must not touch the app's own files.
    public static func defaultFolder(home: String = NSHomeDirectory(),
                                     environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        if let other = environment["BROW_STATE_DIR"], other.hasPrefix("/") {
            return URL(fileURLWithPath: other, isDirectory: true).appendingPathComponent("usage", isDirectory: true)
        }
        return URL(fileURLWithPath: home).appendingPathComponent("Library/Application Support/Brow/usage", isDirectory: true)
    }

    /// The bytes of transcripts read so far: tests check that none is read twice.
    var bytesRead: Int { lock.withLock { reads } }

    /// Reads what is new and returns the numbers.
    ///
    /// `runningSince` is when the session's process started (`RegisteredSession.startedAt`),
    /// nil when none runs: then no subagent works. `progress` is called on a background
    /// thread, about ten times a second, while there is more than a moment's reading; `outline`
    /// on one too, before the first bytes are read.
    /// Throws `CancellationError` when the task was cancelled, `GroveError.io` when no account
    /// holds the session.
    public func count(runningSince: Date? = nil, now: Date = Date(), calendar: Calendar = .current,
                      progress: (@Sendable (SessionUsageProgress) -> Void)? = nil,
                      outline: (@Sendable (SessionOutline) -> Void)? = nil) async throws -> SessionUsage {
        let stop = StopFlag()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                queue.async {
                    continuation.resume(with: Result {
                        try self.run(runningSince: runningSince, now: now, calendar: calendar, stop: stop, outline: outline,
                                     progress: progress)
                    })
                }
            }
        } onCancel: { stop.set() }
    }

    /// Writes the count to disk if it has moved on since it was: for a page that closes.
    public func save() async {
        await withCheckedContinuation { continuation in
            queue.async {
                self.write(at: Date(), always: true)
                continuation.resume()
            }
        }
    }

    // MARK: - counting

    /// A session of the conversation: this one, or one it was copied from.
    private struct Member {
        let id: String
        let files: SessionTranscripts.Session
        /// What an earlier session did after the copy was made is another conversation's.
        var until: Double?
        let isOwn: Bool
    }

    /// A file to read.
    private struct Source {
        let key: UInt64
        let path: String
        let stat: SessionTranscripts.Stat
        /// When its session was made, and when this conversation left it.
        let born: Double
        let until: Double?
        let isSubagent: Bool
        /// The session's own transcript, not that of one it was copied from.
        let isOwn: Bool

        init(_ copy: SessionTranscripts.Copy, number: Int, of id: String, member: Member, isSubagent: Bool) {
            key = SessionUsageCounter.key(id, copy: number)
            path = copy.path
            stat = copy.stat
            born = member.files.born.timeIntervalSince1970
            until = member.until
            self.isSubagent = isSubagent
            isOwn = member.isOwn && !isSubagent
        }
    }

    private func run(runningSince: Date?, now: Date, calendar: Calendar, stop: StopFlag, outline: (@Sendable (SessionOutline) -> Void)?,
                     progress: (@Sendable (SessionUsageProgress) -> Void)?) throws -> SessionUsage {
        if stop.isSet { throw CancellationError() }
        guard let own = transcripts.session(sessionId) else {
            throw GroveError.io("no transcript of session \(sessionId)")
        }
        let today = calendar.startOfDay(for: now)
        let week = calendar.date(byAdding: .day, value: -6, to: today) ?? today.addingTimeInterval(-6 * 86_400)
        let todayQuarter = UsageLedger.quarter(of: Int(today.timeIntervalSince1970))
        let weekQuarter = UsageLedger.quarter(of: Int(week.timeIntervalSince1970))

        if ledger == nil { ledger = start(own: own) }
        if ledger?.keeps(since: weekQuarter) == false { ledger = fresh(own: own) }

        let meter = Meter(report: progress)
        var members: [Member] = []
        var subagents: [(agent: SessionTranscripts.Subagent, member: Member)] = []
        // A second round when the transcript itself has just named sessions it was copied from.
        for _ in 0..<2 {
            let ancestors = ledger?.ancestors ?? []
            members = self.members(own: own, ancestors: ancestors)
            subagents = self.subagents(of: members)
            if let outline, !stop.isSet {
                outline(self.outline(members: members, subagents: subagents, runningSince: runningSince, now: now))
            }
            // The copy that goes on comes last: its context is the conversation's.
            let mains = members.flatMap { member in
                member.files.transcripts.enumerated().reversed().map {
                    Source($0.element, number: $0.offset, of: member.id, member: member, isSubagent: false)
                }
            }
            let others = subagents.flatMap { agent, member in
                agent.transcripts.enumerated().map {
                    Source($0.element, number: $0.offset, of: agent.id, member: member, isSubagent: true)
                }
            }
            let files = mains + others
            meter.begin(done: files.reduce(0) { sum, file in
                // One that is shorter than what was read of it is read from its start.
                let offset = ledger?.files[file.key]?.offset ?? 0
                return sum + (!isDue(file) ? file.stat.size : offset <= file.stat.size ? offset : 0)
            }, of: files.reduce(0) { $0 + $1.stat.size })
            read(mains.filter(isDue), then: others.filter(isDue).sorted { $0.stat.size > $1.stat.size }, meter: meter, stop: stop)
            if stop.isSet {
                write(at: now, always: true)
                throw CancellationError()
            }
            if ledger?.ancestors == ancestors { break }
        }

        // Nine days: today in the time zone furthest ahead and the week in the one furthest
        // behind are both still apart.
        ledger?.fold(before: UsageLedger.quarter(of: Int(now.timeIntervalSince1970) - 9 * 86_400))
        write(at: now, always: false)
        var usage = usage(members: members, subagents: subagents, today: todayQuarter, week: weekQuarter,
                          runningSince: runningSince, now: now)
        usage.day = today
        return usage
    }

    /// `copy`: 0 for the one written last (`SessionTranscripts.Session`). When another one goes
    /// on, both are read from their start, and add only what is new.
    private static func key(_ id: String, copy: Int = 0) -> UInt64 {
        var id = copy == 0 ? id : "\(id)/\(copy)"
        return id.withUTF8 { $0.hashed }
    }

    /// The count to go on from: the one on disk; for a session just copied from another, that
    /// one's, so that a move to another account does not mean reading gigabytes again.
    private func start(own: SessionTranscripts.Session) -> UsageLedger {
        if let saved = load(sessionId) { return saved }
        return fresh(own: own)
    }

    private func fresh(own: SessionTranscripts.Session) -> UsageLedger {
        let ancestors = ancestors(nearTheTopOf: own, of: sessionId)
        var born = own.born
        for ancestor in ancestors.reversed() {
            let id = ancestor.uuidString.lowercased()
            // Only when all it counted was before the copy was made: else its count holds what
            // is not this conversation's, and cannot be taken apart.
            if var saved = load(id),
               saved.files.values.allSatisfy({ Double($0.newest) <= born.timeIntervalSince1970 }) {
                saved.ancestors = ancestors
                saved.contextIsOwn = false
                return saved
            }
            guard let files = transcripts.session(id) else { continue }
            born = min(born, files.born)
        }
        var ledger = UsageLedger()
        ledger.ancestors = ancestors
        return ledger
    }

    private func members(own: SessionTranscripts.Session, ancestors: [UUID]) -> [Member] {
        var members = [Member(id: sessionId, files: own, until: nil, isOwn: true)]
        var born = own.born
        for ancestor in ancestors.reversed() {
            let id = ancestor.uuidString.lowercased()
            guard id != sessionId, let files = transcripts.session(id) else { continue }
            members.append(Member(id: id, files: files, until: born.timeIntervalSince1970, isOwn: false))
            born = min(born, files.born)
        }
        return members.reversed()
    }

    /// Each subagent once: a move takes the subagents' files along, and then the newest
    /// session's copy is the one that goes on.
    private func subagents(of members: [Member]) -> [(agent: SessionTranscripts.Subagent, member: Member)] {
        var byId: [String: (agent: SessionTranscripts.Subagent, member: Member)] = [:]
        for member in members {
            for agent in SessionTranscripts.subagents(in: member.files.folders) { byId[agent.id] = (agent, member) }
        }
        return Array(byId.values)
    }

    private func isDue(_ source: Source) -> Bool {
        guard let file = ledger?.files[source.key] else { return true }
        return file.size != source.stat.size || file.modified != source.stat.modified
    }

    /// The transcripts of the sessions one after the other, the first session's first; then
    /// the subagents', several at a time. So a message that both a session and a fork of it
    /// hold is the session's.
    private func read(_ mains: [Source], then others: [Source], meter: Meter, stop: StopFlag) {
        let pieces = TranscriptPieces()
        for source in mains where !stop.isSet { read(source, with: pieces, meter: meter, stop: stop) }
        guard others.count > 1 else {
            if let only = others.first, !stop.isSet { read(only, with: pieces, meter: meter, stop: stop) }
            return
        }
        let next = Counter()
        DispatchQueue.concurrentPerform(iterations: min(Self.threads, others.count)) { _ in
            let pieces = TranscriptPieces()
            while !stop.isSet, let source = others[safe: next.take()] {
                read(source, with: pieces, meter: meter, stop: stop)
            }
        }
    }

    private func read(_ source: Source, with pieces: TranscriptPieces, meter: Meter, stop: StopFlag) {
        let descriptor = open(source.path, O_RDONLY | O_CLOEXEC)
        guard descriptor >= 0 else { return }
        defer { close(descriptor) }
        var file = lock.withLock { ledger?.files[source.key] } ?? UsageLedger.File()
        // A file that is shorter, or whose bytes before the mark are others, was written anew:
        // from its start then. What it held before was used all the same and stays counted.
        if file.offset > 0,
           source.stat.size < file.offset || TranscriptPieces.mark(descriptor, before: file.offset) != file.mark {
            file.offset = 0
        }

        var message: UInt64 = 0, seen = 0, seconds: Int?
        var modelText: [UInt8] = [], model: UInt8 = 0
        var context: Int?, ancestors: [UUID]?
        var noted: UInt64 = 0, replies = 0, unread = 0, newest = UsageLedger.Newest()
        let from = file.offset
        file.offset = pieces.read(descriptor, from: file.offset, to: source.stat.size) { bytes in
            meter.add(bytes)
            return !stop.isSet
        } line: { bytes, at, isWhole in
            guard let line = UsageLine(bytes, needsTime: file.first == 0) else { return }
            if file.first == 0, line.kind != .reply, let time = line.time { file.first = Int(time) }
            switch line.kind {
            case .other:
                return
            case .lineage:
                // A compaction of a session that is nobody's copy names only the session.
                if source.isOwn, isWhole, let named = Self.ancestors(in: bytes, of: sessionId), !named.isEmpty { ancestors = named }
            case .compaction:
                guard !source.isSubagent else { return }
                if let until = source.until, (line.time ?? .infinity) > until { return }
                if let time = line.time { file.newest = max(file.newest, Int(time)) }
                // The marks a copy took over come with their old times.
                if (line.time ?? .infinity) > source.born || ledger?.ancestors.isEmpty != false { context = 0 }
            case .reply:
                let id = line.message != 0 ? line.message : source.key ^ UInt64(at + 1)
                // The next block of the same message, which says the same.
                if id == message, line.tokens.written <= seen { return }
                let time = id == message ? seconds.map(Double.init) : line.time
                if let time, time > 0 { file.first = file.first == 0 ? Int(time) : min(file.first, Int(time)) }
                if let time, let until = source.until, time > until { return }
                if let time { file.newest = max(file.newest, Int(time)) }
                if id != noted {
                    noted = id
                    replies += 1
                    let isRead = line.hasUsage && time != nil
                    if !isRead { unread += 1 }
                    newest.add(at: time.map { Int($0) } ?? source.stat.modified / 1_000_000_000, isRead: isRead)
                }
                guard line.hasUsage else { return }
                file.ended = line.endsTurn
                // An error Claude Code wrote itself, or a fork's copy of a message: the copies
                // say 0, the original has the numbers.
                guard !line.tokens.isZero else { return }
                if let name = line.model, !name.elementsEqual(modelText) || file.model == 0 {
                    modelText = Array(name)
                    model = lock.withLock { ledger?.model(String(decoding: name, as: UTF8.self)) } ?? 0
                    file.model = model + 1
                } else if line.model == nil {
                    modelText = []
                    model = lock.withLock { ledger?.model("") } ?? 0
                }
                message = id
                seen = line.tokens.written
                seconds = time.map { Int($0) }
                let isSubagent = source.isSubagent || line.isSidechain
                file.tokens += lock.withLock {
                    ledger?.add(message: id, tokens: line.tokens, seconds: seconds, model: model, bySubagent: isSubagent)
                } ?? TokenCount()
                if !isSubagent { context = line.tokens.newInput + line.tokens.cacheRead }
            }
        }
        // Stopped half way, the file is due again.
        (file.size, file.modified) = stop.isSet ? (-1, 0) : (source.stat.size, source.stat.modified)
        file.mark = TranscriptPieces.mark(descriptor, before: file.offset)

        lock.withLock {
            ledger?.files[source.key] = file
            ledger?.note(replies: replies, unread: unread, newest: newest)
            if !source.isSubagent, let context, source.isOwn || ledger?.contextIsOwn == false {
                ledger?.context = context
                ledger?.contextIsOwn = source.isOwn
            }
            if let ancestors { ledger?.ancestors = ancestors }
            reads += file.offset - from
            hasUnsaved = true
        }
    }

    // MARK: - where it was copied from

    /// How much of a transcript is looked through for the sessions it was copied from, before
    /// it is counted. The record stands near the top of a copy; one that comes later is found
    /// when the file is read.
    static let top = 8 << 20

    private func ancestors(nearTheTopOf session: SessionTranscripts.Session, of id: String, depth: Int = 0) -> [UUID] {
        let descriptor = open(session.transcripts[0].path, O_RDONLY | O_CLOEXEC)
        guard descriptor >= 0 else { return [] }
        defer { close(descriptor) }
        var info = stat()
        guard fstat(descriptor, &info) == 0 else { return [] }
        var found: [UUID]?, parent: UUID?
        _ = TranscriptPieces().read(descriptor, from: 0, to: min(Int(info.st_size), Self.top)) { _ in
            found == nil
        } line: { bytes, _, isWhole in
            guard found == nil, isWhole else { return }
            if bytes.holds(#""type":"derived-from""#), UsageLine(bytes)?.kind == .lineage {
                found = Self.ancestors(in: bytes, of: id).flatMap { $0.isEmpty ? nil : $0 }
            } else if parent == nil, bytes.holds(#""forkedFrom":{"#) {
                // A copy that has not ended yet may hold no record: its messages say it too.
                let object = (try? JSONSerialization.jsonObject(with: Data(buffer: bytes))) as? [String: Any]
                parent = ((object?["forkedFrom"] as? [String: Any])?["sessionId"] as? String)
                    .flatMap(UUID.init(uuidString:)).flatMap { $0.uuidString.lowercased() == id ? nil : $0 }
            }
        }
        if let found { return found }
        // The messages name the last session only; that one's own top says where it came from.
        guard let parent, depth < 50 else { return [] }
        let before = transcripts.session(parent.uuidString.lowercased()).map {
            ancestors(nearTheTopOf: $0, of: parent.uuidString.lowercased(), depth: depth + 1)
        } ?? []
        return before.filter { $0 != parent && $0.uuidString.lowercased() != id } + [parent]
    }

    /// The sessions a `derived-from` record names, in its order and each once, without the
    /// session itself (a compaction names that).
    private static func ancestors(in line: JSONWalker.Bytes, of id: String) -> [UUID]? {
        guard let object = (try? JSONSerialization.jsonObject(with: Data(buffer: line))) as? [String: Any],
              let sessions = object["sessions"] as? [[String: Any]] else { return nil }
        var seen: Set<UUID> = []
        return sessions.compactMap { ($0["id"] as? String).flatMap(UUID.init(uuidString:)) }
            .filter { $0.uuidString.lowercased() != id && seen.insert($0).inserted }
    }

    // MARK: - the numbers

    private func usage(members: [Member], subagents: [(agent: SessionTranscripts.Subagent, member: Member)],
                       today: Int32, week: Int32, runningSince: Date?, now: Date) -> SessionUsage {
        guard let ledger else { return SessionUsage() }
        var usage = SessionUsage(today: ledger.span(since: today), sevenDays: ledger.span(since: week),
                                 all: ledger.span(since: nil))
        usage.contextTokens = ledger.context > 0 ? ledger.context : nil
        usage.startedAt = members.flatMap { member in
            member.files.transcripts.indices.compactMap { ledger.files[Self.key(member.id, copy: $0)]?.first }
        }.filter { $0 > 0 }.min()
            .map { Date(timeIntervalSince1970: Double($0)) }
        usage.isTrustworthy = ledger.isTrustworthy
        usage.subagents = started(subagents, runningSince: runningSince, now: now) { agent, _ in
            ledger.files[Self.key(agent.id)].map { Known($0, in: ledger) }
        }
        return usage
    }

    /// What the count will say later, from what is there already and both ends of the files it has
    /// not read: of a subagent's, only where it matters.
    private func outline(members: [Member], subagents: [(agent: SessionTranscripts.Subagent, member: Member)],
                         runningSince: Date?, now: Date) -> SessionOutline {
        let pieces = TranscriptPieces()
        func first(_ copy: SessionTranscripts.Copy, _ key: UInt64) -> Int? {
            (ledger?.files[key]?.first).flatMap { $0 > 0 ? $0 : nil } ?? Self.firstTime(copy, with: pieces)
        }
        var outline = SessionOutline()
        outline.startedAt = members.flatMap { member in
            member.files.transcripts.enumerated().compactMap { first($0.element, Self.key(member.id, copy: $0.offset)) }
        }.min().map { Date(timeIntervalSince1970: Double($0)) }
        // Its own newest message, else that of the session it was copied from before it was.
        for member in members.reversed() {
            guard let copy = member.files.transcripts.first, let end = Self.newestLine(copy, that: { line in
                if line.isSidechain { return false }
                if let until = member.until, (line.time ?? .infinity) > until { return false }
                // The marks a copy took over come with their old times.
                return line.kind == .reply || members.count == 1 || (line.time ?? .infinity) > member.files.born.timeIntervalSince1970
            }) else { continue }
            let context = end.kind == .compaction ? 0 : end.tokens.newInput + end.tokens.cacheRead
            outline.contextTokens = context > 0 ? context : nil
            break
        }
        outline.subagents = started(subagents, runningSince: runningSince, now: now) { agent, until in
            guard let copy = agent.transcripts.first else { return nil }
            // Written for the last time before the conversation left it, it began before that too.
            if let until, copy.stat.modifiedAt.timeIntervalSince1970 <= until { return nil }
            let key = Self.key(agent.id)
            if let ledger, let file = ledger.files[key], file.size == copy.stat.size, file.modified == copy.stat.modified {
                var known = Known(file, in: ledger)
                known.tokens = TokenCount()
                return known
            }
            let end = Self.newestLine(copy)
            return Known(first: first(copy, key) ?? 0, ended: end?.endsTurn == true, model: end?.model)
        }
        return outline
    }

    /// The time of a transcript's first line that has one.
    private static func firstTime(_ copy: SessionTranscripts.Copy, with pieces: TranscriptPieces) -> Int? {
        let descriptor = open(copy.path, O_RDONLY | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        defer { close(descriptor) }
        var found: Int?
        _ = pieces.read(descriptor, from: 0, to: min(copy.stat.size, TranscriptPieces.piece)) { _ in found == nil } line: { bytes, _, _ in
            if found == nil { found = UsageLine(bytes, needsTime: true)?.time.map { Int($0) } }
        }
        return found
    }

    /// The newest message Claude wrote, or a compaction after it, `that` counts.
    private static func newestLine(_ copy: SessionTranscripts.Copy, that: (UsageLine) -> Bool = { _ in true })
        -> (kind: UsageLine.Kind, tokens: TokenCount, model: String?, endsTurn: Bool)? {
        var size = TranscriptTail.window
        while let tail = TranscriptTail.read(path: copy.path, bytes: size) {
            var found: (kind: UsageLine.Kind, tokens: TokenCount, model: String?, endsTurn: Bool)?
            TranscriptTail.forEachLineFromTheEnd(of: tail.data, startsMidFile: tail.offset > 0) { bytes in
                guard let line = UsageLine(bytes), line.kind == .compaction || (line.kind == .reply && line.hasUsage && !line.tokens.isZero),
                      that(line) else { return true }
                found = (line.kind, line.tokens, line.model.map { String(decoding: $0, as: UTF8.self) }, line.endsTurn)
                return false
            }
            if found != nil || tail.offset == 0 || size >= TranscriptTail.maxWindow { return found }
            size = min(size * 4, TranscriptTail.maxWindow)
        }
        return nil
    }

    /// What is known of a subagent's transcript.
    private struct Known {
        /// The first time in it, in seconds since 1970; 0 when it has none.
        var first: Int
        /// Its newest reply ended the turn.
        var ended: Bool
        /// Of that reply.
        var model: String?
        var tokens = TokenCount()

        init(first: Int, ended: Bool, model: String?) { (self.first, self.ended, self.model) = (first, ended, model) }

        init(_ file: UsageLedger.File, in ledger: UsageLedger) {
            self.init(first: file.first, ended: file.ended, model: file.model > 0 ? ledger.models[Int(file.model) - 1] : nil)
            tokens = file.tokens
        }
    }

    /// `known`: what a subagent's transcript says. With a time, only what began after it is asked
    /// for.
    private func started(_ subagents: [(agent: SessionTranscripts.Subagent, member: Member)], runningSince: Date?, now: Date,
                         known: (SessionTranscripts.Subagent, Double?) -> Known?) -> SessionUsage.Subagents {
        var result = SessionUsage.Subagents()
        var workflows: Set<String> = []
        for (agent, member) in subagents where SessionTranscripts.isAgentId(agent.id) {
            // One an earlier session started after this conversation had left it.
            if let until = member.until, let began = began(agent, after: until, known: known(agent, until)), began > until { continue }
            if let run = agent.workflow {
                result.startedByWorkflows += 1
                workflows.insert((run as NSString).lastPathComponent)
            } else {
                result.startedBySession += 1
            }
        }
        result.workflows = workflows.count
        if let runningSince {
            result.working = working(among: subagents.filter(\.member.isOwn).map(\.agent), since: runningSince, now: now) { known($0, nil) }
        }
        return result
    }

    /// When a subagent started: the first time in its transcript. One forked with the whole
    /// conversation may begin with a copy of it, old times and all; that one started when its
    /// file was made. For the others the file says nothing: a move makes it anew. The sidecar
    /// that tells them apart is read only for a file younger than `after`.
    private func began(_ agent: SessionTranscripts.Subagent, after: Double = 0, sidecar: SessionTranscripts.Sidecar? = nil,
                       known: Known?) -> Double? {
        guard let first = known?.first, first > 0 else { return nil }
        guard let born = agent.transcript?.born.timeIntervalSince1970, born > max(after, Double(first)),
              (sidecar ?? SessionTranscripts.Sidecar(path: agent.sidecar))?.isFork == true else { return Double(first) }
        return born
    }

    /// The subagents at work: written to since the session's process started and lately, and
    /// not over by what Claude Code notes when one ends — in its sidecar, or, for a workflow's,
    /// in the run's journal. One that waits for a subagent of its own works too, however long.
    private func working(among agents: [SessionTranscripts.Subagent], since start: Date, now: Date,
                         known: (SessionTranscripts.Subagent) -> Known?) -> [WorkingSubagent] {
        var found: [String: WorkingSubagent] = [:]
        var parents: [String] = []

        func look(at agent: SessionTranscripts.Subagent, waits: Bool) {
            guard found[agent.id] == nil, let stat = agent.transcript, stat.modifiedAt >= start,
                  SessionTranscripts.isAgentId(agent.id) else { return }
            let silence = now.timeIntervalSince(stat.modifiedAt)
            guard waits || silence < Self.quiet else { return }
            let file = known(agent)
            guard waits || !(file?.ended == true && silence > 60) else { return }
            if let run = agent.workflow, finished(inWorkflow: run).contains(agent.id) { return }
            let sidecar = SessionTranscripts.Sidecar(path: agent.sidecar)
            // Taken up again after it had finished, it writes on and the note is older.
            if let sidecar, sidecar.isOver, stat.modifiedAt.timeIntervalSince(sidecar.writtenAt) < 2 { return }
            found[agent.id] = WorkingSubagent(
                id: agent.id, description: sidecar?.description, model: file?.model ?? sidecar?.model,
                startedAt: began(agent, sidecar: sidecar, known: file).map(Date.init(timeIntervalSince1970:)),
                tokens: file?.tokens ?? TokenCount(), startedByWorkflow: agent.workflow != nil)
            if let parent = sidecar?.parent { parents.append(parent) }
        }

        for agent in agents { look(at: agent, waits: false) }
        if !parents.isEmpty {
            let byId = Dictionary(agents.map { ($0.id, $0) }) { first, _ in first }
            while let parent = parents.popLast() { byId[parent].map { look(at: $0, waits: true) } }
        }
        return found.values.sorted { ($0.startedAt ?? now, $0.id) < ($1.startedAt ?? now, $1.id) }
    }

    private func finished(inWorkflow folder: String) -> Set<String> {
        guard let stat = SessionTranscripts.Stat(path: folder + "/journal.jsonl") else { return [] }
        if let known = journals[folder], known.stat == stat { return known.over }
        let over = SessionTranscripts.finished(inWorkflow: folder)
        journals[folder] = (stat, over)
        return over
    }

    // MARK: - on disk

    private func file(of id: String) -> URL? { folder?.appendingPathComponent(id + ".usage") }

    private func load(_ id: String) -> UsageLedger? {
        guard let url = file(of: id), let data = FileManager.default.contents(atPath: url.path) else { return nil }
        return UsageLedger(data)
    }

    /// Whole or not at all, for the user alone. A count that cannot be written is not an error:
    /// the next one reads more.
    private func write(at now: Date, always: Bool) {
        guard hasUnsaved, let folder, let url = file(of: sessionId), let ledger,
              always || savedAt.map({ now.timeIntervalSince($0) >= Self.saveInterval }) ?? true else { return }
        let fm = FileManager.default
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let draft = folder.appendingPathComponent(".\(sessionId).\(getpid())-\(UUID().uuidString.prefix(8))")
        guard fm.createFile(atPath: draft.path, contents: ledger.encoded(), attributes: [.posixPermissions: 0o600]) else { return }
        guard rename(draft.path, url.path) == 0 else { unlink(draft.path); return }
        if savedAt == nil { Self.sweep(folder, now: now) }
        savedAt = now
        hasUnsaved = false
    }

    /// Counts nobody has asked for in two months go: reading brings them back.
    private static func sweep(_ folder: URL, now: Date) {
        for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] {
            let path = folder.appendingPathComponent(name).path
            if let stat = SessionTranscripts.Stat(path: path), now.timeIntervalSince(stat.modifiedAt) > 60 * 86_400 { unlink(path) }
        }
    }
}

// MARK: - helpers of the reading threads

/// Set from the task that cancels, read by the threads that read.
private final class StopFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isSet: Bool { lock.withLock { value } }
    func set() { lock.withLock { value = true } }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    func take() -> Int { lock.withLock { defer { value += 1 }; return value } }
}

/// Adds up what the threads read, and reports it now and then.
private final class Meter: @unchecked Sendable {
    private let lock = NSLock()
    private let report: (@Sendable (SessionUsageProgress) -> Void)?
    private var read = 0
    private var toRead = 0
    private var reportedAt = DispatchTime.now()

    init(report: (@Sendable (SessionUsageProgress) -> Void)?) { self.report = report }

    /// `done` of `all` bytes were read before.
    func begin(done: Int, of all: Int) { lock.withLock { (read, toRead) = (done, all) } }

    func add(_ bytes: Int) {
        guard let report else { return }
        let due: SessionUsageProgress? = lock.withLock {
            read += bytes
            let now = DispatchTime.now()
            guard now.uptimeNanoseconds - reportedAt.uptimeNanoseconds >= 100_000_000 else { return nil }
            reportedAt = now
            return SessionUsageProgress(bytesRead: read, bytesToRead: toRead)
        }
        if let due { report(due) }
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? { index < count ? self[index] : nil }
}

private extension UnsafeBufferPointer where Element == UInt8 {
    func holds(_ text: StaticString) -> Bool {
        memmem(baseAddress, count, text.utf8Start, text.utf8CodeUnitCount) != nil
    }
}
