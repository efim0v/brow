// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import GroveCore
import SwiftUI

/// Where a closed session opens, told before the click: its own account, or the one that has
/// room (`AccountQueue.toResume`).
struct ResumeOffer: Equatable {
    /// By its name in Grove's config.
    let account: String
    /// What the button says: "Resume", "Resume on Personal".
    let title: String
    /// How much is used of the other account's limit nearest its end, in per cent.
    var used: Int?
}

extension SessionQueues {
    /// The account a closed session opens on now, by the limits as they were last read.
    func offer(for ref: SessionRef) -> ResumeOffer {
        let own = ResumeOffer(account: ref.accountName, title: "Resume")
        guard mover != nil, let state, let current = state.config.accounts.first(where: { $0.name == ref.accountName }) else { return own }
        let models = state.models(of: ref.sessionId)
        let folder = AccountQueue.toResume(own: current.configDir, queue: queues[ref.sessionId], offered: state.accounts.map(\.config.configDir),
                                           readings: readings(), models: models, blocked: blocked(in: ref.cwd), now: now())
        guard let name = name(ofFolder: folder), name != ref.accountName, let account = state.workspacesAccount(named: name) else { return own }
        let standing = standing(of: account, for: ref.sessionId, runningAs: nil, folder: ref.cwd, models: models)
        return ResumeOffer(account: name, title: "Resume on \(account.name)", used: standing.meter.map { Int($0.used.rounded()) })
    }

    /// The folders of the accounts where Claude Code would stop at a question first.
    private func blocked(in folder: String) -> Set<String> {
        let names = obstacles[folder] ?? [:]
        return Set(state?.config.accounts.filter { names[$0.name] != nil }.flatMap(\.allConfigDirs) ?? [])
    }

    /// Whether the session is being moved or opened as another account.
    func isUnderWay(_ session: String) -> Bool { moves[card(of: session)]?.isUnderWay == true }

    /// Opens a closed session as another account: its card shows the way as it does for one
    /// that runs. `words`: what it is told, which is so only once it is open. `opening`: the
    /// terminal it comes up in.
    func resume(_ ref: SessionRef, on account: String, options: ResumeOptions, words: StartWords? = nil, opening: @escaping SessionMover.Opening) {
        guard !isUnderWay(ref.sessionId) else { return }
        let move = SessionMove(card: card(of: ref.sessionId), session: ref.sessionId, from: ref.accountName, to: account, title: ref.title,
                               cwd: ref.cwd, wasClosed: true, phase: .running(.checking))
        // The form may have changed the queue a moment ago: the engine reads it from the disk.
        let saved = pendingSave
        carryOut(move) { mover, target, accounts, news in
            await saved?.value
            var options = options
            options.prompt = words?.text
            let end = await mover.resume(move.session, cwd: move.cwd, on: target, accounts: accounts, options: options, opening: opening, news: news)
            if case .moved = end { await words?.started() }
            return end
        }
    }
}

extension AppState {
    /// ↩ on a closed session: opens it where its button says, or as `account`. One that runs
    /// by now is gone to. `saying`: what it goes on with under the account it opens on, asked for
    /// once nothing is known to be in the way.
    public func resume(_ ref: SessionRef, on account: AccountConfig? = nil,
                       saying: (@Sendable (AccountConfig) async -> StartWords?)? = nil) async {
        let skips = effectiveSkipPermissions(cwd: ref.cwd)
        if account == nil, queues.mover != nil { await queues.lookForObstacles(in: ref.cwd, skipsPermissions: skips) }
        let name = account?.name ?? queues.offer(for: ref).account
        let chosen = config.accounts.first { $0.name == name }
        await resume(ref, with: LaunchRequest(sessionId: ref.sessionId, cwd: ref.cwd, title: ref.title, account: name,
                                              nextAccounts: queues.order(of: ref.sessionId, runningAs: name).upcoming,
                                              originAccount: ref.accountName,
                                              model: chosen.flatMap { effectiveModel(cwd: ref.cwd, account: $0) },
                                              effort: chosen.flatMap { effectiveEffort(cwd: ref.cwd, account: $0) },
                                              skipPermissions: skips), isChosen: false, saying: saying)
    }

