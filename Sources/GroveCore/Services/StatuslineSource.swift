// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Foundation

/// The newest rate-limit reading Claude Code's own statusline left for an account:
/// `<configDir>/grove/usage/<session>.json`, written whenever a session that runs as the
/// account draws its status line. For an account with sessions running it is the freshest
/// number there is — and free — while `api/oauth/usage` for that same token is
/// exactly what those sessions keep draining (one 429 per Brow poll, for hours).
/// No model-scoped window: the statusline never emits one, so Fable stays with the
/// API reading, dated separately.
public struct StatuslineReading: Sendable, Equatable {
    /// When Claude Code got these numbers: with a response, not when it drew them.
    public let readAt: Date
    public let fiveHour: CapturedWindow?
    public let sevenDay: CapturedWindow?

    public init(readAt: Date, fiveHour: CapturedWindow?, sevenDay: CapturedWindow?) {
        self.readAt = readAt
        self.fiveHour = fiveHour
        self.sevenDay = sevenDay
    }
}

public protocol StatuslineCaptures: Sendable {
    /// The newest reading with at least one window across the account's dirs, if it is
    /// newer than `date`.
    func latest(configDirs: [String], newerThan date: Date?) -> StatuslineReading?
}

/// Reads the captures from disk and dates them.
///
/// A capture's `capturedAt` is when the status line was drawn, and an idle session draws it
/// again without asking Anthropic anything: numbers from this morning get the time of the
/// last redraw. Taken at its word, such a capture outranks a real reading made since. The
/// numbers arrive with a response, so a capture is dated by the response: the one that
/// changed the session's limits or its response time since the last look, else — the first
/// time a session is seen — the last answer in its transcript from before the line was
/// drawn: a later one may be another account's, which the session was resumed under. A
/// capture neither can date is not used.
///
/// Nor is one from before Claude Code last asked whose folder this is: `/login` signs a
/// folder in to another account, and the captures of the one before stay in it.
public final class FileStatuslineCaptures: StatuslineCaptures, @unchecked Sendable {
    private struct Seen {
        let fiveHour: CapturedWindow?
        let sevenDay: CapturedWindow?
        let apiDuration: Double?
        let readAt: Date?

        /// Claude Code drops a window from the line once its reset has passed, so an idle
        /// session loses one with no response behind it: a missing window is not a change.
        func sameResponse(_ capture: UsageSnapshot) -> Bool {
            (capture.fiveHour == nil || capture.fiveHour == fiveHour)
                && (capture.sevenDay == nil || capture.sevenDay == sevenDay)
                && apiDuration == capture.totalAPIDurationMs
        }
    }

    private let lock = NSLock()
    /// By config dir and session.
    private var seen: [[String]: Seen] = [:]

    private let home: String

    public init(home: String = NSHomeDirectory()) { self.home = home }

    public func latest(configDirs: [String], newerThan date: Date? = nil) -> StatuslineReading? {
        lock.withLock {
            var best: StatuslineReading?
            for dir in configDirs {
                let confirmedAt = AccountDirectory.identity(configDir: dir, home: home)?.confirmedAt
                let captures = UsageReader().read(configDir: dir, accountName: "")
                    .filter { $0.capturedAt != nil && ($0.fiveHour != nil || $0.sevenDay != nil) }
                    .sorted { $0.capturedAt! > $1.capturedAt! }
                for capture in captures {
                    let key = [dir, capture.sessionId]
                    // Read no transcript for a session drawn before the newest reading: it
                    // cannot hold a newer one, and an account may have hundreds.
                    let floor = [best?.readAt, date].compactMap { $0 }.max()
                    if seen[key] == nil, let floor, capture.capturedAt! <= floor { continue }
                    guard let readAt = readAt(of: capture, key: key), floor.map({ readAt > $0 }) ?? true,
                          confirmedAt.map({ readAt >= $0 }) ?? true else { continue }
                    best = StatuslineReading(readAt: readAt, fiveHour: capture.fiveHour, sevenDay: capture.sevenDay)
                }
            }
            return best
        }
    }

    private func readAt(of capture: UsageSnapshot, key: [String]) -> Date? {
        guard let drawnAt = capture.capturedAt else { return nil }
        let readAt: Date?
        if let before = seen[key] {
            if before.sameResponse(capture) { return before.readAt }
            readAt = drawnAt
        } else {
            readAt = capture.transcriptPath
                // The capture's time is cut to the second, an answer's is not.
                .flatMap { TranscriptTail.lastResponse(path: $0, before: drawnAt.addingTimeInterval(1)) }
                .map { min($0, drawnAt) }
        }
        seen[key] = Seen(fiveHour: capture.fiveHour, sevenDay: capture.sevenDay,
                         apiDuration: capture.totalAPIDurationMs, readAt: readAt)
        return readAt
    }
}
