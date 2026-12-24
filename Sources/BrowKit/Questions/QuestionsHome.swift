// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Foundation
import GroveCore

/// What the home of the Questions tab lists, in the order it lists it. Made from what was read,
/// away from the main thread; the views only draw it.
public struct QuestionsHome: Sendable, Equatable {
    /// The questions of one session, or of a tree nobody was named for.
    public struct Row: Sendable, Equatable, Identifiable {
        public let id: String
        public let name: String
        public let project: String?
        public let questions: [String]
        public let minutes: Int
        public let state: SessionState?
        public let works: Bool
        public let since: Date?
        public let fullUntil: Date?
        /// Every one of them is a tree's: Brow cannot delete those, only answer them.
        public let isTrees: Bool
    }

    /// Checks by hand that hold nobody up, by the build they are for.
    public struct Checks: Sendable, Equatable, Identifiable {
        public let build: String?
        public let questions: [String]
        public let minutes: Int
        public var id: String { "checks " + (build ?? "") }
    }

    /// A tree's source without a session.
    public struct Keeperless: Sendable, Equatable, Identifiable {
        public let folder: String
        public let source: String
        public let title: String
        public let questions: Int
        public var id: String { folder + "/" + source }
    }

    /// Recommendations of one session or project that can be taken together.
    public struct Review: Sendable, Equatable, Identifiable {
        public let id: String
        public let name: String
        public let questions: [String]
        /// The important ones, which are answered one by one.
        public let own: [String]
    }

    public var standing: [Row] = []
    public var inTerminal: [SessionFacts] = []
    public var canWait: [Row] = []
    public var checks: [Checks] = []
    public var fromClosed: [Row] = []
    public var keeperless: [Keeperless] = []
    /// The sessions that may keep them.
    public var candidates: [SessionFacts] = []
    public var reviews: [Review] = []
    /// What "Answer" goes through: what stands still, then what can wait.
    public var all: [String] = []
    public var standingMinutes = 0
    public var working = 0
    /// What the others do, for a page with nothing to answer.
    public var inWork: [SessionFacts] = []

    public init() {}

    public var standingQuestions: Int { standing.reduce(0) { $0 + $1.questions.count } }

    static func make(_ state: QuestionsState, facts: [String: SessionFacts], inTerminal: [SessionFacts], working: Int, now: Date) -> QuestionsHome {
        var home = QuestionsHome()
        home.working = working
        let asking = state.open.filter { $0.state == .open && ($0.laterUntil ?? .distantPast) <= now }
        // One that holds its session up is a question of that session like any other.
        let isOnItsOwn: (Question) -> Bool = { $0.kind == .check && !$0.holds }
        let groups = QuestionOrder.groups(asking.filter { !isOnItsOwn($0) }, sessions: facts.values.map(\.standing), now: now)
        let titles = Dictionary(state.trees.trees.flatMap { tree in tree.sources.map { (Question.group(folder: tree.folder, source: $0.name), $0.title) } }) { first, _ in first }
        func name(_ id: String) -> String { facts[id]?.name ?? titles[id] ?? "A session" }
        func row(_ group: QuestionGroup) -> Row {
            let known = facts[group.session.id]
            return Row(id: group.session.id, name: name(group.session.id), project: known?.project,
                       questions: group.questions.map(\.id), minutes: group.minutes, state: group.session.state, works: group.session.works,
                       since: known?.since, fullUntil: group.session.fullUntil.flatMap { $0 > now ? $0 : nil },
                       isTrees: group.questions.allSatisfy { if case .tree = $0.origin { true } else { false } })
        }
        for group in groups {
            switch group.standing {
            case .standsStill: home.standing.append(row(group))
            case .canWait: home.canWait.append(row(group))
            case .fromClosed: home.fromClosed.append(row(group))
            }
        }
        home.standingMinutes = home.standing.reduce(0) { $0 + $1.minutes }
        home.inTerminal = inTerminal.filter { known in !home.standing.contains { $0.id == known.id } }

        var builds: [String?] = []
        var byBuild: [String?: [Question]] = [:]
        for check in asking.filter(isOnItsOwn) {
            if byBuild[check.build] == nil { builds.append(check.build) }
            byBuild[check.build, default: []].append(check)
        }
        // The newest build first: "101" after "99", as people count. Without a build last.
        home.checks = builds.sorted { a, b in
            guard let a, let b else { return a != nil }
            return a.compare(b, options: .numeric) == .orderedDescending
        }.map { build in Checks(build: build, questions: byBuild[build]!.map(\.id), minutes: byBuild[build]!.reduce(0) { $0 + $1.estimate }) }

        for tree in state.trees.trees {
            for source in tree.sources {
                let own = asking.filter { $0.groupID == Question.group(folder: tree.folder, source: source.name) }
                if !own.isEmpty { home.keeperless.append(Keeperless(folder: tree.folder, source: source.name, title: source.title, questions: own.count)) }
            }
        }
        home.reviews = groups.compactMap { group in
            let advised = group.questions.filter { $0.canBeAcceptedAsAdvised }
            guard advised.count > 1 else { return nil }
            let taken = Set(advised.map(\.id))
            return Review(id: group.session.id, name: name(group.session.id), questions: advised.map(\.id),
                          own: group.questions.map(\.id).filter { !taken.contains($0) })
        }
        home.all = (home.standing + home.canWait).flatMap(\.questions)
        return home
    }
}

/// One look at everything: the store, the trees and the sessions, at one moment.
struct QuestionsReading: Sendable, Equatable {
    var state = QuestionsState()
    var facts: [String: SessionFacts] = [:]
    var home = QuestionsHome()
    /// How many of the user's actions it has in it (`QuestionsModel.actions`).
    var actions = 0
    /// Why there is nothing newer than this.
    var problem: String?
    /// Why the action it follows was not done. Said once: the next reading does not know it.
    var failed: String?
    /// The same by question, where the action was about questions.
    var refused: [String: String] = [:]

    var byID: [String: Question] = [:]
    /// What the tree is made of (`TreeCanvasModel.load`).
    var parts = QuestionTree.Parts()
}
