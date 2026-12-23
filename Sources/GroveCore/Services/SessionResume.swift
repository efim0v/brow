// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Foundation

/// A session that is not running, as it lies on disk.
public struct ClosedSession: Sendable, Equatable {
    public let id: String
    /// The folder it is started in.
    public let cwd: String
    /// The config folder of the account it belongs to.
    public let configDir: String
    public let transcript: String

    public init(id: String, cwd: String, configDir: String, transcript: String) {
        self.id = id
        self.cwd = cwd
        self.configDir = configDir
        self.transcript = transcript
    }
}

/// What a closed session is started with. It has no process to read its flags from: its
/// transcript says which effort and permission mode it had last, and Claude Code itself keeps
/// its model.
public struct ResumeOptions: Sendable, Equatable {
    public var model: String?
    public var effort: String?
    public var skipsPermissions: Bool
    /// The user has picked them for this start, and they win over what the session had last;
    /// otherwise they only fill in what its transcript does not say.
    public var areChosen: Bool

    public init(model: String? = nil, effort: String? = nil, skipsPermissions: Bool = false, areChosen: Bool = false) {
        self.model = model
        self.effort = effort
        self.skipsPermissions = skipsPermissions
        self.areChosen = areChosen
    }

    /// The flags, and how the session stands besides. `notes`: the folder of the project's notes
    /// it goes on with, when that is not its account's own.
    func applied(to last: ClaudeLaunchFlags.Now, notes: String? = nil) -> (flags: ClaudeLaunchFlags, now: ClaudeLaunchFlags.Now) {
        var arguments = effort.map { ["--effort", $0] } ?? []
        if let notes, let own = try? LaunchSettings.arguments(["autoMemoryDirectory": notes]) { arguments += own }
        var now = last
        if areChosen {
            if let model { arguments += ["--model", model] }
            now.model = nil
            if effort != nil { now.effort = nil }
            // Switched off in the form: the account's own mode, then.
            if !skipsPermissions, now.permissionMode == ClaudeLaunchFlags.bypass { now.permissionMode = nil }
        }
        if skipsPermissions {
            arguments.append("--dangerously-skip-permissions")
            now.permissionMode = nil
        }
        return (ClaudeLaunchFlags(arguments: arguments), now)
    }
}

/// What a session is started with, in place of the user's first words.
public struct StartWords: Sendable {
    public let text: String
    /// To be called once the session is on its way with them, and not when the start failed.
    public let started: @Sendable () async -> Void

    public init(text: String, started: @escaping @Sendable () async -> Void) {
        self.text = text
        self.started = started
    }
}

/// Opening a closed session, under its own account or as a copy under another: a move
/// (`SessionMover`) without a process to end. The same checks, the same copy made by Claude Code,
/// the same things taken along. When any of it fails the session is as it was, closed and whole.
extension SessionMover {
    /// Opens a new place in a terminal and runs a shell line there: how depends on who asks.
    public typealias Opening = @Sendable (_ line: String, _ title: String, _ cwd: String) async throws -> Void
    /// What a session is told as it opens, nil for nothing. Asked for once nothing is known to
    /// be in the way.
    public typealias Saying = @Sendable (_ session: String, _ account: AccountConfig) async -> StartWords?

    /// A start that has been checked and not begun.
    public struct ResumePlan: Sendable {
        let move: Plan
        let now: ClaudeLaunchFlags.Now
        /// All there are: accounts can share a transcript, so any of them may run it.
        let accounts: [AccountConfig]
        /// Claude Code has a question for the user first. The terminal is new and in front of
        /// them, so it is answered there.
        let asks: Bool
        /// As far as its transcript says it is on a login of the account, not on a key of the shell's.
        let isOnALogin: Bool
        /// What its user has to know before, in words.
        public var losses: [String] { move.losses }
        /// It opens under its own account, as itself.
        public var isOwn: Bool { AccountQueue.key(move.from.configDir) == AccountQueue.key(move.to.configDir) }
    }

