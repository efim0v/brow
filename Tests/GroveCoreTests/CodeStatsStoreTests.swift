// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Foundation
import XCTest
@testable import GroveCore

final class CodeStatsStoreTests: XCTestCase {
    private var dir: URL!
    private var store: CodeStatsStore!
    private let id = UUID()

    override func setUpWithError() throws {
        dir = try Fixture.tempDir("codestats-store").appendingPathComponent("stats")
        store = CodeStatsStore(dir: dir)
    }

    private var file: URL { dir.appendingPathComponent("\(id.uuidString).json") }

    private func mode(_ url: URL) throws -> Int? {
        try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
    }

    private func repo(_ name: String) -> RepoStats {
        let stats = CodeStats(totalFiles: 2, totalLines: 10, code: 7, comment: 1, blank: 2,
                              byLanguage: [LanguageStats(language: "Swift", files: 2, code: 7, comment: 1, blank: 2, total: 10)],
                              scannedAt: Date(timeIntervalSince1970: 1_000_000), skippedBinary: 1)
        var repo = RepoStats(repoPath: "/tmp/\(name)", repoName: name, defaultBranch: "main", stats: stats,
                             history: [RepoHistoryPoint(date: Date(timeIntervalSince1970: 86400), netLines: 10, dayAdded: 12, dayRemoved: 2,
                                                        codeAdded: 9, codeRemoved: 2, dataAdded: 3)],
                             historyState: .reading(done: 3, total: 9))
        repo.linesKey = "abc"
        repo.historyKey = "def"
        return repo
    }

    func testWhatWasShownComesBack() throws {
        let saved = SavedCodeStats(repos: [repo("one"), repo("two")], branches: ["/tmp/one": "feature/übung"])
        try store.save(projectID: id, saved)
        XCTAssertEqual(store.load(projectID: id), saved)
        XCTAssertNil(store.load(projectID: UUID()), "another project's are its own")
    }

    /// The list of 30,000 files is not saved: it is long, and only Stats Settings reads it.
    func testFileListIsNotSaved() throws {
        var listed = repo("one")
        listed.files = [StatFileEntry(path: "one/a.swift", lines: 10, language: "Swift", isDataProse: false)]
        try store.save(projectID: id, SavedCodeStats(repos: [listed]))
        XCTAssertEqual(store.load(projectID: id)?.repos, [repo("one")])
        XCTAssertNil(store.load(projectID: id)?.repos.first?.files)
    }

    func testFileIsTheUsersAlone() throws {
        try store.save(projectID: id, SavedCodeStats(repos: [repo("one")]))
        XCTAssertEqual(try mode(file), 0o600)
        try store.save(projectID: id, SavedCodeStats())
        XCTAssertEqual(try mode(file), 0o600)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path), [file.lastPathComponent], "no temporary file stays")
    }

    /// 0.5.2 wrote the summed history here and never read it.
    func testFileOfAnOlderVersionIsNothingSaved() throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data(#"{"points":[{"date":1000,"totalLines":10,"code":10,"comment":0,"blank":0,"totalFiles":0}]}"#.utf8).write(to: file)
        XCTAssertNil(store.load(projectID: id))
        try Data("{ not json".utf8).write(to: file)
        XCTAssertNil(store.load(projectID: id))
        try store.save(projectID: id, SavedCodeStats(repos: [repo("one")]))
        XCTAssertEqual(store.load(projectID: id)?.repos, [repo("one")])
    }

    func testDeleteForgetsTheProjectAndItsRepositories() throws {
        try store.save(projectID: id, SavedCodeStats(repos: [repo("one")]))
        let cache = store.cache(repoPath: "/tmp/one")
        cache.keep([(ObjectID(String(repeating: "a", count: 40)), CommitLines(codeAdded: 1))], shallowEdge: [], nameLength: 40)
        cache.save()
        let caches = dir.appendingPathComponent("repositories")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: caches.path).count, 1)

        store.delete(projectID: id, repoPaths: ["/tmp/one"])
        XCTAssertNil(store.load(projectID: id))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: caches.path), [])
        store.delete(projectID: id, repoPaths: ["/tmp/one"])   // nothing there: no complaint
    }
}
