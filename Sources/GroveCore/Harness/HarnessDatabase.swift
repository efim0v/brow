// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Darwin
import Foundation
import SQLite3

/// What sessions and the user leave for each other: questions, answers, progress, and whose
/// turn it is with what sessions share. One
/// SQLite file in Brow's folder, and an empty file next to it that is touched after every
/// change, for whoever watches.
public struct HarnessFolder: Sendable, Equatable {
    public let root: URL

    public init(root: URL) { self.root = root }

    /// `~/Library/Application Support/Brow`, or the folder `BROW_STATE_DIR` names: for a
    /// test, or a script that must not touch the app's own questions.
    public static func live(home: String = NSHomeDirectory(),
                            environment: [String: String] = ProcessInfo.processInfo.environment) -> HarnessFolder {
        if let override = environment["BROW_STATE_DIR"], override.hasPrefix("/") {
            return HarnessFolder(root: URL(fileURLWithPath: override, isDirectory: true))
        }
        return standard(home: home)
    }

    static func standard(home: String = NSHomeDirectory()) -> HarnessFolder {
        HarnessFolder(root: URL(fileURLWithPath: home).appendingPathComponent("Library/Application Support/Brow", isDirectory: true))
    }

    /// Whether these are the user's own questions, and not a test's.
    public var isStandard: Bool {
        root.resolvingSymlinksInPath().path == Self.standard().root.resolvingSymlinksInPath().path
    }

    public var database: URL { root.appendingPathComponent("harness.db") }
    /// Touched after each commit that changed something.
    public var signal: URL { root.appendingPathComponent("harness.changed") }
}

/// One value of a row.
enum SQLValue: Equatable, ExpressibleByStringLiteral, ExpressibleByIntegerLiteral, ExpressibleByNilLiteral {
    case int(Int64)
    case text(String)
    case null

    init(stringLiteral value: String) { self = .text(value) }
    init(integerLiteral value: Int64) { self = .int(value) }
    init(nilLiteral: ()) { self = .null }
    init(_ value: String?) { self = value.map(SQLValue.text) ?? .null }
    init(_ value: Int?) { self = value.map { .int(Int64($0)) } ?? .null }
    init(_ value: Bool) { self = .int(value ? 1 : 0) }
    /// Milliseconds since 1970: a time every process reads the same way. Rounded down, so that
    /// what is due now is not written as due in half a millisecond.
    init(_ value: Date?) { self = value.map { .int(Int64(($0.timeIntervalSince1970 * 1000).rounded(.down))) } ?? .null }
}

extension ProcessIdentity {
    /// Its two columns: the pid, and when it started, exactly.
    var columns: [SQLValue] { [.int(Int64(pid)), .int(Int64((startedAt * 1_000_000).rounded()))] }
}

extension Optional where Wrapped == ProcessIdentity {
    var columns: [SQLValue] { self?.columns ?? [.null, .null] }
}

/// One row, by column name. A column that is not there reads as nil.
struct SQLRow {
    var values: [String: SQLValue] = [:]

    func text(_ name: String) -> String? {
        if case .text(let value)? = values[name] { return value }
        return nil
    }
    func int(_ name: String) -> Int? {
        if case .int(let value)? = values[name] { return Int(value) }
        return nil
    }
    func bool(_ name: String) -> Bool { int(name) == 1 }
    func date(_ name: String) -> Date? { int(name).map { Date(timeIntervalSince1970: Double($0) / 1000) } }
    /// A process by the columns of its pid and of when it started.
    func process(_ pid: String, _ started: String) -> ProcessIdentity? {
        guard let number = int(pid).flatMap(pid_t.init(exactly:)), let microseconds = int(started) else { return nil }
        return ProcessIdentity(pid: number, startedAt: Double(microseconds) / 1_000_000)
    }
}

public enum HarnessError: Error, Equatable, LocalizedError {
    /// Another process kept the file for longer than anyone should.
    case busy
    /// The file is there and is not a database any more. It is left as it is.
    case damaged(String)
    case failed(String)

