// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Darwin
import Foundation

/// How a session's transcript ends: the last thing asked, the last thing Claude wrote,
/// and where the turn stood when the file was last written. What a session row shows
/// so that two sessions of one project can be told apart at a glance.
public struct SessionPreview: Sendable, Equatable, Codable {
    /// Where the conversation stands, as its newest entries tell it. The file lags the
    /// session by a moment (Claude Code writes it asynchronously), and it cannot tell a
    /// tool that is running from one waiting for a permission prompt: for a live session
    /// the process's own record (`SessionRegistry`) says that, and wins.
    public enum Turn: String, Sendable, Equatable, Codable {
        /// A prompt, or a tool's result, came last: Claude owes a reply.
        case working
        /// A tool call came last, with no result yet: running, or waiting to be allowed.
        case tool
        /// Claude's reply ended the turn.
        case answered
        /// The user stopped the turn.
        case interrupted
        /// The turn ended in an API error.
        case failed
        /// Nothing in the end of the file says.
        case unknown
    }

    /// Who the newest prompt came from: the user, or another session that messaged this
    /// one (named as its envelope names it).
    public enum Sender: Sendable, Equatable, Codable {
        case you
        case peer(String)

        /// The other session's name.
        public var peer: String? { if case .peer(let name) = self { name } else { nil } }
    }

    /// The user's own newest prompt, on one line, at most `TranscriptTail.length` characters;
    /// another session's message (its body) only when the user has asked nothing.
    public let prompt: String?
    /// The newest text Claude wrote in the main conversation, on one line, markdown dropped.
    public let reply: String?
    /// The tool the newest entry calls, when `turn` is `.tool`.
    public let tool: String?
    /// The session's name: one given with `/rename` or `--name`, else the generated one.
    public let title: String?
    public let turn: Turn
    /// When the newest message was written, a tool's call or result too.
    public let at: Date?
    /// When `prompt` and `reply` were written; nil when only the text is known.
    public let promptAt: Date?
    public let replyAt: Date?
    /// What the pending tool call works on, in a line: a Bash command, the file an Edit or
    /// Write changes, the address WebFetch reads. With `turn` `.tool`.
    public let pendingInput: String?
    /// The question a pending AskUserQuestion puts to the user.
    public let question: String?
    /// Who sent `prompt`.
    public let sender: Sender
    /// The git branch and the model of the newest message.
    public let gitBranch: String?
    public let model: String?
    /// `reply` came after `prompt`: Claude has answered the newest prompt (or is answering
    /// it). False while the newest prompt has no text from Claude yet.
    public let replyIsCurrent: Bool
    /// The login the session belongs to, as Claude Code records it in the transcript.
    public let owner: SessionLogin?
    /// The session that messaged this one after `prompt`, if one did.
    public let peer: String?
    /// `prompt` and `reply` are known to be the newest. False while they are only the best that
    /// is known: the newest lie far from the transcript's end, and the search for them
    /// (`TranscriptMessages`) has not ended.
    public let isSettled: Bool

    public init(prompt: String?, reply: String?, tool: String?, title: String?, turn: Turn, at: Date?,
                pendingInput: String? = nil, question: String? = nil, sender: Sender = .you,
                gitBranch: String? = nil, model: String? = nil, replyIsCurrent: Bool = true,
                owner: SessionLogin? = nil, peer: String? = nil, isSettled: Bool = true,
                promptAt: Date? = nil, replyAt: Date? = nil) {
        self.prompt = prompt
        self.reply = reply
        self.tool = tool
        self.title = title
        self.turn = turn
        self.at = at
        self.pendingInput = pendingInput
        self.question = question
        self.sender = sender
        self.gitBranch = gitBranch
        self.model = model
        self.replyIsCurrent = replyIsCurrent
        self.owner = owner
        self.peer = peer
        self.isSettled = isSettled
        self.promptAt = promptAt
        self.replyAt = replyAt
    }

    /// This preview, or `shown` while this one is only the best that is known and `shown` was
    /// settled for the same end of the conversation: a list from the last launch must not go
    /// back to an older prompt until the search has found the newest again.
    public func keeping(_ shown: SessionPreview?) -> SessionPreview {
        guard !isSettled, let shown, shown.isSettled, shown.prompt != nil, at != nil, shown.at == at,
              shown.title == title else { return self }
        return shown
    }

