// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Foundation
import DemoFixture
@testable import GroveAppKit
@testable import GroveCore
@testable import BrowKit

/// The one made-up morning all pictures of the README, the docs and the website show: three
/// projects, seven sessions on three accounts, what they ask and what they share, at 09:41. The
/// same names, numbers and questions stand wherever two pictures meet. It is `SessionsWorld` with
/// what 0.6 brings.
@MainActor
struct DemoWorld {
    let base: SessionsWorld
    let questions: QuestionsModel
    let parts: QuestionTree.Parts
    let agents: AgentsModel
    let engine = StillEngine()
    let now: Date

    var state: AppState { base.state }
    var store: LimitsStore { base.store }

    /// The question that is open beside the tree, and the first one of the cards.
    nonisolated static let beside = "q-format", first = "q-video"
    nonisolated static let checkout = "s-checkout", media = "s-mu-1", webhooks = "s-webhooks", sync = "s-offline"
    nonisolated static let search = "s-find", maps = "s-maps", route = "s-import"

    private struct Session {
        let id: String, name: String, project: String, place: String, account: Int, ago: TimeInterval, state: SessionState
        let prompt: String, reply: String
        var step: (String, String)?
        var topic: String
    }

    private static let sessions = [
        Session(id: webhooks, name: "fix-payment-webhooks", project: "acme-shop", place: "/Users/demo/Workspaces/acme.shop/fix-payment-webhooks", account: 2, ago: 120,
                state: .needsPermission, prompt: "retry failed webhook deliveries, cap at 5 attempts", reply: "Backoff is in: 1 s, 2 s, 4 s, 8 s, 16 s. Running the suite.",
                step: ("Bash", "npm run test:webhooks -- --retries=5"), topic: "Payment"),
        Session(id: checkout, name: "checkout-redesign", project: "acme-shop", place: "/Users/demo/Workspaces/acme.shop/checkout-redesign", account: 1, ago: 20,
                state: .working, prompt: "make the address step check as I type", reply: "9 of 12 checkout tests pass. Fixing the postcode rule.",
                step: ("Bash", "npm test"), topic: "Checkout"),
        Session(id: media, name: "media-upload", project: "acme-shop", place: "/Users/demo/Workspaces/acme.shop/media-upload", account: 2, ago: 24 * 60,
                state: .yourTurn, prompt: "accept large files on /media", reply: "Photos are done. For video I left you two questions.", topic: "Media upload"),
        Session(id: sync, name: "offline-sync", project: "field-notes", place: "/Users/demo/Code/field-notes/offline-sync", account: 0, ago: 3_600,
                state: .yourTurn, prompt: "resolve offline sync conflicts without losing edits", reply: "The merge is written. One rule is yours to choose.", topic: "Sync"),
        Session(id: search, name: "note-search", project: "field-notes", place: "/Users/demo/Code/field-notes/note-search", account: 0, ago: 45,
                state: .working, prompt: "now add a search over the old notes", reply: "Search works. Writing the tests for it.", step: ("Edit", "SearchTests.swift"), topic: "Search"),
        Session(id: maps, name: "offline-maps", project: "trail-guide", place: "/Users/demo/Code/trail-guide/offline-maps", account: 0, ago: 70,
                state: .working, prompt: "make the maps work without a network", reply: "The new tile server answers. Next is the shading.",
                step: ("Bash", "make tiles"), topic: "Maps"),
        Session(id: route, name: "route-import", project: "trail-guide", place: "/Users/demo/Code/trail-guide/route-import", account: 2, ago: 2 * 86_400,
                state: .closed, prompt: "import a route from a file", reply: "GPX files work. One question about the others is in Brow.", topic: "Import"),
    ]

    static func make(now: Date, calendar: Bool = true, queue: [Int] = [1, 0, 2]) throws -> DemoWorld {
        var options = SessionsWorld.Options()
        options.settings = { $0.showCalendar = calendar }
        let base = try SessionsWorld.make(now: now, options)
        let state = base.state
        Self.fill(state)
        let parts = Self.parts(now: now)
        let questions = QuestionsModel(clock: { now })
        questions.show(Self.reading(parts, now: now))
        state.questionsBySession = questions.questionsBySession
        state.openQuestions = { _ in }
        let agents = AgentsModel(clock: { now })
        agents.isShown = true
        agents.show(Self.shared(now: now))
        let world = DemoWorld(base: base, questions: questions, parts: parts, agents: agents, now: now)
        world.fillQueues(queue)
        return world
    }

