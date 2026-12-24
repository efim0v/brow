// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Foundation
import XCTest
@testable import GroveCore

/// `GitStatsService.count` on the repositories that are not plain: names outside ASCII,
/// filters, partial and shallow clones, links, conflicts, nothing committed — and on work
/// cut short.
final class RepoStatsTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = try Fixture.tempDir("repo-stats")
    }

    // MARK: - Making repositories

    private func makeRepo(_ name: String = "r", options: String = "") throws -> URL {
        let repo = root.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        try Fixture.sh("git init -q -b main \(options) && git config user.email t@t && git config user.name t", cwd: repo)
        return repo
    }

    private func write(_ text: String, _ path: String, in repo: URL) throws {
        let file = repo.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file)
    }

    private func commit(_ repo: URL, day: Int) throws {
        let date = String(format: "2025-01-%02dT12:00:00Z", day)
        try Fixture.sh("git add -A && GIT_AUTHOR_DATE=\(date) GIT_COMMITTER_DATE=\(date) git commit -q --allow-empty -m c", cwd: repo)
    }

    private func swift(_ lines: Int) -> String { String(repeating: "let a = 1\n", count: lines) }

    private func count(_ repo: URL, branch: String? = nil, known: [String: RepoStats] = [:], listingFiles: Bool = false,
                       now: Date = Date(), cache: RepoStatsCache = RepoStatsCache(file: nil), runner: any CommandRunning = ProcessRunner(),
                       found: @escaping @Sendable (GitStatsService.Finding) async -> Void = { _ in }) async throws -> RepoStats {
        try await GitStatsService(runner: runner).count(
            RepoInfo(path: repo.path, dirName: repo.lastPathComponent), projectPath: repo.path, branch: branch,
            known: known, listingFiles: listingFiles, now: now, cache: cache, found: found)
    }

    // MARK: - The history against `git log`

    /// Merges, a second root, a rename, a binary file, an empty commit: day by day what
    /// `git log --numstat --no-renames`, which 0.5 summed, says.
    func testHistoryIsWhatGitLogSays() async throws {
        let repo = try makeRepo()
        try write(swift(10), "a.swift", in: repo); try write("# t\n\nx\n", "README.md", in: repo); try commit(repo, day: 1)
        try Fixture.sh("git checkout -q -b side", cwd: repo)
        try write(swift(4), "Папка/файл.swift", in: repo); try commit(repo, day: 2)
        try Fixture.sh("git checkout -q main && git mv a.swift b.swift", cwd: repo); try commit(repo, day: 3)
        try Fixture.sh("GIT_COMMITTER_DATE=2025-01-04T12:00:00Z git merge -q --no-ff -m m side", cwd: repo)
        try write("a\u{0}b", "bin.swift", in: repo); try write("x\n", "notes.txt", in: repo); try commit(repo, day: 5)
        try write(swift(2), "build/gen.swift", in: repo); try commit(repo, day: 6)
        try commit(repo, day: 7)
        try Fixture.sh("git checkout -q --orphan other && git rm -rfq .", cwd: repo)
        try write(swift(3), "o.swift", in: repo); try commit(repo, day: 8)
        try Fixture.sh("git checkout -q main && GIT_COMMITTER_DATE=2025-01-09T12:00:00Z git merge -q --allow-unrelated-histories -m m2 other", cwd: repo)

        let log = try Fixture.sh("git -c core.quotePath=false log --numstat --no-renames --format=@%ct main", cwd: repo)
        var expected: [Int: (Int, Int)] = [:]
        var day = 0
        for line in log.split(separator: "\n") {
            if line.hasPrefix("@") { day = Int(line.dropFirst())! / 86400; if expected[day] == nil { expected[day] = (0, 0) }; continue }
            let fields = line.split(separator: "\t").map(String.init)
            guard let added = Int(fields[0]), let removed = Int(fields[1]), !fields[2].hasPrefix("build/"),
                  ReferenceClassifier.language(forPath: fields[2]) != nil else { continue }
            expected[day]!.0 += added; expected[day]!.1 += removed
        }
        let stats = try await count(repo)
        XCTAssertEqual(stats.historyState, .complete)
        XCTAssertEqual(stats.history.map { Int($0.date.timeIntervalSince1970) / 86400 }, expected.keys.sorted())
        XCTAssertEqual(stats.history.map(\.dayAdded), expected.sorted { $0.key < $1.key }.map(\.value.0))
        XCTAssertEqual(stats.history.map(\.dayRemoved), expected.sorted { $0.key < $1.key }.map(\.value.1))
        XCTAssertEqual(stats.history.last?.netLines, stats.stats.totalLines, "every line there is was added once")
        XCTAssertEqual(stats.stats.totalLines, 10 + 3 + 4 + 3)
    }

    // MARK: - Names and object formats

    /// git quotes such a name unless asked for NULs, and the quoted one ended in `swift"`.
    func testNamesOutsideASCIICountOnEveryPath() async throws {
        let repo = try makeRepo()
        try write(swift(3), "Документы/Имя файла.swift", in: repo)
        try write(swift(2), "tab\there \"q\".swift", in: repo)
        try commit(repo, day: 1)
        try Fixture.sh("git branch other", cwd: repo)
        for branch in ["main", "other"] {   // in the folder, and in a commit
            let stats = try await count(repo, branch: branch, listingFiles: true)
            XCTAssertEqual(stats.stats.code, 5, branch)
            XCTAssertEqual(stats.history.last?.netLines, 5, branch)
            XCTAssertEqual(Set((stats.files ?? []).map(\.path)), ["Документы/Имя файла.swift", "tab\there \"q\".swift"], branch)
        }
    }

    func testSHA256Repository() async throws {
        let repo = try makeRepo(options: "--object-format=sha256")
        try write(swift(3), "a.swift", in: repo); try commit(repo, day: 1)
        try Fixture.sh("git branch other", cwd: repo)
        try write(swift(5), "a.swift", in: repo); try commit(repo, day: 2)
        let file = root.appendingPathComponent("c.lines")
        let main = try await count(repo, cache: RepoStatsCache(file: file))
        XCTAssertEqual(main.stats.code, 5)
        XCTAssertEqual(main.history.map(\.netLines), [3, 5])
        let other = try await count(repo, branch: "other", cache: RepoStatsCache(file: file))
        XCTAssertEqual(other.stats.code, 3)
        XCTAssertEqual(other.history.map(\.netLines), [3])
    }

    // MARK: - Files git and the disk see differently

    /// Git LFS keeps a pointer in git; what the user has in the folder is the file.
    func testFileBehindAFilterIsCountedAsItIsOnDisk() async throws {
        let repo = try makeRepo()
        try Fixture.sh("git config filter.stub.clean 'echo pointer' && git config filter.stub.smudge cat && git config filter.stub.required true", cwd: repo)
        try write("*.json filter=stub\n", ".gitattributes", in: repo)
        try write("{\n\"a\": 1,\n\"b\": 2\n}\n", "data.json", in: repo)
        try write(swift(1), "a.swift", in: repo)
        try commit(repo, day: 1)
        XCTAssertEqual(try Fixture.sh("git show HEAD:data.json", cwd: repo), "pointer\n")
        let stats = try await count(repo)
        XCTAssertEqual(stats.stats.byLanguage.first { $0.language == "JSON" }?.code, 4)
        XCTAssertEqual(stats.stats.code, 5)
    }

    func testChangedDeletedAndUntrackedFiles() async throws {
        let repo = try makeRepo()
        for name in ["same", "changed", "deleted"] { try write(swift(2), name + ".swift", in: repo) }
        try commit(repo, day: 1)
        let cache = RepoStatsCache(file: nil)
        try write(swift(7), "changed.swift", in: repo)
        try Fixture.sh("rm deleted.swift", cwd: repo)
        try write(swift(1), "new.swift", in: repo)
        let first = try await count(repo, cache: cache)
        XCTAssertEqual(first.stats.code, 2 + 7 + 1)
        try write(swift(8), "changed.swift", in: repo)
        let second = try await count(repo, known: ["main": first], cache: cache)
        XCTAssertEqual(second.stats.code, 2 + 8 + 1)
        XCTAssertEqual(second.history, first.history)
    }

    /// In a sparse checkout most of the index is not on disk; a skip-worktree file can also
    /// be there and differ, and git does not say so.
    func testSparseCheckoutAndSkippedFiles() async throws {
        let repo = try makeRepo()
        try write(swift(2), "in/a.swift", in: repo); try write(swift(50), "out/b.swift", in: repo); try write(swift(3), "in/c.swift", in: repo)
        try commit(repo, day: 1)
        try Fixture.sh("git sparse-checkout set --cone in", cwd: repo)
        let sparse = try await count(repo)
        XCTAssertEqual(sparse.stats.code, 5)
        try Fixture.sh("git update-index --skip-worktree in/c.swift", cwd: repo)
        try write(swift(9), "in/c.swift", in: repo)
        let skipped = try await count(repo)
        XCTAssertEqual(skipped.stats.code, 2 + 9)
    }

    /// A link is not a file with lines, wherever it points; nor is a repository inside.
    func testLinksAndSubmodulesAreNotFiles() async throws {
        let inner = try makeRepo("inner")
        try write(swift(40), "i.swift", in: inner); try commit(inner, day: 1)
        let repo = try makeRepo()
        try write(swift(2), "a.swift", in: repo)
        try Fixture.sh("ln -s a.swift tracked.swift && ln -s /dev/zero endless.swift", cwd: repo)
        try Fixture.sh("git -c protocol.file.allow=always submodule --quiet add ../inner lib.js 2>/dev/null", cwd: repo)
        try commit(repo, day: 1)
        try Fixture.sh("git branch other && ln -s a.swift untracked.swift && mkfifo pipe.swift", cwd: repo)
        for branch in ["main", "other"] {
            let stats = try await count(repo, branch: branch)
            XCTAssertEqual(stats.stats.code, 2, branch)
            XCTAssertEqual(stats.stats.totalFiles, 1, branch)
        }
    }

    /// The index holds a file in conflict three times.
    func testFileInConflictCountsOnce() async throws {
        let repo = try makeRepo()
        try write("let a = 1\n", "a.swift", in: repo); try commit(repo, day: 1)
        try Fixture.sh("git checkout -q -b other", cwd: repo)
        try write("let a = 2\n", "a.swift", in: repo); try commit(repo, day: 2)
        try Fixture.sh("git checkout -q main", cwd: repo)
        try write("let a = 3\n", "a.swift", in: repo); try commit(repo, day: 2)
        try Fixture.sh("git merge other >/dev/null || true", cwd: repo)
        let stats = try await count(repo)
        XCTAssertEqual(stats.stats.totalFiles, 1)
        XCTAssertEqual(stats.stats.code, 5, "two versions and the three marks")
    }

    // MARK: - Hardly a repository

    func testRepositoryWithoutCommits() async throws {
        let repo = try makeRepo()
        let empty = try await count(repo)
        XCTAssertEqual(empty.stats.totalFiles, 0)
        XCTAssertEqual(empty.history, [])
        XCTAssertEqual(empty.linesState, .complete)
        XCTAssertEqual(empty.historyState, .complete, "nothing to read is not a failure")
        try write(swift(2), "a.swift", in: repo)
        let untracked = try await count(repo)
        XCTAssertEqual(untracked.stats.code, 2)
    }

    func testDetachedHead() async throws {
        let repo = try makeRepo()
        try write(swift(1), "a.swift", in: repo); try commit(repo, day: 1)
        try write(swift(2), "a.swift", in: repo); try commit(repo, day: 2)
        try Fixture.sh("git checkout -q --detach HEAD~1", cwd: repo)
        let stats = try await count(repo)
        XCTAssertEqual(stats.defaultBranch, "main")
        XCTAssertEqual(stats.stats.code, 1, "the folder as it is")
        XCTAssertEqual(stats.history.count, 2, "main's history")
    }

    /// A worktree whose folder was deleted by hand stays in git's list until it is pruned.
    func testBranchOfADeletedWorktree() async throws {
        let repo = try makeRepo()
        try write(swift(1), "a.swift", in: repo); try commit(repo, day: 1)
        try Fixture.sh("git worktree add -q -b other ../gone && rm -rf ../gone", cwd: repo)
        let stats = try await count(repo, branch: "other")
        XCTAssertEqual(stats.defaultBranch, "other")
        XCTAssertEqual(stats.stats.code, 1)
    }

    /// The oldest commit a shallow clone has looks like the first, with the whole project
    /// added in it — until the clone is deepened, and that must not stay in the cache.
    func testShallowCloneThenDeepened() async throws {
        let origin = try makeRepo("origin")
        for day in 1...3 { try write(swift(day * 10), "a.swift", in: origin); try commit(origin, day: day) }
        try Fixture.sh("git clone -q --depth 1 file://\(origin.path) shallow", cwd: root)
        let clone = root.appendingPathComponent("shallow")
        let cache = RepoStatsCache(file: root.appendingPathComponent("c.lines"))
        let shallow = try await count(clone, cache: cache)
        XCTAssertEqual(shallow.history.map(\.dayAdded), [30])
        try Fixture.sh("git fetch -q --unshallow", cwd: clone)
        let whole = try await count(clone, known: ["main": shallow], cache: cache)
        XCTAssertEqual(whole.history.map(\.dayAdded), [10, 10, 10])
    }

    // MARK: - A partial clone

    private func partialClone(commits: Int = 4) throws -> URL {
        let origin = try makeRepo("origin")
        try Fixture.sh("git config uploadpack.allowFilter true && git config uploadpack.allowAnySHA1InWant true", cwd: origin)
        for day in 1...commits { try write(swift(day), "a.swift", in: origin); try commit(origin, day: day) }
        try Fixture.sh("git branch old HEAD~1", cwd: origin)
        try Fixture.sh("git clone -q --filter=blob:none file://\(origin.path) partial && cd partial && git branch old origin/old", cwd: root)
        return root.appendingPathComponent("partial")
    }

    private func missing(in clone: URL) throws -> Int {
        try Fixture.sh("git rev-list --objects --all --missing=print | grep -c '^?' || true", cwd: clone)
            .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? 0
            : Int(try Fixture.sh("git rev-list --objects --all --missing=print | grep -c '^?' || true", cwd: clone).trimmingCharacters(in: .whitespacesAndNewlines))!
    }

    /// The lines are on disk and are counted; the history is not there, and saying so must
    /// download nothing.
    func testPartialCloneShowsLinesAndFetchesNothing() async throws {
        let clone = try partialClone()
        let before = try missing(in: clone)
        XCTAssertGreaterThan(before, 0)
        let cache = RepoStatsCache(file: nil)
        let stats = try await count(clone, cache: cache)
        XCTAssertEqual(stats.stats.code, 4)
        XCTAssertEqual(stats.linesState, .complete)
        XCTAssertEqual(stats.historyState, .notDownloaded)
        XCTAssertEqual(stats.history, [])
        // A branch that is checked out nowhere has no files here at all.
        let old = try await count(clone, branch: "old", cache: cache)
        XCTAssertEqual(old.linesState, .notDownloaded)
        await GitStatsService(runner: ProcessRunner()).prepareAllBranches(of: RepoInfo(path: clone.path, dirName: "partial"), cache: cache)
        XCTAssertEqual(try missing(in: clone), before, "nothing was fetched")
    }

    func testDownloadingTheHistoryOfAPartialClone() async throws {
        let clone = try partialClone()
        let repo = RepoInfo(path: clone.path, dirName: "partial")
        let service = GitStatsService(runner: ProcessRunner())
        let can = await service.canDownloadHistory(of: repo)
        try XCTSkipUnless(can == true, "this git has no backfill")
        let cache = RepoStatsCache(file: nil)
        let before = try await count(clone, cache: cache)
        XCTAssertEqual(before.historyState, .notDownloaded)
        let problem = try await service.downloadHistory(of: repo, branch: "main", cache: cache)
        XCTAssertNil(problem)
        let after = try await count(clone, known: ["main": before], cache: cache)
        XCTAssertEqual(after.historyState, .complete)
        XCTAssertEqual(after.history.map(\.netLines), [1, 2, 3, 4])
        let gone = try await service.downloadHistory(of: repo, branch: "nosuch", cache: cache)
        XCTAssertNotNil(gone)
    }

    /// The folders left out of the checkout have a history too.
    func testDownloadingTheHistoryOfASparsePartialClone() async throws {
        let origin = try makeRepo("origin")
        try Fixture.sh("git config uploadpack.allowFilter true && git config uploadpack.allowAnySHA1InWant true", cwd: origin)
        for day in 1...3 {
            try write(swift(day), "in/a.swift", in: origin); try write(swift(day * 10), "outside/b.swift", in: origin)
            try commit(origin, day: day)
        }
        try Fixture.sh("git clone -q --filter=blob:none --sparse file://\(origin.path) sparse && git -C sparse sparse-checkout set in", cwd: root)
        let clone = root.appendingPathComponent("sparse")
        let repo = RepoInfo(path: clone.path, dirName: "sparse")
        let service = GitStatsService(runner: ProcessRunner())
        let can = await service.canDownloadHistory(of: repo)
        try XCTSkipUnless(can == true, "this git has no backfill")
        let cache = RepoStatsCache(file: nil)
        let before = try await count(clone, cache: cache)
        XCTAssertEqual(before.historyState, .notDownloaded)
        let problem = try await service.downloadHistory(of: repo, branch: "main", cache: cache)
        XCTAssertNil(problem)
        let after = try await count(clone, known: ["main": before], cache: cache)
        XCTAssertEqual(after.historyState, .complete)
        XCTAssertEqual(after.history.map(\.netLines), [11, 22, 33])
        XCTAssertEqual(after.stats.code, 3, "the lines are of what is checked out")
    }

    /// A git that is slow has not said that anything is missing.
    func testTimeoutInAPartialCloneIsATimeout() async throws {
        let clone = try partialClone()
        let cache = RepoStatsCache(file: nil)
        let stats = try await count(clone, cache: cache, runner: FailingGit(failing: "diff-tree", error: .timeout(command: "git")))
        XCTAssertEqual(stats.historyState, .failed("git took too long to answer."))
        XCTAssertFalse(cache.lacksHistory)
    }

    /// The branch moved to commits whose files are not here: what is here is not the branch.
    func testLinesOfAPartOfTheFilesDoNotReplaceThemAll() async throws {
        let clone = try partialClone()
        let origin = root.appendingPathComponent("origin")
        func moveOld(day: Int, _ change: () throws -> Void) throws {
            try Fixture.sh("git checkout -q old", cwd: origin)
            try change()
            try commit(origin, day: day)
            try Fixture.sh("git fetch -q && git branch -qf old origin/old", cwd: clone)
        }
        try moveOld(day: 10) { try write(swift(2), "b.swift", in: origin) }
        // Its files, from the origin.
        try Fixture.sh("git cat-file -p old:a.swift && git cat-file -p old:b.swift", cwd: clone)
        let whole = try await count(clone, branch: "old")
        XCTAssertEqual(whole.linesState, .complete)
        XCTAssertEqual(whole.stats.code, 5)

        try moveOld(day: 11) { try write(swift(6), "b.swift", in: origin) }
        let kept = try await count(clone, branch: "old", known: ["old": whole])
        XCTAssertEqual(kept.linesState, .notDownloaded)
        XCTAssertEqual(kept.stats, whole.stats)
        let again = try await count(clone, branch: "old", known: ["old": kept])
        XCTAssertEqual(again.stats, whole.stats)

        // Never counted whole: what is here, and said to be that, after a relaunch too.
        let part = try await count(clone, branch: "old")
        XCTAssertEqual(part.linesState, .partial)
        XCTAssertEqual(part.stats.code, 3)
        let failed = try await count(clone, branch: "old", known: ["old": part], runner: FailingGit(failing: "ls-tree"))
        XCTAssertNotEqual(failed.linesState, .partial)
        XCTAssertEqual(failed.lastGood?.linesState, .partial)

        try Fixture.sh("git cat-file -p old:b.swift", cwd: clone)
        let healed = try await count(clone, branch: "old", known: ["old": kept])
        XCTAssertEqual(healed.linesState, .complete)
        XCTAssertEqual(healed.stats.code, 9)
    }

    /// Even the list of what not to count can be a file that was left out.
    func testIgnoreListThatIsNotDownloaded() async throws {
        let clone = try partialClone()
        let origin = root.appendingPathComponent("origin")
        try Fixture.sh("git checkout -q old", cwd: origin)
        try write("a.swift\n", ".ignorestats", in: origin)
        try commit(origin, day: 10)
        try Fixture.sh("git fetch -q && git branch -qf old origin/old", cwd: clone)
        let stats = try await count(clone, branch: "old")
        XCTAssertEqual(stats.linesState, .notDownloaded)
    }

    // MARK: - Failures

    /// A git that fails or takes too long at one kind of command, and answers the others.
    private struct FailingGit: CommandRunning {
        var failing: String
        var error: GroveError?
        func run(_ executable: String, _ args: [String], cwd: String?, env: [String: String]?, timeout: TimeInterval) async throws -> ProcessResult {
            try await ProcessRunner().run(executable, args, cwd: cwd, env: env, timeout: timeout)
        }
        func runData(_ executable: String, _ args: [String], stdin: Data?, cwd: String?, env: [String: String]?, timeout: TimeInterval) async throws -> ProcessOutput {
            if args.contains(failing) {
                if let error { throw error }
                return ProcessOutput(exitCode: 128, stdout: Data(), stderr: "fatal: broken\n")
            }
            return try await ProcessRunner().runData(executable, args, stdin: stdin, cwd: cwd, env: env, timeout: timeout)
        }
    }

    /// 0.5 took any failure for an empty history, showed it and saved it over the good one.
    func testFailureKeepsTheNumbersAndSaysSo() async throws {
        let repo = try makeRepo()
        try write(swift(3), "a.swift", in: repo); try commit(repo, day: 1)
        let good = try await count(repo)
        try write(swift(4), "a.swift", in: repo); try commit(repo, day: 2)

        for failing in [FailingGit(failing: "diff-tree"), FailingGit(failing: "rev-list", error: .timeout(command: "git"))] {
            let stats = try await count(repo, known: ["main": good], runner: failing)
            XCTAssertEqual(stats.stats.code, 4, "the lines were read")
            XCTAssertEqual(stats.history, good.history)
            guard case .failed(let reason) = stats.historyState else { return XCTFail("\(stats.historyState)") }
            XCTAssertTrue(reason.hasPrefix("git "), reason)
        }
        for failing in ["ls-files", "cat-file", "for-each-ref"] {
            let stats = try await count(repo, known: ["main": good], runner: FailingGit(failing: failing))
            XCTAssertEqual(stats.stats, good.stats, failing)
            guard case .failed = stats.linesState else { return XCTFail(failing) }
        }
        // And the next good read is whole again.
        let failed = try await count(repo, known: ["main": good], runner: FailingGit(failing: "diff-tree"))
        let healed = try await count(repo, known: ["main": failed])
        XCTAssertEqual(healed.historyState, .complete)
        XCTAssertEqual(healed.history.map(\.netLines), [3, 4])
    }

    /// Asked for HEAD and not answering, git has not said that there is no commit.
    func testTimeoutOnADetachedHeadKeepsTheHistory() async throws {
        let repo = try makeRepo()
        try write(swift(3), "a.swift", in: repo); try commit(repo, day: 1)
        try Fixture.sh("git checkout -q --detach && git branch -qD main", cwd: repo)
        let good = try await count(repo)
        XCTAssertEqual(good.history.count, 1)
        let stats = try await count(repo, known: [good.defaultBranch: good], runner: FailingGit(failing: "rev-parse", error: .timeout(command: "git")))
        XCTAssertEqual(stats.history, good.history)
        XCTAssertEqual(stats.historyState, .failed("git took too long to answer."))
    }

    /// The numbers of one branch never stand in for another's.
    func testFailureOnAnotherBranchDoesNotBorrowNumbers() async throws {
        let repo = try makeRepo()
        try write(swift(3), "a.swift", in: repo); try commit(repo, day: 1)
        try Fixture.sh("git branch other", cwd: repo)
        let good = try await count(repo)
        let stats = try await count(repo, branch: "other", known: ["main": good], runner: FailingGit(failing: "for-each-ref"))
        XCTAssertEqual(stats.defaultBranch, "other")
        XCTAssertEqual(stats.stats.code, 0)
        XCTAssertNotEqual(stats.linesState, .complete)
    }

    // MARK: - Work not done twice, and work cut short

    /// Counts the commands of each kind, and can hold back or stop at one.
    private final class WatchedGit: CommandRunning, @unchecked Sendable {
        private let lock = NSLock()
        private var asked: [String] = []
        var stopAfter: (command: String, times: Int, action: @Sendable () -> Void)?
        var commands: [String] { lock.withLock { asked } }
        func forget() { lock.withLock { asked = [] } }
        func run(_ executable: String, _ args: [String], cwd: String?, env: [String: String]?, timeout: TimeInterval) async throws -> ProcessResult {
            try await ProcessRunner().run(executable, args, cwd: cwd, env: env, timeout: timeout)
        }
        func runData(_ executable: String, _ args: [String], stdin: Data?, cwd: String?, env: [String: String]?, timeout: TimeInterval) async throws -> ProcessOutput {
            let times = lock.withLock { () -> Int in asked.append(args[2]); return asked.filter { $0 == args[2] }.count }
            if let stopAfter, stopAfter.command == args[2], times > stopAfter.times {
                stopAfter.action()
                try await Task.sleep(nanoseconds: 60_000_000_000)
            }
            return try await ProcessRunner().runData(executable, args, stdin: stdin, cwd: cwd, env: env, timeout: timeout)
        }
    }

    func testNothingNewReadsNoFileAndNoCommit() async throws {
        let repo = try makeRepo()
        try write(swift(3), "a.swift", in: repo); try commit(repo, day: 1)
        let git = WatchedGit(), cache = RepoStatsCache(file: nil)
        let first = try await count(repo, cache: cache, runner: git)
        git.forget()
        let second = try await count(repo, known: ["main": first], cache: cache, runner: git)
        XCTAssertEqual(second, first, "the same numbers, with the time they were counted at")
        XCTAssertEqual(Set(git.commands), ["for-each-ref", "ls-files"])
    }

    /// A branch seen before, and then one with a single new commit.
    func testAnotherBranchReadsOnlyWhatItAdds() async throws {
        let repo = try makeRepo()
        for day in 1...3 { try write(swift(day), "f\(day).swift", in: repo); try commit(repo, day: day) }
        try Fixture.sh("git checkout -q -b other", cwd: repo)
        try write(swift(9), "f1.swift", in: repo); try commit(repo, day: 4)
        try Fixture.sh("git checkout -q main", cwd: repo)
        let git = WatchedGit(), cache = RepoStatsCache(file: nil)
        _ = try await count(repo, cache: cache, runner: git)
        XCTAssertEqual(git.commands.filter { $0 == "cat-file" || $0 == "diff-tree" }.sorted(), ["cat-file", "diff-tree"])
        git.forget()
        let other = try await count(repo, branch: "other", cache: cache, runner: git)
        XCTAssertEqual(other.stats.code, 9 + 2 + 3)
        XCTAssertEqual(other.history.map(\.netLines), [1, 3, 6, 14])
        git.forget()
        _ = try await count(repo, branch: "other", cache: cache, runner: git)
        XCTAssertEqual(git.commands.filter { $0 == "cat-file" || $0 == "diff-tree" }, [], "all of it is known")
        // After a relaunch too, and for a worktree of the branch.
        try Fixture.sh("git worktree add -q ../wt other", cwd: repo)
        _ = try await count(repo, branch: "other", cache: cache, runner: git)
        XCTAssertEqual(git.commands.filter { $0 == "cat-file" || $0 == "diff-tree" }, [])
    }

    func testAllBranchesArePreparedAhead() async throws {
        let repo = try makeRepo()
        try write(swift(1), "a.swift", in: repo); try commit(repo, day: 1)
        try Fixture.sh("git checkout -q -b other", cwd: repo)
        try write(swift(5), "a.swift", in: repo); try commit(repo, day: 2)
        try Fixture.sh("git checkout -q main", cwd: repo)
        let git = WatchedGit(), file = root.appendingPathComponent("c.lines")
        await GitStatsService(runner: git).prepareAllBranches(of: RepoInfo(path: repo.path, dirName: "r"), cache: RepoStatsCache(file: file))
        git.forget()
        let other = try await count(repo, branch: "other", cache: RepoStatsCache(file: file), runner: git)
        XCTAssertEqual(other.history.map(\.netLines), [1, 5])
        XCTAssertFalse(git.commands.contains("diff-tree"))
    }

    /// Cancelled in the middle of its history, a count stops at once, keeps the chunks it
    /// finished — on disk too — and the next one ends where a clean one does.
    func testCancelledCountKeepsWhatItReadAndResumes() async throws {
        let repo = try makeRepo()
        // Written here: a shell starts a process or two for each of the 700 commits.
        let stream = (1...700).map { i in
            let lines = (1...(i % 5 + 1)).map { "let a\(i) = \($0)\n" }.joined()
            return "commit refs/heads/main\ncommitter t <t@t> \(1_735_732_800 + i * 3600) +0000\ndata 1\nc\n"
                + "M 644 inline f\(i % 7).swift\ndata <<E\n\(lines)E\n\n"
        }
        let importStream = root.appendingPathComponent("import")
        try Data(stream.joined().utf8).write(to: importStream)
        try Fixture.sh("git fast-import --quiet < ../import && git reset -q --hard", cwd: repo)
        let clean = try await count(repo)
        XCTAssertGreaterThan(clean.history.count, 20)

        let git = WatchedGit(), file = root.appendingPathComponent("c.lines")
        let task = Task { [self] in try await count(repo, cache: RepoStatsCache(file: file), runner: git) }
        let stopped = expectation(description: "cancelled")
        stopped.assertForOverFulfill = false
        // The first chunks go through, and then the user picks another branch.
        git.stopAfter = ("diff-tree", 3, { DispatchQueue.global().asyncAfter(deadline: .now() + 0.3) { task.cancel(); stopped.fulfill() } })
        await fulfillment(of: [stopped], timeout: 30)
        let started = Date()
        do { _ = try await task.value; XCTFail("a cancelled count answered") } catch { XCTAssertTrue(error is CancellationError) }
        XCTAssertLessThan(Date().timeIntervalSince(started), 10, "at once, as far as a busy Mac lets it")

        let cache = RepoStatsCache(file: file)
        let names = try Fixture.sh("git rev-list main", cwd: repo).split(separator: "\n").map { ObjectID(String($0)) }
        let left = cache.unknown(among: names).count
        XCTAssertGreaterThan(left, 0)
        XCTAssertLessThan(left, 700, "the chunks that ended were kept")
        let resumed = try await count(repo, cache: cache)
        XCTAssertEqual(resumed.history, clean.history)
        XCTAssertEqual(resumed.stats.byLanguage, clean.stats.byLanguage)
    }

    /// The lines are there before the history, which then says how far it is.
    func testLinesComeBeforeTheHistory() async throws {
        let repo = try makeRepo()
        try write(swift(3), "a.swift", in: repo); try commit(repo, day: 1)
        actor Heard { var findings: [GitStatsService.Finding] = []; func add(_ finding: GitStatsService.Finding) { findings.append(finding) } }
        let heard = Heard()
        _ = try await count(repo, found: { await heard.add($0) })
        let findings = await heard.findings
        guard case .branches(let branches) = findings.first else { return XCTFail("the branches come first") }
        XCTAssertEqual(branches.map(\.name), ["main"])
        let numbers = findings.compactMap { finding in if case .numbers(let stats) = finding { stats } else { nil } }
        XCTAssertEqual(numbers.first?.stats.code, 3)
        XCTAssertEqual(numbers.map(\.historyState), [.reading(done: 0, total: 0), .reading(done: 0, total: 1), .reading(done: 1, total: 1)])
        XCTAssertTrue(numbers.allSatisfy { $0.history.isEmpty }, "half a history is not shown as one")
    }

    func testBranchesNewestFirst() async throws {
        let repo = try makeRepo()
        try write(swift(1), "a.swift", in: repo); try commit(repo, day: 1)
        try Fixture.sh("git branch old", cwd: repo)
        try commit(repo, day: 2)
        try Fixture.sh("git checkout -q -b new/тема", cwd: repo); try commit(repo, day: 3)
        try Fixture.sh("git checkout -q main", cwd: repo)
        let branches = try await RepoStatsReader(runner: ProcessRunner(), path: repo.path, cache: RepoStatsCache(file: nil)).branches()
        XCTAssertEqual(branches.map(\.name), ["new/тема", "main", "old"])
        XCTAssertEqual(branches.map(\.isCurrent), [false, true, false])
    }
}
