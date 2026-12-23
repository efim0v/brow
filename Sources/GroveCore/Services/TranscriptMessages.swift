// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Darwin
import Foundation

/// Finds the newest prompts and replies of transcripts, wherever in the file they are.
///
/// The end of a file does not hold them: subagents' reports and tool results put tens of
/// megabytes between a prompt and the end of a long session. So the file is searched
/// backwards, in chunks, line by line, and only the few lines that can be a message are
/// decoded. What was found is remembered with the stretch of the file it was found in:
/// transcripts are appended to, so the next read looks at the bytes added since, and a
/// search for more (a session's page wants five prompts, its card one) goes on from where the
/// last one stopped. A file that was replaced, shortened or rewritten is started anew.
///
/// `@unchecked Sendable`: `files` and each file's `known` are guarded by `lock`, its `state`
/// by its own `search` lock, held while the file is read. Reads block; not for the main thread.
public final class TranscriptMessages: @unchecked Sendable {
    /// How far a read goes when the messages it wants are not near the end.
    public enum Reach: Sendable {
        /// The last 64 KiB of a file not known yet, or what was added to a known one. Returns
        /// at once with what is known, also while another thread searches the file.
        case near
        /// Until they are found, or the file's start.
        case far
    }

    public struct Reading: Sendable, Equatable {
        public var messages = SessionMessages()
        /// The messages are the file's newest: as many of the user's prompts as were asked
        /// for, and a reply — or all there are.
        public var isSettled = false
    }

    /// The most appended bytes a near read goes through.
    static let nearAppend = 4 << 20
    /// How much is read at a time, at most; inside a line longer than that, more.
    static let chunk = 1 << 20
    static let longChunk = 4 << 20
    /// A line longer than this is passed over. No message is: a request to Claude, with the
    /// whole conversation in it, is at most 32 MB.
    static let longestLine = 32 << 20

    private struct FileID: Hashable {
        let device: Int32
        let inode: UInt64
    }

    private final class File {
        let search = NSLock()
        var state: State?
        var known = Reading()
    }

    /// What is known of a file: its lines from `floor` to `end` have been read.
    private struct State {
        /// Just past the last complete line read.
        var end: Int
        var floor: Int
        /// The bytes before `end`: still there when the file was only appended to.
        var anchor = Data()
        /// Every message in that stretch that has a place (`SessionMessages`).
        var messages = SessionMessages()
        var queue = Queue()
    }

    private let lock = NSLock()
    /// By the file, not its path: a shared workspace's transcript is reached from every
    /// linked account, and is searched once.
    private var files: [FileID: File] = [:]
    private var bytes = 0

    public init() {}

    /// Test observability: how many bytes were read, all files together.
    var bytesRead: Int { lock.withLock { bytes } }

    /// The newest messages of the transcript at `path`, with at least `prompts` of the user's
    /// (at most `SessionMessages.kept`) when there are as many; nil when it cannot be opened. A
    /// cancelled search returns what it found; the next one goes on from there.
    public func read(_ path: String, prompts: Int = 1, reach: Reach,
                     isCancelled: () -> Bool = { Task.isCancelled }) -> Reading? {
        guard let source = Source(path: path) else { return nil }
        defer { lock.withLock { bytes += source.bytesRead } }
        let file = lock.withLock { () -> File in
            if let file = files[source.id] { return file }
            let file = File()
            files[source.id] = file
            return file
        }
        if reach == .near {
            guard file.search.try() else { return lock.withLock { file.known } }
        } else {
            file.search.lock()
        }
        defer { file.search.unlock() }
        source.lookAgain()          // it may have grown, and been read, while this one waited

        var state = file.state
        if let known = state, !Self.continues(known, in: source) { state = nil }
        if var known = state, source.size > known.end {
            // The appended lines, all of them: what is known goes on without a gap.
            if reach == .near, source.size - known.end > Self.nearAppend {
                return Reading(messages: Self.messages(of: known), isSettled: false)
            }
            guard let added = Self.search(source, from: source.size, downTo: known.end, bottomStartsLine: true,
                                          isCancelled: isCancelled, until: { $0.messages.isFull && !$0.queue.isOpen }),
                  added.isDone else {
                return Reading(messages: Self.messages(of: known), isSettled: false)
            }
            if let news = added.state {
                if news.floor > known.end {
                    known = news                        // full before it got there
                } else {
                    known.messages = known.messages.followed(by: news.messages)
                    known.queue = known.queue.followed(by: news.queue)
                    known.end = news.end
                    known.anchor = news.anchor
                }
            }
            state = known
        }

        let wanted = min(prompts, SessionMessages.kept)
        func isEnough(_ state: State) -> Bool {
            state.messages.ownCount >= wanted && state.messages.reply != nil && !state.queue.isOpen
        }
        let bottom = reach == .near ? max(0, source.size - TranscriptTail.window) : 0
        if state.map({ !isEnough($0) && $0.floor > bottom }) ?? true {
            guard let found = Self.search(source, from: state?.floor ?? source.size, downTo: bottom,
                                          bottomStartsLine: bottom == 0, onto: state, isCancelled: isCancelled,
                                          until: isEnough) else { return lock.withLock { file.known } }
            state = found.state
        }
        guard let state else { return Reading() }
        file.state = state
        let reading = Reading(messages: Self.messages(of: state), isSettled: isEnough(state) || state.floor == 0)
        lock.withLock { file.known = reading }
        return reading
    }