    /// This one, read from the transcript's end, with the prompt and the reply `reading` found.
    /// Whose prompt a card shows: the user's own, always. The card is there to tell the user
    /// which of their sessions this is, and another session's message, however new, is not
    /// what they remember it by; `peer` says that one came.
    func with(_ reading: TranscriptMessages.Reading) -> SessionPreview {
        let messages = reading.messages
        let own = messages.ownPrompt
        // Until the search has ended, the record Claude Code keeps is nearer to the user's
        // prompt than another session's message; then it only stands for one not in the file.
        let peer = reading.isSettled || prompt == nil ? messages.peerPrompt : nil
        let shown = own ?? peer
        var sender = Sender.you
        if case .peer(let name)? = shown?.author { sender = .peer(name) }
        return SessionPreview(prompt: shown?.text ?? prompt, reply: messages.reply?.text, tool: tool, title: title,
                              turn: turn, at: at, pendingInput: pendingInput, question: question, sender: sender,
                              gitBranch: gitBranch, model: model, replyIsCurrent: messages.replyIsCurrent,
                              owner: owner, peer: messages.peerSinceOwnPrompt, isSettled: reading.isSettled,
                              promptAt: shown?.at, replyAt: messages.reply?.at)
    }
}

/// A login: the account and the organization it is signed in to. Claude Code writes it
/// into a transcript (`session-owner`, seen since 2.1.327) and asks before a session goes on
/// under another one.
public struct SessionLogin: Sendable, Equatable, Codable {
    public let accountUuid: String
    public let organizationUuid: String?

    public init(accountUuid: String, organizationUuid: String?) {
        self.accountUuid = accountUuid
        self.organizationUuid = organizationUuid
    }

    /// From an object with `accountUuid` and `organizationUuid`: a `session-owner` record,
    /// or `.claude.json`'s `oauthAccount`.
    init?(_ object: [String: Any]) {
        guard let account = object["accountUuid"] as? String, !account.isEmpty else { return nil }
        self.init(accountUuid: account, organizationUuid: object["organizationUuid"] as? String)
    }
}

/// Reads a transcript for a `SessionPreview`: from its last 64 KiB, never the whole file, what
/// the session is and where its turn stands; from `TranscriptMessages` the newest prompt and
/// reply, which may lie anywhere.
///
/// Why the end is enough for the first: Claude Code writes the session's metadata again
/// (`last-prompt`, `custom-title`, `ai-title`, …) after every 32 KiB it appends, so the last
/// 64 KiB hold a copy of them. The newest entries are there too, unless one of them is bigger
/// than the window (a pasted screenshot, a long tool result): then the window grows, up to
/// `maxWindow`.
///
/// Why it is not for the second: a prompt typed while Claude works does not renew
/// `last-prompt`, and what Claude reads and its subagents report fills tens of megabytes
/// after it.
///
/// The read is safe against a file being written: the first line of a window that
/// starts mid-file is dropped, a last line still being written fails to parse and is
/// skipped, and a file that shrank (Claude Code rewrites a transcript now and then) is
/// simply read again at its new end.
public enum TranscriptTail {
    public static let window = 64 << 10
    public static let maxWindow = 4 << 20
    /// Claude Code's own limit for the prompt it shows for a session.
    public static let length = 200
    /// How much of a message is kept for a page that opens it in place.
    public static let longLength = 1_200

    /// `messages` remembers what it finds: pass the same one for the next read. With `.near` the
    /// prompt may be the best that is known (`isSettled`).
    public static func preview(path: String, messages: TranscriptMessages = TranscriptMessages(),
                               reach: TranscriptMessages.Reach = .far) -> SessionPreview? {
        let end = end(path: path)
        guard let reading = messages.read(path, reach: reach) else { return end }
        // Nothing yet, with the search not ended, is not nothing: a line longer than `maxWindow`
        // can end the file.
        guard end != nil || !reading.messages.all.isEmpty || !reading.isSettled else { return nil }
        return (end ?? SessionPreview(prompt: nil, reply: nil, tool: nil, title: nil, turn: .unknown, at: nil)).with(reading)
    }

