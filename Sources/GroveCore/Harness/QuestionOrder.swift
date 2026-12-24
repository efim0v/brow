// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Foundation

/// A session as far as its questions need it: what is seen of it, not what it claims.
public struct AskingSession: Sendable, Equatable {
    public let id: String
    /// nil: which session it is, is not known (a tree nobody was named for).
    public var state: SessionState?
    /// Subagents or background commands of it still run while it is idle.
    public var worksInBackground: Bool
    public var closedSince: Date?
    /// Its account has reached a limit, until then.
    public var fullUntil: Date?

    public init(id: String, state: SessionState?, worksInBackground: Bool = false, closedSince: Date? = nil, fullUntil: Date? = nil) {
        self.id = id
        self.state = state
        self.worksInBackground = worksInBackground
        self.closedSince = closedSince
        self.fullUntil = fullUntil
    }

    public var works: Bool { state == .working || (state?.isLive == true && worksInBackground) }
}

/// The questions of one session together: its answers travel together too.
public struct QuestionGroup: Sendable, Equatable {
    public enum Standing: Sendable, Equatable {
        /// A question holds up work, and the session does not work now.
        case standsStill
        case canWait
        /// Closed for more than three days.
        case fromClosed
    }

    public let session: AskingSession
    public let questions: [Question]
    public let standing: Standing

    public var minutes: Int { questions.reduce(0) { $0 + $1.estimate } }
}

/// In which order the user is asked, in one sentence: what stands still comes first, the
/// quickest to set going before the others, then what stands still on a full account, then the
/// rest, the oldest first.
public enum QuestionOrder {
    /// After that a closed session's questions fold into one row.
    public static let foldAfter: TimeInterval = 3 * 86_400

    /// `questions` may hold those put off: they are left out until their time comes.
    ///
    /// `sessions`: every one that runs, idle ones too. A question of any other belongs to a
    /// session that is closed. Since when, is taken from `lastSeen` (`HarnessStore.lastSeen`, or
    /// for a tree `State.unchangedSince`), and from its newest question.
    public static func groups(_ questions: [Question], sessions: [AskingSession], lastSeen: [String: Date] = [:],
                              now: Date = Date()) -> [QuestionGroup] {
        let known = Dictionary(sessions.map { ($0.id, $0) }) { first, _ in first }
        let due = questions.filter { $0.state == .open && ($0.laterUntil ?? .distantPast) <= now }
        var order: [String] = []
        var bySession: [String: [Question]] = [:]
        for question in due {
            let key = question.group
            if bySession[key] == nil { order.append(key) }
            bySession[key, default: []].append(question)
        }
        let groups = order.map { key -> QuestionGroup in
            // Those that hold up work first, the others as they were asked.
            let own = bySession[key]!.enumerated().sorted {
                ($0.element.holds ? 0 : 1, $0.element.askedAt ?? .distantPast, $0.offset)
                    < ($1.element.holds ? 0 : 1, $1.element.askedAt ?? .distantPast, $1.offset)
            }.map(\.element)
            var session = known[key] ?? AskingSession(id: key, state: own[0].session == nil ? nil : .closed)
            if session.state == .closed, session.closedSince == nil {
                session.closedSince = (own.compactMap(\.askedAt) + [lastSeen[key]].compactMap { $0 }).max()
            }
            return QuestionGroup(session: session, questions: own, standing: standing(of: session, questions: own, now: now))
        }
        return groups.enumerated().sorted { a, b in
            let (left, right) = (rank(a.element, now), rank(b.element, now))
            if left != right { return left < right }
            if left < 2, a.element.minutes != b.element.minutes { return a.element.minutes < b.element.minutes }
            let (first, second) = (oldest(a.element), oldest(b.element))
            return first == second ? a.offset < b.offset : first < second
        }.map(\.element)
    }

    public static func standing(of session: AskingSession, questions: [Question], now: Date = Date()) -> QuestionGroup.Standing {
        if session.state == .closed, let since = session.closedSince, now.timeIntervalSince(since) > foldAfter { return .fromClosed }
        // Not known is not "stands still": Brow says what it sees.
        guard session.state != nil, !session.works, questions.contains(where: \.holds) else { return .canWait }
        return .standsStill
    }

    /// The yellow number: sessions, not questions.
    public static func standingStill(_ groups: [QuestionGroup]) -> Int { groups.filter { $0.standing == .standsStill }.count }

    private static func rank(_ group: QuestionGroup, _ now: Date) -> Int {
        switch group.standing {
        case .standsStill: return (group.session.fullUntil ?? .distantPast) > now ? 1 : 0
        case .canWait: return 2
        case .fromClosed: return 3
        }
    }

    private static func oldest(_ group: QuestionGroup) -> Date { group.questions.compactMap(\.askedAt).min() ?? .distantPast }
}

extension Question {
    /// What it is grouped by: its session, or its tree while nobody knows the session.
    var group: String {
        if let session { return session }
        if case .tree(let folder, let source, _) = origin { return Self.group(folder: folder, source: source) }
        return ""
    }

    /// The questions of a tree's source nobody knows the session of.
    public static func group(folder: String, source: String) -> String { "tree " + folder + "/" + source }
}