    // MARK: - The search

    /// Reads the lines between `bottom` and `top`, the last one first, until `until` or the
    /// bottom. `onto`: a state whose floor is `top`, to go on with; what was found is added to
    /// it. `isDone` is false when it was cancelled first. The state is nil when no line ends
    /// there; all of it is nil when the file could not be read.
    private static func search(_ source: Source, from top: Int, downTo bottom: Int, bottomStartsLine: Bool,
                               onto known: State? = nil, isCancelled: () -> Bool,
                               until: (State) -> Bool) -> (state: State?, isDone: Bool)? {
        var state = known
        let walk = source.forEachLineFromTheEnd(from: top, downTo: bottom, bottomStartsLine: bottomStartsLine,
                                                isCancelled: isCancelled) { line, start, end in
            var next = state ?? State(end: end, floor: end)
            if let line { Entry.read(line, into: &next.messages, &next.queue) }
            next.floor = start
            state = next
            return !until(next)
        }
        guard let walk else { return nil }
        if state == nil {
            // Not one whole line: where the next read starts is known, if a line ended there, or
            // if there is no newline at all.
            state = walk.end.map { State(end: $0, floor: $0) }
            if state == nil, bottom == 0, walk.isDone { state = State(end: 0, floor: 0) }
        }
        if known == nil, let end = state?.end {
            guard let anchor = source.anchor(before: end) else { return nil }
            state?.anchor = anchor
        }
        return (state, walk.isDone)
    }

    private static func continues(_ state: State, in source: Source) -> Bool {
        source.anchor(before: state.end) == state.anchor         // nil when it is shorter now
    }

    // MARK: - Prompts typed ahead

    /// A prompt typed while Claude works waits in a queue: `queue-operation` records say when
    /// it was put there, and when it was taken back. Handed to Claude, it is written again as a
    /// message of its own. Until then — minutes, behind a long command — only the queue has it.
    private enum QueueEvent {
        /// `whole`: every word of it, as it was typed.
        case typed(SessionMessage, key: String, whole: String)
        case takenBack(key: String)
        case allTakenBack
        /// A message in the conversation, with its whole text flattened: as it was typed, for a
        /// command.
        case delivered(String, Delivery)
    }

    private enum Delivery {
        /// The user's, and Claude Code says that it was typed with nothing waiting before it.
        case typed
        /// The user's, and it came out of the queue; or a command, of which nothing says
        /// whether it did.
        case mayHaveWaited
        /// Not the user's prompt.
        case other
    }

    /// What happened to prompts typed ahead, newest first.
    private struct Queue {
        /// How many events are remembered: more than anyone types ahead.
        private static let kept = 40

        private(set) var events: [QueueEvent] = []
        private var typing = Typing.unknown

        /// Where the user's newest prompt in the conversation was typed: prompts typed after
        /// it, and before it was handed over, may be waiting still.
        private enum Typing {
            case unknown
            /// Further back than was read: the prompt's text.
            case before(String)
            case read
        }

        /// A waiting prompt may lie further back than what was read.
        var isOpen: Bool { if case .before = typing { true } else { false } }

        mutating func note(older event: QueueEvent) {
            guard events.count < Self.kept else {
                typing = .read
                return
            }
            events.append(event)
            switch (typing, event) {
            case (.unknown, .delivered(let text, .mayHaveWaited)): typing = .before(text)
            case (.unknown, .delivered(_, .typed)), (.before, .delivered(_, .typed)), (.before, .allTakenBack): typing = .read
            case (.before(let text), .typed(_, let key, _)) where text.contains(key): typing = .read
            default: break
            }
        }