    public var errorDescription: String? {
        switch self {
        case .busy: return "Another process keeps Brow's store busy. Try again."
        case .damaged(let path): return "\(path) is damaged. Brow left it untouched."
        case .failed(let why): return "Brow's store: \(why)"
        }
    }
}

/// The database several processes write at once: the app, the tool server inside every
/// session, the command-line tool.
///
/// Nothing is lost, because nobody reads, thinks and then writes:
///  - every change is one transaction that takes the write lock BEFORE it reads
///    (`BEGIN IMMEDIATE`), so two processes never decide on the same old state;
///  - the others wait for the lock, up to ten seconds, or as long as the caller has;
///  - a commit is on disk when it returns (`synchronous=FULL`), and a process killed in the
///    middle leaves nothing of its transaction behind.
///
/// Who only looks never waits for who writes: reading has a connection of its own and sees
/// the last commit, so the panel can open while another process holds the write lock.
///
/// A session can go on with last week's `brow` while the app is new. So the tables only
/// ever gain columns that may be empty, and every statement names the columns it means.
public final class HarnessDatabase: @unchecked Sendable {
    public let folder: HarnessFolder
    private let writer: Connection
    private let reader: Connection

    public static let wait: TimeInterval = 10
    /// How long the file of the last changes (`-wal`) may become. SQLite begins it anew by itself,
    /// but only while nobody reads: with the waiters of many sessions that moment may not come, and
    /// the file would keep the length it had once.
    private static let longestLog = 4 << 20
    /// How long a change then waits for those who read. They are quick; if not, the next one tries.
    private static let waitForReaders: TimeInterval = 0.1

