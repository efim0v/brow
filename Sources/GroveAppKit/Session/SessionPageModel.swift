// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Foundation
import GroveCore

/// A line of the session page the keyboard can stand on, in the page's order.
public enum SessionPageRow: Hashable, Sendable {
    case prompt(String)
    case reply(String)
    /// "Earlier", "Less".
    case earlier
    /// What the session waits for in its terminal.
    case terminal
    case question(String)
    /// The rest of a long list of questions.
    case allQuestions
}

/// The session page while it is in front (`follow`): reads what is new, and stops the moment
/// it leaves or the panel closes. What it had read is kept, so a page opened again shows that
/// at once and corrects it.
///
/// Four things go on side by side, so that a slow one holds up none of the others: the last
/// messages, read again when the transcript grows; the questions, when the store or a tree
/// changes; the count of the tokens; and the clock of the ages. The kernel says when a file
/// changes. Only the count of a session at work asks by itself, since its subagents write to
/// hundreds of files of their own.
@MainActor
public final class SessionPageModel: ObservableObject {
    @Published public private(set) var page: SessionPage?
    /// How the transcript ends, newer than any list's.
    @Published public private(set) var preview: SessionPreview?
    /// What the ages are counted to.
    @Published public private(set) var now = Date()
    /// The messages that are open in place.
    @Published public private(set) var opened: Set<SessionPageRow> = []
    @Published public private(set) var showsEarlier = false
    @Published public private(set) var showsAllQuestions = false
    @Published public var focus: SessionPageRow?

    /// Pages that were open lately, for the next time, the last one last.
    private var kept: [SessionPage] = []
    private static let keeps = 12
    private var poke: [AsyncStream<Void>.Continuation] = []

    public init() {}

    // MARK: - Pace

    /// How long a burst of writes is gathered into one read of the messages.
    static let settle: Duration = .milliseconds(400)
    /// How often a session without a transcript is looked at again.
    static let search: Duration = .seconds(2)
    static let clock: Duration = .seconds(20)
    /// The first count is said to go on after this long, also before it knows how far it is.
    static let patience: Duration = .milliseconds(300)
    /// The count rests this long after each round, as `SessionUsageCounter` asks; longer after a
    /// slow one — thousands of subagents, a busy Mac — and never so long that a page in view
    /// looks forgotten.
    static let rest: Duration = .seconds(5)
    static func rest(after round: Duration) -> Duration { min(max(rest, round * 10), rest * 3) }

    // MARK: - Showing

    /// Brings the page of `id` to the front: as it was last seen, or with what a list knows
    /// (`preview`).
    public func show(_ id: String, preview: SessionPreview? = nil) {
        guard page?.id != id else { return }
        keepPage()
        page = kept.first { $0.id == id } ?? SessionPage(id: id, messages: preview.map(Self.messages) ?? SessionMessages())
        self.preview = preview
        opened = []
        showsEarlier = false
        showsAllQuestions = false
        focus = nil
    }

    /// Puts a page there as a whole: for tests and renders.
    func show(_ page: SessionPage, now: Date, opened: Set<SessionPageRow> = [], showsEarlier: Bool = false, focus: SessionPageRow? = nil) {
        self.page = page
        self.now = now
        self.opened = opened
        self.showsEarlier = showsEarlier
        self.focus = focus
    }

    /// A list knows the newest prompt and reply: enough for the page's first frame.
    nonisolated static func messages(of preview: SessionPreview) -> SessionMessages {
        let author: SessionMessage.Author = if case .peer(let name) = preview.sender { .peer(name) } else { .you }
        let prompt = preview.prompt.map { SessionMessage(author: author, text: $0, at: preview.at) }
        let reply = preview.reply.map { SessionMessage(author: .claude, text: $0, at: preview.at) }
        return SessionMessages(newestFirst: (preview.replyIsCurrent ? [reply, prompt] : [prompt, reply]).compactMap { $0 })
    }

    private func keepPage() {
        guard var page else { return }
        // Half a count is worth nothing the next time.
        if case .counting = page.count { page.count = .waiting }
        kept.removeAll { $0.id == page.id }
        kept.append(page)
        if kept.count > Self.keeps { kept.removeFirst() }
    }

    // MARK: - Following

    /// Keeps the page of `id` current until the task is cancelled. `live`: the session's
    /// process now, nil while none runs.
    public func follow(_ id: String, reader: any SessionPageReading, live: @escaping @MainActor () -> LiveProcess?) async {
        show(id)
        now = Date()
        let transcript = Signal(), counting = Signal(), asking = Signal()
        poke = [transcript.send, counting.send]
        await withTaskGroup(of: Void.self) { group in
            group.addTask { await self.followTalk(id, reader, live, news: transcript, also: counting) }
            group.addTask { await self.followQuestions(id, reader, news: asking) }
            group.addTask { await self.followCount(id, reader, live, news: counting) }
            group.addTask { await self.followClock() }
        }
        poke = []
        await reader.close()
    }

    /// The session's state changed: it started, stopped or closed, which no file of its own says.
    public func stateChanged() { poke.forEach { $0.yield() } }

    private func followTalk(_ id: String, _ reader: any SessionPageReading, _ live: @MainActor () -> LiveProcess?,
                            news: Signal, also counting: Signal) async {
        var watched: (path: String, watch: HarnessWatch)?
        while !Task.isCancelled {
            let talk = await reader.talk()
            guard !Task.isCancelled else { return }
            change(id) {
                $0.hasTranscript = talk != nil
                if let talk { $0.messages = talk.messages }
            }
            if let talk, talk.preview != nil, talk.preview != preview { preview = talk.preview }
            guard let talk else {
                // Nothing is there to be watched; a closed session will not write any more.
                if live() == nil { watched = nil; await news.next() } else { try? await Task.sleep(for: Self.search) }
                continue
            }
            if watched?.path != talk.path {
                watched = (talk.path, HarnessWatch(paths: [talk.path], queue: .global(qos: .utility)) {
                    news.send.yield()
                    counting.send.yield()
                })
                counting.send.yield()
            }
            await news.next()
            try? await Task.sleep(for: Self.settle)
        }
    }