    /// The closed session `id` as it lies on disk; or the copy Brow has made of it, as long as
    /// nothing was said in the old one since. nil: its transcript is not there.
    public func closedSession(_ id: String, cwd: String? = nil, accounts: [AccountConfig]) throws -> ClosedSession? {
        let claude = ClaudeService()
        let moved = try setup.store.conversations(), moves = moved.moves
        // Without it a copy passes for a program's session.
        claude.conversations = { moved }
        var found = claude.session(id: id, cwd: cwd, accounts: accounts)
        var seen: Set<String> = [id]
        // Also one nobody has opened yet, left behind by a move that was cut off.
        while let last = found, let move = moves[last.id], last.lastActivity <= move.at, seen.insert(move.to).inserted,
              let copy = claude.session(id: move.to, cwd: last.cwd, accounts: accounts) { found = copy }
        return found.flatMap { closed($0, accounts: accounts) }
    }

    private func closed(_ session: ClaudeSession, accounts: [AccountConfig]) -> ClosedSession? {
        guard let transcript = session.transcriptPath else { return nil }
        // Several accounts may share the folder: the one it belongs to reaches it as well.
        let suffix = "/projects/" + transcript.split(separator: "/").suffix(2).joined(separator: "/")
        let dirs = (accounts.first { $0.name == session.accountName }?.allConfigDirs ?? []).map(AccountQueue.key)
        guard let dir = dirs.first(where: { access($0 + suffix, R_OK) == 0 }) else { return nil }
        return ClosedSession(id: session.id, cwd: session.cwd, configDir: dir, transcript: dir + suffix)
    }

    /// The project's notes of a conversation that moves have brought to the account it is closed
    /// under: those of the account it began under, which it has read and written since. While it ran
    /// its settings named them; now only the recorded moves lead there. nil: its account's own are
    /// right, because it has some or because there are none elsewhere.
    private func notes(of session: ClosedSession, in folder: String, accounts: [AccountConfig]) throws -> String? {
        let root = try setup.store.conversations().root(of: session.id)
        guard root != session.id, let first = ClaudeService().session(id: root, cwd: folder, accounts: accounts),
              let home = closed(first, accounts: accounts)?.configDir else { return nil }
        func memory(_ configDir: String) -> String {
            SessionSettings(configDir: configDir, folder: folder, given: .init(arguments: [], folder: folder)).memory
        }
        func hasNotes(_ configDir: String) -> Bool {
            (try? FileManager.default.contentsOfDirectory(atPath: memory(configDir)))?.contains { $0.hasSuffix(".md") } ?? false
        }
        return hasNotes(home) && !hasNotes(session.configDir) ? memory(home) : nil
    }

    /// Checks everything opening `session` as `target` depends on, without touching it. Throws
    /// `MoveProblem` when it cannot be done, in words for the user.
    public func plan(resuming session: ClosedSession, as target: AccountConfig, accounts: [AccountConfig],
                     options: ResumeOptions = ResumeOptions()) async throws -> ResumePlan {
        let accounts = accounts + [target]
        guard !Self.isRunning(session.id, in: accounts) else { throw MoveProblem.isRunning }
        guard access(session.transcript, R_OK) == 0 else { throw MoveProblem.nothingToOpen }
        let state = TranscriptState.read(path: session.transcript)
        let isOwn = target.allConfigDirs.map(AccountQueue.key).contains(AccountQueue.key(session.configDir))
        guard isOwn || state.credential ?? "login" == "login" else { throw MoveProblem.notOnALogin }
        // The folder its transcript's own is named after, or Claude Code does not find it.
        let name = ((session.transcript as NSString).deletingLastPathComponent as NSString).lastPathComponent
        let cwd = [session.cwd, TranscriptCwds.head(ofTranscriptAt: session.transcript)?.cwd].compactMap { $0 }
            .first { ClaudeService.mangle($0) == name } ?? session.cwd
        guard access(cwd, X_OK) == 0 else { throw MoveProblem.folderGone(cwd) }

        let (flags, now) = options.applied(to: state.now, notes: try notes(of: session, in: cwd, accounts: accounts))
        let readiness = AccountReadiness.of(configDir: target.configDir, folder: cwd, skipsPermissions: flags.needsBypass(now: now),
                                            previous: isOwn ? nil : session.configDir, home: setup.home)
        let moved = try setup.store.conversations()
        let from = accounts.first { $0.allConfigDirs.map(AccountQueue.key).contains(AccountQueue.key(session.configDir)) }
            ?? AccountConfig(name: (session.configDir as NSString).lastPathComponent, configDir: session.configDir)
        // The very folder it is in: an account can have more than one.
        let target = isOwn ? AccountConfig(name: target.name, configDir: session.configDir) : target
        // Under its own account whatever stands in the way is the user's to see there.
        if !isOwn, let obstacle = readiness.obstacles.first(where: { !$0.isAsked }) { throw MoveProblem.notReady(target.name, obstacle) }
        let record = RegisteredSession(pid: 0, sessionId: session.id, cwd: session.cwd, status: nil, configDir: session.configDir)
        var plan = Plan(session: record, from: isOwn ? target : from, to: target, root: moved.root(of: session.id), process: .nobody,
                        transcript: session.transcript, cwd: cwd, flags: flags,
                        title: state.title ?? (cwd as NSString).lastPathComponent, place: nil, run: nil, carried: [:],
                        hasCmuxHooks: false, asksAboutChrome: readiness.asksAboutChrome,
                        isQueued: queues.queue(for: session.id) != nil, app: nil)
        if !isOwn {
            let checked = plan
            async let login = signedIn(target)
            async let rehearsal = copy(checked, as: nil)
            async let alarm = trial.alarm()
            guard try await login else { throw MoveProblem.signedOut(target.name) }
            if let failure = await rehearsal { throw MoveProblem.cannotCopy(failure) }
            if let alarm = await alarm { plan.losses.insert(alarm, at: 0) }
        }
        return ResumePlan(move: plan, now: now, accounts: accounts,
                          asks: !readiness.obstacles.isEmpty || !readiness.questions.isEmpty, isOnALogin: state.credential == "login")
    }