    /// Questions and Agents beside Limits and Projects, as with "Let Claude use Brow" on.
    func addRooms(to controller: NotchPanelController) {
        QuestionsHost(model: questions).notch = controller
        section(controller)?.canvas.loadNow(parts, now: now)
        AgentsHost(model: agents).notch = controller
    }

    /// The tree on the canvas as somebody left it who looks at all of it: as large as the room beside
    /// a side panel `panel` wide allows, and where that is not enough, from the questions back to the left.
    func lookAtAll(_ canvas: TreeCanvasModel, room: CGSize, panel: CGFloat = 0) {
        canvas.unfoldAll()
        if panel > 0 { canvas.setPanelWidth(panel, room: room.width) }
        let tree = canvas.layout.size, free = CGSize(width: room.width - panel, height: room.height - 44)
        let zoom = min(1, max(0.6, min((free.width - 52) / tree.width, (free.height - 52) / tree.height)))
        look(canvas, zoom: zoom, at: CGPoint(x: min((free.width - tree.width * zoom) / 2, free.width - 25 - tree.width * zoom), y: max(26, (free.height - tree.height * zoom) / 2)))
    }

    func look(_ canvas: TreeCanvasModel, zoom: CGFloat, at offset: CGPoint) {
        let eye = StillCanvas()
        eye.camera = TreeCamera(zoom: zoom, offset: offset)
        canvas.canvas = eye
        canvas.keepCamera()
        canvas.canvas = nil
    }

    private final class StillCanvas: TreeCanvas {
        var camera: TreeCamera?
        func perform(_ move: TreeMove) {}
    }

    func section(_ controller: NotchPanelController) -> QuestionsSection? { controller.sections.section(.questions) as? QuestionsSection }

    // MARK: - Projects

    private static func fill(_ state: AppState) {
        let real = Date()
        let guide = ProjectConfig(name: "trail-guide", path: "/Users/demo/Code/trail-guide")
        state.config.projects.insert(guide, at: 2)
        var rows = state.recentSessionsByProject
        for (at, session) in sessions.enumerated() {
            guard let project = state.config.projects.first(where: { $0.name == session.project })?.id else { continue }
            let row = ProjectSessionRow(
                sessionId: session.id, title: session.name, cwd: session.place, location: session.name, accountName: SessionsWorld.accountNames[session.account],
                lastActivity: real.addingTimeInterval(-session.ago), state: session.state, cmuxWorkspaceId: session.state.isLive ? "ws-" + session.id : nil,
                preview: SessionPreview(prompt: session.prompt, reply: session.reply, tool: session.step?.0, title: session.name, turn: session.step == nil ? .answered : .tool,
                                        at: nil, pendingInput: session.step?.1, question: nil, sender: .you, gitBranch: nil, replyIsCurrent: true))
            rows[project, default: []].removeAll { $0.sessionId == session.id }
            rows[project, default: []].insert(row, at: min(at, rows[project]?.count ?? 0))
        }
        state.recentSessionsByProject = rows.mapValues { $0.sorted { ($0.state.rank, $1.lastActivity) < ($1.state.rank, $0.lastActivity) } }
        state.sessionCountByProject[guide.id] = 4
        Self.rename(state)
        let own = Set(sessions.map(\.id))
        state.liveSessions = state.liveSessions.filter { !own.contains($0.sessionId) } + sessions.filter(\.state.isLive).enumerated().map { index, session in
            LiveProcess(pid: 42_000 + Int32(index), sessionId: session.id, cwd: session.place,
                        status: session.state == .working ? "busy" : session.state == .needsPermission ? "waiting" : "idle",
                        accountName: SessionsWorld.accountNames[session.account], waitingFor: session.state == .needsPermission ? "permission prompt" : nil)
        }
    }

