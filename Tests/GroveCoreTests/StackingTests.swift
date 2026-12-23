// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import XCTest
@testable import GroveCore

final class StackingTests: XCTestCase {

    private func tip(_ branch: String, _ repo: URL) throws -> String {
        try Fixture.sh("git rev-parse \(branch)", cwd: repo).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// B, forked from A, is stacked on it, two commits of A's deep; A is not stacked on B,
    /// though the two share the same commits, and C, forked from main, on neither.
    func testABranchIsStackedOnTheOneItWasForkedFrom() async throws {
        let tmp = try Fixture.tempDir("stacking")
        let repo = try Fixture.makeRepo(in: tmp, name: "repo") // main @ commit "base"
        let wtA = tmp.appendingPathComponent("wt-A")
        try Fixture.addWorktree(repo: repo, branch: "feat/A", from: "main", at: wtA)
        try Fixture.commit(repo: wtA, file: "a1.txt", content: "1", message: "A1")
        try Fixture.commit(repo: wtA, file: "a2.txt", content: "2", message: "A2")
        let wtB = tmp.appendingPathComponent("wt-B")
        try Fixture.addWorktree(repo: repo, branch: "feat/B", from: "feat/A", at: wtB)
        try Fixture.commit(repo: wtB, file: "b1.txt", content: "1", message: "B1")
        let wtC = tmp.appendingPathComponent("wt-C")
        try Fixture.addWorktree(repo: repo, branch: "feat/C", from: "main", at: wtC)
        try Fixture.commit(repo: wtC, file: "c1.txt", content: "1", message: "C1")
        let (a, b, c) = (try tip("feat/A", repo), try tip("feat/B", repo), try tip("feat/C", repo))

        let stacking = await GitService().stacking(repoPath: repo.path, tips: [a, b, c], base: "main")
        XCTAssertEqual(stacking[b]?.map(\.tip), [a])
        XCTAssertEqual(stacking[b]?.map(\.depth), [2])
        XCTAssertNil(stacking[a], "an ancestor is not a child")
        XCTAssertNil(stacking[c])
        let unknown = await GitService().stacking(repoPath: repo.path, tips: [a, b], base: "no-such-ref")
        XCTAssertTrue(unknown.isEmpty)
    }

    /// The staircase bug: three workspaces forked from `main` at different times.
    /// merge-base(later, earlier) is the EARLIER fork point — on main — and differs
    /// from the later one's own fork point, which the old rule read as "stacked".
    /// What separates a sibling from a stack is whether that merge-base lies off base.
    func testSiblingsForkedFromAMovingBaseAreNotStacked() async throws {
        let tmp = try Fixture.tempDir("stacking-siblings")
        let repo = try Fixture.makeRepo(in: tmp, name: "repo")
        let wtA = tmp.appendingPathComponent("wt-A")
        try Fixture.addWorktree(repo: repo, branch: "feat/A", from: "main", at: wtA)
        try Fixture.commit(repo: wtA, file: "a1.txt", content: "1", message: "A1")
        // main moves on.
        try Fixture.commit(repo: repo, file: "m2.txt", content: "2", message: "M2")
        let wtB = tmp.appendingPathComponent("wt-B")
        try Fixture.addWorktree(repo: repo, branch: "feat/B", from: "main", at: wtB)
        try Fixture.commit(repo: wtB, file: "b1.txt", content: "1", message: "B1")
        // C really is stacked on A.
        let wtC = tmp.appendingPathComponent("wt-C")
        try Fixture.addWorktree(repo: repo, branch: "feat/C", from: "feat/A", at: wtC)
        try Fixture.commit(repo: wtC, file: "c1.txt", content: "1", message: "C1")
        let (a, b, c) = (try tip("feat/A", repo), try tip("feat/B", repo), try tip("feat/C", repo))

        let stacking = await GitService().stacking(repoPath: repo.path, tips: [a, b, c], base: "main")
        XCTAssertNil(stacking[b], "what B shares with A is on main: B carries nothing of A's")
        XCTAssertEqual(stacking[c]?.map(\.tip), [a])
        XCTAssertEqual(stacking[c]?.map(\.depth), [1])
    }

    /// The rule by itself: two branches that split off a third's work are stacked on it and
    /// on each other, as deep as what they share, through a merge too.
    func testStackingRuleOnAGraph() {
        // a1 ← a2 (tip a2); a1 ← b1; b1+a2 ← bm (tip bm); a1 ← c1 (tip c1); a1's parent is on base.
        let offBase = [["bm", "b1", "a2"], ["b1", "a1"], ["c1", "a1"], ["a2", "a1"], ["a1", "base"]]
        let stacking = GitService.stacking(tips: ["a2", "bm", "c1"], offBase: offBase)
        XCTAssertEqual(stacking["bm"]?.map(\.tip).sorted(), ["a2", "c1"])
        XCTAssertEqual(stacking["bm"]?.first { $0.tip == "a2" }?.depth, 2)
        XCTAssertEqual(stacking["bm"]?.first { $0.tip == "c1" }?.depth, 1)
        XCTAssertEqual(stacking["a2"]?.map(\.tip), ["c1"], "bm holds all of a2: a2 is not its child")
        XCTAssertEqual(stacking["c1"]?.map(\.tip).sorted(), ["a2", "bm"])
    }

    // MARK: resolveParentName (pure)

    func testResolveParentNameDeepestDepthWins() {
        let parent = resolveParentName(candidates: [
            (name: "alpha", depth: 2),
            (name: "beta", depth: 5),
            (name: "gamma", depth: 3),
        ])
        XCTAssertEqual(parent, "beta")
    }

    func testResolveParentNameTieBreaksAlphabetically() {
        let parent = resolveParentName(candidates: [
            (name: "zeta", depth: 4),
            (name: "alpha", depth: 4),
            (name: "mid", depth: 4),
        ])
        XCTAssertEqual(parent, "alpha")
    }

    func testResolveParentNameEmptyCandidates() {
        XCTAssertNil(resolveParentName(candidates: []))
    }
}