    private func followQuestions(_ id: String, _ reader: any SessionPageReading, news: Signal) async {
        var watched: (files: [String], watch: HarnessWatch)?
        while !Task.isCancelled {
            // Watched first, so that nothing falls between the look and the watch.
            let files = await reader.questionFiles()
            if watched?.files != files {
                watched = (files, HarnessWatch(paths: files, queue: .global(qos: .utility)) { news.send.yield() })
            }
            if let questions = await reader.questions(), !Task.isCancelled {
                change(id) {
                    $0.questions = questions.open
                    $0.answersWaiting = questions.answersWaiting
                }
            }
            await news.next()
            try? await Task.sleep(for: Self.settle)
        }
    }

    private func followCount(_ id: String, _ reader: any SessionPageReading, _ live: @MainActor () -> LiveProcess?, news: Signal) async {
        let clock = ContinuousClock()
        var isFirst = true
        while !Task.isCancelled {
            let process = live()
            let began = clock.now
            let result: SessionUsage?
            // Finding the files of thousands of subagents takes its time too, on a busy Mac.
            let patience = Task { [weak self] in
                try await Task.sleep(for: Self.patience)
                self?.counted(id, 0)
            }
            do {
                result = try await reader.usage(runningSince: process.map { $0.startedAt ?? .distantPast }) { part in
                    Task { @MainActor [weak self] in self?.counted(id, part) }
                }
            } catch { result = nil }
            patience.cancel()
            guard !Task.isCancelled else { return }
            if let result { change(id) { $0.count = result.isTrustworthy ? .done(result) : .unreadable(result) } }
            // The first round may have read gigabytes; the next ones read what is new.
            try? await Task.sleep(for: isFirst ? Self.rest : Self.rest(after: clock.now - began))
            isFirst = false
            let isBusy = live().map { SessionState.of($0, turn: preview?.turn) == .working } ?? false
            if !isBusy, result?.subagents.working.isEmpty ?? true { await news.next() }
        }
    }

    private func followClock() async {
        while !Task.isCancelled {
            try? await Task.sleep(for: Self.clock)
            if !Task.isCancelled { now = Date() }
        }
    }

    /// Said while the first count goes on; later ones have the last numbers to show.
    private func counted(_ id: String, _ part: Double) {
        guard page?.id == id else { return }
        switch page?.count {
        case .waiting?: change(id) { $0.count = .counting(part) }
        case .counting(let before)? where part > before: change(id) { $0.count = .counting(part) }
        default: break
        }
    }

    /// Publishes only what is different: every publish draws the page again.
    private func change(_ id: String, _ body: (inout SessionPage) -> Void) {
        guard var next = page, next.id == id else { return }
        body(&next)
        guard next != page else { return }
        page = next
        now = Date()
    }

    /// Something happened, said once however often it did before anybody looked.
    private final class Signal: Sendable {
        let send: AsyncStream<Void>.Continuation
        private let stream: AsyncStream<Void>

        init() { (stream, send) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1)) }

        /// Returns after the next one, at once when it has been already, or when the task is
        /// cancelled.
        func next() async { for await _ in stream { return } }
    }

    // MARK: - What the user does

    public func toggle(_ row: SessionPageRow) {
        if opened.contains(row) { opened.remove(row) } else { opened.insert(row) }
    }

    public func toggleEarlier() { showsEarlier.toggle() }
    public func showAllQuestions() { showsAllQuestions = true }

    /// The questions shown before "Show all".
    static let fewQuestions = 5

    var exchanges: [SessionExchange] {
        guard let page else { return [] }
        return SessionExchange.newest(showsEarlier ? SessionExchange.more : SessionExchange.few, of: SessionExchange.all(in: page.messages))
    }

    var hasEarlier: Bool { page.map { SessionExchange.all(in: $0.messages).count > SessionExchange.few } ?? false }

    var questions: [Question] {
        let all = page?.questions ?? []
        // One more is as long as the line that would stand for it.
        return showsAllQuestions || all.count <= Self.fewQuestions + 1 ? all : Array(all.prefix(Self.fewQuestions))
    }

    /// The lines the keyboard goes through. `showsMessages`: false with previews off;
    /// `terminal`: it waits for something there.
    func rows(showsMessages: Bool, terminal: Bool) -> [SessionPageRow] {
        var rows: [SessionPageRow] = []
        if showsMessages {
            for exchange in exchanges {
                if exchange.prompt != nil { rows.append(.prompt(exchange.id)) }
                if exchange.reply != nil { rows.append(.reply(exchange.id)) }
            }
            if hasEarlier { rows.append(.earlier) }
        }
        if terminal { rows.append(.terminal) }
        rows += questions.map { .question($0.id) }
        if questions.count < page?.questions.count ?? 0 { rows.append(.allQuestions) }
        return rows
    }

    /// ↑ and ↓. The first press enters from the end it comes from.
    func moveFocus(by step: Int, in rows: [SessionPageRow]) {
        guard !rows.isEmpty else { return focus = nil }
        guard let at = focus.flatMap(rows.firstIndex(of:)) else { return focus = step > 0 ? rows.first : rows.last }
        focus = rows[min(max(at + step, 0), rows.count - 1)]
    }
}
