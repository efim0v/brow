// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import XCTest
@testable import GroveCore

final class GitMetaTests: XCTestCase {

    func testMetaOnForkedDirtyWorktree() async throws {
        let tmp = try Fixture.tempDir("git-meta")
        let repo = try Fixture.makeRepo(in: tmp, name: "repo") // main @ commit "base"

        // Fork feat/x from main, then let main advance by 1 commit.
        let wt = tmp.appendingPathComponent("wt-feature")
        try Fixture.addWorktree(repo: repo, branch: "feat/x", from: "main", at: wt)
        try Fixture.commit(repo: repo, file: "main-only.txt", content: "m", message: "main advance")

        // 3 commits on the branch (made inside the worktree).
        try Fixture.commit(repo: wt, file: "a.txt", content: "1", message: "feat a")
        try Fixture.commit(repo: wt, file: "b.txt", content: "2", message: "feat b")
        try Fixture.commit(repo: wt, file: "c.txt", content: "3", message: "feat c")

        // Dirty the worktree: modify 2 tracked files without committing.
        try "dirty".write(to: wt.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        try "dirty".write(to: wt.appendingPathComponent("b.txt"), atomically: true, encoding: .utf8)

        let expectedFork = try Fixture.sh("git merge-base main feat/x", cwd: repo)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let head = try Fixture.sh("git rev-parse feat/x", cwd: repo)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let git = GitService()
        let entry = WorktreeEntry(path: wt.path, branch: "feat/x", head: head, isMain: false)
        let metas = await git.metas(repoPath: repo.path, worktrees: [(entry, "main")])
        let meta = try XCTUnwrap(metas[wt.path])
        let fork = await git.forkPoint(repoPath: repo.path, of: "feat/x", from: "main")
        let dirty = await git.dirtyCount(worktreePath: wt.path)

        XCTAssertEqual(meta.baseBranch, "main")
        XCTAssertEqual(fork?.commit, expectedFork, "fork point must equal git merge-base main feat/x")
        XCTAssertEqual(meta.ahead, 3, "3 commits on feat/x that are not on main")
        XCTAssertEqual(meta.behind, 1, "main advanced by 1 commit after the fork")
        XCTAssertEqual(dirty, 2)
        XCTAssertNotNil(fork?.date)
        XCTAssertNil(meta.dirtyCount, "the files are read apart from the numbers")
        XCTAssertNotNil(meta.lastCommitDate)
        XCTAssertEqual(meta.lastCommitSubject, "feat c")
    }

    func testMetaDegradesWithoutThrowingWhenBaseMissing() async throws {
        let tmp = try Fixture.tempDir("git-meta-degrade")
        let repo = try Fixture.makeRepo(in: tmp, name: "repo")
        let wt = tmp.appendingPathComponent("wt-y")
        try Fixture.addWorktree(repo: repo, branch: "feat/y", from: "main", at: wt)
        let head = try Fixture.sh("git rev-parse feat/y", cwd: repo)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let git = GitService()
        let entry = WorktreeEntry(path: wt.path, branch: "feat/y", head: head, isMain: false)
        let metas = await git.metas(repoPath: repo.path, worktrees: [(entry, "no-such-branch")])
        let meta = try XCTUnwrap(metas[wt.path])
        let fork = await git.forkPoint(repoPath: repo.path, of: "feat/y", from: "no-such-branch")
        let dirty = await git.dirtyCount(worktreePath: wt.path)

        XCTAssertEqual(meta.baseBranch, "no-such-branch")
        XCTAssertNil(fork)
        XCTAssertEqual(meta.ahead, 0)
        XCTAssertEqual(meta.behind, 0)
        XCTAssertEqual(dirty, 0)
        // Fields that do not depend on the base are still populated.
        XCTAssertEqual(meta.lastCommitSubject, "base")
        XCTAssertNotNil(meta.lastCommitDate)
    }

    /// A checkout that is gone has no count of changed files: not zero of them.
    func testDirtyCountIsUnknownWhereGitCannotLook() async throws {
        let gone = try Fixture.tempDir("git-meta-gone").appendingPathComponent("nothing-here")
        let count = await GitService().dirtyCount(worktreePath: gone.path)
        XCTAssertNil(count)
    }
}