        /// These events with `newer` ones after them.
        func followed(by newer: Queue) -> Queue {
            var result = newer
            for event in events { result.note(older: event) }
            return result
        }
    }

    /// The messages of the conversation, with the prompts still waiting on top.
    private static func messages(of state: State) -> SessionMessages {
        let waiting = waiting(in: state)
        guard !waiting.isEmpty else { return state.messages }
        return state.messages.followed(by: SessionMessages(newestFirst: waiting.reversed().map(\.message)))
    }

    /// The prompts typed since `start` that Claude never got, because its session ended first:
    /// each as it was typed, the oldest first. For a session that has ended.
    static func undelivered(at path: String, since start: Date) -> [String] {
        let reader = TranscriptMessages()
        guard reader.read(path, reach: .far, isCancelled: { false }) != nil,
              let state = reader.files.values.first?.state else { return [] }
        return waiting(in: state).filter { $0.message.at.map { $0 >= start } ?? false }.map(\.whole)
    }

    private static func waiting(in state: State) -> [(message: SessionMessage, key: String, whole: String)] {
        var waiting: [(message: SessionMessage, key: String, whole: String)] = []
        for event in state.queue.events.reversed() {
            switch event {
            case .typed(let message, let key, let whole):
                waiting.append((message, key, whole))
            case .takenBack(let key):
                if let index = waiting.firstIndex(where: { $0.key == key }) { waiting.remove(at: index) }
            case .allTakenBack:
                waiting = []
            case .delivered(let text, let delivery):
                // In turn: with this one, the ones typed before it have been handed over too. A
                // prompt that never waited was typed with nothing before it in the queue.
                if let index = waiting.lastIndex(where: { text.contains($0.key) }) {
                    waiting.removeFirst(index + 1)
                } else if delivery != .other {
                    waiting = []
                }
            }
        }
        return waiting
    }

    /// A line of the transcript, decoded when it can be a message.
    private enum Entry {
        static func read(_ line: UnsafeBufferPointer<UInt8>, into messages: inout SessionMessages, _ queue: inout Queue) {
            let wantsReply = messages.all.last?.author != .claude
            guard mayBeMessage(line, wantsReply: wantsReply),
                  let object = (try? JSONSerialization.jsonObject(with: Data(buffer: line))) as? [String: Any],
                  let type = object["type"] as? String, object["isSidechain"] as? Bool != true else { return }
            let at = (object["timestamp"] as? String).flatMap(parseISODate)
            switch type {
            case "queue-operation":
                if let event = queueEvent(object, at: at) { queue.note(older: event) }
            case "assistant":
                if let text = TranscriptTail.Message(object, assistant: true).reply {
                    messages.add(older: SessionMessage(author: .claude, line: text, at: at))
                }
            case "user":
                let entry = TranscriptTail.Message(object, assistant: false)
                let texts = TranscriptTail.Message.texts((object["message"] as? [String: Any])?["content"])
                note(entry.prompt.map { ($0, entry.sender) }, texts: texts,
                     hasWaited: object["promptSource"] as? String == "queued", at: at, in: &messages, &queue)
            case "attachment":
                guard let attachment = object["attachment"] as? [String: Any],
                      attachment["type"] as? String == "queued_command" else { return }
                let typed = (attachment["timestamp"] as? String).flatMap(parseISODate)
                note(TranscriptTail.queuedPrompt(attachment), texts: TranscriptTail.Message.texts(attachment["prompt"]),
                     hasWaited: true, at: typed ?? at, in: &messages, &queue)
            default:
                break
            }
        }

        private static func note(_ prompt: (text: String, sender: SessionPreview.Sender)?, texts: [String], hasWaited: Bool,
                                 at: Date?, in messages: inout SessionMessages, _ queue: inout Queue) {
            let command = texts.lazy.compactMap(TranscriptTail.command).first
            let delivery: Delivery = prompt?.sender != .you ? .other : hasWaited || command != nil ? .mayHaveWaited : .typed
            queue.note(older: .delivered(flat(command ?? texts.joined(separator: " ")), delivery))
            guard let prompt else { return }
            switch prompt.sender {
            case .you: messages.add(older: SessionMessage(author: .you, line: prompt.text, at: at))
            case .peer(let name): messages.add(older: SessionMessage(author: .peer(name), line: prompt.text, at: at))
            }
        }

