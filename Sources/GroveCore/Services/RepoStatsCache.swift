// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import CryptoKit
import Foundation

/// A git object name, 20 bytes or, in a SHA-256 repository, 32.
struct ObjectID: Hashable, Sendable {
    private var words: (UInt64, UInt64, UInt64, UInt64) = (0, 0, 0, 0)

    /// Reads `length` hex digits.
    init(hex: UnsafePointer<UInt8>, length: Int) {
        func word(_ index: Int) -> UInt64 {
            let start = index * 16
            guard start < length else { return 0 }
            var value: UInt64 = 0
            for offset in start..<(start + 16) {
                let digit = offset < length ? hex[offset] : UInt8(ascii: "0")
                value = value << 4 | UInt64(digit < 58 ? digit &- 48 : (digit | 0x20) &- 87) & 0xF
            }
            return value
        }
        words = (word(0), word(1), word(2), word(3))
    }

    init(_ hex: String) {
        let digits = Array(hex.utf8)
        self = digits.withUnsafeBufferPointer { ObjectID(hex: $0.baseAddress!, length: $0.count) }
    }

    fileprivate init(words: (UInt64, UInt64, UInt64, UInt64)) { self.words = words }

    fileprivate var parts: (UInt64, UInt64, UInt64, UInt64) { words }

    static func == (a: ObjectID, b: ObjectID) -> Bool { a.words == b.words }

    /// The name is a hash already: its first bytes spread as well as all of them.
    func hash(into hasher: inout Hasher) { hasher.combine(words.0) }

    /// Writes the name as git reads it, a line of `length` hex digits.
    func append(to data: inout Data, length: Int) {
        for index in 0..<length {
            let word = index < 16 ? words.0 : index < 32 ? words.1 : index < 48 ? words.2 : words.3
            let digit = UInt8(truncatingIfNeeded: word >> (60 - 4 * UInt64(index % 16)) & 0xF)
            data.append(digit < 10 ? digit + 48 : digit + 87)
        }
        data.append(UInt8(ascii: "\n"))
    }
}

/// A file's content, counted as a language: the same bytes count differently as Markdown
/// and as Swift.
struct CountedBlob: Hashable, Sendable {
    let name: ObjectID
    let language: UInt8
}

/// One file's lines.
struct LineCounts: Equatable, Sendable {
    var code: Int32
    var comment: Int32
    var blank: Int32

    /// A file with a NUL byte, which git calls binary too: not text, so not counted.
    static let binary = LineCounts(code: -1, comment: 0, blank: 0)
    var isBinary: Bool { code < 0 }
    var total: Int { Int(code) + Int(comment) + Int(blank) }

    init(code: Int32, comment: Int32, blank: Int32) {
        self.code = code
        self.comment = comment
        self.blank = blank
    }

    init(of bytes: UnsafeBufferPointer<UInt8>, language: Int) {
        if let base = bytes.baseAddress, memchr(base, 0, bytes.count) != nil {
            self = .binary
        } else {
            let lines = CodeStatsEngine.classify(bytes, language: language)
            self.init(code: Int32(clamping: lines.code), comment: Int32(clamping: lines.comment),
                      blank: Int32(clamping: lines.blank))
        }
    }
}

/// What one commit added and removed, in the files that count.
struct CommitLines: Equatable, Sendable {
    var codeAdded: Int32 = 0
    var codeRemoved: Int32 = 0
    var dataAdded: Int32 = 0
    var dataRemoved: Int32 = 0
}

/// What has been read of one repository: the lines of a file's content, by its object name,
/// and what each commit changed. Neither can ever change, so nothing here is thrown away
/// when a branch, HEAD or a file does, and every branch, worktree and project that holds the
/// repository shares it — a branch seen once costs only its new commits.
///
/// The one file it is saved to is rewritten whole; a cache that cannot be read, or that was
/// made by other rules (`CodeStatsEngine.rulesFingerprint`), is started afresh.
public final class RepoStatsCache: @unchecked Sendable {
    /// A file as the disk has it: read again only once one of these is different.
    struct FileStamp: Hashable, Sendable {
        let inode: UInt64
        let size: Int64
        let seconds: Int
        let nanoseconds: Int
        let language: UInt8
    }

