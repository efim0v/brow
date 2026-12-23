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
    /// Nothing on this Mac knows the session: it was looked for on the disk too.
    @Published private(set) var isGone = false

    /// Pages that were open lately, for the next time, the last one last.
    private var kept: [SessionPage] = []
    private static let keeps = 12
    /// What `stateChanged` wakes: two of every follow that goes on.
    private var pokes: [Signal] = []
    /// The lines as they were when the focus last stood on one of them.
    private var around: [SessionPageRow] = []
    private let time: () -> Date
    private let tick: Duration

    /// `time` and `tick`, how often the ages move on: a test has its own.
    public init(time: @escaping () -> Date = Date.init, tick: Duration = .seconds(20)) {
        self.time = time
        self.tick = tick
    }

    // MARK: - Pace

    /// How long a burst of writes is gathered into one read of the messages.
    static let settle: Duration = .milliseconds(400)
    /// How often a session without a transcript is looked at again.
    static let search: Duration = .seconds(2)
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
        isGone = false
    }

    /// Nobody has the session of this page.
    func notFound(_ id: String) { if page?.id == id { isGone = true } }

    /// Puts a page there as a whole: for tests and renders.
    func show(_ page: SessionPage, now: Date, opened: Set<SessionPageRow> = [], showsEarlier: Bool = false, focus: SessionPageRow? = nil,
              isGone: Bool = false) {
        self.page = page
        self.now = now
        self.opened = opened
        self.showsEarlier = showsEarlier
        self.focus = focus
        self.isGone = isGone
    }

    /// A list knows the newest prompt and reply: enough for the page's first frame. With their
    /// own times, which are also what tells one exchange from another: the same lines go on
    /// when all the messages are there.
    nonisolated static func messages(of preview: SessionPreview) -> SessionMessages {
        let author: SessionMessage.Author = if case .peer(let name) = preview.sender { .peer(name) } else { .you }
        let prompt = preview.prompt.map { SessionMessage(author: author, text: $0, at: preview.promptAt) }
        let reply = preview.reply.map { SessionMessage(author: .claude, text: $0, at: preview.replyAt) }
        return SessionMessages(newestFirst: (preview.replyIsCurrent ? [reply, prompt] : [prompt, reply]).compactMap { $0 })
    }

    private func keepPage() {
        guard var page else { return }
        // The next count says itself how far it is.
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
        now = time()
        let transcript = Signal(), counting = Signal(), asking = Signal()
        pokes += [transcript, counting]
        await withTaskGroup(of: Void.self) { group in
            group.addTask { await self.followTalk(id, reader, live, news: transcript, also: counting) }
            group.addTask { await self.followQuestions(id, reader, news: asking) }
            group.addTask { await self.followCount(id, reader, live, news: counting) }
            group.addTask { await self.followClock(newDay: counting) }
        }
        // Its own only: when the last read was slow, the page is followed anew by now.
        pokes.removeAll { $0 === transcript || $0 === counting }
        await reader.close()
    }

    /// The session's state changed: it started, stopped or closed, which no file of its own says.
    public func stateChanged() { pokes.forEach { $0.send.yield() } }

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
        var watched: (marks: [String], watch: HarnessWatch)?
        while !Task.isCancelled {
            // Watched first, so that nothing falls between the look and the watch.
            let files = await reader.questionFiles(), marks = files.map(HarnessWatch.mark)
            if watched?.marks != marks {
                watched = (marks, HarnessWatch(paths: files, queue: .global(qos: .utility)) { news.send.yield() })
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
                let outline: @Sendable (SessionOutline) -> Void = { [weak self] found in
                    Task { @MainActor [weak self] in self?.outlined(id, found) }
                }
                result = try await reader.usage(runningSince: process.map { $0.startedAt ?? .distantPast },
                                                outline: hasNumbers(id) ? nil : outline) { [weak self] part in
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

    /// Moves the ages on. At midnight "today" begins anew, whether or not the session writes.
    private func followClock(newDay counting: Signal) async {
        var day = Calendar.current.startOfDay(for: now)
        while !Task.isCancelled {
            try? await Task.sleep(for: tick)
            guard !Task.isCancelled else { return }
            now = time()
            let today = Calendar.current.startOfDay(for: now)
            if today != day { counting.send.yield() }
            day = today
        }
    }

    private func hasNumbers(_ id: String) -> Bool {
        guard page?.id == id else { return false }
        switch page?.count {
        case .done?, .unreadable?: return true
        case .waiting?, .counting?, nil: return false
        }
    }

    private func outlined(_ id: String, _ outline: SessionOutline) { change(id) { $0.outline = outline } }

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
        now = time()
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
    public func showAllQuestions() {
        // The line itself goes: the focus is then on the first question it stood for.
        if focus == .allQuestions, let page { focus = page.questions.dropFirst(questions.count).first.map { .question($0.id) } }
        showsAllQuestions = true
    }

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
        keepFocus(in: rows)
        guard let at = focus.flatMap(rows.firstIndex(of:)) else { return focus = step > 0 ? rows.first : rows.last }
        focus = rows[min(max(at + step, 0), rows.count - 1)]
    }

    /// The lines are now `rows`. When the one with the focus is not among them any more, the focus
    /// goes to the nearest that stayed: without one, ↩ would mean the session itself.
    func keepFocus(in rows: [SessionPageRow]) {
        defer { around = rows }
        guard let gone = focus, !rows.contains(gone) else { return }
        let at = around.firstIndex(of: gone) ?? 0
        focus = around.dropFirst(at).first(where: rows.contains) ?? around.prefix(at).last(where: rows.contains) ?? rows.first
    }
}