    /// Carries out `resumed`: copies the conversation to its account and opens the copy where
    /// `opening` says. The journal says how it ended: `.moved`, or `.kept` with the reason, and
    /// then the session is closed as before and there is no copy.
    ///
    /// `continuing`: unlike a session that was moved while it ran, this one waits for its user
    /// unless told otherwise. Somebody may only want to read it.
    public func resume(_ resumed: ResumePlan, continuing: Continuing = .never, saying: Saying? = nil, opening: Opening,
                       progress: @escaping Progress = { _ in }) async throws -> MoveJournal {
        let plan = resumed.move
        precondition(!resumed.isOwn, "a copy beside the original is a branch")
        guard let lock = try journals.lock(plan.root) else { throw MoveProblem.alreadyOpening }
        defer { withExtendedLifetime(lock) {} }
        let old = plan.session.sessionId
        guard !Self.isRunning(old, in: resumed.accounts) else { throw MoveProblem.isRunning }

        let newSession = UUID().uuidString.lowercased()
        let run = SupervisorRuns.newID()
        let started = Date().timeIntervalSince1970
        let goesOn: Bool
        switch continuing {
        case .always: goesOn = true
        case .never: goesOn = false
        case .ifWorking: goesOn = [.working, .tool, .failed].contains(TranscriptState.read(path: plan.transcript).turn)
        }
        var journal = MoveJournal(
            id: UUID().uuidString.lowercased(), step: .planned, at: started, times: [:], mover: .current, root: plan.root,
            oldSession: old, newSession: newSession, old: .nobody, from: AccountQueue.key(plan.session.configDir),
            to: AccountQueue.key(plan.to.configDir), cwd: plan.cwd, transcript: plan.transcript, place: nil, run: run, wasWorking: goesOn,
            original: nil, copy: command(plan, sessionId: newSession, as: plan.to, run: run, now: resumed.now))
        let own = placeInAccount(journal)
        journal.lent = access(own, F_OK) == 0 ? nil : own
        try enter(.planned, &journal, progress)

        let failure = await copy(plan, from: lend(journal), as: newSession)
        takeBack(&journal)
        if let failure {
            await giveUp(&journal, because: "Claude Code did not copy the conversation: \(failure)", progress)
            return journal
        }
        // The copy takes a while, and somebody may have opened the old one by hand meanwhile.
        guard !Self.isRunning(old, in: resumed.accounts) else {
            await giveUp(&journal, because: MoveProblem.isRunning.description, progress)
            return journal
        }
        do {
            try enter(.copied, &journal, progress)
            takeAlong(&journal)
            try record(journal)
            try enter(.starting, &journal, progress)
        } catch {
            await giveUp(&journal, because: String(describing: error), progress)
            return journal
        }
        // What was under way when it was closed, its last day's: which of its processes that was
        // nobody knows any more.
        var stopped = ContinuePrompt(moved: true, work: OpenWork.read(transcript: plan.transcript, since: lastWord(plan).addingTimeInterval(-24 * 3600)))
        look(at: &journal, telling: &stopped)
        if goesOn, stopped.work.hasWait { forgetWaits(journal) }
        if let failure = await open(journal.copy!, session: newSession, in: journal.to, resumed, run: run, prompt: goesOn ? stopped.text : nil, saying, opening) {
            await giveUp(&journal, because: failure, progress)
        } else {
            finish(.moved, &journal, progress)
        }
        return journal
    }

