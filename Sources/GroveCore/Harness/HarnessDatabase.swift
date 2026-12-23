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
/// A session can go on with last week's `brow` while the app is new. So the tables only
/// ever gain columns that may be empty, and every statement names the columns it means.
public final class HarnessDatabase: @unchecked Sendable {
    public let folder: HarnessFolder
    private var handle: OpaquePointer?
    private let lock = NSRecursiveLock()
    private var depth = 0

    static let version = 2
    public static let wait: TimeInterval = 10
    private let wait: TimeInterval

    /// Table, columns, and what follows the columns. Only ever add to it.
    static let tables: [(name: String, columns: [(name: String, type: String)], rest: String)] = [
        // `pid_started`, here and below: microseconds since 1970, as the kernel has it.
        // `moving_awake`: seconds awake in `moving_boot`, on the session that is being started.
        ("session", [("id", "TEXT PRIMARY KEY"), ("moved_to", "TEXT"), ("moved_at", "INTEGER"),
                     ("config_dir", "TEXT"), ("cwd", "TEXT"), ("seen_at", "INTEGER"),
                     ("name", "TEXT"), ("name_given", "TEXT"), ("pid", "INTEGER"), ("pid_started", "INTEGER"),
                     ("moving_awake", "INTEGER"), ("moving_boot", "TEXT"),
                     ("mode", "TEXT"), ("waiter_pid", "INTEGER"), ("waiter_started", "INTEGER"), ("has_tools", "INTEGER")], ""),
        ("question", [("id", "TEXT PRIMARY KEY"), ("session", "TEXT"), ("topic", "TEXT"), ("kind", "TEXT"),
                      ("title", "TEXT"), ("why", "TEXT"), ("parts", "TEXT"), ("steps", "TEXT"), ("expect", "TEXT"),
                      ("build", "TEXT"), ("link", "TEXT"), ("holds", "INTEGER"), ("minutes", "INTEGER"),
                      ("default_at", "INTEGER"), ("default_do", "TEXT"), ("revision", "INTEGER"), ("state", "TEXT"),
                      ("asked_at", "INTEGER"), ("changed_at", "INTEGER"), ("closed_at", "INTEGER")], ""),
        ("answer", [("question", "TEXT"), ("n", "INTEGER"), ("revision", "INTEGER"), ("reply", "TEXT"),
                    ("words", "TEXT"), ("note", "TEXT"), ("by", "TEXT"), ("given_at", "INTEGER"),
                    ("release_at", "INTEGER"), ("sent_at", "INTEGER"), ("read_at", "INTEGER"),
                    ("knocks", "INTEGER"), ("seen_at", "INTEGER")], ", PRIMARY KEY(question, n)"),
        ("draft", [("ref", "TEXT PRIMARY KEY"), ("value", "TEXT"), ("later_until", "INTEGER"), ("at", "INTEGER")], ""),
        ("progress", [("session", "TEXT"), ("key", "TEXT"), ("topic", "TEXT"), ("title", "TEXT"),
                      ("percent", "INTEGER"), ("done", "INTEGER"), ("note", "TEXT"), ("said_at", "INTEGER")],
         ", PRIMARY KEY(session, key)"),
        ("waiting", [("session", "TEXT"), ("pid", "INTEGER"), ("since", "INTEGER")], ", PRIMARY KEY(session, pid)"),
        ("tree_folder", [("path", "TEXT PRIMARY KEY"), ("connected_at", "INTEGER"), ("seen", "TEXT")], ""),
        ("tree", [("folder", "TEXT"), ("source", "TEXT"), ("session", "TEXT"), ("hash", "TEXT"),
                  ("changed_at", "INTEGER")], ", PRIMARY KEY(folder, source)"),
        ("tree_answer", [("folder", "TEXT"), ("leaf", "TEXT"), ("source", "TEXT"), ("revision", "TEXT"),
                         ("reply", "TEXT"), ("before", "TEXT"), ("value", "TEXT"), ("written_at", "INTEGER"),
                         ("release_at", "INTEGER"), ("at", "INTEGER"), ("repairs", "INTEGER")],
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
                     ("sent_at", "INTEGER"), ("read_at", "INTEGER")], ""),
        ("past", [("n", "INTEGER PRIMARY KEY"), ("thing", "TEXT"), ("session", "TEXT"), ("purpose", "TEXT"),
                  ("from_at", "INTEGER"), ("to_at", "INTEGER"), ("how", "TEXT"), ("note", "TEXT"),
                  ("command_pid", "INTEGER"), ("command_started", "INTEGER"), ("told", "INTEGER")], ""),
    ]

    /// `wait`: how long another process may keep the file before a call gives up.
    public init(folder: HarnessFolder, wait: TimeInterval = HarnessDatabase.wait) throws {
        self.folder = folder
        self.wait = wait
        let path = folder.database.path
        do {
            try FileManager.default.createDirectory(at: folder.root, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
        } catch { throw HarnessError.failed("cannot make \(folder.root.path)") }
        // The file exists with its mode before SQLite writes a word into it, and SQLite gives
        // its two companions (-wal, -shm) the mode of the database.
        try Self.makePrivate(path)
        try Self.makePrivate(folder.signal.path)
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX | SQLITE_OPEN_NOFOLLOW
        // NOFOLLOW refuses a link anywhere in the path, and a home folder may well be one.
        let real = folder.root.resolvingSymlinksInPath().path
        guard let resolved = realpath(real, nil) else { throw HarnessError.failed("cannot open \(path)") }
        defer { free(resolved) }
        let opened = sqlite3_open_v2(String(cString: resolved) + "/harness.db", &handle, flags, nil)
        guard opened == SQLITE_OK else {
            let error = problem(opened)
            sqlite3_close_v2(handle)
            throw error
        }
        sqlite3_busy_timeout(handle, Int32(wait * 1000))
        do {
            // Changing to WAL needs the file alone for a moment, and SQLite does not always
            // wait for that by itself.
            try retrying { _ = try rows("PRAGMA journal_mode=WAL") }
            _ = try rows("PRAGMA synchronous=FULL")
            // Deleted means gone from the file, not only from the list.
            _ = try rows("PRAGMA secure_delete=ON")
            try prepareTables()
        } catch {
            sqlite3_close_v2(handle)
            handle = nil
            throw error
        }
    }

    deinit { sqlite3_close_v2(handle) }

    private static func makePrivate(_ path: String) throws {
        let fd = open(path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw HarnessError.failed("cannot open \(path): \(String(cString: strerror(errno)))") }
        defer { close(fd) }
        var info = stat()
        if fstat(fd, &info) == 0, info.st_mode & 0o777 != 0o600 { fchmod(fd, 0o600) }
    }

    private func prepareTables() throws {
        func current() throws -> Bool { (try rows("PRAGMA user_version").first?.int("user_version") ?? 0) >= Self.version }
        guard try !current() else { return }
        try write { db in
            guard try !current() else { return }
            for table in Self.tables {
                let columns = table.columns.map { "\($0.name) \($0.type)" }.joined(separator: ", ")
                try db.run("CREATE TABLE IF NOT EXISTS \(table.name)(\(columns)\(table.rest))")
                let there = Set(try db.rows("PRAGMA table_info(\(table.name))").compactMap { $0.text("name") })
                for column in table.columns where !there.contains(column.name) {
                    try db.run("ALTER TABLE \(table.name) ADD COLUMN \(column.name) \(column.type)")
                }
            }
            try db.run("CREATE INDEX IF NOT EXISTS question_session ON question(session, state)")
            try db.run("CREATE INDEX IF NOT EXISTS message_receiver ON message(receiver, state)")
            try db.run("PRAGMA user_version=\(Self.version)")
        }
    }

    // MARK: - Transactions

    /// One change, whole or not at all. The write lock is held from the first read on.
    func write<T>(_ body: (HarnessDatabase) throws -> T) throws -> T {
        lock.lock()
        defer { lock.unlock() }
        guard depth == 0 else { return try body(self) }
        try run("BEGIN IMMEDIATE")
        let before = sqlite3_total_changes64(handle)
        depth = 1
        defer { depth = 0 }
        let result: T
        do {
            result = try body(self)
            try run("COMMIT")
        } catch {
            sqlite3_exec(handle, "ROLLBACK", nil, nil, nil)
            throw error
        }
        if sqlite3_total_changes64(handle) != before { utimes(folder.signal.path, nil) }
        return result
    }

    /// Several reads of one and the same state.
    func read<T>(_ body: (HarnessDatabase) throws -> T) throws -> T {
        lock.lock()
        defer { lock.unlock() }
        guard depth == 0 else { return try body(self) }
        try run("BEGIN")
        depth = 1
        defer { depth = 0 }
        defer { sqlite3_exec(handle, "COMMIT", nil, nil, nil) }
        return try body(self)
    }

    func run(_ sql: String, _ arguments: [SQLValue] = []) throws { _ = try rows(sql, arguments) }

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

    private func retrying(_ body: () throws -> Void) throws {
        let deadline = Date().addingTimeInterval(wait)
        while true {
            do { return try body() } catch HarnessError.busy where Date() < deadline { usleep(20_000) }
        }
    }

    /// The error in words that hold none of the user's text (SQLite's own name the statement).
    private func problem(_ code: Int32) -> HarnessError {
        switch code & 0xFF {
        case SQLITE_BUSY, SQLITE_LOCKED: return .busy
        case SQLITE_CORRUPT, SQLITE_NOTADB: return .damaged(folder.database.path)
        default: return .failed(handle.map { String(cString: sqlite3_errmsg($0)) } ?? "error \(code)")
        }
    }
}

/// Wakes up when a file is touched or a folder's files change, from the kernel and without
/// polling: the signal file of the questions, the folders of a connected tree.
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
}