    /// The workspaces and the commits of the engine's own made-up project, with the names and the
    /// sessions of this morning.
    private static func rename(_ state: AppState) {
        func named(_ name: String) -> String {
            [("folders-followup", "gift-cards"), ("live-tier-redis", "search-cache"), ("acme-server-config-a", "acme_config")].reduce(name) { $0.replacingOccurrences(of: $1.0, with: $1.1) }
        }
        for index in state.config.projects.indices {
            state.config.projects[index].baseBranchOverrides = Dictionary(uniqueKeysWithValues: state.config.projects[index].baseBranchOverrides.map { (named($0.key), "main") })
        }
        let own = sessions.first { $0.id == media }!, account = SessionsWorld.accountNames[own.account]
        for (id, was) in state.snapshots {
            let workspaces = was.workspaces.map { space in
                FeatureWorkspace(
                    name: named(space.name), umbrellaPath: named(space.umbrellaPath),
                    repos: space.repos.map { repo in
                        WorkspaceRepoState(repo: RepoInfo(path: repo.repo.path, dirName: named(repo.repo.dirName)),
                                           entry: WorktreeEntry(path: named(repo.entry.path), branch: repo.entry.branch.map(named), head: repo.entry.head, isMain: repo.entry.isMain, createdAt: repo.entry.createdAt),
                                           meta: repo.meta, scanError: repo.scanError)
                    },
                    parentName: space.parentName,
                    sessions: space.sessions.map { session in
                        guard session.id == media else { return session }
                        return ClaudeSession(id: media, cwd: session.cwd, title: own.name, lastActivity: Date().addingTimeInterval(-own.ago), accountName: account, gitBranch: session.gitBranch,
                                             preview: SessionPreview(prompt: own.prompt, reply: own.reply, tool: nil, title: own.name, turn: .answered, at: nil, pendingInput: nil, question: nil, replyIsCurrent: true))
                    },
                    liveProcesses: space.liveProcesses.map { process in
                        process.sessionId == media ? LiveProcess(pid: process.pid, sessionId: media, cwd: process.cwd, status: "idle", accountName: account, startedAt: process.startedAt) : process
                    }, cmuxWorkspaces: space.cmuxWorkspaces)
            }
            state.snapshots[id] = ProjectSnapshot(project: was.project, repos: was.repos.map { RepoInfo(path: $0.path, dirName: named($0.dirName)) }, workspaces: workspaces, loose: [], errors: was.errors)
        }
        let words = ["Folder share ACL checks": "Check the balance of a gift card", "Redis live tier experiment": "Try a cache for the search"]
        state.graphNodes = state.graphNodes.map { node in
            CommitNode(hash: node.hash, parents: node.parents, author: node.author == "claude" ? "sam" : "alex", date: node.date, refs: node.refs.map(named), subject: words[node.subject] ?? node.subject, lane: node.lane)
        }
    }

    private func fillQueues(_ order: [Int]) {
        let now = now, queues = state.queues
        queues.now = { now }
        queues.readLists = { _ in }
        queues.readiness = { _, _, _, _ in nil }
        queues.work = { _, _, _, _ in StoppedWork() }
        queues.announce = { _ in }
        for row in state.recentSessionsByProject.values.joined() { queues.obstacles[queues.place(row.cwd)] = [:] }
        queues.mover = engine
        queues.refreshLimits()
        if !order.isEmpty { queues.save(QueueOrder(order.map { SessionsWorld.accountNames[$0] }), for: Self.checkout) }
    }

    func ref(_ session: String = checkout) -> SessionRef {
        SessionRef(row: state.recentSessionsByProject.values.joined().first { $0.sessionId == state.queues.current(of: session) }!)
    }

    // MARK: - Questions

    private static func question(_ id: String, _ session: String, _ title: String, _ options: [String], _ minutes: Int = 1, _ change: (inout Question) -> Void = { _ in }) -> Question {
        var question = MadeUpQuestions.question(id, title, session: session, topic: sessions.first { $0.id == session }?.topic ?? "", options: options)
        question.minutes = minutes
        change(&question)
        return question
    }