    /// Opens the session again as it is, under its own account. nil: it is open. Otherwise why
    /// it is not, in a sentence.
    public func reopen(_ resumed: ResumePlan, saying: Saying? = nil, opening: Opening) async -> String? {
        let plan = resumed.move, session = plan.session.sessionId
        let lock: FileLock
        do {
            guard let held = try journals.lock(plan.root) else { return MoveProblem.alreadyOpening.description }
            lock = held
        } catch { return String(describing: error) }
        // Until its record says that it runs: another start looks at nothing else.
        defer { withExtendedLifetime(lock) {} }
        guard !Self.isRunning(session, in: resumed.accounts) else { return MoveProblem.isRunning.description }
        let run = SupervisorRuns.newID()
        var command = command(plan, sessionId: session, as: plan.to, run: run, now: resumed.now)
        // It may be the shell's own key it ran on.
        if !resumed.isOnALogin { command.unset.removeAll { Self.loginVariables.contains($0) } }
        let failure = await open(command, session: session, in: AccountQueue.key(plan.session.configDir), resumed, run: run, prompt: nil, saying, opening)
        runs.clearHold(run)
        if runs.run(run) == nil { runs.forget(run) }
        return failure
    }

    /// A new place in a terminal with `command` in it under a supervisor. nil: the session is open.
    private func open(_ command: SupervisedCommand, session: String, in configDir: String, _ resumed: ResumePlan, run: String, prompt: String?,
                      _ saying: Saying?, _ opening: Opening) async -> String? {
        let plan = resumed.move
        do {
            // The supervisor waits for the command, and has it even if this process goes away.
            try hold(run, "Opening this session on \(plan.to.name)…", fallback: command)
            try await opening("\(shellQuote(setup.tool.path)) run \(run)", plan.title, plan.cwd)
        } catch {
            return (error as? LocalizedError)?.errorDescription ?? String(describing: error)
        }
        guard await wait(patience.start, for: { runs.run(run)?.supervisor.isRunning == true }) else {
            return "There was no terminal to start the session in."
        }
        // A terminal takes its time too.
        guard !Self.isRunning(plan.session.sessionId, in: resumed.accounts) else { return MoveProblem.isRunning.description }
        let words = await saying?(session, plan.to)
        let told = [prompt, words?.text].compactMap { $0 }
        var failure = await start(Self.prompted(command, told.isEmpty ? nil : told.joined(separator: "\n\n")), session: session, in: configDir, run: run,
                                  within: resumed.asks ? patience.answer : nil)
        // Slow, or at a question of its own: it is up, and in front of its user.
        if resumed.isOwn, failure != nil, runs.run(run)?.child?.isRunning == true { failure = nil }
        if failure == nil { await words?.started() }
        return failure != nil && resumed.asks ? "Claude Code asked something in the terminal first, and was closed there." : failure
    }

    /// The end of a start that did not work out: whatever has come up goes, and the copy with it.
    func giveUp(_ journal: inout MoveJournal, because reason: String, _ progress: Progress) async {
        journal.problem = reason
        // This start's own, by its run.
        if let copy = runs.run(journal.run)?.child { _ = await end(copy, writing: copyPath(journal)) }
        unrecord(journal)
        discardCopy(journal)
        finish(.kept, &journal, progress)
    }

    private func lastWord(_ plan: Plan) -> Date {
        TranscriptTail.preview(path: plan.transcript)?.at ?? FileStat(plan.transcript)?.mtime ?? Date()
    }

    /// Whether any of these accounts runs the session now, by the records of what runs.
    static func isRunning(_ session: String, in accounts: [AccountConfig]) -> Bool {
        Set(accounts.flatMap(\.allConfigDirs).map(AccountQueue.key)).contains { dir in
            SessionRegistry.sessions(configDir: dir).contains { $0.sessionId == session }
        }
    }
}
