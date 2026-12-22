// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import CryptoKit
import Foundation

/// A local branch and its last commit.
public struct BranchTip: Sendable, Equatable {
    public let name: String
    public let date: Date
    /// Checked out in the repository's own folder.
    public let isCurrent: Bool
    let commit: String
    /// The folder it is checked out in, a worktree or the repository's own; nil for none.
    let worktree: String?

    public init(name: String, date: Date, isCurrent: Bool, commit: String = "", worktree: String? = nil) {
        self.name = name
        self.date = date
        self.isCurrent = isCurrent
        self.commit = commit
        self.worktree = worktree
    }
}

/// Why a repository's numbers could not be read.
enum StatsFailure: Error, Equatable {
    /// A partial clone whose files git would have to fetch, one commit at a time.
    case notDownloaded
    /// git ran and would not read what it was asked for.
    case refused(String)
    /// git gave no answer: it took too long, or did not start.
    case failed(String)
}

/// The git commands behind the code statistics, for one repository. Every one is a read
/// that takes no lock and downloads nothing, has a time limit, and ends with the task that
/// asked. What they find goes into `cache` as it comes, so a read cut short is not lost.
struct RepoStatsReader: Sendable {
    let runner: any CommandRunning
    /// The repository's own folder, which holds `.git`.
    let path: String
    let cache: RepoStatsCache

    /// In a partial clone git fetches a file it lacks the moment it is asked for it, each on
    /// its own: a history took longer than anyone waits, and left hundreds of packs behind.
    /// The second setting says the same to a git from before the first (2.44).
    private static let offline = ["GIT_NO_LAZY_FETCH": "1", "GIT_ALLOW_PROTOCOL": "", "GIT_OPTIONAL_LOCKS": "0"]

    /// How many commands of one kind are asked for at a time.
    private static let jobs = 6

    private func git(_ arguments: [String], at folder: String? = nil, stdin: Data? = nil,
                     timeout: TimeInterval = 60) async throws -> Data {
        let output: ProcessOutput
        do {
            output = try await runner.runData("git", ["-C", folder ?? path] + arguments, stdin: stdin,
                                              cwd: nil, env: Self.offline, timeout: timeout)
        } catch let error as CancellationError {
            throw error
        } catch GroveError.timeout {
            throw StatsFailure.failed("git took too long to answer.")
        } catch {
            throw StatsFailure.failed("git could not be started.")
        }
        try Task.checkCancellation()
        guard output.exitCode == 0 else {
            let reason = output.stderr.split(separator: "\n").last { !$0.hasPrefix("hint:") }.map(String.init) ?? ""
            throw StatsFailure.refused("git could not read this repository." + (reason.isEmpty ? "" : " " + reason))
        }
        return output.stdout
    }

    // MARK: - Branches

    /// Every local branch, the one with the newest commit first. One command where the
    /// list, the current branch, each branch's worktree and its last commit took five.
    func branches() async throws -> [BranchTip] {
        let format = "%(refname)%00%(objectname)%00%(HEAD)%00%(committerdate:unix)%00%(worktreepath)"
        let listed = try await git(["for-each-ref", "--sort=-committerdate", "--format=" + format, "refs/heads"])
        return String(decoding: listed, as: UTF8.self).split(separator: "\n").compactMap { line in
            let fields = line.split(separator: "\0", omittingEmptySubsequences: false)
            guard fields.count == 5 else { return nil }
            return BranchTip(name: String(fields[0].dropFirst("refs/heads/".count)),
                             date: Date(timeIntervalSince1970: Double(fields[3]) ?? 0),
                             isCurrent: fields[2] == "*", commit: String(fields[1]),
                             worktree: fields[4].isEmpty ? nil : String(fields[4]))
        }
    }