    /// What the end of the file says. Its `prompt` is Claude Code's record of one.
    private static func end(path: String) -> SessionPreview? {
        var size = window
        while true {
            guard let tail = read(path: path, bytes: size) else { return nil }
            let result = preview(tail: tail.data, startsMidFile: tail.offset > 0)
            // Done when the window held a message, or there is nothing more to read.
            if result.found || tail.offset == 0 || size >= maxWindow { return result.preview }
            size = min(size * 4, maxWindow)
        }
    }

    /// When Claude last answered before `limit`, a subagent's turn included; nil when the end
    /// of the file has no such answer in it. An API error Claude Code wrote down as a message
    /// is not one.
    static func lastResponse(path: String, before limit: Date) -> Date? {
        var size = window
        while let tail = read(path: path, bytes: size) {
            var found: Date?
            forEachLineFromTheEnd(of: tail.data, startsMidFile: tail.offset > 0) { line in
                guard contains(assistantPattern, line),
                      let object = (try? JSONSerialization.jsonObject(with: Data(buffer: line))) as? [String: Any],
                      object["type"] as? String == "assistant", object["isApiErrorMessage"] as? Bool != true,
                      (object["message"] as? [String: Any])?["model"] as? String != "<synthetic>",
                      let at = (object["timestamp"] as? String).flatMap(parseISODate), at < limit else { return true }
                found = at
                return false
            }
            if found != nil || tail.offset == 0 || size >= maxWindow { return found }
            size = min(size * 4, maxWindow)
        }
        return nil
    }

    /// The last `bytes` of the file, and where they start.
    static func read(path: String, bytes: Int) -> (data: Data, offset: Int)? {
        let fd = open(path, O_RDONLY | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { return nil }
        let size = Int(info.st_size)
        let length = min(bytes, size)
        let offset = size - length
        var data = Data(count: length)
        let got = data.withUnsafeMutableBytes { pread(fd, $0.baseAddress, length, off_t(offset)) }
        guard got >= 0 else { return nil }
        if got < length { data.removeSubrange(got..<length) }   // shrank between fstat and pread
        return (data, offset)
    }

    /// What `tail` says, newest entry first. `found` is false when no message entry was in it
    /// at all, which asks for a bigger window.
    private static func preview(tail: Data, startsMidFile: Bool) -> (preview: SessionPreview?, found: Bool) {
        var promptRecord: String?          // `last-prompt`
        var customTitle: String?
        var titleRecordSeen = false        // the newest `custom-title` decides, even an empty one
        var aiTitle: String?
        var turn: SessionPreview.Turn?
        var tool: (name: String?, input: String?, question: String?)?
        var at: Date?
        var gitBranch: String?
        var model: String?
        var sawMessage = false
        var owner: SessionLogin?

        forEachLineFromTheEnd(of: tail, startsMidFile: startsMidFile) { line in
            guard Self.mayMatter(line),
                  let object = (try? JSONSerialization.jsonObject(with: Data(buffer: line))) as? [String: Any],
                  let type = object["type"] as? String else { return true }
            switch type {
            case "custom-title":
                if !titleRecordSeen {
                    titleRecordSeen = true
                    customTitle = (object["customTitle"] as? String).flatMap(Self.oneLine)
                }
            case "ai-title":
                if aiTitle == nil { aiTitle = (object["aiTitle"] as? String).flatMap(Self.oneLine) }
            case "last-prompt":
                if promptRecord == nil {
                    promptRecord = (object["lastPrompt"] as? String).flatMap(Self.oneLine)
                        .flatMap { ContinuePrompt.isOne($0) || $0.hasPrefix("/rename ") ? nil : $0 }
                }
            case "session-owner":
                if owner == nil { owner = SessionLogin(object) }
            case "system":
                // The end of a turn, written after Claude's last reply.
                if turn == nil, !sawMessage, (object["subtype"] as? String) == "turn_duration" { turn = .answered }
            case "user", "assistant":
                guard object["isSidechain"] as? Bool != true else { return true }
                let entry = Message(object, assistant: type == "assistant")
                if !sawMessage, entry.counts {
                    sawMessage = true
                    at = (object["timestamp"] as? String).flatMap(parseISODate)
                    if turn == nil { (turn, tool) = (entry.turn, entry.call) }
                }
                if gitBranch == nil, entry.counts, let branch = object["gitBranch"] as? String, !branch.isEmpty {
                    gitBranch = branch
                }
                if model == nil, let name = entry.model { model = name }
            default:
                break
            }
            let titled = customTitle != nil || aiTitle != nil
            return !(sawMessage && titled && model != nil && promptRecord != nil && owner != nil)
        }

        let title = customTitle ?? aiTitle
        guard sawMessage || promptRecord != nil || title != nil else { return (nil, false) }
        let pending = turn == .tool ? tool : nil
        return (SessionPreview(prompt: promptRecord, reply: nil, tool: pending?.name, title: title,
                               turn: turn ?? .unknown, at: at, pendingInput: pending?.input,
                               question: pending?.question, gitBranch: gitBranch, model: model, owner: owner), sawMessage)
    }

    /// Calls `body` with each complete line, the last one first, until it returns false.
    /// A window that starts mid-file starts mid-line: that first piece is not an entry.
    /// Claude Code also writes down what it has sent to the API: the same messages and calls a
    /// second time, without a date and long after they were news. Those lines are left out.
    static func forEachLineFromTheEnd(of data: Data, startsMidFile: Bool,
                                      _ body: (UnsafeBufferPointer<UInt8>) -> Bool) {
        data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            let bytes = raw.assumingMemoryBound(to: UInt8.self)
            guard let base = bytes.baseAddress, !bytes.isEmpty else { return }
            var floor = 0
            if startsMidFile {
                guard let newline = bytes.firstIndex(of: 0x0A) else { return }
                floor = newline + 1
            }
            var end = bytes.count
            while end > floor {
                var start = end
                while start > floor, base[start - 1] != 0x0A { start -= 1 }
                let line = UnsafeBufferPointer(start: base + start, count: end - start)
                if line.count > 2, !line.starts(with: sent), !body(line) { return }
                end = start - 1
            }
        }
    }