    private let lock = NSLock()
    private let file: URL?
    private var blobs: [CountedBlob: LineCounts] = [:]
    private var commits: [ObjectID: CommitLines] = [:]
    /// Hex digits in this repository's object names; nil until one was kept.
    private var nameLength: Int?
    private var unsaved = false
    /// Whether the file was looked at: opening a cache costs nothing until it is used.
    private var isRead = false
    /// Files that are not in git as they are on disk, by absolute path. Not saved: few, and
    /// read again in no time.
    private var files: [String: (stamp: FileStamp, lines: LineCounts)] = [:]
    /// The commits at the edge of a shallow clone. They look like first commits until the
    /// clone is deepened, so what they "added" holds only for this edge and is not saved.
    private var shallow: (edge: Data, commits: [ObjectID: CommitLines]) = (Data(), [:])
    /// Set once a commit could not be read because its files were never downloaded.
    private var lacksObjects = false
    private let saving = NSLock()

    /// `file` nil: kept in memory only.
    public init(file: URL?) {
        self.file = file
    }

    /// What is kept, for one caller at a time.
    private func locked<T>(_ body: () -> T) -> T {
        lock.withLock {
            if !isRead {
                isRead = true
                if let file, let data = try? Data(contentsOf: file) { decode(data) }
            }
            return body()
        }
    }

    /// The file for the repository whose git folder is at `gitDirectory`, in `folder`.
    public static func file(forGitDirectory gitDirectory: String, in folder: URL) -> URL {
        let digest = SHA256.hash(data: Data(gitDirectory.utf8)).prefix(16)
        return folder.appendingPathComponent(digest.map { String(format: "%02x", $0) }.joined() + ".lines")
    }

    // MARK: - Reading and keeping

    func lines(of keys: [CountedBlob]) -> [LineCounts?] {
        locked { keys.map { blobs[$0] } }
    }

    func keep(_ counted: [(CountedBlob, LineCounts)], nameLength: Int) {
        guard !counted.isEmpty else { return }
        locked {
            for (key, lines) in counted { blobs[key] = lines }
            self.nameLength = nameLength
            unsaved = true
        }
    }

    func unknown(among names: [ObjectID]) -> [ObjectID] {
        locked { names.filter { commits[$0] == nil && shallow.commits[$0] == nil } }
    }

    /// The numbers of `names`, in their order; nil for a commit not read yet.
    func commitLines(of names: [ObjectID]) -> [CommitLines?] {
        locked { names.map { commits[$0] ?? shallow.commits[$0] } }
    }

    func keep(_ read: [(ObjectID, CommitLines)], shallowEdge: Set<ObjectID>, nameLength: Int) {
        locked {
            for (name, lines) in read {
                if shallowEdge.contains(name) { shallow.commits[name] = lines } else { commits[name] = lines }
            }
            self.nameLength = nameLength
            unsaved = true
        }
    }

    /// Told what git's `shallow` file holds before the commits are asked for: another edge
    /// makes what was kept of the old one wrong.
    func setShallowEdge(_ edge: Data) {
        locked { if shallow.edge != edge { shallow = (edge, [:]) } }
    }

    func fileLines(at path: String, stamp: FileStamp) -> LineCounts? {
        locked { files[path].flatMap { $0.stamp == stamp ? $0.lines : nil } }
    }

    func keep(file path: String, stamp: FileStamp, lines: LineCounts) {
        locked { files[path] = (stamp, lines) }
    }

    var lacksHistory: Bool {
        get { locked { lacksObjects } }
        set { locked { lacksObjects = newValue } }
    }

    // MARK: - The file

    /// What the file starts with; the number changes with the layout.
    private static let magic: UInt64 = 0x42726F_7753_7401     // "BrowSt", 1

