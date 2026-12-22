// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import AppKit
import XCTest
import SwiftUI
@testable import GroveAppKit
import GroveCore

/// Renders the Stats tab (Stage 5) in both the offscreen snapshot path (the manual,
/// non-Charts stacked-bar fallback) and the live path (the hand-drawn, horizontally-
/// scrollable cumulative codebase-size strip — a `ScrollView` of per-day stacked-by-repo
/// bars with a `ScrollViewReader` and per-bar tap gesture; no Swift Charts), and asserts
/// the snapshot scene produces a NON-BLANK image — content, not just an empty backdrop.
/// Mirrors DashboardRenderTests / ViewStatesRenderTests.
@MainActor
final class CodeStatsRenderTests: XCTestCase {
    private let projectSize = CGSize(width: 600, height: 540)

    /// True when not every pixel in the image is the same color — a render that
    /// drew real content over the backdrop. (A blank/flat render is uniform.)
    private func isNonBlank(_ image: CGImage) -> Bool {
        guard let data = image.dataProvider?.data,
              let ptr = CFDataGetBytePtr(data) else { return false }
        let length = CFDataGetLength(data)
        guard length >= 8 else { return false }
        let first0 = ptr[0], first1 = ptr[1], first2 = ptr[2], first3 = ptr[3]
        var i = 4
        while i + 3 < length {
            if ptr[i] != first0 || ptr[i + 1] != first1
                || ptr[i + 2] != first2 || ptr[i + 3] != first3 {
                return true
            }
            i += 4
        }
        return false
    }

    /// The offscreen snapshot scene (manual growth fallback) renders real content.
    func testStatsSceneRendersNonBlank() {
        let state = SnapshotMode.configuredState(for: .stats)
        // Sanity: the fixture seeded the data the snapshot path relies on.
        let id = state.selectedProjectID!
        XCTAssertNotNil(state.codeStats[id])
        XCTAssertGreaterThanOrEqual((state.codeStatsHistory[id] ?? []).count, 2)

        let view = RootView(state: state)
            .frame(width: projectSize.width, height: projectSize.height)
            .environment(\.colorScheme, .dark)
            .environment(\.isSnapshotRender, true)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 1
        let image = renderer.cgImage
        XCTAssertNotNil(image, "stats scene produced no image")
        XCTAssertTrue(isNonBlank(image!), "stats scene rendered blank (no content)")
    }

    /// The LIVE path (isSnapshotRender=false) evaluates the horizontally-scrollable
    /// cumulative stacked-by-repo strip (the per-day ScrollView, its ScrollViewReader,
    /// and the per-bar tap gesture) and the period segmented control — a crash or broken
    /// expression is caught even though offscreen ScrollView pixels are blank.
    func testStatsScreenLiveChartBranch() {
        let state = SnapshotMode.fixtureState()
        state.selectedTab = .stats
        state.route = .project(state.selectedProjectID!)
        let view = CodeStatsScreen(state: state)
            .frame(width: projectSize.width, height: projectSize.height)
            .environment(\.colorScheme, .dark)
            .environment(\.isSnapshotRender, false)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 1
        _ = renderer.cgImage   // forces body eval, incl. the live cumulative chart (ScrollView strip)
    }

    /// The per-repo blocks render: the fixture seeds two repos, so the snapshot
    /// path must draw the "Repositories" card without crashing.
    func testStatsScreenRepoBlocksRender() {
        let state = SnapshotMode.configuredState(for: .stats)
        let id = state.selectedProjectID!
        // Sanity: the fixture seeded the per-repo breakdown the blocks render from.
        XCTAssertFalse((state.repoStats[id] ?? []).isEmpty)

        let view = RootView(state: state)
            .frame(width: projectSize.width, height: projectSize.height)
            .environment(\.colorScheme, .dark)
            .environment(\.isSnapshotRender, true)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 1
        let image = renderer.cgImage
        XCTAssertNotNil(image, "stats scene with repo blocks produced no image")
        XCTAssertTrue(isNonBlank(image!), "stats scene with repo blocks rendered blank")
    }

