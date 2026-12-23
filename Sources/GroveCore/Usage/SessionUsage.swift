// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Foundation

/// Tokens as Claude Code records them for each message (`message.usage`).
public struct TokenCount: Sendable, Equatable {
    /// What Claude wrote (`output_tokens`).
    public var written: Int
    /// What it read for the first time: `input_tokens` and `cache_creation_input_tokens`.
    public var newInput: Int
    /// What it read again from the cache (`cache_read_input_tokens`).
    public var cacheRead: Int

    public init(written: Int = 0, newInput: Int = 0, cacheRead: Int = 0) {
        self.written = written
        self.newInput = newInput
        self.cacheRead = cacheRead
    }

    public var isZero: Bool { written == 0 && newInput == 0 && cacheRead == 0 }

    static func += (left: inout TokenCount, right: TokenCount) {
        left.written += right.written
        left.newInput += right.newInput
        left.cacheRead += right.cacheRead
    }

    /// "938", "3K", "41K", "1.2M", "270M", "88B": three figures at most.
    public static func short(_ count: Int) -> String {
        for (unit, name) in [(1e9, "B"), (1e6, "M"), (1e3, "K")] {
            let value = Double(count) / unit
            // 999.6K is 1M, not 1000K.
            guard value >= 0.9995 else { continue }
            let text = String(format: value < 9.95 ? "%.1f" : "%.0f", value)
            return (text.hasSuffix(".0") ? String(text.dropLast(2)) : text) + name
        }
        return String(count)
    }
}

/// What one conversation has used and who works in it: the numbers of the session page.
///
/// A conversation is the session and the ones it was copied from, as a move to another
/// account, `/branch` or `--fork-session` leave them: each earlier session counts up to the
/// moment the copy was made.
public struct SessionUsage: Sendable, Equatable {
    /// The tokens of a stretch of time.
    public struct Span: Sendable, Equatable {
        public struct Model: Sendable, Equatable {
            /// The model's id as the transcript names it (`claude-opus-5-5`).
            public let id: String
            public let tokens: TokenCount
            /// Its part of the written tokens, 0…1.
            public let share: Double

            public init(id: String, tokens: TokenCount, share: Double) {
                self.id = id
                self.tokens = tokens
                self.share = share
            }
        }

        /// Everything, subagents included.
        public var total: TokenCount
        /// The part of it the subagents used.
        public var bySubagents: TokenCount
        /// The most written first.
        public var models: [Model]

        public init(total: TokenCount = TokenCount(), bySubagents: TokenCount = TokenCount(), models: [Model] = []) {
            self.total = total
            self.bySubagents = bySubagents
            self.models = models
        }
    }

    public struct Subagents: Sendable, Equatable {
        /// Started by the session itself: by its Agent tool, or by a subagent of it.
        public var startedBySession: Int
        /// Started by the workflows it ran.
        public var startedByWorkflows: Int
        /// The workflow runs that started any.
        public var workflows: Int
        /// The ones at work, the longest running first. Empty for a session that does not run.
        public var working: [WorkingSubagent]

        public var started: Int { startedBySession + startedByWorkflows }

        public init(startedBySession: Int = 0, startedByWorkflows: Int = 0, workflows: Int = 0,
                    working: [WorkingSubagent] = []) {
            self.startedBySession = startedBySession
            self.startedByWorkflows = startedByWorkflows
            self.workflows = workflows
            self.working = working
        }
    }

    /// Since midnight, by the calendar the count was asked with.
    public var today: Span
    /// That midnight: a count shown on a later day says nothing of its today. nil in one no
    /// counter made.
    public var day: Date?
    /// Today and the six days before it.
    public var sevenDays: Span
    /// From the first message on.
    public var all: Span
    /// What the conversation's newest message was given to read: how full its context is. nil
    /// before the first reply, and between a compaction and the reply after it.
    public var contextTokens: Int?
    /// The conversation's first message.
    public var startedAt: Date?
    public var subagents: Subagents
    /// False when the newest replies, or many of all, do not say their usage as they should, so
    /// the numbers may be far off: a newer Claude Code may write them another way. Then show none.
    public var isTrustworthy: Bool

    public init(today: Span = Span(), sevenDays: Span = Span(), all: Span = Span(), contextTokens: Int? = nil,
                startedAt: Date? = nil, subagents: Subagents = Subagents(), isTrustworthy: Bool = true, day: Date? = nil) {
        self.today = today
        self.sevenDays = sevenDays
        self.all = all
        self.contextTokens = contextTokens
        self.startedAt = startedAt
        self.subagents = subagents
        self.isTrustworthy = isTrustworthy
        self.day = day
    }

    /// All but the tables. A count that is not to be trusted has no number from usage here either.
    public var outline: SessionOutline {
        var outline = SessionOutline(contextTokens: isTrustworthy ? contextTokens : nil, startedAt: startedAt, subagents: subagents)
        if !isTrustworthy {
            outline.subagents.working = subagents.working.map {
                WorkingSubagent(id: $0.id, description: $0.description, model: $0.model, startedAt: $0.startedAt, tokens: TokenCount(),
                                startedByWorkflow: $0.startedByWorkflow)
            }
        }
        return outline
    }
}

/// What there is to say of a conversation beside its tokens. Known before they are counted,
/// which can take a minute, from both ends of a few files; its subagents then say no tokens.
public struct SessionOutline: Sendable, Equatable {
    /// As in `SessionUsage`.
    public var contextTokens: Int?
    public var startedAt: Date?
    public var subagents: SessionUsage.Subagents

    public init(contextTokens: Int? = nil, startedAt: Date? = nil, subagents: SessionUsage.Subagents = .init()) {
        self.contextTokens = contextTokens
        self.startedAt = startedAt
        self.subagents = subagents
    }
}

/// A subagent at work.
public struct WorkingSubagent: Sendable, Equatable, Identifiable {
    public let id: String
    /// What it was started for, on one line.
    public let description: String?
    /// The model of its newest reply, else the one it was started on.
    public let model: String?
    public let startedAt: Date?
    public let tokens: TokenCount
    public let startedByWorkflow: Bool

    public init(id: String, description: String?, model: String?, startedAt: Date?, tokens: TokenCount,
                startedByWorkflow: Bool) {
        self.id = id
        self.description = description
        self.model = model
        self.startedAt = startedAt
        self.tokens = tokens
        self.startedByWorkflow = startedByWorkflow
    }
}

/// How far a count is: the page says "counting" while there is much to read. Of all the
/// conversation's bytes, those read by earlier counts too: one that was stopped goes on from
/// the share it had.
public struct SessionUsageProgress: Sendable, Equatable {
    public let bytesRead: Int
    public let bytesToRead: Int

    public init(bytesRead: Int, bytesToRead: Int) {
        self.bytesRead = bytesRead
        self.bytesToRead = bytesToRead
    }

    public var fraction: Double { bytesToRead > 0 ? min(1, Double(bytesRead) / Double(bytesToRead)) : 1 }
}
