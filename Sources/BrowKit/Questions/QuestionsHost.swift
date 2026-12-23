// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Combine
import Foundation
import GroveAppKit
import GroveCore

/// Keeps the Questions section in the notch while there is something in it, and its number in
/// the switch; tells the model what the rest of Brow knows, and the user that a session stands
/// still.
@MainActor
public final class QuestionsHost {
    public let model: QuestionsModel
    private(set) lazy var section = QuestionsSection(model: model)
    private(set) var notices: StandstillNotices?
    private var watch: AnyCancellable?
    private var tellCards: (() -> Void)?
    private var lookedInto: [String] = []
    /// A click on a notice that started Brow comes before the questions were read, and before there
    /// is a tab for them.
    private var early: String?
    /// Whether Claude may ask is known, and not only assumed.
    private var hasLooked = false
    /// Opens the settings where the user lets Claude ask.
    var openClaudeSettings: (() -> Void)?
    private var sources: Set<AnyCancellable> = []

    public init(model: QuestionsModel? = nil) { self.model = model ?? QuestionsModel() }

    public weak var notch: NotchPresenting? {
        didSet {
            section.notch = notch
            sync()
            // A turn later: the model publishes what is about to be set.
            watch = model.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] _ in
                MainActor.assumeIsolated { self?.sync() }
            }
        }
    }

    func sync() {
        guard let notch else { return }
        let mark = model.isOn ? model.mark : NotchMark()
        if notch.badges.questions != mark { notch.badges.questions = mark }
        tellCards?()
        if model.isOn { notch.sections.register(.questions, section) } else { notch.sections.unregister(.questions) }
        if model.isRead, let early {
            self.early = nil
            notch.open(.question(early))
        }
    }

    /// A click on the notice of a session that stands still.
    func clicked(_ question: String) {
        if model.isRead { notch?.open(.question(question)) } else { early = question }
    }

    // MARK: - In the app

    /// Starts reading, with Brow's accounts and Workspaces' projects to go by.
    func start(store: LimitsStore, workspaces: WorkspacesHost, poster: QuestionNoticePosting, isAllowed: @escaping () -> Bool) {
        let look = { [weak self, weak store, weak workspaces] in
            guard let self, let store else { return }
            var around = Self.surroundings(accounts: store.rows, state: workspaces?.state, mayAsk: self.model.surroundings.mayAsk, now: Date())
            around.showsMessages = store.settings.workspaces.showMessagePreviews
            self.model.surroundings = around
            self.tellCards?()
            self.lookIntoAccounts(store.rows.map(\.account.configDir))
        }
        look()
        // Published before the values change, and in bursts.
        store.objectWillChange.debounce(for: .milliseconds(300), scheduler: DispatchQueue.main)
            .sink { _ in MainActor.assumeIsolated { look() } }.store(in: &sources)
        // Workspaces can start later than Brow: its cards are told on every change of either.
        tellCards = { [weak self, weak workspaces] in
            guard let self, let state = workspaces?.state else { return }
            let bySession = self.model.questionsBySession
            if state.questionsBySession != bySession { state.questionsBySession = bySession }
            if state.openQuestions == nil { state.openQuestions = { [weak self] in self?.openCards(of: $0) } }
            let offers = self.hasLooked && !self.model.surroundings.mayAsk && self.openClaudeSettings != nil
            if (state.turnOnQuestions != nil) != offers { state.turnOnQuestions = offers ? { [weak self] in self?.openClaudeSettings?() } : nil }
        }
        section.onGo = { [weak self, weak workspaces] facts in
            guard let state = workspaces?.state, let cwd = facts.cwd else { self?.section.open(.session(facts.id)); return }
            let account = state.config.accounts.first { $0.allConfigDirs.map(AccountQueue.key).contains(facts.configDir.map(AccountQueue.key) ?? "") }
            let row = state.recentSessionsByProject.values.joined().first { $0.sessionId == facts.id }
                ?? ProjectSessionRow(sessionId: facts.id, title: facts.name, cwd: cwd, location: (cwd as NSString).lastPathComponent,
                                     accountName: account?.name ?? "", lastActivity: facts.since ?? Date(), state: facts.state ?? .yourTurn, cmuxWorkspaceId: nil)
            Task { await state.openSession(row) }
        }
        let notices = StandstillNotices(model: model, poster: poster, isAllowed: isAllowed)
        poster.onOpen = { [weak self] in self?.clicked($0) }
        self.notices = notices
        model.start()
    }

    /// Whether some account has Brow's tools and may use them for questions: a look into each
    /// account's own file, away from the main thread, when there are other accounts than before.
    private func lookIntoAccounts(_ dirs: [String]) {
        guard dirs != lookedInto else { return }
        lookedInto = dirs
        Task { [weak self] in
            let mayAsk = await Task.detached(priority: .utility) {
                McpSwitches().isOn(.questions) && dirs.contains(where: ClaudePlugin.isOn)
            }.value
            self?.hasLooked = true
            self?.model.surroundings.mayAsk = mayAsk
            self?.tellCards?()
        }
    }

    /// After somebody switched the tools on or off.
    func mayAskChanged() {
        let dirs = lookedInto
        lookedInto = []
        lookIntoAccounts(dirs)
    }

    /// The cards of one session's questions.
    func openCards(of session: String) {
        let ids = model.questions(of: session)
        guard let first = model.begin(ids) else { return }
        notch?.open(.question(first))
    }

    static func surroundings(accounts: [AccountRow], state: AppState?, mayAsk: Bool, now: Date) -> QuestionSurroundings {
        var around = QuestionSurroundings()
        around.mayAsk = mayAsk
        var seen = Set<String>()
        around.configDirs = (accounts.flatMap { [$0.account.configDir] + $0.account.aliasDirs } + (state?.config.accounts.flatMap(\.allConfigDirs) ?? []))
            .filter { seen.insert(AccountQueue.key($0)).inserted }
        for (index, row) in accounts.enumerated() {
            for dir in [row.account.configDir] + row.account.aliasDirs { around.colors[AccountQueue.key(dir)] = index }
            let full = [row.snapshot?.fiveHour, row.snapshot?.sevenDay].compactMap { window -> Date? in
                // As the queue and whoever wakes a session count it: from there on its answers are kept.
                guard let window, window.usedPercentage >= AccountQueue.threshold, let reset = RateLimitModel.resetInstant(window.resetsAt), reset > now else { return nil }
                return reset
            }.max()
            for dir in [row.account.configDir] + row.account.aliasDirs { around.fullUntil[dir] = full }
        }
        for project in state?.config.projects ?? [] {
            around.projects[project.path] = project.name
            if let root = project.workspacesRoot, !root.isEmpty { around.projects[root] = project.name }
        }
        return around
    }

    /// Brow quits: the answers go out first.
    func stop() {
        sources = []
        notices?.stop()
        model.finish()
    }
}