    /// The LIVE path evaluates the shared controls strip's repo-selector `Menu` and the
    /// language-row continuous-hover overlay expression (cursor-anchored tooltip) — a crash
    /// in the menu/overlay branch is caught even though offscreen pixels stay blank. The
    /// fixture seeds two repos so the repo selector renders.
    func testStatsScreenLiveSharedControlsAndHoverOverlay() {
        let state = SnapshotMode.fixtureState()
        let id = state.selectedProjectID!
        XCTAssertGreaterThan((state.repoStats[id] ?? []).count, 1, "fixture has >1 repo")
        state.selectedTab = .stats
        state.route = .project(id)
        let view = CodeStatsScreen(state: state)
            .frame(width: projectSize.width, height: projectSize.height)
            .environment(\.colorScheme, .dark)
            .environment(\.isSnapshotRender, false)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 1
        _ = renderer.cgImage   // forces body eval, incl. the repo-selector Menu + hover overlay
    }

    /// The new stats-settings page (directory+file exclusion tree) renders real
    /// content offscreen — it builds purely from the seeded per-file list, so the
    /// flat expanded fallback (snapshot path) draws folder + file rows.
    func testStatsSettingsSceneRendersNonBlank() {
        let state = SnapshotMode.configuredState(for: .statsSettings)
        let id = state.selectedProjectID!
        // Sanity: the fixture seeded the per-file list the tree builds from, and one
        // excluded folder so the dimmed/disabled state participates.
        XCTAssertFalse((state.statsFiles[id] ?? []).isEmpty)
        XCTAssertFalse(state.selectedProject?.statsIgnoredFolders.isEmpty ?? true)

        let view = RootView(state: state)
            .frame(width: 560, height: 560)
            .environment(\.colorScheme, .dark)
            .environment(\.isSnapshotRender, true)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 1
        let image = renderer.cgImage
        XCTAssertNotNil(image, "stats-settings scene produced no image")
        XCTAssertTrue(isNonBlank(image!), "stats-settings scene rendered blank (no content)")
    }

    /// The LIVE path (isSnapshotRender=false) evaluates the nested DisclosureGroup
    /// recursion + the folder-exclude checkbox bindings — a crash in the recursive
    /// node view or binding is caught even though offscreen pixels stay blank.
    func testStatsSettingsLiveDisclosureBranch() {
        let state = SnapshotMode.fixtureState()
        let id = state.selectedProjectID!
        state.route = .statsSettings(id)
        let view = StatsSettingsScreen(state: state, projectID: id)
            .frame(width: 560, height: 560)
            .environment(\.colorScheme, .dark)
            .environment(\.isSnapshotRender, false)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 1
        _ = renderer.cgImage   // forces body eval, incl. the recursive DisclosureGroup
    }

    /// Empty (no stats, not scanning) and scanning states render without crashing.
    func testStatsScreenEmptyAndScanningStates() {
        let empty = AppState(configStore: ConfigStore(
            url: URL(fileURLWithPath: NSTemporaryDirectory() + "grove-stats-empty-\(UUID().uuidString).json")))
        empty.addProject(at: "/Users/demo/Desktop/nothing")
        empty.selectedTab = .stats
        render(empty)

        empty.isStatsScanning = true
        render(empty)
    }

    // MARK: - Numbers that are not whole, and the picker