    /// Under its own account the session itself is opened, under another a copy of it.
    /// `isChosen`: the user has picked the model, effort and permissions of `request`.
    func resume(_ ref: SessionRef, with request: LaunchRequest, isChosen: Bool,
                saying: (@Sendable (AccountConfig) async -> StartWords?)? = nil) async {
        // The row, or a form that was open for a while, may be older than what runs.
        if await readLiveNow().liveProcess(forSessionId: ref.sessionId, cwd: ref.cwd) != nil {
            return await focus(sessionId: ref.sessionId, cwd: ref.cwd, place: ref.title)
        }
        guard mayLaunch(in: ref.cwd, resuming: ref.sessionId, accountName: ref.accountName) else { return }
        guard let account = config.accounts.first(where: { $0.name == request.account }) else {
            actionError = request.account.isEmpty ? "Brow does not know the account this session ran on."
                : "The account “\(request.account)” is not set up here any more."
            return
        }
        guard account.name != ref.accountName else {
            // A second click, before the first one's session is up.
            if let last = lastLaunches[ref.sessionId], Date().timeIntervalSince(last) < 10 { return }
            lastLaunches[ref.sessionId] = Date()
            let words = await saying?(account)
            let hasStarted = await launchClaude(cwd: ref.cwd, title: request.title, account: account, resume: ref.sessionId, model: request.model,
                                                effort: request.effort, skipPermissions: request.skipPermissions,
                                                arguments: queueLaunch(request) + (words.map { [$0.text] } ?? []), target: request.target)
            // It did not open: the next click may try at once, with the same words.
            if hasStarted { await words?.started() } else { lastLaunches[ref.sessionId] = nil }
            return
        }
        guard queues.mover != nil else {
            actionError = "A session can't be opened as another account here."
            return
        }
        // A second click: it must not ask for the answers a start is taking along already.
        guard !queues.isUnderWay(ref.sessionId) else { return }
        if isChosen { _ = queueLaunch(request) }
        let target = request.target
        let options = ResumeOptions(model: request.model, effort: request.effort, skipsPermissions: request.skipPermissions, areChosen: isChosen)
        queues.resume(ref, on: account.name, options: options, words: await saying?(account)) { [weak self] line, title, cwd in
            try await self?.openTerminal(line, title: title, cwd: cwd, target: target)
        }
    }

    /// Runs a shell line in a new place of a terminal, and takes the user there.
    func openTerminal(_ command: String, title: String, cwd: String, target: LaunchTarget) async throws {
        handOff()
        switch target {
        case .cmux:
            let service = cmux()
            try await service.ensureRunning()
            try await service.newWorkspace(name: title, cwd: cwd, command: command, focus: true)
        case .terminal:
            let isOpen = await Task.detached(priority: .userInitiated) { TerminalFocus.launchInTerminal(command: command, cwd: cwd) }.value
            if !isOpen { throw GroveError.io("Couldn't open Terminal.app for the session.") }
        }
    }
}

/// What the button of a session says: "Go", "Resume", "Resume on Personal 12%"; "… and send" when
/// answers of the user go along (`sends`).
struct SessionPrimaryLabel: View {
    @ObservedObject var queues: SessionQueues
    let ref: SessionRef
    let size: CGFloat
    var sends = false

    var body: some View {
        let offer = ref.isLive ? nil : queues.offer(for: ref)
        HStack(spacing: 5) {
            Text(offer.map { sends ? $0.title + " and send" : $0.title } ?? "Go").fontWeight(.semibold).lineLimit(1).truncationMode(.middle)
            if let used = offer?.used {
                Text("\(used)%").fontWeight(.medium).opacity(0.65).monospacedDigit().fixedSize()
                    .accessibilityLabel("\(used)% used")
            }
        }
        .font(.system(size: size))
    }
}