    /// Table, columns, and what follows the columns. Only ever add to it: what a file lacks is
    /// added when it is opened (`prepareTables`), there is no version to raise.
    static let tables: [(name: String, columns: [(name: String, type: String)], rest: String)] = [
        // `arrived_at`: the move to `moved_to` is over. Until then it can still fail.
        // `moving_awake`: on the session a move goes to; the clock of what it holds stands since
        // then, in seconds awake of `moving_boot`.
        // `pid_started`, here and below: microseconds since 1970, as the kernel has it.
        ("session", [("id", "TEXT PRIMARY KEY"), ("moved_to", "TEXT"), ("moved_at", "INTEGER"),
                     ("arrived_at", "INTEGER"), ("config_dir", "TEXT"), ("cwd", "TEXT"), ("seen_at", "INTEGER"),
                     ("moved_from", "TEXT"), ("name", "TEXT"), ("name_given", "TEXT"), ("pid", "INTEGER"), ("pid_started", "INTEGER"),
                     // `mode`: how it asked for permission at `mode_at`, by its hooks.
                     ("moving_awake", "INTEGER"), ("moving_boot", "TEXT"), ("mode", "TEXT"), ("mode_at", "INTEGER")], ""),
        ("question", [("id", "TEXT PRIMARY KEY"), ("session", "TEXT"), ("topic", "TEXT"), ("kind", "TEXT"),
                      ("title", "TEXT"), ("why", "TEXT"), ("parts", "TEXT"), ("steps", "TEXT"), ("expect", "TEXT"),
                      ("build", "TEXT"), ("link", "TEXT"), ("holds", "INTEGER"), ("minutes", "INTEGER"),
                      ("default_at", "INTEGER"), ("default_do", "TEXT"), ("revision", "INTEGER"), ("state", "TEXT"),
                      ("asked_at", "INTEGER"), ("changed_at", "INTEGER"), ("closed_at", "INTEGER")], ""),
        ("answer", [("question", "TEXT"), ("n", "INTEGER"), ("revision", "INTEGER"), ("reply", "TEXT"),
                    ("words", "TEXT"), ("note", "TEXT"), ("by", "TEXT"), ("given_at", "INTEGER"),
                    ("release_at", "INTEGER"), ("sent_at", "INTEGER"), ("read_at", "INTEGER"),
                    ("knocks", "INTEGER"), ("seen_at", "INTEGER")], ", PRIMARY KEY(question, n)"),
        // `revision`: of the question the user had in front of them when they began.
        ("draft", [("ref", "TEXT PRIMARY KEY"), ("value", "TEXT"), ("later_until", "INTEGER"), ("at", "INTEGER"),
                   ("came_back", "TEXT"), ("revision", "TEXT")], ""),
        ("progress", [("session", "TEXT"), ("key", "TEXT"), ("topic", "TEXT"), ("title", "TEXT"),
                      ("percent", "INTEGER"), ("done", "INTEGER"), ("note", "TEXT"), ("said_at", "INTEGER")],
         ", PRIMARY KEY(session, key)"),
        // Calls that wait for answers, one row each.
        ("waits", [("id", "TEXT PRIMARY KEY"), ("session", "TEXT"), ("pid", "INTEGER"), ("pid_started", "INTEGER"),
                   ("since", "INTEGER")], ""),
        ("tree_folder", [("path", "TEXT PRIMARY KEY"), ("connected_at", "INTEGER"), ("seen", "TEXT")], ""),
        ("tree", [("folder", "TEXT"), ("source", "TEXT"), ("session", "TEXT"), ("hash", "TEXT"),
                  ("changed_at", "INTEGER")], ", PRIMARY KEY(folder, source)"),
        ("tree_answer", [("folder", "TEXT"), ("leaf", "TEXT"), ("source", "TEXT"), ("revision", "TEXT"),
                         ("reply", "TEXT"), ("before", "TEXT"), ("value", "TEXT"), ("written_at", "INTEGER"),
                         ("release_at", "INTEGER"), ("at", "INTEGER"), ("repairs", "INTEGER"),
                         ("repaired_at", "INTEGER"), ("earlier", "TEXT")],
         ", PRIMARY KEY(folder, leaf)"),
        ("meta", [("key", "TEXT PRIMARY KEY"), ("value", "INTEGER")], ""),
        // The bus. The thing is the key of `hold`: two holders cannot be written down.
        // `…_awake`: whole seconds awake in `boot` (`AwakeTime`).
        ("thing", [("name", "TEXT PRIMARY KEY"), ("about", "TEXT")], ""),
        ("hold", [("thing", "TEXT PRIMARY KEY"), ("session", "TEXT"), ("pid", "INTEGER"), ("pid_started", "INTEGER"),
                  ("command_pid", "INTEGER"), ("command_started", "INTEGER"), ("reserved", "INTEGER"), ("state", "TEXT"),
                  ("purpose", "TEXT"), ("minutes", "INTEGER"), ("keep", "INTEGER"), ("boot", "TEXT"), ("since_awake", "INTEGER"),
                  ("ends_awake", "INTEGER"), ("since_at", "INTEGER"), ("closed_awake", "INTEGER"), ("extended", "INTEGER"),
                  ("told", "INTEGER")], ""),
        ("queue", [("n", "INTEGER PRIMARY KEY"), ("thing", "TEXT"), ("session", "TEXT"), ("pid", "INTEGER"),
                   ("pid_started", "INTEGER"), ("minutes", "INTEGER"), ("purpose", "TEXT"), ("keep", "INTEGER"),
                   ("boot", "TEXT"), ("since_awake", "INTEGER"), ("expected_awake", "INTEGER"), ("closed_awake", "INTEGER"),
                   ("told", "INTEGER")], ""),
        ("message", [("id", "TEXT PRIMARY KEY"), ("sender", "TEXT"), ("receiver", "TEXT"), ("text", "TEXT"),
                     ("asks", "INTEGER"), ("answers", "TEXT"), ("boot", "TEXT"), ("due_awake", "INTEGER"), ("state", "TEXT"),
                     ("sent_at", "INTEGER"), ("read_at", "INTEGER"), ("why", "TEXT"), ("minutes", "INTEGER"), ("wakes", "INTEGER"),
                     ("told", "INTEGER"), ("told_awake", "INTEGER"), ("outcome", "TEXT"), ("outcome_told", "INTEGER")], ""),
        // Who sits by a session to wake it (`BusWaiter`): two for each Claude Code process, one
        // awake (slot 0) and one behind it.
        ("waiter", [("pid", "INTEGER"), ("pid_started", "INTEGER"), ("slot", "INTEGER"), ("waiter_pid", "INTEGER"),
                    ("waiter_started", "INTEGER")], ", PRIMARY KEY(pid, slot)"),
        ("past", [("n", "INTEGER PRIMARY KEY"), ("thing", "TEXT"), ("session", "TEXT"), ("purpose", "TEXT"),
                  ("from_at", "INTEGER"), ("to_at", "INTEGER"), ("how", "TEXT"), ("note", "TEXT"),
                  ("command_pid", "INTEGER"), ("command_started", "INTEGER"), ("told", "INTEGER")], ""),
    ]
    static let indexes: [(name: String, on: String)] = [("question_session", "question(session, state)"), ("message_receiver", "message(receiver, state)")]

