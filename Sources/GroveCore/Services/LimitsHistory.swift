// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Darwin
import Foundation
import os

private let historyLog = Logger(subsystem: "dev.artemefimov.brow", category: "limits")

/// `<directory>/limits-history.jsonl`: how each account's limits moved over the last two
/// weeks, one line for each change. `limits.json` holds one moment, and a pace needs two.
///
/// A line names the account by its organisation id alone: no email, no name. Only the app
/// writes the file, and only its user can read it.
public actor LimitsHistory {
    /// One reading that differed from the account's last. Instants are in whole seconds.
    public struct Entry: Codable, Sendable, Equatable {
        /// When the numbers were read.
        public var t: Int
        public var org: String
        public var five: Double?
        public var fiveReset: Int?
        public var week: Double?
        public var weekReset: Int?
        /// By model name.
        public var scoped: [Scoped]?
        /// Only ever true: the account has no 5-hour limit.
        public var noFive: Bool?

        public struct Scoped: Codable, Sendable, Equatable {
            public var model: String?
            public var used: Double
            public var reset: Int?
        }

        public init(_ snapshot: LimitSnapshot) {
            func instant(_ window: CapturedWindow?) -> Int? {
                RateLimitModel.resetInstant(window?.resetsAt).map { Int($0.timeIntervalSince1970) }
            }
            t = Int(snapshot.fetchedAt.timeIntervalSince1970)
            org = snapshot.organizationUuid
            (five, fiveReset) = (snapshot.fiveHour?.usedPercentage, instant(snapshot.fiveHour))
            (week, weekReset) = (snapshot.sevenDay?.usedPercentage, instant(snapshot.sevenDay))
            // Sorted, so that the active model changing is not a change of the numbers.
            let models = snapshot.scoped.map { Scoped(model: $0.model, used: $0.window.usedPercentage, reset: instant($0.window)) }
                .sorted { ($0.model ?? "") < ($1.model ?? "") }
            scoped = models.isEmpty ? nil : models
            noFive = snapshot.noFiveHourLimit ? true : nil
        }

        /// The same numbers in the same periods, whenever they were read.
        func says(theSameAs other: Entry) -> Bool {
            func samePeriod(_ a: Int?, _ b: Int?) -> Bool {
                guard let a, let b else { return a == b }
                return abs(Double(a - b)) <= RateLimitModel.samePeriod
            }
            let mine = scoped ?? [], theirs = other.scoped ?? []
            return five == other.five && week == other.week && noFive == other.noFive
                && samePeriod(fiveReset, other.fiveReset) && samePeriod(weekReset, other.weekReset)
                && mine.count == theirs.count
                && zip(mine, theirs).allSatisfy { $0.model == $1.model && $0.used == $1.used && samePeriod($0.reset, $1.reset) }
        }
    }

    public static let kept: TimeInterval = 14 * 86_400
    /// The file is rewritten without its oldest lines at most this often.
    static let trimEvery: TimeInterval = 86_400

    private let directory: String
    private let file: String
    /// Each account's last line; nil until the file has been read.
    private var last: [String: Entry]?
    private var trimmedAt = Date.distantPast

    public init(directory: String = LimitSnapshotStore.defaultDirectory) {
        self.directory = directory
        file = Self.path(in: directory)
    }

    private static func path(in directory: String) -> String { directory + "/limits-history.jsonl" }

    /// The lines on disk, oldest first. A line that cannot be read is skipped: the last one
    /// may be half written.
    public static func entries(directory: String = LimitSnapshotStore.defaultDirectory) -> [Entry] {
        guard let data = FileManager.default.contents(atPath: path(in: directory)) else { return [] }
        let decoder = JSONDecoder()
        return data.split(separator: 0x0A).compactMap { try? decoder.decode(Entry.self, from: $0) }
    }

    /// Adds a line for each reading that says something new about its account.
    public func record(_ snapshots: [LimitSnapshot], now: Date) {
        do {
            if last == nil || now.timeIntervalSince(trimmedAt) >= Self.trimEvery { try trim(now: now) }
            let new = snapshots.map(Entry.init).filter { entry in
                last?[entry.org].map { entry.t > $0.t && !entry.says(theSameAs: $0) } ?? true
            }
            guard !new.isEmpty else { return }
            try write(new, to: file, flags: O_APPEND)
            for entry in new { last?[entry.org] = entry }
        } catch {
            historyLog.error("limits history not written: \(String(describing: error), privacy: .public)")
        }
    }

    /// Reads the file for each account's last line, and drops what is older than `kept`.
    private func trim(now: Date) throws {
        let entries = Self.entries(directory: directory)
        let cutoff = Int(now.timeIntervalSince1970 - Self.kept)
        last = Dictionary(entries.map { ($0.org, $0) }, uniquingKeysWith: { $1 })
        trimmedAt = now
        let fresh = entries.filter { $0.t >= cutoff }
        // Also after a write that was cut short: the next line must not be glued to half a line.
        let whole = FileManager.default.contents(atPath: file).map { $0.isEmpty || $0.last == 0x0A } ?? true
        guard fresh.count < entries.count || !whole else { return }
        let temporary = file + ".tmp"
        try write(fresh, to: temporary, flags: O_TRUNC)
        guard rename(temporary, file) == 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
    }

    private func write(_ entries: [Entry], to path: String, flags: Int32) throws {
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        var data = Data()
        for entry in entries { data += try encoder.encode(entry) + [0x0A] }
        let fd = open(path, O_WRONLY | O_CREAT | O_CLOEXEC | flags, 0o600)
        guard fd >= 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        try FileHandle(fileDescriptor: fd, closeOnDealloc: true).write(contentsOf: data)
    }
}