    /// The commit `revision` names; nil when it names none, as HEAD before the first commit.
    func commit(of revision: String) async throws -> String? {
        do {
            let name = try await git(["rev-parse", "--verify", "--quiet", revision + "^{commit}"])
            return String(decoding: name, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        } catch StatsFailure.refused {
            return nil
        }
    }

    // MARK: - Lines now

    /// Where a branch's files are read.
    enum Source: Equatable {
        /// Checked out: the files as they are, changed and untracked ones included.
        case folder(String)
        /// Not checked out anywhere: the files of its last commit.
        case commit(String)
    }

    /// One file that counts.
    struct File {
        let path: Range<Int>
        let language: UInt8
        /// Its content's name in git; nil when git does not have it as it is on disk.
        var name: ObjectID?
    }

    /// A listing's files, with the bytes their paths are in.
    struct Listing {
        var bytes: Data
        var files: [File] = []
        /// The `.ignorestats` lists found, by path.
        var ignoreLists: [String] = []
        /// Hex digits in an object name.
        var nameLength = 40

        func path(_ file: File) -> String { String(decoding: bytes[file.path], as: UTF8.self) }
    }

    /// The files of a source, and a key that changes when any of them does.
    func files(of source: Source) async throws -> (listing: Listing, key: String) {
        switch source {
        case .commit(let commit):
            let listing = Self.parseTree(try await git(["ls-tree", "-r", "-z", commit]))
            return (listing, commit)
        case .folder(let folder):
            async let index = git(["ls-files", "-s", "-v", "-z"], at: folder)
            async let changed = git(["ls-files", "-m", "-z"], at: folder)
            async let untracked = git(["ls-files", "-o", "--exclude-standard", "-z"], at: folder)
            // Paths a filter rewrites on their way to disk: Git LFS keeps three lines about
            // the file in git and the file itself in the folder.
            async let filtered = git(["ls-files", "-z", "--", ":(exclude,attr:!filter)"], at: folder)
            let listing = Self.parseIndex(try await index, readFromDisk: [try await changed, try await filtered],
                                          untracked: try await untracked)
            var hash = SHA256()
            hash.update(data: listing.bytes)
            for file in listing.files where file.name == nil {
                let path = listing.path(file)
                hash.update(data: Data(path.utf8))
                if let stamp = Self.stamp(folder + "/" + path, language: file.language) {
                    hash.update(data: Data("\(stamp.inode) \(stamp.size) \(stamp.seconds) \(stamp.nanoseconds)".utf8))
                }
            }
            return (listing, hash.finalize().prefix(16).map { String(format: "%02x", $0) }.joined())
        }
    }

    /// The lines of each of the listing's files, in its order: nil for one that is not
    /// there. `missing`: files of a commit that were never downloaded.
    func lines(of listing: Listing, source: Source) async throws -> (lines: [LineCounts?], missing: Int) {
        let folder: String? = if case .folder(let folder) = source { folder } else { nil }
        let keys = listing.files.map { file in file.name.map { CountedBlob(name: $0, language: file.language) } }
        var lines = [LineCounts?](repeating: nil, count: keys.count)

        /// Fills in what the cache knows and answers the rest, by index in `files`.
        func fill() -> [Int] {
            let inGit = keys.indices.filter { keys[$0] != nil }
            for (index, known) in zip(inGit, cache.lines(of: inGit.map { keys[$0]! })) { lines[index] = known }
            return inGit.filter { lines[$0] == nil }
        }
        var seen: Set<CountedBlob> = []
        try await count(fill().compactMap { keys[$0] }.filter { seen.insert($0).inserted }, nameLength: listing.nameLength)
        let absent = fill()

        guard let folder else { return (lines, absent.count) }
        // What git lacks — a partial clone's — is on disk all the same.
        let onDisk = keys.indices.filter { keys[$0] == nil } + absent
        for (index, read) in await readFiles(onDisk.map { ($0, folder + "/" + listing.path(listing.files[$0]), listing.files[$0].language) }) {
            lines[index] = read
        }
        try Task.checkCancellation()
        return (lines, 0)
    }

    /// The contents of the listing's `.ignorestats` files, as rules for its paths.
    func ignoreRules(of listing: Listing, source: Source) async throws -> GitignoreScope {
        var frames: [GitignoreScope.Frame] = []
        for list in listing.ignoreLists {
            let contents: Data?
            switch source {
            case .folder(let folder): contents = try? Data(contentsOf: URL(fileURLWithPath: folder + "/" + list))
            case .commit(let commit):
                do { contents = try await git(["cat-file", "blob", commit + ":" + list]) } catch let failure as StatsFailure {
                    throw await meaning(of: failure)
                }
            }
            guard let contents else { continue }
            frames.append(GitignoreScope.Frame(directory: (list as NSString).deletingLastPathComponent,
                                               rules: GitignoreRules(contents: String(decoding: contents, as: UTF8.self))))
        }
        // The deepest list is asked first, and `GitignoreScope` starts from the end.
        return GitignoreScope(frames: frames.sorted { $0.directory.count < $1.directory.count })
    }

    /// Counts contents the cache does not have. A content git lacks is left out.
    private func count(_ blobs: [CountedBlob], nameLength: Int) async throws {
        try await inChunks(blobs, of: 200...1500) { chunk in
            var names = Data(capacity: chunk.count * (nameLength + 1))
            for blob in chunk { blob.name.append(to: &names, length: nameLength) }
            let contents = try await git(["cat-file", "--batch", "--buffer"], stdin: names, timeout: 120)
            cache.keep(Self.parseContents(contents, of: chunk), nameLength: nameLength)
        }
    }

    /// Reads files that git does not have as they are, a few at a time.
    private func readFiles(_ files: [(index: Int, path: String, language: UInt8)]) async -> [(Int, LineCounts?)] {
        await withTaskGroup(of: [(Int, LineCounts?)].self) { group in
            for job in 0..<min(Self.jobs, files.count) {
                group.addTask { [cache] in
                    stride(from: job, to: files.count, by: Self.jobs).map { position in
                        let file = files[position]
                        guard !Task.isCancelled, let stamp = Self.stamp(file.path, language: file.language) else { return (file.index, nil) }
                        if let known = cache.fileLines(at: file.path, stamp: stamp) { return (file.index, known) }
                        return autoreleasepool {
                            guard let contents = FileManager.default.contents(atPath: file.path) else { return (file.index, nil) }
                            let lines = contents.withUnsafeBytes {
                                LineCounts(of: $0.bindMemory(to: UInt8.self), language: Int(file.language))
                            }
                            cache.keep(file: file.path, stamp: stamp, lines: lines)
                            return (file.index, lines)
                        }
                    }
                }
            }
            return await group.reduce(into: []) { $0 += $1 }
        }
    }

    /// nil for anything but a file: a link has no lines of its own, and what it names is
    /// counted where it is.
    private static func stamp(_ path: String, language: UInt8) -> RepoStatsCache.FileStamp? {
        var info = stat()
        guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
        return .init(inode: info.st_ino, size: info.st_size, seconds: info.st_mtimespec.tv_sec,
                     nanoseconds: info.st_mtimespec.tv_nsec, language: language)
    }

    // MARK: - History

    /// Every commit of `tip`'s history with its time and what it changed. Only commits the
    /// cache does not know are read, newest first; `progress` hears how many are known.
    func history(of tip: String, progress: @Sendable (_ done: Int, _ total: Int) async -> Void)
        async throws -> [(seconds: Int, lines: CommitLines)] {
        let listed = Self.parseCommits(try await git(["rev-list", "--timestamp", tip]))
        let edge = shallowEdge()
        let unknown = cache.unknown(among: listed.names)
        if !unknown.isEmpty {
            await progress(listed.names.count - unknown.count, listed.names.count)
            try await readCommits(unknown, edge: edge, nameLength: listed.nameLength) { left in
                await progress(listed.names.count - left, listed.names.count)
            }
        }
        return try zip(listed.seconds, cache.commitLines(of: listed.names)).map { seconds, lines in
            guard let lines else { throw StatsFailure.failed("Some commits could not be read.") }
            return (seconds, lines)
        }
    }

    /// Changes when `history(of: tip)` would: with the tip, and in a shallow clone with the
    /// commits it ends at.
    func historyKey(of tip: String) -> String {
        guard let edge = shallowFile() else { return tip }
        return tip + " " + SHA256.hash(data: edge).prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    /// Reads the commits of every local branch that the cache does not know, two commands at
    /// a time, so that the next branch picked is there already.
    func readAllBranches() async throws {
        let listed = Self.parseCommits(try await git(["rev-list", "--timestamp", "--branches"]))
        let edge = shallowEdge()
        try await readCommits(cache.unknown(among: listed.names), edge: edge, nameLength: listed.nameLength,
                              jobs: 2, priority: .background) { _ in }
    }

    private func readCommits(_ names: [ObjectID], edge: Set<ObjectID>, nameLength: Int, jobs: Int = Self.jobs,
                             priority: TaskPriority = .utility, left: @Sendable (Int) async -> Void) async throws {
        do {
            // A clone known to lack files answers with its first commits alone, and at once.
            if cache.lacksHistory { try await readChunk(names.prefix(50), edge: edge, nameLength: nameLength) }
            // The lines of every repository are read before the history of any.
            try await inChunks(names, of: 50...400, jobs: jobs, priority: priority, left: left) { chunk in
                try await readChunk(chunk, edge: edge, nameLength: nameLength)
            }
            cache.lacksHistory = false
        } catch let failure as StatsFailure {
            let failure = await meaning(of: failure)
            if failure == .notDownloaded { cache.lacksHistory = true }
            throw failure
        }
    }

    private func readChunk(_ names: ArraySlice<ObjectID>, edge: Set<ObjectID>, nameLength: Int) async throws {
        var input = Data(capacity: names.count * (nameLength + 1))
        for name in names { name.append(to: &input, length: nameLength) }
        // A merge shows nothing, as in `git log`: its lines came with the commits it merges.
        let numbers = try await git(["diff-tree", "--stdin", "--root", "-r", "-z", "--no-renames", "--numstat", "--always", "--"]
            + CodeStatsEngine.pathspecs, stdin: input, timeout: 120)
        cache.keep(Self.parseNumbers(numbers, of: names, nameLength: nameLength), shallowEdge: edge, nameLength: nameLength)
    }

    private func shallowFile() -> Data? { FileManager.default.contents(atPath: path + "/.git/shallow") }

    /// The commits a shallow clone ends at.
    private func shallowEdge() -> Set<ObjectID> {
        let edge = shallowFile() ?? Data()
        cache.setShallowEdge(edge)
        return Set(String(decoding: edge, as: UTF8.self).split(separator: "\n").map { ObjectID(String($0)) })
    }

    /// What git refuses to read in a partial clone was never downloaded. A git that took too
    /// long says nothing about that.
    private func meaning(of failure: StatsFailure) async -> StatsFailure {
        guard case .refused = failure, await isPartialClone() else { return failure }
        return .notDownloaded
    }

    private func isPartialClone() async -> Bool {
        let settings = #"^(extensions\.partialclone|remote\..*\.(promisor|partialclonefilter))$"#
        return (try? await git(["config", "--get-regexp", settings])).map { !$0.isEmpty } ?? false
    }

    // MARK: - Downloading

    /// Whether this git can fetch a partial clone's files in one go; nil when it did not
    /// answer. Asked for its help, a command git has answers 129 and one it lacks answers 1.
    func canDownload() async -> Bool? {
        let answer = try? await runner.runData("git", ["backfill", "-h"], stdin: nil, cwd: nil, env: Self.offline, timeout: 10)
        return answer.map { $0.exitCode == 129 }
    }

    /// Fetches every file in `tip`'s history: the one command here that uses the network and
    /// writes to the repository, run only when the user asks for it.
    func download(_ tip: String) async throws {
        func backfill(_ revisions: [String]) async throws -> ProcessOutput {
            // Left to itself it fetches only the folders of a sparse checkout; the history is
            // of them all.
            try await runner.runData("git", ["-C", path, "backfill", "--no-sparse"] + revisions, stdin: nil, cwd: nil,
                                     env: ["GIT_OPTIONAL_LOCKS": "1"], timeout: 1800)
        }
        do {
            var output = try await backfill([tip])
            // Git before 2.54 takes no revision and fetches the history of HEAD.
            if output.exitCode == 129 { output = try await backfill([]) }
            guard output.exitCode == 0 else {
                throw StatsFailure.failed("The download failed. " + (output.stderr.split(separator: "\n").last.map(String.init) ?? ""))
            }
            cache.lacksHistory = false
        } catch GroveError.timeout {
            throw StatsFailure.failed("The download took too long.")
        }
    }

    // MARK: - Chunks

    /// Runs `work` over `items`, `jobs` chunks at a time, first ones first. The first chunk to
    /// fail ends the others.
    private func inChunks<Item: Sendable>(_ items: [Item], of sizes: ClosedRange<Int>, jobs: Int = Self.jobs,
                                          priority: TaskPriority? = nil, left: @Sendable (Int) async -> Void = { _ in },
                                          _ work: @escaping @Sendable (ArraySlice<Item>) async throws -> Void) async throws {
        guard !items.isEmpty else { return }
        let size = min(max(items.count / jobs + 1, sizes.lowerBound), sizes.upperBound)
        try await withThrowingTaskGroup(of: Int.self) { group in
            var next = 0
            func start() {
                guard next < items.count else { return }
                let chunk = items[next..<min(next + size, items.count)]
                next = chunk.endIndex
                group.addTask(priority: priority) { try await work(chunk); return chunk.count }
            }
            for _ in 0..<jobs { start() }
            var remaining = items.count
            while let done = try await group.next() {
                try Task.checkCancellation()
                remaining -= done
                await left(remaining)
                start()
            }
        }
    }
}

// MARK: - What git prints

extension RepoStatsReader {
    /// `ls-files -s -v -z`: "H 100644 <name> 0\t<path>". Files are read from disk that git
    /// does not have as they are: those in `readFromDisk` and `untracked`, those left in
    /// conflict, and those git was told not to look at (skip-worktree, assume-unchanged).
    static func parseIndex(_ index: Data, readFromDisk: [Data], untracked: Data) -> Listing {
        var listing = Listing(bytes: index + untracked)
        let differ = Set(readFromDisk.flatMap { $0.split(separator: 0) })
        var last: Data.SubSequence?
        listing.bytes.withUnsafeBytes { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            eachRecord(of: bytes) { record in
                guard record.lowerBound < index.count else {
                    add(path: record, name: nil, bytes, to: &listing)
                    return
                }
                guard let tab = firstByte(9, in: record, of: bytes),
                      let space = firstByte(32, in: (record.lowerBound + 9)..<tab, of: bytes) else { return }
                let path = (tab + 1)..<record.upperBound
                // A link (120000) and a repository inside this one (160000) are not files.
                guard bytes[record.lowerBound + 2] == UInt8(ascii: "1"), bytes[record.lowerBound + 3] == UInt8(ascii: "0") else { return }
                let nameStart = record.lowerBound + 9
                listing.nameLength = space - nameStart
                let inConflict = bytes[space + 1] != UInt8(ascii: "0")
                if inConflict {
                    // Listed once for each side.
                    if let last, last.elementsEqual(index[path]) { return }
                    last = index[path]
                }
                let asInGit = bytes[record.lowerBound] == UInt8(ascii: "H") && !inConflict
                    && (differ.isEmpty || !differ.contains(index[path]))
                add(path: path, name: asInGit ? ObjectID(hex: bytes.baseAddress! + nameStart, length: listing.nameLength) : nil,
                    bytes, to: &listing)
            }
        }
        return listing
    }

    /// `ls-tree -r -z`: "100644 blob <name>\t<path>".
    static func parseTree(_ tree: Data) -> Listing {
        var listing = Listing(bytes: tree)
        tree.withUnsafeBytes { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            eachRecord(of: bytes) { record in
                guard let tab = firstByte(9, in: record, of: bytes),
                      bytes[record.lowerBound] == UInt8(ascii: "1"), bytes[record.lowerBound + 1] == UInt8(ascii: "0") else { return }
                let nameStart = record.lowerBound + 12
                listing.nameLength = tab - nameStart
                add(path: (tab + 1)..<record.upperBound,
                    name: ObjectID(hex: bytes.baseAddress! + nameStart, length: tab - nameStart), bytes, to: &listing)
            }
        }
        return listing
    }

    private static let ignoreList = Array(".ignorestats".utf8)

    private static func add(path: Range<Int>, name: ObjectID?, _ bytes: UnsafeBufferPointer<UInt8>, to listing: inout Listing) {
        let text = UnsafeBufferPointer(rebasing: bytes[path])
        if let language = CodeStatsEngine.countedLanguage(ofPath: text) {
            listing.files.append(File(path: path, language: UInt8(language), name: name))
        } else if text.count >= ignoreList.count, text.suffix(ignoreList.count).elementsEqual(ignoreList),
                  text.count == ignoreList.count || text[text.count - ignoreList.count - 1] == UInt8(ascii: "/") {
            listing.ignoreLists.append(String(decoding: text, as: UTF8.self))
        }
    }

    /// `cat-file --batch`: "<name> blob <size>\n<content>\n", or "<name> missing\n".
    static func parseContents(_ contents: Data, of blobs: ArraySlice<CountedBlob>) -> [(CountedBlob, LineCounts)] {
        var counted: [(CountedBlob, LineCounts)] = []
        counted.reserveCapacity(blobs.count)
        contents.withUnsafeBytes { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            var position = 0
            for blob in blobs {
                guard let end = firstByte(10, in: position..<bytes.count, of: bytes) else { return }
                let header = bytes[position..<end].split(separator: 32)
                position = end + 1
                guard header.count == 3, let size = Int(String(decoding: header[2], as: UTF8.self)),
                      position + size <= bytes.count else { continue }
                counted.append((blob, LineCounts(of: UnsafeBufferPointer(rebasing: bytes[position..<(position + size)]),
                                                 language: Int(blob.language))))
                position += size + 1
            }
        }
        return counted
    }

    /// `rev-list --timestamp`: "<seconds> <name>\n".
    static func parseCommits(_ list: Data) -> (names: [ObjectID], seconds: [Int], nameLength: Int) {
        var names: [ObjectID] = [], seconds: [Int] = []
        var nameLength = 40
        names.reserveCapacity(list.count / 52)
        seconds.reserveCapacity(list.count / 52)
        list.withUnsafeBytes { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            var position = 0
            while position < bytes.count, let end = firstByte(10, in: position..<bytes.count, of: bytes),
                  let space = firstByte(32, in: position..<end, of: bytes) {
                nameLength = end - space - 1
                names.append(ObjectID(hex: bytes.baseAddress! + space + 1, length: nameLength))
                seconds.append(number(position..<space, of: bytes))
                position = end + 1
            }
        }
        return (names, seconds, nameLength)
    }

    /// `diff-tree --stdin -z --numstat --always`: "<name>\0", then "<added>\t<removed>\t<path>\0"
    /// for each file, with "-" for both numbers of a binary one.
    static func parseNumbers(_ output: Data, of names: ArraySlice<ObjectID>, nameLength: Int) -> [(ObjectID, CommitLines)] {
        var read = Dictionary(names.map { ($0, CommitLines()) }, uniquingKeysWith: { first, _ in first })
        output.withUnsafeBytes { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            var commit: ObjectID?
            var lines = CommitLines()
            func finish() { if let commit { read[commit] = lines } }
            eachRecord(of: bytes) { record in
                guard let first = firstByte(9, in: record, of: bytes) else {
                    guard record.count == nameLength else { return }
                    finish()
                    commit = ObjectID(hex: bytes.baseAddress! + record.lowerBound, length: nameLength)
                    lines = CommitLines()
                    return
                }
                guard bytes[record.lowerBound] != UInt8(ascii: "-"),
                      let second = firstByte(9, in: (first + 1)..<record.upperBound, of: bytes),
                      let language = CodeStatsEngine.countedLanguage(ofPath: UnsafeBufferPointer(rebasing: bytes[(second + 1)..<record.upperBound]))
                else { return }
                let added = Int32(clamping: number(record.lowerBound..<first, of: bytes))
                let removed = Int32(clamping: number((first + 1)..<second, of: bytes))
                if isData[language] {
                    lines.dataAdded &+= added
                    lines.dataRemoved &+= removed
                } else {
                    lines.codeAdded &+= added
                    lines.codeRemoved &+= removed
                }
            }
            finish()
        }
        return read.map { ($0.key, $0.value) }
    }

    private static let isData = CodeStatsEngine.languageTable.map { CodeStatsEngine.isDataProse($0.name) }

    /// Each stretch of bytes that a NUL ends.
    private static func eachRecord(of bytes: UnsafeBufferPointer<UInt8>, _ body: (Range<Int>) -> Void) {
        var position = 0
        while position < bytes.count {
            let end = firstByte(0, in: position..<bytes.count, of: bytes) ?? bytes.count
            body(position..<end)
            position = end + 1
        }
    }

    private static func firstByte(_ byte: Int32, in range: Range<Int>, of bytes: UnsafeBufferPointer<UInt8>) -> Int? {
        guard !range.isEmpty, let base = bytes.baseAddress,
              let found = memchr(base + range.lowerBound, byte, range.count) else { return nil }
        return base.distance(to: UnsafePointer(found.assumingMemoryBound(to: UInt8.self)))
    }

    private static func number(_ range: Range<Int>, of bytes: UnsafeBufferPointer<UInt8>) -> Int {
        range.reduce(0) { $0 &* 10 &+ Int(bytes[$1] &- 48) }
    }
}
