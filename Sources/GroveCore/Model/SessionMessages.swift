// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Foundation

/// One message of a session's main conversation, on one line of at most
/// `TranscriptTail.length` characters.
public struct SessionMessage: Sendable, Equatable, Codable {
    public enum Author: Sendable, Equatable, Codable {
        case you
        /// Another session or a teammate, named as its envelope names it.
        case peer(String)
        case claude
    }

    public let author: Author
    public let text: String
    /// More of it, at most `TranscriptTail.longLength` characters; nil when `text` is all.
    public let whole: String?
    /// When it was written; for a prompt typed while Claude worked, when it was typed.
    public let at: Date?

    public init(author: Author, text: String, whole: String? = nil, at: Date?) {
        self.author = author
        self.text = text
        self.whole = whole
        self.at = at
    }

    /// From a line of up to `TranscriptTail.longLength` characters.
    init(author: Author, line: String, at: Date?) {
        let text = TranscriptTail.oneLine(line) ?? line
        self.init(author: author, text: text, whole: text == line ? nil : line, at: at)
    }
}

/// The newest messages of a session: the user's last prompts, what other sessions sent it in
/// between, and what Claude said last in each turn. A turn can hold dozens of Claude's lines
/// ("running the tests now…"); the one it ended with is the answer, so only that one is kept.
public struct SessionMessages: Sendable, Equatable, Codable {
    /// How many of the user's prompts are kept, and of other sessions' messages.
    public static let kept = 5

    /// Newest first.
    public private(set) var all: [SessionMessage] = []

    public init() {}

    /// From messages in any number, newest first.
    public init(newestFirst messages: [SessionMessage]) {
        for message in messages { add(older: message) }
    }

    /// The user's prompts and the other sessions' messages, newest first.
    public var prompts: [SessionMessage] { all.filter { $0.author != .claude } }
    /// The last thing Claude said in each turn, newest first.
    public var replies: [SessionMessage] { all.filter { $0.author == .claude } }

    /// The user's own newest prompt.
    public var ownPrompt: SessionMessage? { all.first { $0.author == .you } }
    /// The newest message of another session.
    public var peerPrompt: SessionMessage? { all.first { if case .peer = $0.author { true } else { false } } }
    public var reply: SessionMessage? { all.first { $0.author == .claude } }

    /// Whether Claude has written something since the user's newest prompt.
    public var replyIsCurrent: Bool {
        guard let reply = all.firstIndex(where: { $0.author == .claude }) else { return false }
        return reply < all.firstIndex { $0.author != .claude && (ownPrompt == nil || $0.author == .you) } ?? .max
    }

    /// The session that wrote after the user's newest prompt, if one did.
    public var peerSinceOwnPrompt: String? {
        guard ownPrompt != nil else { return nil }
        for message in all {
            switch message.author {
            case .you: return nil
            case .peer(let name): return name
            case .claude: continue
            }
        }
        return nil
    }

    var ownCount: Int { all.lazy.filter { $0.author == .you }.count }
    /// Nothing older has a place: every prompt kept is here, and a reply.
    var isFull: Bool { ownCount >= Self.kept && reply != nil }

    /// Takes the next older message, unless it has no place.
    mutating func add(older message: SessionMessage) {
        switch message.author {
        case .claude:
            if all.last?.author == .claude { return }                     // the same turn, said earlier
            if ownCount >= Self.kept, reply != nil { return }
        case .you:
            if ownCount >= Self.kept { return }
        case .peer:
            if ownCount >= Self.kept || prompts.count - ownCount >= Self.kept { return }
        }
        all.append(message)
    }

    /// These messages with `newer` ones after them.
    func followed(by newer: SessionMessages) -> SessionMessages {
        var result = newer
        for message in all { result.add(older: message) }
        return result
    }
}
