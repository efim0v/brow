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
    /// What Claude Code asks there before it opens the session.
    var question: String?

    /// `sending`: with the user's answers.
    func title(sending: Bool) -> String { sending ? title + " and send" : title }
    /// Under the pointer.
    func help(sending: Bool) -> String {
        (sending ? "Resume with your answers to its questions (↩)" : "Resume this session (↩), or choose how first (⌘↩)")
            + (question.map { ". Claude Code \($0)." } ?? "")
    }
}

extension SessionQueues {
    /// The account a closed session opens on now, by the limits as they were last read.
    func offer(for ref: SessionRef) -> ResumeOffer {
        let own = ResumeOffer(account: ref.accountName, title: "Resume")
        guard mover != nil, let state, let current = state.config.accounts.first(where: { $0.name == ref.accountName }) else { return own }
        let models = state.models(of: ref.sessionId)
        let folder = AccountQueue.toResume(own: current.configDir, queue: queues[ref.sessionId], offered: state.accounts.map(\.config.configDir),
                                           readings: readings(), models: models, blocked: folders(in: ref.cwd) { !$0.isAsked },
                                           asking: folders(in: ref.cwd, where: \.isAsked), now: now())
        guard let name = name(ofFolder: folder), name != ref.accountName, let account = state.workspacesAccount(named: name) else { return own }
        let standing = standing(of: account, for: ref.sessionId, runningAs: nil, folder: ref.cwd, models: models, opensTerminal: true)
        return ResumeOffer(account: name, title: "Resume on \(account.name)", used: standing.meter.map { Int($0.used.rounded()) },
                           question: AccountStanding.question(standing.asks))
    }

    /// The folders of the accounts with something in the way in `folder`.
    private func folders(in folder: String, where isMeant: (AccountReadiness.Obstacle) -> Bool) -> Set<String> {
        guard let state else { return [] }
        let found = obstacles[place(folder)] ?? [:]
        return Set(state.config.accounts.filter { found[$0.name].map(isMeant) ?? false }.flatMap(\.allConfigDirs))
    }

    func isBusy(_ session: String) -> Bool { reopening.contains(session) || moves[card(of: session)]?.isUnderWay == true }

    /// Opens a closed session as another account: its card shows the way as it does for one
    /// that runs. `opening`: the terminal it comes up in.
    func resume(_ ref: SessionRef, on account: String, options: ResumeOptions, saying: SessionMover.Saying?, opening: @escaping SessionMover.Opening) {
        guard !isBusy(ref.sessionId) else { return }
        let move = SessionMove(card: card(of: ref.sessionId), session: ref.sessionId, from: ref.accountName, to: account, title: ref.title,
                               cwd: ref.cwd, wasClosed: true, phase: .running(.checking))
        // The form may have changed the queue a moment ago: the engine reads it from the disk.
        let saved = pendingSave
        carryOut(move) { mover, target, accounts, news in
            await saved?.value
            return await mover.resume(move.session, cwd: move.cwd, on: target, accounts: accounts, options: options, saying: saying, opening: opening, news: news)
        }
    }

    /// Opens a closed session as itself, by the same engine. A click before it is up does
    /// nothing. Says what went wrong; nil: it is open.
    func reopen(_ ref: SessionRef, on account: AccountConfig, options: ResumeOptions, saying: SessionMover.Saying?,
                opening: @escaping SessionMover.Opening) async -> String? {
        guard let mover, let state, !isBusy(ref.sessionId) else { return nil }
        reopening.insert(ref.sessionId)
        defer { reopening.remove(ref.sessionId) }
        await pendingSave?.value
        switch await mover.resume(ref.sessionId, cwd: ref.cwd, on: called(account), accounts: state.config.accounts.map { called($0) }, options: options, saying: saying,
                                  opening: opening, news: { _ in }) {
        case .moved: return nil
        case .kept(let reason), .keptUnlessInNewTab(let reason), .returned(let reason, _), .lost(let reason): return reason
        }
    }
}

