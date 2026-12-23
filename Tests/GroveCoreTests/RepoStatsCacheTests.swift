// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Foundation
import XCTest
@testable import GroveCore

final class RepoStatsCacheTests: XCTestCase {
    private var file: URL!

    override func setUpWithError() throws {
        file = try Fixture.tempDir("stats-cache").appendingPathComponent("repositories/repo.lines")
    }

    private func name(_ index: Int, length: Int) -> String {
        String(String(format: "%016x", UInt64(index) &* 0x9E37_79B9_7F4A_7C15) + String(repeating: "0123456789abcdef", count: 4)).prefix(length).description
    }

    /// Writes 50 of each with names of `length` digits, and answers what they are.
    @discardableResult
    private func fill(_ cache: RepoStatsCache, length: Int) -> (blobs: [CountedBlob], commits: [ObjectID]) {
        let blobs = (0..<50).map { CountedBlob(name: ObjectID(name($0, length: length)), language: UInt8($0 % 3)) }
        let commits = (50..<100).map { ObjectID(name($0, length: length)) }
        cache.keep(blobs.enumerated().map { ($1, $0 == 7 ? .binary : LineCounts(code: Int32($0), comment: 2, blank: 3)) }, nameLength: length)
        cache.keep(commits.enumerated().map { ($1, CommitLines(codeAdded: Int32($0), codeRemoved: 1, dataAdded: 2, dataRemoved: 3)) },
                   shallowEdge: [], nameLength: length)
        cache.save()
        return (blobs, commits)
    }

    func testObjectNamesSurviveBothLengths() {
        for length in [40, 64] {
            let text = name(3, length: length)
            var written = Data()
            ObjectID(text).append(to: &written, length: length)
            XCTAssertEqual(String(decoding: written, as: UTF8.self), text + "\n")
        }
    }

    func testEverythingComesBackFromTheFile() throws {
        for length in [40, 64] {
            let cache = RepoStatsCache(file: file)
            let (blobs, commits) = fill(cache, length: length)
            let read = RepoStatsCache(file: file)
            XCTAssertEqual(read.lines(of: blobs), cache.lines(of: blobs))
            XCTAssertEqual(read.lines(of: blobs)[7], .binary)
            XCTAssertEqual(read.lines(of: blobs)[9], LineCounts(code: 9, comment: 2, blank: 3))
            XCTAssertEqual(read.commitLines(of: commits), cache.commitLines(of: commits))
            XCTAssertEqual(read.unknown(among: commits + [ObjectID(name(500, length: length))]).count, 1)
            XCTAssertNil(read.lines(of: [CountedBlob(name: blobs[0].name, language: 9)])[0], "the same content in another language")
            try FileManager.default.removeItem(at: file)
        }
    }

    func testFileIsTheUsersAloneAndWrittenOnlyWithSomethingNew() throws {
        let cache = RepoStatsCache(file: file)
        cache.save()
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path), "nothing learned, nothing written")
        fill(cache, length: 40)
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int, 0o600)
        try FileManager.default.removeItem(at: file)
        cache.save()
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path), "saved already")
    }

    /// A file from other rules, of another layout, cut short or made of noise starts the
    /// cache afresh. None of it may be believed, and none of it may crash.
    func testFileThatCannotBeBelievedIsIgnored() throws {
        let (blobs, commits) = fill(RepoStatsCache(file: file), length: 40)
        let good = try Data(contentsOf: file)
        func damaged(_ change: (inout Data) -> Void) -> Data { var data = good; change(&data); return data }
        let bad: [String: Data] = [
            "empty": Data(), "short": good.prefix(20), "cut": good.dropLast(1), "cut by an entry": good.dropLast(36),
            "longer": good + Data([0]), "layout": damaged { $0[0] ^= 1 }, "rules": damaged { $0[8] ^= 1 },
            "name length": damaged { $0[16] = 41 },
            "blob count": damaged { for i in 24..<32 { $0[i] = 0xFF } }, "commit count": damaged { for i in 32..<40 { $0[i] = 0xFF } },
            "old": Data(#"{"points":[]}"#.utf8), "noise": Data((0..<4096).map { _ in UInt8.random(in: 0...255) }),
        ]
        for (what, data) in bad {
            try data.write(to: file)
            let cache = RepoStatsCache(file: file)
            XCTAssertEqual(cache.lines(of: blobs).compactMap { $0 }.count, 0, what)
            XCTAssertEqual(cache.unknown(among: commits).count, commits.count, what)
        }
        // And the next save replaces it.
        fill(RepoStatsCache(file: file), length: 40)
        XCTAssertEqual(RepoStatsCache(file: file).unknown(among: commits), [])
    }

    /// What the last commits of a shallow clone "added" is the whole project, until the clone
    /// is deepened: it is neither saved nor kept past that.
    func testShallowEdgeIsForgottenWhenItMoves() {
        let cache = RepoStatsCache(file: file)
        let edge = ObjectID(name(1, length: 40)), other = ObjectID(name(2, length: 40))
        cache.setShallowEdge(Data("one".utf8))
        cache.keep([(edge, CommitLines(codeAdded: 900)), (other, CommitLines(codeAdded: 1))], shallowEdge: [edge], nameLength: 40)
        cache.save()
        cache.setShallowEdge(Data("one".utf8))
        XCTAssertEqual(cache.commitLines(of: [edge])[0]?.codeAdded, 900)
        XCTAssertEqual(RepoStatsCache(file: file).unknown(among: [edge, other]), [edge])
        cache.setShallowEdge(Data("two".utf8))
        XCTAssertEqual(cache.unknown(among: [edge, other]), [edge])
    }
}