        private static func queueEvent(_ object: [String: Any], at: Date?) -> QueueEvent? {
            let content = object["content"] as? String
            switch object["operation"] as? String {
            case "enqueue":
                // A command by itself is no prompt (`promptLine`), and is not delivered as typed.
                guard let content, let text = TranscriptTail.promptLine(content),
                      !(text.hasPrefix("/") && !text.contains(" ")) else { return nil }
                return .typed(SessionMessage(author: .you, line: text, at: at), key: key(content), whole: content)
            case "remove":
                // Taken up mid-turn: its message follows, and says so.
                guard let content, object["reason"] as? String != "absorbed_mid_turn" else { return nil }
                return .takenBack(key: key(content))
            case "popAll":
                return .allTakenBack
            default:
                return nil
            }
        }

        /// What a queued prompt is recognised by in the message it becomes.
        private static func key(_ text: String) -> String { String(flat(text).prefix(120)) }

        /// Enough of `text` to look for a key in, its white space as single spaces.
        private static func flat(_ text: String) -> String {
            text.prefix(8_000).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        }

        // MARK: Which lines

        /// Whether to decode the line, told from its bytes: Claude Code writes compact JSON,
        /// and a string cannot fake a key and value (its quotes are escaped). A nested object
        /// can; the decoded entry has the last word.
        static func mayBeMessage(_ line: UnsafeBufferPointer<UInt8>, wantsReply: Bool) -> Bool {
            // Most records say what they are first: {"type":"…
            if let type = leadingType(of: line) {
                if type.elementsEqual(Bytes.queueOperation) {
                    // Notifications and reports queue up too, each in its tag.
                    return !has(Bytes.taggedContent, in: line)
                }
                if !type.elementsEqual(Bytes.user), !type.elementsEqual(Bytes.assistant),
                   !type.elementsEqual(Bytes.attachment) { return false }
            }
            if has(Bytes.toolResult, in: line) { return false }
            if wantsReply, has(Bytes.textBlock, in: line), has(Bytes.typeAssistant, in: line) { return true }
            if has(Bytes.queuedCommand, in: line) { return !has(Bytes.notification, in: line) }
            if has(Bytes.typeUser, in: line) { return !has(Bytes.notification, in: line) }
            return has(Bytes.typeQueueOperation, in: line)
        }

        private static func leadingType(of line: UnsafeBufferPointer<UInt8>) -> Slice<UnsafeBufferPointer<UInt8>>? {
            let lead = Bytes.lead.count
            guard line.count > lead, let base = line.baseAddress,
                  Bytes.lead.withUnsafeBytes({ memcmp(base, $0.baseAddress!, lead) }) == 0,
                  let close = line[lead..<min(line.count, lead + 40)].firstIndex(of: UInt8(ascii: "\"")) else { return nil }
            return line[lead..<close]
        }

        private static func has(_ pattern: [UInt8], in line: UnsafeBufferPointer<UInt8>) -> Bool {
            pattern.withUnsafeBytes { memmem(line.baseAddress, line.count, $0.baseAddress, $0.count) != nil }
        }