    private static func parts(now: Date) -> QuestionTree.Parts {
        var asked = [
            question(first, media, "Keep the 25 MB limit, or raise it for video?", ["Raise it to 200 MB, for video only", "Keep 25 MB and compress on the phone", "Raise it to 200 MB for everything"], 2) {
                $0.why = "Phones record 4K now. A clip of 20 seconds is about 90 MB, so most videos fail to upload."
                $0.holds = true
            },
            question("q-breaks", media, "What happens to an upload that breaks off?", ["It goes on where it stopped", "It starts again"]) { $0.holds = true },
            question("q-edits", sync, "Two phones edit the same note offline. Which edit wins?", ["Keep both as versions of the note", "The later edit wins, as today", "Ask the person each time"], 2) {
                $0.why = "Today the later one wins, and the other text is lost without a word."
                $0.holds = true
            },
            question(beside, checkout, "Keep the old address format?", ["Yes, for one more release", "No, change it now"], 2) {
                $0.why = "Two partners still send the old one. Both said they need a month."
            },
            question("q-failed", webhooks, "How long do we keep failed deliveries?", ["30 days", "Until somebody deletes them"]),
            question("q-countries", maps, "Which countries first?", ["The Alps", "All of Europe"]) { $0.why = "All of Europe is 14 GB." },
            question("q-heights", maps, "Show heights in metres or feet?", ["Metres, feet in Settings", "By the phone’s region"]),
            question("q-mobile", maps, "Download maps over mobile data?", ["Only on Wi-Fi", "Yes, after asking"]),
            question("q-files", route, "Which other files does the import take?", ["KML too", "Only GPX"]),
        ]
        var check = Question(id: "c-list", session: search, kind: .check, title: "Does the list stay put while you type?", revision: "1")
        check.topic = "Search"
        check.build = "88"
        check.minutes = 2
        check.steps = ["Install build 88 on a phone", "Open the search and type slowly"]
        check.expect = "The list does not jump."
        asked.append(check)
        for index in asked.indices { asked[index].askedAt = now.addingTimeInterval(-Double(asked.count - index) * 900) }
        var answered = [question("q-texts", checkout, "Keep the old error texts?", ["Yes", "Write new ones"]), question("q-photos", route, "Where do photos on a route go?", ["On the map", "In a list"])]
        for index in answered.indices { answered[index].state = .answered }

        func piece(_ key: String, _ session: String, _ title: String, _ percent: Int?, done: Bool = false) -> HarnessStore.Progress {
            var piece = HarnessStore.Progress(key: key, title: title, topic: sessions.first { $0.id == session }?.topic, percent: percent, done: done)
            piece.session = session
            piece.saidAt = now.addingTimeInterval(-600)
            return piece
        }
        let progress = [
            piece("typing", checkout, "Check the address while typing", 88), piece("last", checkout, "Remember the last address", 0), piece("texts", checkout, "Old error texts kept", 100, done: true),
            piece("retry", webhooks, "Retry failed deliveries", 70), piece("replay", webhooks, "Replay them from the admin page", 0),
            piece("chunks", media, "Upload in parts", 60), piece("thumbs", media, "Thumbnails made on the phone", 100, done: true),
            piece("queue", sync, "Queue without network", 72), piece("waits", sync, "Show what waits to be sent", 0),
            piece("filters", search, "Filters", 45), piece("index", search, "Index in the background", 100, done: true),
            piece("tiles", maps, "Tiles from the new server", 64), piece("shading", maps, "Hill shading", 20), piece("packs", maps, "Offline packs", 0),
            piece("gpx", route, "GPX files", 100, done: true),
        ]
        return QuestionTree.Parts(
            questions: asked + answered, answers: ["q-texts": .init(reply: nil, words: [.init(question: nil, answer: "Yes", advised: true)]),
                                                   "q-photos": .init(reply: nil, words: [.init(question: nil, answer: "On the map", advised: true)])],
            progress: progress, sessions: sessions.map { session in
                .init(id: session.id, name: session.name, folder: session.place, state: session.state, color: session.account, doing: session.reply)
            }, projects: [.init(name: "acme-shop", folder: "/Users/demo/Workspaces/acme.shop"), .init(name: "field-notes", folder: "/Users/demo/Code/field-notes"),
                          .init(name: "trail-guide", folder: "/Users/demo/Code/trail-guide")])
    }