    private static let sent = Array(#"{"type":"api-request-blob""#.utf8)
    private static let assistantPattern = Array(#""type":"assistant""#.utf8)
    private static let patterns: [[UInt8]] = [assistantPattern] + [
        #""type":"user""#, #""type":"last-prompt""#,
        #""type":"custom-title""#, #""type":"ai-title""#, #""type":"system""#,
        #""type":"session-owner""#,
    ].map { Array($0.utf8) }

    /// The record's `type`, by the first one in its line, without parsing it: Claude Code writes it
    /// among the first fields, or behind an answer, whose own type is "message". Of a record in
    /// another order it may be wrong. nil: there is none near the start.
    static func type(of line: UnsafeBufferPointer<UInt8>) -> String? {
        let head = UnsafeBufferPointer(rebasing: line.prefix(1_024)), name = #""type":""# as StaticString
        guard let base = head.baseAddress,
              let found = memmem(base, head.count, name.utf8Start, name.utf8CodeUnitCount) else { return nil }
        let rest = head[(UnsafeRawPointer(found) - UnsafeRawPointer(base) + name.utf8CodeUnitCount)...]
        guard let end = rest.firstIndex(of: UInt8(ascii: "\"")) else { return nil }
        let type = String(decoding: rest[..<end], as: UTF8.self)
        return type == "message" ? "assistant" : type
    }

    /// Whether the line can be an entry a preview reads: it has one of their `"type":"…"`
    /// spelled the compact way Claude Code writes them. A string can't fake one (its
    /// quotes are escaped); a nested object can (a progress entry embeds a message), so
    /// the parsed top-level `type` has the last word.
    static func mayMatter(_ line: UnsafeBufferPointer<UInt8>) -> Bool {
        patterns.contains { contains($0, line) }
    }

    private static func contains(_ pattern: [UInt8], _ line: UnsafeBufferPointer<UInt8>) -> Bool {
        pattern.withUnsafeBytes { memmem(line.baseAddress, line.count, $0.baseAddress, $0.count) != nil }
    }

    /// A prompt queued mid-turn: another session's message (its envelope, or the origin
    /// Claude Code keeps beside it), else what the user typed ahead.
    static func queuedPrompt(_ attachment: [String: Any]) -> (String, SessionPreview.Sender)? {
        let texts = Message.texts(attachment["prompt"])
        let origin = attachment["origin"] as? [String: Any]
        if let (body, sender) = Message.peerPrompt(in: texts, origin: origin) { return (body, sender) }
        let mode = attachment["commandMode"] as? String ?? "prompt"
        guard attachment["isMeta"] as? Bool != true, mode == "prompt" || mode == "bash" else { return nil }
        guard let line = Message.ownPrompt(in: attachment["prompt"], origin: origin) else { return nil }
        return (mode == "bash" && !line.hasPrefix("! ") ? "! " + line : line, .you)
    }

    /// One `user` or `assistant` entry, as far as a preview needs it.
    struct Message {
        /// Takes part in the conversation: not a meta entry (a command's caveat, a skill's
        /// prompt) and not the summary a compaction left. A message from another agent does,
        /// meta as it is: it is what the session was asked.
        let counts: Bool
        let turn: SessionPreview.Turn
        /// The newest tool call of an assistant entry: its name, its input in a line, and
        /// the question when it asks the user one.
        let call: (name: String?, input: String?, question: String?)?
        let prompt: String?
        let sender: SessionPreview.Sender
        let reply: String?
        let model: String?

        init(_ object: [String: Any], assistant: Bool) {
            let message = object["message"] as? [String: Any]
            let content = message?["content"]
            let blocks = content as? [[String: Any]] ?? []
            let isMeta = object["isMeta"] as? Bool == true || object["isCompactSummary"] as? Bool == true
            if assistant {
                counts = !isMeta
                let synthetic = object["isApiErrorMessage"] as? Bool == true
                    || (message?["model"] as? String) == "<synthetic>"
                let texts = blocks.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }
                let callBlock = blocks.last { $0["type"] as? String == "tool_use" }
                if synthetic {
                    turn = .failed
                    call = nil
                } else if let callBlock {
                    turn = .tool
                    let name = callBlock["name"] as? String
                    let input = callBlock["input"] as? [String: Any] ?? [:]
                    call = (name, TranscriptTail.inputLine(tool: name, input: input, cwd: object["cwd"] as? String),
                            name == "AskUserQuestion" ? TranscriptTail.question(in: input) : nil)
                } else {
                    turn = texts.isEmpty ? .working : .answered     // thinking only: the reply is on its way
                    call = nil
                }
                prompt = nil
                sender = .you
                reply = synthetic ? nil : texts.reversed().lazy.compactMap(TranscriptTail.replyLine).first
                    ?? texts.reversed().lazy.compactMap(TranscriptTail.codeLine).first
                model = synthetic ? nil : (message?["model"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            } else {
                let texts = Self.texts(content)
                let isResult = blocks.contains { $0["type"] as? String == "tool_result" }
                let interrupted = texts.contains { $0.hasPrefix("[Request interrupted by user") }
                turn = interrupted ? .interrupted : .working        // a prompt or a result: Claude's move
                call = nil
                reply = nil
                model = nil
                if let (body, peer) = Self.peerPrompt(in: texts, origin: object["origin"] as? [String: Any]) {
                    prompt = body
                    sender = peer
                    counts = true
                } else {
                    prompt = isMeta || isResult || object["promptSource"] as? String == "system" ? nil
                        : Self.ownPrompt(in: content, origin: object["origin"] as? [String: Any])
                    sender = .you
                    // A local command's echo (`/model`, its output) is not a turn; a
                    // subagent's report (`<agent-message>`) is, though not a prompt.
                    let agentReport = texts.contains { $0.contains("<agent-message") }
                    counts = (!isMeta || agentReport) && (isResult || interrupted || prompt != nil || agentReport)
                }
            }
        }

        /// A message content's texts: a plain string, or its text blocks.
        static func texts(_ content: Any?) -> [String] {
            if let string = content as? String { return [string] }
            guard let blocks = content as? [[String: Any]] else { return [] }
            return blocks.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }
        }

        /// What the user typed, in a line: the first of the texts that is a prompt, `image` for a
        /// pasted image alone. Newer Claude Codes mark what a person typed
        /// (`origin`); what came from anything else is no prompt of theirs, and without the mark the
        /// text decides.
        static func ownPrompt(in content: Any?, origin: [String: Any]?) -> String? {
            let kind = origin?["kind"] as? String
            guard kind == nil || kind == "human" else { return nil }
            let lines = texts(content).compactMap { TranscriptTail.promptLine($0, isTyped: kind == "human") }
            if let words = lines.first(where: { $0 != TranscriptTail.image }) { return words }
            let hasImage = (content as? [[String: Any]])?.contains { $0["type"] as? String == "image" } == true
            return lines.first ?? (hasImage ? TranscriptTail.image : nil)
        }

        /// Another session's or a teammate's message among `texts`: its body on one line and
        /// who sent it — the envelope's name, else the `origin` Claude Code keeps beside it. An
        /// envelope in what a person typed is quoted.
        static func peerPrompt(in texts: [String], origin: [String: Any]?) -> (String, SessionPreview.Sender)? {
            guard origin?["kind"] as? String != "human" else { return nil }
            for text in texts {
                for envelope in AgentEnvelope.all(in: text) where envelope.kind != .agent {
                    guard let body = TranscriptTail.longLine(envelope.body) else { continue }
                    let name = envelope.senderName ?? (origin?["name"] as? String) ?? "another session"
                    return (body, .peer(name))
                }
            }
            return nil
        }
    }

    // MARK: - text

    /// What stands for a prompt that is an image and no words.
    static let image = "image"

    /// A prompt as Claude Code's session list shows it: a custom command with its
    /// arguments, `! command` for a shell line, and nothing for the wrappers Claude Code
    /// puts around command output, reminders and interruptions. Of a prompt with something
    /// pasted in it, the words around it. `isTyped`: it is known to be what a person typed, so
    /// a tag at its start is theirs.
    static func promptLine(_ text: String, isTyped: Bool = false) -> String? {
        // Claude Code puts its reminders before or after the user's words, in the same text.
        let words = withoutBlocks("system-reminder", in: text).kept.trimmingCharacters(in: .whitespacesAndNewlines)
        if ContinuePrompt.isOne(words) { return nil }
        let command = command(words)
        // Answered by Claude Code itself, and what makes a copy of a session (`SessionMover`). In the
        // queue it stands without its tags.
        if (command ?? words).hasPrefix("/rename ") { return nil }
        if let command { return command.contains(" ") ? longLine(command) : nil }       // a bare one: /clear, /compact, /model
        if words.hasPrefix("<bash-input>"), let shell = tag("bash-input", in: words) { return longLine("! " + shell) }
        if words.hasPrefix("[Request interrupted by user") { return nil }
        let (around, pasted) = withoutBlocks("pasted_content", in: words)
        var line = around.drop { $0.isWhitespace }
        var hasImage = false
        while line.hasPrefix("[Image #"), let close = line.firstIndex(of: "]") {
            hasImage = true
            line = line[line.index(after: close)...].drop { $0.isWhitespace }
        }
        if line.allSatisfy(\.isWhitespace) { return pasted.lazy.compactMap(longLine).first ?? (hasImage ? image : nil) }
        if !isTyped, line.first == "<", let second = line.dropFirst().first, second.isLetter, second.isLowercase {
            return nil                                  // <local-command-stdout>, <task-notification>, …
        }
        return longLine(String(line))
    }

    /// The command `text` stands for, as it was typed: `/name arguments`. Claude Code writes one as
    /// tags, from the first character on; further in, they are quoted by whoever wrote the text.
    static func command(_ text: String) -> String? {
        guard text.hasPrefix("<command-name>") || text.hasPrefix("<command-message>"),
              let name = tag("command-name", in: text) else { return nil }
        let arguments = tag("command-args", in: text)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return arguments.isEmpty ? name : name + " " + arguments
    }

    /// `text` without its `<name …>…</name>` blocks, and what was in them. A paste ends with its
    /// own number, `</pasted_content id="…">`, so that one inside it does not end it.
    static func withoutBlocks(_ name: String, in text: String) -> (kept: String, blocks: [String]) {
        var kept = ""
        var blocks: [String] = []
        var rest = text[...]
        while let open = rest.range(of: "<" + name),
              let after = rest[open.upperBound...].first, after == ">" || after.isWhitespace,
              let openEnd = rest[open.upperBound...].firstIndex(of: ">"),
              let close = rest.range(of: "</" + name + rest[open.upperBound...openEnd], range: openEnd..<rest.endIndex)
                ?? rest.range(of: "</" + name + ">", range: openEnd..<rest.endIndex) {
            kept += rest[..<open.lowerBound] + " "
            blocks.append(String(rest[rest.index(after: openEnd)..<close.lowerBound]))
            rest = rest[close.upperBound...]
        }
        return (blocks.isEmpty ? text : kept + rest, blocks)
    }

    /// A reply that is only a block of code or a table, on one line.
    static func codeLine(_ text: String) -> String? {
        longLine(text.split(separator: "\n").filter { line in
            let start = line.drop { $0 == " " || $0 == "\t" }
            return !start.hasPrefix("```") && !start.hasPrefix("~~~") && !line.allSatisfy { "-=*_| :".contains($0) }
        }.joined(separator: " "))
    }

    /// Claude's reply on one line: code blocks left out, markdown marks dropped.
    static func replyLine(_ text: String) -> String? {
        var kept: [Substring] = []
        var inFence = false
        for raw in text.split(separator: "\n", omittingEmptySubsequences: true) {
            let line = raw.drop { $0 == " " || $0 == "\t" }
            if line.hasPrefix("```") || line.hasPrefix("~~~") { inFence.toggle(); continue }
            if inFence { continue }
            var body = line.drop { "#>".contains($0) }.drop { $0 == " " }
            if body.hasPrefix("- ") || body.hasPrefix("* ") || body.hasPrefix("+ ") { body = body.dropFirst(2) }
            if body.hasPrefix("|") || body.allSatisfy({ "-=*_| :".contains($0) }) { continue }   // tables, rules
            kept.append(body)
        }
        var line = kept.joined(separator: " ")
        for mark in ["**", "`"] { line = line.replacingOccurrences(of: mark, with: "") }
        return longLine(line)
    }

    /// What a tool call works on, in a line: the command a Bash call runs, the file an
    /// Edit, Write or Read touches (relative to the session's folder when it is in it), the
    /// address WebFetch reads, what a search looks for, the task a subagent is given.
    static func inputLine(tool: String?, input: [String: Any], cwd: String?) -> String? {
        func string(_ key: String) -> String? { (input[key] as? String).flatMap { $0.isEmpty ? nil : $0 } }
        let value: String?
        switch tool {
        case "Bash":
            value = string("command")
        case "Edit", "MultiEdit", "Write", "Read", "NotebookEdit":
            value = (string("file_path") ?? string("notebook_path")).map { path in
                guard let cwd, path.hasPrefix(cwd + "/") else { return path }
                return String(path.dropFirst(cwd.count + 1))
            }
        case "WebFetch":
            value = string("url")
        case "WebSearch":
            value = string("query")
        case "Grep", "Glob":
            value = string("pattern")
        case "Agent", "Task":
            value = string("description")
        case "AskUserQuestion":
            value = nil
        default:
            value = nil
        }
        return value.flatMap(oneLine)
    }

    /// The first question an AskUserQuestion call asks, on one line.
    static func question(in input: [String: Any]) -> String? {
        if let questions = input["questions"] as? [[String: Any]],
           let first = questions.first?["question"] as? String { return oneLine(first) }
        return (input["question"] as? String).flatMap(oneLine)
    }

    /// Newlines and runs of spaces become one space; longer than `length`, the text is
    /// cut at a character boundary and ends in an ellipsis.
    static func oneLine(_ text: String) -> String? { line(text, upTo: length) }

    /// The same, with as much of a message as is kept (`SessionMessage.whole`).
    static func longLine(_ text: String) -> String? { line(text, upTo: longLength) }

    private static func line(_ text: String, upTo length: Int) -> String? {
        let words = text.split(whereSeparator: \.isWhitespace)
        guard !words.isEmpty else { return nil }
        let line = words.joined(separator: " ")
        guard line.count > length else { return line }
        return String(line.prefix(length)).trimmingCharacters(in: .whitespaces) + "\u{2026}"
    }

    /// The text between `<name>` and `</name>`.
    static func tag(_ name: String, in text: String) -> String? {
        guard let open = text.range(of: "<\(name)>"),
              let close = text.range(of: "</\(name)>", range: open.upperBound..<text.endIndex) else { return nil }
        return String(text[open.upperBound..<close.lowerBound])
    }
}