    /// The Stats tab as the notch shows it, at the panel's narrowest and at its widest. With
    /// `BROW_REVIEW_DIR` set the pictures go there, to be looked at.
    @discardableResult
    private func draw(_ name: String, _ state: AppState, pickerRepo: String? = nil, file: StaticString = #filePath, line: UInt = #line) throws -> [Data] {
        try [CGFloat(432), 720].map { width in
            let view = CodeStatsScreen(state: state, pickerRepo: pickerRepo)
                .frame(width: width - 24, height: 860)
                .padding(12)
                .background(.black)
                .environment(\.colorScheme, .dark)
                .environment(\.groveHost, .notch(width: width - 24))
                .environment(\.isSnapshotRender, true)
            let renderer = ImageRenderer(content: view)
            renderer.scale = 2
            let image = try XCTUnwrap(renderer.cgImage, name, file: file, line: line)
            let png = try XCTUnwrap(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]), file: file, line: line)
            if let folder = ProcessInfo.processInfo.environment["BROW_REVIEW_DIR"], !folder.isEmpty {
                try png.write(to: URL(fileURLWithPath: folder).appendingPathComponent("stats-\(name)-\(Int(width)).png"))
            }
            return png
        }
    }

    /// The fixture's project with its first repository changed.
    private func state(_ change: (inout RepoStats) -> Void = { _ in }) -> AppState {
        let state = SnapshotMode.configuredState(for: .stats)
        change(&state.repoStats[state.selectedProjectID!]![0])
        return state
    }

    private func changed(_ repo: RepoStats, history: [RepoHistoryPoint]? = nil, lines: StatsState = .complete, historyState: StatsState = .complete) -> RepoStats {
        RepoStats(repoPath: repo.repoPath, repoName: repo.repoName, defaultBranch: repo.defaultBranch, stats: repo.stats,
                  history: history ?? repo.history, linesState: lines, historyState: historyState)
    }

    /// Each state of the numbers is told on the page: it does not look like the whole one.
    func testNumbersThatAreNotWholeLookDifferent() throws {
        let whole = try draw("whole", state())
        let first = AppState(configStore: ConfigStore(url: FileManager.default.temporaryDirectory.appendingPathComponent("grove-\(UUID().uuidString).json")))
        first.addProject(at: "/Users/demo/Workspaces/acme.shop")
        first.isStatsScanning = true
        var pictures = ["loading": try draw("loading", first)]

        let reading = state { $0 = self.changed($0, history: [], historyState: .reading(done: 1_240, total: 4_318)) }
        reading.isStatsScanning = true
        // The sums are of the repositories: without this one's history they are the other's.
        let id = reading.selectedProjectID!
        reading.codeStatsHistory[id] = GitStatsService.aggregate(reading.repoStats[id]!, now: Date()).aggregateHistory
        pictures["history"] = try draw("history-in-progress", reading)

        let partial = state { $0 = self.changed($0, history: [], historyState: .notDownloaded) }
        partial.canDownloadStatsHistory = true
        pictures["partial"] = try draw("not-downloaded", partial)
        partial.statsDownloads[partial.repoStats[projectID(partial)]![0].repoPath] = .running
        pictures["downloading"] = try draw("downloading", partial)

        let rest = state { $0 = self.changed($0, history: [], lines: .partial, historyState: .notDownloaded) }
        rest.canDownloadStatsHistory = true
        pictures["rest"] = try draw("some-files-not-downloaded", rest)

        let failed = state { $0 = self.changed($0, historyState: .failed("git took too long to answer.")) }
        pictures["failed"] = try draw("failed", failed)

        let pending = state()
        pending.selectedStatsBranchByRepo[pending.repoStats[projectID(pending)]![0].repoPath] = "feature/upload-retries"
        pending.isStatsScanning = true
        pictures["pending"] = try draw("branch-pending", pending)

        XCTAssertEqual(Set(pictures.values.map { $0[0] } + [whole[0]]).count, pictures.count + 1, "two states look the same")
    }

    private func projectID(_ state: AppState) -> UUID { state.selectedProjectID! }

    /// The picker opens in the page, in sight without a menu.
    func testOpenPickerDrawsItsBranches() throws {
        let state = state()
        let repo = state.repoStats[state.selectedProjectID!]![0].repoPath
        let now = Date()
        let words = ["upload-retries", "caption-overflow", "a-rather-long-name-for-a-branch-that-does-everything-at-once-and-more", "dark-mode",
                     "queue-limits", "thumbnail-cache", "webhook-signature", "eu-storage", "cleanup", "player-seek"]
        state.statsBranchesByRepo[repo] = (0..<40).map { index -> BranchTip in
            let kind = ["feature/", "fix/", "demo/"][index % 3], number = index < 10 ? "" : "-\(index / 10)"
            let name = index == 3 ? "main" : kind + words[index % words.count] + number
            return BranchTip(name: name, date: now.addingTimeInterval(Double(index * index * -5_000)), isCurrent: index == 3)
        }
        let closed = try draw("whole", state), open = try draw("picker", state, pickerRepo: repo)
        XCTAssertNotEqual(closed[0], open[0])
        XCTAssertNotEqual(closed[1], open[1])
    }

    private func render(_ state: AppState) {
        let view = CodeStatsScreen(state: state)
            .frame(width: projectSize.width, height: projectSize.height)
            .environment(\.colorScheme, .dark)
            .environment(\.isSnapshotRender, true)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 1
        _ = renderer.cgImage
    }
}