        private enum Bytes {
            static let lead = Array(#"{"type":""#.utf8)
            static let user = Array("user".utf8)
            static let assistant = Array("assistant".utf8)
            static let attachment = Array("attachment".utf8)
            static let queueOperation = Array("queue-operation".utf8)
            static let typeUser = Array(#""type":"user""#.utf8)
            static let typeAssistant = Array(#""type":"assistant""#.utf8)
            static let typeQueueOperation = Array(#""type":"queue-operation""#.utf8)
            static let toolResult = Array(#""type":"tool_result""#.utf8)
            static let textBlock = Array(#""type":"text""#.utf8)
            static let queuedCommand = Array(#""type":"queued_command""#.utf8)
            static let notification = Array(#""kind":"task-notification""#.utf8)
            static let taggedContent = Array(#""content":"<task-notification>"#.utf8)
        }
    }

    // MARK: - The file

    /// A transcript opened for one read.
    private final class Source {
        let id: FileID
        private(set) var size: Int
        private let fd: Int32
        private(set) var bytesRead = 0

        init?(path: String) {
            let fd = open(path, O_RDONLY | O_CLOEXEC)
            guard fd >= 0 else { return nil }
            var info = stat()
            guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else {
                close(fd)
                return nil
            }
            self.fd = fd
            id = FileID(device: info.st_dev, inode: UInt64(info.st_ino))
            size = Int(info.st_size)
        }

        deinit { close(fd) }

        func lookAgain() {
            var info = stat()
            if fstat(fd, &info) == 0 { size = Int(info.st_size) }
        }

        /// Fills `buffer` from `offset`; false when the file ended first (it was shortened).
        private func fill(_ buffer: UnsafeMutableRawBufferPointer, from offset: Int) -> Bool {
            var done = 0
            while done < buffer.count {
                let got = pread(fd, buffer.baseAddress! + done, buffer.count - done, off_t(offset + done))
                if got < 0, errno == EINTR { continue }
                guard got > 0 else { return false }
                done += got
            }
            bytesRead += done
            return true
        }

        /// The 512 bytes before `offset`: a line's end, with its ids and times.
        func anchor(before offset: Int) -> Data? {
            var data = Data(count: min(512, offset))
            guard !data.isEmpty else { return data }
            let count = data.count
            return data.withUnsafeMutableBytes { fill($0, from: offset - count) } ? data : nil
        }

        /// Calls `body` with each complete line between `bottom` and `top`, the last one first,
        /// and where it starts and ends (past its newline), until it returns false. What follows
        /// the last newline is a line still being written, and is left out; what comes before
        /// the first one is a line only when the bottom starts one. A line longer than
        /// `longestLine` is passed as nil. Returns where the last complete line ends (nil: there
        /// is no newline), and `isDone` false when cancelled; nil when the file could not be read.
        func forEachLineFromTheEnd(from top: Int, downTo bottom: Int, bottomStartsLine: Bool, isCancelled: () -> Bool,
                                   _ body: (UnsafeBufferPointer<UInt8>?, Int, Int) -> Bool) -> (end: Int?, isDone: Bool)? {
            var position = top              // the start of what has been read
            var piece: [UInt8] = []         // the end of a line whose start has not been
            var pieceEnd = top              // where that line ends, past its newline
            var lastEnd: Int?               // nil until a newline is met: `piece` is still being written
            var isTooLong = false
            var step = TranscriptTail.window
            while position > bottom {
                if isCancelled() { return (lastEnd, false) }
                // In a long line, as much again as its piece: it is not copied at every step.
                let count = min(max(step, min(piece.count, TranscriptMessages.longChunk)), position - bottom)
                step = min(step * 4, TranscriptMessages.chunk)
                var isRead = false
                let block = [UInt8](unsafeUninitializedCapacity: count + piece.count) { buffer, initialized in
                    let raw = UnsafeMutableRawBufferPointer(buffer)
                    isRead = fill(UnsafeMutableRawBufferPointer(rebasing: raw[..<count]), from: position - count)
                    piece.withUnsafeBytes { UnsafeMutableRawBufferPointer(rebasing: raw[count...]).copyMemory(from: $0) }
                    initialized = isRead ? count + piece.count : 0
                }
                guard isRead else { return nil }
                position -= count
                let goesOn = block.withUnsafeBufferPointer { bytes -> Bool in
                    var end = bytes.count       // where the line at hand ends, before its newline
                    for newline in Self.newlines(in: UnsafeBufferPointer(rebasing: bytes[..<count])).reversed() {
                        let start = newline + 1
                        if lastEnd == nil {
                            lastEnd = position + start
                        } else {
                            isTooLong = isTooLong || end - start > TranscriptMessages.longestLine
                            let line = isTooLong ? nil : UnsafeBufferPointer(rebasing: bytes[start..<end])
                            if !body(line, position + start, pieceEnd) { return false }
                        }
                        isTooLong = false
                        end = newline
                        pieceEnd = position + start
                    }
                    piece = Array(bytes[..<end])
                    return true
                }
                guard goesOn else { return (lastEnd, true) }
                if piece.count > TranscriptMessages.longestLine {
                    piece = []
                    isTooLong = true
                }
            }
            if bottomStartsLine, lastEnd != nil, pieceEnd > bottom {
                _ = piece.withUnsafeBufferPointer { body(isTooLong ? nil : $0, bottom, pieceEnd) }
            }
            return (lastEnd, true)
        }

        private static func newlines(in bytes: UnsafeBufferPointer<UInt8>) -> [Int] {
            guard let base = bytes.baseAddress else { return [] }
            var found: [Int] = []
            var from = 0
            while from < bytes.count, let hit = memchr(base + from, 0x0A, bytes.count - from) {
                let index = UnsafeRawPointer(base).distance(to: UnsafeRawPointer(hit))
                found.append(index)
                from = index + 1
            }
            return found
        }
    }
}