    private static func reading(_ parts: QuestionTree.Parts, now: Date) -> QuestionsReading {
        let facts = sessions.map { session -> SessionFacts in
            // The pages count from the clock on the wall.
            let since = (session.state == .closed ? now : Date()).addingTimeInterval(-session.ago)
            return SessionFacts(AskingSession(id: session.id, state: session.state, closedSince: session.state == .closed ? since : nil), name: session.name,
                                project: session.project, cwd: session.place, configDir: DemoAccounts.home + "/" + DemoAccounts.all[session.account].folder, since: since,
                                waitingFor: session.state == .needsPermission ? "permission prompt" : nil, prompt: session.prompt, reply: session.reply)
        }
        var state = QuestionsState()
        state.asked = parts.questions.filter { $0.state == .open }
        var decided = question("q-order", search, "Order of the results?", ["Newest first", "Best match first"])
        decided.state = .answered
        let at = now.addingTimeInterval(-4.4 * 3600)
        state.decided = [DeliveredAnswer(question: decided, answer: Answer(question: decided.id, number: 1, reply: nil, words: [AnswerWords(question: nil, answer: "Newest first", advised: true)],
                                                                          note: nil, by: .nobody, givenAt: at, releaseAt: at, sentAt: nil, knocks: 0, readAt: nil), corrects: false)]
        var reading = MadeUpQuestions.reading(state, sessions: facts, inTerminal: facts.filter { $0.state == .needsPermission }, working: 3, now: now)
        reading.parts = parts
        return reading
    }

    // MARK: - Agents

    private static func agent(_ id: String) -> AgentSession {
        let session = sessions.first { $0.id == id }!
        return AgentSession(id: id, name: session.name, account: .init(name: DemoAccounts.all[session.account].name, colorIndex: session.account))
    }

    private static func shared(now: Date) -> AgentsReading {
        func at(_ minutes: Double) -> Date { now.addingTimeInterval(minutes * 60) }
        let (checkout, media, sync, maps) = (agent(Self.checkout), agent(Self.media), agent(Self.sync), agent(Self.maps))
        let box = SharedThing(name: "test-box", about: "the test server, one test run at a time",
                              hold: .init(who: .session(checkout), purpose: "full test run", from: at(-22), until: at(24)),
                              line: [.init(id: 1, who: .session(media), purpose: "check the upload", minutes: 10), .init(id: 2, who: .session(sync), purpose: "try the migration", minutes: 30)],
                              past: [.init(who: .session(sync), purpose: "merge tests", from: at(-52), to: at(-29), how: .returned)])
        let staging = SharedThing(name: "staging", about: "the staging server, one deploy at a time",
                                  hold: .init(who: .session(maps), purpose: "trial deploy", from: at(-14), until: at(11)),
                                  past: [.init(who: .session(checkout), purpose: "deploy", from: at(-46), to: at(-26), how: .returned)])
        return AgentsReading(things: [box, staging], talks: [
            AgentTalk(media, checkout, [.init(id: "m-1", fromA: true, text: "How long do you still need test-box? My check takes 10 minutes.", at: at(-4)),
                                        .init(id: "m-2", fromA: false, text: "Until 10:05, the full run is halfway. You are next in line.", at: at(-3))]),
            AgentTalk(checkout, sync, [.init(id: "m-3", fromA: true, text: "The orders table has a new column. Run your migration after mine.", at: at(-12))]),
        ], sessions: [checkout, media, sync, maps])
    }

    // MARK: - A session's page

    /// `checkout-redesign`, two hours into the morning.
    func page() -> SessionPage {
        let now = Date()
        typealias M = MadeUpSessionPages
        return SessionPage(id: Self.checkout, messages: M.messages(now, [
            (.claude, "9 of 12 checkout tests pass. Fixing the postcode rule.", 0.5), (.you, "make the address step check as I type", 6),
            (.claude, "Kept. Two of them were never shown.", 60), (.you, "and keep the old error texts", 62),
            (.claude, "Draft is open: three commits, 12 files.", 119), (.you, "open a draft pull request when the tests pass", 121),
            (.claude, "The form has four fields and one shared error line.", 170), (.you, "look at the address form first", 172),
        ]), hasTranscript: true, count: .done(SessionUsage(
            today: M.span(1_200_000, 1_100_000, 3_400_000, 86_000_000), sevenDays: M.span(9_400_000, 8_800_000, 21_000_000, 740_000_000),
            all: M.span(31_000_000, 28_000_000, 64_000_000, 2_600_000_000, models: [("claude-opus-5-6", 0.94), ("claude-haiku-5-5", 0.06)]),
            contextTokens: 212_000, startedAt: now.addingTimeInterval(-19 * 86_400),
            subagents: .init(startedBySession: 44, startedByWorkflows: 0, workflows: 0, working: [
                M.agent("a1", "Fix the postcode rule", "claude-opus-5-6", 6, 41_000, now), M.agent("a2", "Review the validator", "claude-opus-5-6", 2, 18_000, now),
            ]))), questions: parts.questions.filter { $0.id == Self.beside })
    }
}