    /// `wait`: how long another process may keep the file before a call gives up.
    public init(folder: HarnessFolder, wait: TimeInterval = HarnessDatabase.wait) throws {
        self.folder = folder
        let path = folder.database.path
        do {
            try FileManager.default.createDirectory(at: folder.root, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
        } catch { throw HarnessError.failed("cannot make \(folder.root.path)") }
        // The file exists with its mode before SQLite writes a word into it, and SQLite gives
        // its two companions (-wal, -shm) the mode of the database.
        try Self.makePrivate(path)
        try Self.makePrivate(folder.signal.path)
        // NOFOLLOW refuses a link anywhere in the path, and a home folder may well be one.
        guard let resolved = realpath(folder.root.resolvingSymlinksInPath().path, nil) else { throw HarnessError.failed("cannot open \(path)") }
        defer { free(resolved) }
        let file = String(cString: resolved) + "/harness.db"
        writer = try Connection(file, named: path, wait: wait)
        // Changing to WAL needs the file alone for a moment, and SQLite does not always
        // wait for that by itself.
        let deadline = Date().addingTimeInterval(wait)
        while true {
            do {
                _ = try writer.rows("PRAGMA journal_mode=WAL")
                break
            } catch HarnessError.busy where Date() < deadline { usleep(20_000) }
        }
        _ = try writer.rows("PRAGMA synchronous=FULL")
        // Deleted means gone from the file, not only from the list.
        _ = try writer.rows("PRAGMA secure_delete=ON")
        reader = try Connection(file, named: path, wait: wait)
        _ = try reader.rows("PRAGMA query_only=ON")
        try prepareTables()
        // Not in Time Machine: what is deleted here would stay there for months. SQLite makes the
        // two companions anew now and then, so this looks each time.
        for name in ["", "-wal", "-shm"] { Self.leaveOutOfBackups(URL(fileURLWithPath: file + name)) }
    }

    private static func leaveOutOfBackups(_ file: URL) {
        var file = file
        guard (try? file.resourceValues(forKeys: [.isExcludedFromBackupKey]))?.isExcludedFromBackup == false else { return }
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? file.setResourceValues(values)
    }

    private static func makePrivate(_ path: String) throws {
        let fd = open(path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw HarnessError.failed("cannot open \(path): \(String(cString: strerror(errno)))") }
        defer { close(fd) }
        var info = stat()
        if fstat(fd, &info) == 0, info.st_mode & 0o777 != 0o600 { fchmod(fd, 0o600) }
    }

    /// Makes what the file lacks, by looking at the file. A number for its version would have
    /// to be raised with every change here, by hand, and whoever forgot it would find new files
    /// right and the user's own one without the new table.
    private func prepareTables() throws {
        func lacks() throws -> (tables: [String: Set<String>], isComplete: Bool) {
            var there: [String: Set<String>] = [:]
            for row in try rows("SELECT m.name AS t, c.name AS c FROM sqlite_master m JOIN pragma_table_info(m.name) c WHERE m.type='table'") {
                if let table = row.text("t"), let column = row.text("c") { there[table, default: []].insert(column) }
            }
            let indexes = Set(try rows("SELECT name FROM sqlite_master WHERE type='index'").compactMap { $0.text("name") })
            return (there, Self.tables.allSatisfy { table in there[table.name].map { $0.isSuperset(of: table.columns.map(\.name)) } ?? false }
                && Self.indexes.allSatisfy { indexes.contains($0.name) })
        }
        guard try !lacks().isComplete else { return }
        try write { db in
            let there = try lacks().tables
            for table in Self.tables {
                guard let columns = there[table.name] else {
                    try db.run("CREATE TABLE \(table.name)(\(table.columns.map { "\($0.name) \($0.type)" }.joined(separator: ", "))\(table.rest))")
                    continue
                }
                for column in table.columns where !columns.contains(column.name) {
                    try db.run("ALTER TABLE \(table.name) ADD COLUMN \(column.name) \(column.type)")
                }
            }
            for index in Self.indexes { try db.run("CREATE INDEX IF NOT EXISTS \(index.name) ON \(index.on)") }
        }
    }

    // MARK: - Transactions

    /// One change, whole or not at all. The write lock is held from the first read on.
    func write<T>(_ body: (HarnessDatabase) throws -> T) throws -> T {
        let result = try writer.transaction("BEGIN IMMEDIATE") { try body(self) }
        if result.changed {
            // Before the others are called to read.
            if logLength > Self.longestLog { writer.waiting(Self.waitForReaders) { emptyLog() } }
            utimes(folder.signal.path, nil)
        }
        return result.value
    }

    /// Several reads of one and the same state. Inside a change they see the change.
    func read<T>(_ body: (HarnessDatabase) throws -> T) throws -> T {
        if writer.isMine { return try body(self) }
        return try reader.transaction("BEGIN") { try body(self) }.value
    }

    func run(_ sql: String, _ arguments: [SQLValue] = []) throws { _ = try writer.rows(sql, arguments) }

    /// What was deleted still stands in the file of the last changes (`-wal`) until those are in
    /// the database. Not inside a change. Another process that reads just now keeps it there.
    func emptyLog() { _ = try? writer.rows("PRAGMA wal_checkpoint(TRUNCATE)") }

    private var logLength: Int {
        var info = stat()
        return stat(folder.database.path + "-wal", &info) == 0 ? Int(info.st_size) : 0
    }

    /// The file was deleted, or another is in its place: what is read here is of the past, and what
    /// is written here nobody will ever see. Whoever keeps a store open asks before using it.
    public var isGone: Bool { reader.isGone }

    /// What a query finds. Inside a change it sees the change, else the last commit.
    func rows(_ sql: String, _ arguments: [SQLValue] = []) throws -> [SQLRow] {
        try (writer.isMine ? writer : reader).rows(sql, arguments)
    }
}

/// One connection to the file, used by one thread at a time.
private final class Connection {
    private var handle: OpaquePointer?
    private let lock = NSRecursiveLock()
    private var depth = 0
    /// The file as the user knows it, for what is said about it.
    private let name: String
    private let wait: TimeInterval