extension AppState {
    /// ↩ on a closed session: opens it where its button says, or as `account`. One that runs
    /// by now is gone to.
    /// `offered`: what the button said at the click. When it says something else by now, nothing
    /// is opened, and the next click decides. `sending`: the button has said that the user's
    /// answers to its questions go with it.
    func resume(_ ref: SessionRef, on account: AccountConfig? = nil, offered: ResumeOffer? = nil, sending: Bool = false) async {
        let skips = effectiveSkipPermissions(cwd: ref.cwd)
        if account == nil, queues.mover != nil {
            await queues.lookForObstacles(in: ref.cwd, skipsPermissions: skips)
            if let offered, queues.offer(for: ref).account != offered.account { return }
        }
        let name = account?.name ?? queues.offer(for: ref).account
        let chosen = config.accounts.first { $0.name == name }
        await resume(ref, with: LaunchRequest(sessionId: ref.sessionId, cwd: ref.cwd, title: ref.title, account: name,
                                              originAccount: ref.accountName,
                                              model: chosen.flatMap { effectiveModel(cwd: ref.cwd, account: $0) },
                                              effort: chosen.flatMap { effectiveEffort(cwd: ref.cwd, account: $0) },
                                              skipPermissions: skips), isChosen: false, sending: sending)
    }

    /// Under its own account the session itself is opened, under another a copy of it.
    /// `isChosen`: the user has picked the model, effort, permissions and queue of `request`.
    func resume(_ ref: SessionRef, with request: LaunchRequest, isChosen: Bool, sending: Bool = false) async {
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
        if isChosen { _ = queueLaunch(request) }
        let folder = harness, target = request.target
        let saying: SessionMover.Saying = { await SessionPageReader.answers(for: $0, openingOn: $1, folder: folder, sending: sending) }
        let options = ResumeOptions(model: request.model, effort: request.effort, skipsPermissions: request.skipPermissions, areChosen: isChosen)
        let opening: SessionMover.Opening = { [weak self] line, title, cwd in
            try await self?.openTerminal(line, title: title, cwd: cwd, target: target)
        }
        let isOwn = account.name == ref.accountName
        // Without its engine Brow still opens a session as itself: nothing has to be copied.
        guard let mover = queues.mover, await mover.isReady() || !isOwn else {
            guard isOwn else {
                actionError = "A session can't be opened as another account here."
                return
            }
            let queues = queues
            guard !queues.isBusy(ref.sessionId) else { return }
            queues.reopening.insert(ref.sessionId)
            let words = await saying(ref.sessionId, account)
            let hasStarted = await launchClaude(cwd: ref.cwd, title: request.title, account: account, resume: ref.sessionId, model: request.model,
                                                effort: request.effort, skipPermissions: request.skipPermissions,
                                                arguments: words.map { [$0.text] } ?? [], target: target)
            if hasStarted { await words?.started() }
            // Nobody waits here until it is up, as the engine does: until then a second click would open it twice.
            Task {
                if hasStarted { try? await Task.sleep(for: .seconds(10)) }
                queues.reopening.remove(ref.sessionId)
            }
            return
        }
        guard isOwn else { return queues.resume(ref, on: account.name, options: options, saying: saying, opening: opening) }
        if let problem = await queues.reopen(ref, on: account, options: options, saying: saying, opening: opening) { actionError = problem }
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
    /// With the user's answers.
    var sending = false

    var body: some View {
        let offer = ref.isLive ? nil : queues.offer(for: ref)
        HStack(spacing: 5) {
            Text(offer?.title(sending: sending) ?? "Go").fontWeight(.semibold).lineLimit(1).truncationMode(.middle)
            if let used = offer?.used {
                Text("\(used)%").fontWeight(.medium).opacity(0.65).monospacedDigit().fixedSize()
                    .accessibilityLabel("\(used)% used")
            }
        }
        .font(.system(size: size))
    }
}