    /// Writes what was learned since the last save. Two callers at once take turns, and the
    /// second finds nothing left to write.
    public func save() {
        guard let file else { return }
        saving.withLock {
            let data = locked { () -> Data? in
                guard unsaved, let nameLength else { return nil }
                unsaved = false
                return encode(nameLength: nameLength)
            }
            guard let data else { return }
            do { try writePrivately(data, to: file) } catch { locked { unsaved = true } }
        }
    }

    private func encode(nameLength: Int) -> Data {
        var data = Data(capacity: 40 + (blobs.count + commits.count) * (nameLength / 2 + 16))
        func put(_ value: some FixedWidthInteger) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        func put(_ name: ObjectID) {
            put(name.parts.0)
            put(name.parts.1)
            // 20 bytes are two words and a half.
            if nameLength == 40 { put(UInt32(truncatingIfNeeded: name.parts.2 >> 32)) } else { put(name.parts.2); put(name.parts.3) }
        }
        put(Self.magic)
        put(CodeStatsEngine.rulesFingerprint)
        put(UInt64(nameLength))
        put(UInt64(blobs.count))
        put(UInt64(commits.count))
        for (key, lines) in blobs {
            put(key.name); put(UInt32(key.language))
            put(lines.code); put(lines.comment); put(lines.blank)
        }
        for (name, lines) in commits {
            put(name)
            put(lines.codeAdded); put(lines.codeRemoved); put(lines.dataAdded); put(lines.dataRemoved)
        }
        return data
    }

    private func decode(_ data: Data) {
        data.withUnsafeBytes { raw in
            var offset = 0
            func take<T: FixedWidthInteger>(_: T.Type) -> T {
                defer { offset += MemoryLayout<T>.size }
                return T(littleEndian: raw.loadUnaligned(fromByteOffset: offset, as: T.self))
            }
            guard raw.count >= 40, take(UInt64.self) == Self.magic,
                  take(UInt64.self) == CodeStatsEngine.rulesFingerprint else { return }
            let length = take(UInt64.self), blobCount = take(UInt64.self), commitCount = take(UInt64.self)
            guard length == 40 || length == 64 else { return }
            // Two counts that a damaged file could make anything: neither may overflow.
            let entry = length / 2 + 16
            let room = UInt64(raw.count - 40)
            guard room % entry == 0, blobCount <= room / entry, commitCount == room / entry - blobCount else { return }

            func name() -> ObjectID {
                let first = take(UInt64.self), second = take(UInt64.self)
                return length == 40
                    ? ObjectID(words: (first, second, UInt64(take(UInt32.self)) << 32, 0))
                    : ObjectID(words: (first, second, take(UInt64.self), take(UInt64.self)))
            }
            blobs.reserveCapacity(Int(blobCount))
            commits.reserveCapacity(Int(commitCount))
            for _ in 0..<blobCount {
                let key = CountedBlob(name: name(), language: UInt8(truncatingIfNeeded: take(UInt32.self)))
                blobs[key] = LineCounts(code: take(Int32.self), comment: take(Int32.self), blank: take(Int32.self))
            }
            for _ in 0..<commitCount {
                let commit = name()
                commits[commit] = CommitLines(codeAdded: take(Int32.self), codeRemoved: take(Int32.self),
                                              dataAdded: take(Int32.self), dataRemoved: take(Int32.self))
            }
            nameLength = Int(length)
        }
    }
}

/// Replaces `file` in one step, readable by the user alone: the numbers name their folders
/// and branches. Makes the folder when it is not there.
func writePrivately(_ data: Data, to file: URL) throws {
    let folder = file.deletingLastPathComponent()
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let temporary = folder.appendingPathComponent(".\(file.lastPathComponent).\(UUID().uuidString.prefix(8))")
    guard FileManager.default.createFile(atPath: temporary.path, contents: data, attributes: [.posixPermissions: 0o600]) else {
        throw GroveError.io("failed to write \(temporary.path)")
    }
    guard rename(temporary.path, file.path) == 0 else {
        let reason = String(cString: strerror(errno))
        unlink(temporary.path)
        throw GroveError.io("failed to replace \(file.path): \(reason)")
    }
}