    init(_ file: String, named name: String, wait: TimeInterval) throws {
        self.name = name
        self.wait = wait
        let opened = sqlite3_open_v2(file, &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX | SQLITE_OPEN_NOFOLLOW, nil)
        guard opened == SQLITE_OK else { throw problem(opened) }
        setWait(wait)
    }

    private func setWait(_ seconds: TimeInterval) { sqlite3_busy_timeout(handle, Int32(seconds * 1000)) }

    /// Runs `body` with another patience for the file.
    func waiting(_ seconds: TimeInterval, _ body: () -> Void) {
        lock.lock()
        defer { lock.unlock() }
        setWait(min(seconds, wait))
        defer { setWait(wait) }
        body()
    }

    var isGone: Bool {
        var moved: Int32 = 0
        let said = sqlite3_file_control(handle, "main", SQLITE_FCNTL_HAS_MOVED, &moved)
        // The Mac's own SQLite sees a deletion by itself a moment later, and from then on refuses
        // every call with this code (SQLITE_IOERR_VNODE).
        return said == SQLITE_OK ? moved != 0 : said == SQLITE_IOERR | 27 << 8
    }

    deinit { sqlite3_close_v2(handle) }

    /// Whether this thread is in the middle of a transaction here.
    var isMine: Bool {
        // Free, or held by this very thread: then `depth` is this thread's to read.
        guard lock.try() else { return false }
        defer { lock.unlock() }
        return depth > 0
    }

    /// One inside another is a part of the outer one.
    func transaction<T>(_ begin: String, _ body: () throws -> T) throws -> (value: T, changed: Bool) {
        lock.lock()
        defer { lock.unlock() }
        guard depth == 0 else { return (try body(), false) }
        _ = try rows(begin)
        let before = sqlite3_total_changes64(handle)
        depth = 1
        defer { depth = 0 }
        do {
            let value = try body()
            _ = try rows("COMMIT")
            return (value, sqlite3_total_changes64(handle) != before)
        } catch {
            sqlite3_exec(handle, "ROLLBACK", nil, nil, nil)
            throw error
        }
    }

    func rows(_ sql: String, _ arguments: [SQLValue] = []) throws -> [SQLRow] {
        lock.lock()
        defer { lock.unlock() }
        var statement: OpaquePointer?
        let prepared = sqlite3_prepare_v2(handle, sql, -1, &statement, nil)
        guard prepared == SQLITE_OK else { throw problem(prepared) }
        defer { sqlite3_finalize(statement) }
        // SQLITE_TRANSIENT: SQLite copies the text before the call returns.
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (index, value) in arguments.enumerated() {
            let place = Int32(index + 1)
            switch value {
            case .int(let number): sqlite3_bind_int64(statement, place, number)
            case .text(let text): sqlite3_bind_text(statement, place, text, Int32(text.utf8.count), transient)
            case .null: sqlite3_bind_null(statement, place)
            }
        }
        var result: [SQLRow] = []
        while true {
            let step = sqlite3_step(statement)
            if step == SQLITE_DONE { return result }
            guard step == SQLITE_ROW else { throw problem(step) }
            var row = SQLRow()
            for column in 0..<sqlite3_column_count(statement) {
                let name = String(cString: sqlite3_column_name(statement, column))
                switch sqlite3_column_type(statement, column) {
                case SQLITE_INTEGER: row.values[name] = .int(sqlite3_column_int64(statement, column))
                case SQLITE_TEXT: row.values[name] = .text(String(cString: sqlite3_column_text(statement, column)))
                default: row.values[name] = .null
                }
            }
            result.append(row)
        }
    }

    /// The error in words that hold none of the user's text (SQLite's own name the statement).
    private func problem(_ code: Int32) -> HarnessError {
        switch code & 0xFF {
        case SQLITE_BUSY, SQLITE_LOCKED: return .busy
        case SQLITE_CORRUPT, SQLITE_NOTADB: return .damaged(name)
        default: return .failed(handle.map { String(cString: sqlite3_errmsg($0)) } ?? "error \(code)")
        }
    }
}

/// Wakes up when a file is written or touched, or a file is added to a folder, taken out of it or
/// replaced there, from the kernel and without polling. What is written into a file in place its
/// folder does not say: whoever needs that names the file too.
public final class HarnessWatch: @unchecked Sendable {
    private var sources: [DispatchSourceFileSystemObject] = []

    /// `onChange` runs on `queue`. A path that is not there is left out.
    public init(paths: [String], queue: DispatchQueue = .main, onChange: @escaping @Sendable () -> Void) {
        for path in paths {
            let fd = open(path, O_EVTONLY | O_CLOEXEC)
            guard fd >= 0 else { continue }
            let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .attrib, .rename, .delete],
                                                                   queue: queue)
            source.setEventHandler(handler: onChange)
            source.setCancelHandler { close(fd) }
            source.resume()
            sources.append(source)
        }
    }

    deinit { sources.forEach { $0.cancel() } }

    /// What `path` is now. A file put in the place of another has another mark, and the watch
    /// still sees the old one.
    public static func mark(_ path: String) -> String {
        var info = stat()
        return stat(path, &info) == 0 ? "\(path) \(info.st_ino)" : path
    }
}
