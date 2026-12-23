// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Darwin
import Foundation

/// Moves a running Claude Code session to another account: ends its process, copies the
/// conversation under the other account, and starts the copy in the same place in the
/// terminal. Claude Code itself makes the copy (`--fork-session`); nothing here writes a
/// transcript, a login or an account's settings.
///
/// The order is the point. Everything that can refuse is asked while the session still runs
/// (`plan`). Then the old process ends before the copy is made, so the copy has its last
/// word, and before the copy starts, so that one conversation never runs twice. Each step is
/// in the journal before it is taken, and a step that fails takes the session back to the
/// account it was under.
public struct SessionMover: Sendable {
    /// What a move needs from around it.
    public struct Setup: Sendable {
        public var folders: SessionFolders
        /// The `claude` to run.
        public var claude: String
        /// The tool sessions are started under (`SupervisorTool.install`).
        public var tool: URL
        public var home: String
        public var runner: any CommandRunning
        public var terminals: any TerminalTyping
        /// Where a process sits: its pid, and the surface its environment names.
        public var place: @Sendable (Int32, String?) throws -> TerminalPlace
        /// What a session under this account starts with besides its folder: the app's
        /// `BROWSER` for its logins.
        public var environment: @Sendable (AccountConfig) -> [String: String]
        /// The root of the transcript mirror, from which a copy nobody used is deleted too.
        public var canonicalDir: String

        public init(folders: SessionFolders, claude: String = ClaudeService.claudeExecutable(), tool: URL,
                    home: String = NSHomeDirectory(), runner: any CommandRunning = ProcessRunner(),
                    terminals: any TerminalTyping = TerminalApps(),
                    place: @escaping @Sendable (Int32, String?) throws -> TerminalPlace = { try TerminalPlace.of($0, surfaceHint: $1) },
                    environment: @escaping @Sendable (AccountConfig) -> [String: String] = { _ in [:] },
                    canonicalDir: String? = nil) {
            self.folders = folders
            self.claude = claude
            self.tool = tool
            self.home = home
            self.runner = runner
            self.terminals = terminals
            self.place = place
            self.environment = environment
            self.canonicalDir = canonicalDir ?? home + "/.claude"
        }
    }

    /// How long each step may take before it counts as failed.
    struct Patience {
        var end: TimeInterval = 10
        var hangup: TimeInterval = 7
        var prompt: TimeInterval = 10
        var seat: TimeInterval = 4
        var start: TimeInterval = 30
    }

    /// A move left behind longer ago than this is not taken up again: the user has seen the
    /// session gone, and has gone on somehow.
    static let recoverWithin: TimeInterval = 15 * 60

    let setup: Setup
    var patience = Patience()
    private var runs: SupervisorRuns { SupervisorRuns(folders: setup.folders) }
    private var journals: MoveJournals { MoveJournals(folders: setup.folders) }

    public init(_ setup: Setup) { self.setup = setup }

    // MARK: - Before

    /// A move that has been checked and not begun.
    public struct Plan: Sendable {
        public let session: RegisteredSession
        public let from: AccountConfig
        public let to: AccountConfig
        public let lineage: SessionLineage
        /// The session is started again where it is; false: in a new tab.
        public var staysInPlace: Bool { place != nil || run != nil }

        let process: ProcessIdentity
        let transcript: String
        let cwd: String
        let flags: ClaudeLaunchFlags
        let title: String
        let place: TerminalPlace?
        let run: SupervisorRuns.Run?
        /// The session's own variables that go along.
        let carried: [String: String]
        let hasCmuxHooks: Bool
        let asksAboutChrome: Bool
        /// Where a new tab opens when the session cannot stay.
        let app: TerminalPlace.App?
    }

    /// Checks everything a move of `session` to `target` depends on, without touching the
    /// session. Throws `MoveProblem` when it cannot be done, in words for the user.
    /// `newTab`: a session whose place Brow cannot type into opens in a new tab instead.
    public func plan(_ session: RegisteredSession, to target: AccountConfig, accounts: [AccountConfig],
                     newTab: Bool = false) async throws -> Plan {
        guard session.kind == nil || session.kind == "interactive" else { throw MoveProblem.notInTerminal }
        let from = accounts.first { $0.allConfigDirs.map(AccountQueue.key).contains(AccountQueue.key(session.configDir)) }
            ?? AccountConfig(name: (session.configDir as NSString).lastPathComponent, configDir: session.configDir)
        guard !target.allConfigDirs.map(AccountQueue.key).contains(AccountQueue.key(session.configDir)) else {
            throw MoveProblem.alreadyThere(target.name)
        }
        let all = Set((accounts.flatMap(\.allConfigDirs) + target.allConfigDirs + [session.configDir]).map(AccountQueue.key))
        guard all.flatMap({ SessionRegistry.sessions(configDir: $0) }).filter({ $0.sessionId == session.sessionId })
            .reduce(into: Set<Int32>(), { $0.insert($1.pid) }).count == 1,
              SessionRegistry.isLive(session), let process = ProcessIdentity(pid: session.pid) else {
            throw MoveProblem.notRunningOnce
        }
        guard session.pid != getpid(), !ProcessTable.ancestors(of: getpid()).contains(where: { $0.pid == session.pid }) else {
            throw MoveProblem.fromInside
        }
        // Stopped with Ctrl-Z it cannot end, and the shell is not waiting for it to.
        if let group = ProcessTable.kin(of: session.pid)?.group, let front = ProcessTable.foregroundGroup(of: session.pid),
           group != front { throw MoveProblem.suspended }

        var hasKey = false
        var hasCmuxHooks = false
        guard let arguments = ProcessTable.arguments(of: session.pid, keeping: { name in
            if Self.loginVariables.contains(name) { hasKey = true }
            if name == "CMUX_CLAUDE_PID" { hasCmuxHooks = true }
            return Self.goesAlong(name) || name == "CMUX_SURFACE_ID"
        }) else { throw MoveProblem.notRunningOnce }
        // `node …/cli.js --resume …`: the runtime's script is not a prompt.
        let own = arguments.argv.dropFirst(arguments.argv.dropFirst().first?.hasSuffix(".js") == true ? 2 : 1)
        let flags = ClaudeLaunchFlags(arguments: Array(own))
        guard !flags.isHeadless else { throw MoveProblem.notInTerminal }

        guard let transcript = transcript(of: session) else { throw MoveProblem.nothingSaid }
        let state = TranscriptState.read(path: transcript)
        guard state.credential.map({ $0 == "login" }) ?? !hasKey else { throw MoveProblem.notOnALogin }
        let lineage = SessionLineage.read(transcript: transcript) ?? SessionLineage(sessionId: session.sessionId, ancestors: [])
        let cwd = folder(of: session, transcript: transcript)

        let run = runs.supervising(session.pid)
        var place: TerminalPlace?
        var app: TerminalPlace.App?
        if run == nil {
            do {
                let found = try setup.place(session.pid, arguments.environment["CMUX_SURFACE_ID"])
                app = found.app
                if await setup.terminals.canReach(found) { place = found }
                else if !newTab { throw TerminalPlace.Obstacle.unknownTerminal(name: found.app.name) }
            } catch let obstacle as TerminalPlace.Obstacle {
                guard newTab else { throw MoveProblem.cannotStay(obstacle) }
            }
        }

        let readiness = AccountReadiness.of(configDir: target.configDir, folder: cwd,
                                            skipsPermissions: flags.skipsPermissions, home: setup.home)
        if let obstacle = readiness.obstacles.first { throw MoveProblem.notReady(target.name, obstacle) }
        let name = (cwd as NSString).lastPathComponent
        let plan = Plan(session: session, from: from, to: target, lineage: lineage, process: process,
                        transcript: transcript, cwd: cwd, flags: flags,
                        title: state.title ?? session.name.flatMap(TranscriptTail.oneLine) ?? name,
                        place: place, run: run, carried: arguments.environment.filter { $0.key != "CMUX_SURFACE_ID" },
                        hasCmuxHooks: hasCmuxHooks, asksAboutChrome: readiness.asksAboutChrome, app: app)
        async let login = signedIn(target)
        async let rehearsal = copy(plan, as: nil)
        guard try await login else { throw MoveProblem.signedOut(target.name) }
        if let failure = await rehearsal { throw MoveProblem.cannotCopy(failure) }
        return plan
    }

    /// Variables that sign Claude Code in past its folder. A session on one of them is not on
    /// an account Brow could change, and a copy must not pick one up.
    static let loginVariables: Set<String> = [
        "ANTHROPIC_API_KEY", "ANTHROPIC_AUTH_TOKEN", "CLAUDE_CODE_OAUTH_TOKEN", "CLAUDE_CODE_USE_BEDROCK",
        "CLAUDE_CODE_USE_VERTEX", "CLAUDE_CODE_USE_FOUNDRY",
    ]
    /// What a session sets for the processes under it, and says about itself.
    static let sessionVariables: Set<String> = [
        "CLAUDECODE", "CLAUDE_CODE_SESSION_ID", "CLAUDE_CODE_ENTRYPOINT", "CLAUDE_CODE_EXECPATH", "CLAUDE_CODE_SSE_PORT",
        "CLAUDE_CODE_CHILD_SESSION", "CLAUDE_CODE_PARENT_SESSION_ID", "CLAUDE_CODE_MESSAGING_SOCKET",
        "CLAUDE_CODE_REMOTE_SESSION_ID", "CLAUDE_CODE_TMPDIR",
    ]

    /// The user's own switches for this one session (`CLAUDE_CODE_MAX_OUTPUT_TOKENS=… claude`),
    /// which the shell it is started from does not have. Nothing that could be a secret.
    static func goesAlong(_ name: String) -> Bool {
        if name == "CMUX_CLAUDE_HOOK_CMUX_BIN" { return true }
        guard name.hasPrefix("CLAUDE_CODE_"), !loginVariables.contains(name), !sessionVariables.contains(name) else { return false }
        return !["_TOKEN", "_KEY", "_SECRET", "_PASSWORD", "_PASSPHRASE", "_HEADERS", "_CERT"].contains { name.hasSuffix($0) }
    }

    private func transcript(of session: RegisteredSession) -> String? {
        let projects = AccountQueue.key(session.configDir) + "/projects/"
        let file = "/" + session.sessionId + ".jsonl"
        let expected = projects + ClaudeService.mangle(session.cwd) + file
        if access(expected, R_OK) == 0 { return expected }
        // A session that has gone into a worktree keeps its transcript where it began.
        return ((try? FileManager.default.contentsOfDirectory(atPath: projects)) ?? [])
            .map { projects + $0 + file }.first { access($0, R_OK) == 0 }
    }

    /// The folder a session has to be started in to find its transcript: the one the
    /// transcript's own folder is named after.
    private func folder(of session: RegisteredSession, transcript: String) -> String {
        let name = ((transcript as NSString).deletingLastPathComponent as NSString).lastPathComponent
        let candidates: [String] = [session.cwd, TranscriptCwds.head(ofTranscriptAt: transcript)?.cwd,
                          ProcessTable.workingDirectory(of: session.pid)].compactMap { $0 }
        return candidates.first { ClaudeService.mangle($0) == name && access($0, X_OK) == 0 } ?? session.cwd
    }

    private func signedIn(_ account: AccountConfig) async throws -> Bool {
        let result = try await claude(["auth", "status"], as: account, cwd: setup.home, timeout: 20)
        let status = (try? JSONSerialization.jsonObject(with: Data(result.stdout.utf8))) as? [String: Any]
        return status?["loggedIn"] as? Bool == true
    }

    /// Has Claude Code copy the conversation to `id` under the plan's account; without an id
    /// it only goes through the motions and keeps nothing. No prompt is sent: `/rename` is
    /// answered without a model. nil: it worked. Otherwise what Claude Code said.
    private func copy(_ plan: Plan, as id: String?) async -> String? {
        var arguments = ["-p", "--resume", plan.transcript, "--fork-session", "--output-format", "json",
                         // None of the user's servers and hooks is needed for this, and each takes time.
                         "--strict-mcp-config", "--settings", #"{"disableAllHooks":true}"#]
        arguments += id.map { ["--session-id", $0] } ?? ["--no-session-persistence"]
        do {
            let result = try await claude(arguments + ["/rename " + plan.title], as: plan.to, cwd: plan.cwd, timeout: 60)
            if result.exitCode == 0 { return nil }
            let words = result.stderr.split(separator: "\n").last { !$0.hasPrefix("Warning:") }
            return words.map(String.init) ?? "claude ended with \(result.exitCode)"
        } catch {
            return String(describing: error)
        }
    }

    private func claude(_ arguments: [String], as account: AccountConfig, cwd: String,
                        timeout: TimeInterval) async throws -> ProcessResult {
        // This may itself run inside a session, or a shell with a key of its own.
        let unset = Self.loginVariables.union(Self.sessionVariables).union([ProcessArguments.configDirName]).sorted()
        let set = accountFolder(account).map { [ProcessArguments.configDirName + "=" + $0] } ?? []
        return try await setup.runner.run("/usr/bin/env", unset.flatMap { ["-u", $0] } + set + [setup.claude] + arguments,
                                          cwd: cwd, env: nil, timeout: timeout)
    }

    /// nil for the default account, whose login Claude Code finds only with the variable unset.
    private func accountFolder(_ account: AccountConfig) -> String? {
        let dir = AccountQueue.key(account.configDir)
        return isDefaultClaudeDir(dir, home: setup.home) ? nil : dir
    }

    // MARK: - The commands

    /// How `sessionId` is started under `account`, as the session was started before.
    private func command(_ plan: Plan, sessionId: String, as account: AccountConfig,
                         now: ClaudeLaunchFlags.Now) -> SupervisedCommand {
        var arguments = plan.flags.arguments(resuming: sessionId, now: now)
        if account.configDir == plan.to.configDir, plan.asksAboutChrome,
           !plan.flags.kept.contains(where: { $0 == "--chrome" || $0 == "--no-chrome" }) {
            // The account has not been asked yet, and the question would stand in the way.
            arguments.append("--no-chrome")
        }
        var set = plan.carried.merging(setup.environment(account)) { $1 }
        set[ProcessArguments.configDirName] = accountFolder(account)
        // The task list is kept under the id of the session that made it.
        set["CLAUDE_CODE_TASK_LIST_ID"] = plan.carried["CLAUDE_CODE_TASK_LIST_ID"] ?? plan.session.sessionId
        let unset = Self.loginVariables.union(Self.sessionVariables).union([ProcessArguments.configDirName]).sorted()
        var command = SupervisedCommand(executable: setup.claude, arguments: arguments, set: set, unset: unset, cwd: plan.cwd)
        if plan.hasCmuxHooks { command = Self.withCmuxHooks(command) }
        return command
    }

    /// cmux follows a session through hooks its own `claude` wrapper puts into `--settings`,
    /// which go along with the flags, and through a few variables, which do not. The wrapper
    /// itself takes one to two and a half seconds to start.
    static func withCmuxHooks(_ command: SupervisedCommand) -> SupervisedCommand {
        var command = command
        var launch = command.arguments
        if let index = launch.firstIndex(of: "--settings") { launch.removeSubrange(index..<min(index + 2, launch.count)) }
        let words = ([command.executable] + launch).map { $0 + "\0" }.joined()
        command.set["CMUX_AGENT_LAUNCH_KIND"] = "claude"
        command.set["CMUX_AGENT_LAUNCH_EXECUTABLE"] = command.executable
        command.set["CMUX_AGENT_LAUNCH_ARGV_B64"] = Data(words.utf8).base64EncodedString()
        command.set["CMUX_AGENT_LAUNCH_CWD"] = command.cwd
        // The hooks name the session's process, which only it knows before it starts.
        command.arguments = ["-c", #"export CMUX_CLAUDE_PID=$$; exec "$0" "$@""#, command.executable] + command.arguments
        command.executable = "/bin/sh"
        return command
    }

    /// The command with the session's next prompt, right behind the session's id.
    static func prompted(_ command: SupervisedCommand, _ prompt: String?) -> SupervisedCommand {
        guard let prompt, let index = command.arguments.firstIndex(of: "--resume"), index + 1 < command.arguments.count else { return command }
        var command = command
        command.arguments.insert(prompt, at: index + 2)
        return command
    }

    // MARK: - The move

    /// What the caller is told as a move goes on: the step just entered.
    public typealias Progress = @Sendable (MoveJournal.Step) -> Void

    /// Whether a session's work goes on by itself after the move.
    public enum Continuing: Sendable {
        /// When the session was in the middle of something.
        case ifWorking
        case always, never
    }

    /// Carries out `plan`. The result says how it ended: `.moved`, or `.returned` with the
    /// reason when the session is back under its old account. Throws only when the session
    /// was not ended, or is not running anywhere afterwards.
    public func move(_ plan: Plan, continuing: Continuing = .ifWorking,
                     progress: @escaping Progress = { _ in }) async throws -> MoveJournal {
        guard let lock = try journals.lock(plan.lineage.root) else { throw MoveProblem.alreadyMoving }
        defer { withExtendedLifetime(lock) {} }

        // The session as it is now, a moment after it was checked.
        guard let session = SessionRegistry.sessions(configDir: plan.session.configDir).first(where: { $0.pid == plan.session.pid }),
              session.sessionId == plan.session.sessionId, plan.process.isRunning else { throw MoveProblem.notRunningOnce }
        let before = TranscriptState.read(path: plan.transcript)
        // A turn that is over, with a command still running behind it, goes on when the session
        // is the one that started the command: its transcript says so, once it is complete.
        let works = Self.isWorking(session, turn: before.turn)
        let shells = Self.shells(under: session.pid)
        let goesOn = { (hasCommands: Bool) -> Bool in
            switch continuing {
            case .always: return true
            case .never: return false
            case .ifWorking: return works ?? hasCommands
            }
        }
        let wasWorking = goesOn(!shells.isEmpty)

        let newSession = UUID().uuidString.lowercased()
        let run = plan.run?.id ?? SupervisorRuns.newID()
        let started = Date().timeIntervalSince1970
        var journal = MoveJournal(
            id: UUID().uuidString.lowercased(), step: .planned, at: started, times: [MoveJournal.Step.planned.rawValue: started],
            mover: .current, root: plan.lineage.root, oldSession: session.sessionId, newSession: newSession, old: plan.process,
            from: AccountQueue.key(session.configDir), to: AccountQueue.key(plan.to.configDir), cwd: plan.cwd,
            transcript: plan.transcript, place: plan.place, run: run, wasWorking: wasWorking,
            original: command(plan, sessionId: session.sessionId, as: plan.from, now: before.now),
            copy: command(plan, sessionId: newSession, as: plan.to, now: before.now))
        try enter(.planned, &journal, progress)

        // From here on a supervisor whose session ends waits instead of ending with it, and
        // starts the original by itself if this process goes away.
        let message = "Moving this session to \(plan.to.name)…"
        try hold(run, message, fallback: Self.prompted(journal.original!, wasWorking ? ContinuePrompt(moved: false, transcript: plan.transcript).text : nil))
        try enter(.ending, &journal, progress)
        guard await end(plan.process) else {
            runs.clearHold(run)
            journal.problem = "The session did not end."
            try enter(.kept, &journal, progress)
            throw MoveProblem.didNotEnd
        }
        try enter(.ended, &journal, progress)

        // The transcript is complete now, and says what the flags of the start may not.
        let after = TranscriptState.read(path: plan.transcript)
        let commands = shells.isEmpty ? [] : TranscriptState.backgroundCommands(transcript: plan.transcript, running: shells)
        journal.original = command(plan, sessionId: session.sessionId, as: plan.from, now: after.now)
        journal.copy = command(plan, sessionId: newSession, as: plan.to, now: after.now)
        func prompt(moved: Bool) -> String? {
            goesOn(!commands.isEmpty)
                ? ContinuePrompt(moved: moved, transcript: plan.transcript, stoppedCommands: commands).text : nil
        }
        let original = Self.prompted(journal.original!, prompt(moved: false))
        let copied = Self.prompted(journal.copy!, prompt(moved: true))
        try? hold(run, message, fallback: original)

        async let seat = seat(run, in: plan.run == nil ? plan.place : nil, isSeated: plan.run != nil,
                              title: plan.title, cwd: plan.cwd, app: plan.app)
        let failure = await copy(plan, as: newSession)
        let isSeated = await seat
        guard isSeated else { throw try lose(&journal, "There was no terminal to start the session in.", progress) }
        if let failure {
            return try await goBack(&journal, original, because: "Claude Code did not copy the conversation: \(failure)", progress)
        }
        do {
            try enter(.copied, &journal, progress)
            takeAlong(journal)
            try enter(.starting, &journal, progress)
        } catch {
            return try await goBack(&journal, original, because: String(describing: error), progress)
        }
        if let failure = await start(copied, session: newSession, in: journal.to, run: run) {
            return try await goBack(&journal, original, because: failure, progress)
        }
        try finish(.moved, &journal, progress)
        try? AccountQueueStore(folders: setup.folders).touch(plan.lineage)
        return journal
    }

    /// Starts the original again where the copy was to run.
    private func goBack(_ journal: inout MoveJournal, _ original: SupervisedCommand, because reason: String,
                        _ progress: Progress) async throws -> MoveJournal {
        journal.problem = reason
        try? enter(.returning, &journal, progress)
        // The copy may be up and stuck: it goes first. It is this move's own, by its run.
        if let copy = runs.run(journal.run)?.child, copy != journal.old { _ = await end(copy) }
        if let failure = await start(original, session: journal.oldSession, in: journal.from, run: journal.run) {
            throw try lose(&journal, "\(reason) Then the session did not start again: \(failure)", progress)
        }
        discardCopy(journal)
        try finish(.returned, &journal, progress)
        return journal
    }

    /// Deletes the copy of a move that did not happen, unless something was said in it. The
    /// original is still there, and two of one conversation would only confuse. The mirror's
    /// link goes too, or the mirror would bring the copy back.
    private func discardCopy(_ journal: MoveJournal) {
        let path = copyPath(journal)
        if let said = TranscriptTail.preview(path: path)?.at, let copied = journal.times[MoveJournal.Step.copied.rawValue],
           said.timeIntervalSince1970 > copied { return }
        try? TranscriptMirror().purge(sessionId: journal.newSession, accounts: [MirrorAccount(key: accountKey(journal.to), configDir: journal.to)],
                                      canonicalDir: setup.canonicalDir)
        try? FileManager.default.removeItem(atPath: String(path.dropLast(".jsonl".count)))
    }

    // MARK: - After a crash

    /// Settles every move whose mover is gone: at the start of Brow, and before a new move.
    /// Returns the journals it settled, each at one of the four ends.
    public func recover(now: Date = Date()) async -> [MoveJournal] {
        var settled: [MoveJournal] = []
        for journal in journals.all(now: now) where !journal.step.isOver && !journal.mover.isRunning {
            guard let lock = try? journals.lock(journal.root) else { continue }
            defer { withExtendedLifetime(lock) {} }
            var journal = journal
            if (try? await settle(&journal, now: now)) != nil { settled.append(journal) }
        }
        return settled
    }

    private func settle(_ journal: inout MoveJournal, now: Date) async throws {
        let quiet: Progress = { _ in }
        journal.isRecovered = true
        // Asked to end or not, it is still there: give it the time an end takes.
        if journal.old.isRunning {
            let old = journal.old
            guard journal.step == .ending, await wait(patience.end, for: { !old.isRunning }) else {
                return try finish(.kept, &journal, quiet)
            }
        }
        // A supervisor without its mover starts the original again by itself, in a moment.
        let (id, from, to, oldSession, newSession) = (journal.run, journal.from, journal.to, journal.oldSession, journal.newSession)
        if runs.run(id)?.supervisor.isRunning == true {
            _ = await wait(patience.start, every: 50_000_000) {
                Self.isOpen(oldSession, in: from) || Self.isOpen(newSession, in: to) || runs.run(id)?.supervisor.isRunning != true
            }
        }
        if Self.isOpen(newSession, in: to) { return try finish(.moved, &journal, quiet) }
        // By this supervisor, or by the user in the meantime.
        if Self.isOpen(oldSession, in: from) {
            discardCopy(journal)
            journal.problem = journal.problem ?? "Brow was closed in the middle of the move."
            return try finish(.returned, &journal, quiet)
        }
        // Nothing runs. Go on to the end where the copy is whole, back otherwise; but only in
        // the shell the session has left, and only while its user may still be waiting for it.
        let isRecent = now.timeIntervalSince1970 - journal.at < Self.recoverWithin
        let hasCopy = [.copied, .starting].contains(journal.step) && access(copyPath(journal), R_OK) == 0
        if isRecent, let place = journal.place, place.isAtPrompt, let original = journal.original, let copy = journal.copy {
            let (wasWorking, transcript) = (journal.wasWorking, journal.transcript)
            let prompt = { (moved: Bool) in wasWorking ? ContinuePrompt(moved: moved, transcript: transcript).text : nil }
            let back = Self.prompted(original, prompt(false))
            try hold(journal.run, "Starting this session again…", fallback: back)
            if await seat(journal.run, in: place, isSeated: false, title: "", cwd: journal.cwd, app: nil, inNewTab: false) {
                if hasCopy, await start(Self.prompted(copy, prompt(true)), session: newSession, in: to, run: id) == nil {
                    return try finish(.moved, &journal, quiet)
                }
                let reason = "Brow was closed in the middle of the move."
                _ = try? await goBack(&journal, back, because: reason, quiet)
                if journal.step.isOver { return }
            }
        }
        journal.problem = "Brow was closed in the middle of the move."
        try finish(.lost, &journal, quiet)
    }

    /// true: in the middle of something, false: waiting for its user, nil: its turn is over and
    /// a command still runs in the background.
    static func isWorking(_ session: RegisteredSession, turn: SessionPreview.Turn) -> Bool? {
        switch session.status {
        case .busy: return true
        case .shell: return nil
        // Stopped by an error of the service, a limit most of all: the work was not finished.
        case .idle: return turn == .failed
        case .waiting:
            // A question in the middle of the work. A dialog the user has opened is not one.
            if session.waitingFor != "dialog open" { return true }
            return turn == .working || turn == .tool
        case nil: return turn == .working || turn == .tool || turn == .failed
        }
    }

    /// The command lines of the shells directly under `pid`: what its Bash tool runs now.
    private static func shells(under pid: pid_t) -> [String] {
        ProcessTable.userProcesses().filter { $0.ppid == pid && TerminalPlace.shells.contains($0.name) }
            .compactMap { ProcessTable.arguments(of: $0.pid, keeping: { _ in false })?.argv }
            .filter { $0.count > 2 && $0[1] == "-c" }.map { $0[2] }
    }

    private func hold(_ run: String, _ message: String, fallback: SupervisedCommand) throws {
        try runs.setHold(SupervisorRuns.Hold(message: message, fallback: fallback), for: run)
    }

    private func enter(_ step: MoveJournal.Step, _ journal: inout MoveJournal, _ progress: Progress) throws {
        journal.step = step
        journal.at = Date().timeIntervalSince1970
        journal.times[step.rawValue] = journal.at
        try journals.write(journal)
        progress(step)
    }

    private func finish(_ step: MoveJournal.Step, _ journal: inout MoveJournal, _ progress: Progress) throws {
        journal.original = nil
        journal.copy = nil
        runs.clearHold(journal.run)
        try enter(step, &journal, progress)
    }

    private func lose(_ journal: inout MoveJournal, _ reason: String, _ progress: Progress) throws -> MoveProblem {
        let how = resume(journal)
        journal.problem = reason
        try finish(.lost, &journal, progress)
        return .lost(reason, resume: how)
    }

    /// The line that opens a lost session by hand.
    public func resume(_ journal: MoveJournal) -> String {
        let folder = accountFolder(AccountConfig(name: "", configDir: journal.from))
        return "cd \(shellQuote(journal.cwd)) && "
            + (folder.map { "CLAUDE_CONFIG_DIR=\(shellQuote($0)) " } ?? "") + "claude --resume \(journal.oldSession)"
    }

    /// Ends the process that was recorded, and no other. Its record goes away before it does,
    /// so it is the process that is waited for.
    private func end(_ process: ProcessIdentity) async -> Bool {
        for (signal, patience) in [(SIGTERM, patience.end), (SIGHUP, patience.hangup), (SIGKILL, 2)] {
            guard process.isRunning else { return true }
            guard kill(process.pid, signal) == 0 || errno == ESRCH else { return false }
            if await wait(patience, for: { !process.isRunning }) { return true }
        }
        return false
    }

    private func wait(_ limit: TimeInterval, every step: UInt64 = 10_000_000, for condition: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(limit)
        while !condition() {
            guard Date() < deadline else { return false }
            try? await Task.sleep(nanoseconds: step)
        }
        return true
    }

    /// Sees to it that a supervisor for `run` is up: the one the session ran under, or one
    /// typed into the shell the session has left, or, failing that, one in a new tab.
    private func seat(_ run: String, in place: TerminalPlace?, isSeated: Bool, title: String, cwd: String,
                      app: TerminalPlace.App?, inNewTab: Bool = true) async -> Bool {
        func isUp() -> Bool { runs.run(run)?.supervisor.isRunning == true }
        if isSeated { return isUp() }
        let line = "\(shellQuote(setup.tool.path)) run \(run)"
        if let place {
            // Twice: a shell that swallowed the line is at its prompt again, and one that took it is not.
            for _ in 0..<2 {
                guard await wait(patience.prompt, for: { place.isAtPrompt }) else { break }
                do { try await setup.terminals.type(" " + line, in: place) } catch { break }
                if await wait(patience.seat, for: isUp) { return true }
            }
            if isUp() { return true }
        }
        guard inNewTab else { return false }
        do { try await setup.terminals.openTab(running: line, title: title, cwd: cwd, app: app) } catch { return false }
        return await wait(patience.prompt, for: isUp)
    }

    /// What Claude Code keeps beside a transcript and does not copy: without its subagents and
    /// workflows a conversation cannot take them up again.
    private func takeAlong(_ journal: MoveJournal) {
        let fm = FileManager.default
        let source = String(journal.transcript.dropLast(".jsonl".count))
        guard access(copyPath(journal), F_OK) == 0 else { return }
        let target = String(copyPath(journal).dropLast(".jsonl".count))
        for name in ["subagents", "workflows"] where fm.fileExists(atPath: "\(source)/\(name)") {
            guard !fm.fileExists(atPath: "\(target)/\(name)") else { continue }
            try? fm.createDirectory(atPath: target, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try? fm.copyItem(atPath: "\(source)/\(name)", toPath: "\(target)/\(name)")      // a clone on APFS
        }
        // Accounts that share one store have the task list already.
        if let list = journal.copy?.set["CLAUDE_CODE_TASK_LIST_ID"], !list.contains("/") {
            let (mine, theirs) = ("\(journal.from)/tasks/\(list)", "\(journal.to)/tasks/\(list)")
            if fm.fileExists(atPath: mine), !fm.fileExists(atPath: theirs) {
                try? fm.createDirectory(atPath: "\(journal.to)/tasks", withIntermediateDirectories: true)
                try? fm.copyItem(atPath: mine, toPath: theirs)
            }
        }
    }

    /// Where Claude Code puts the copy: in the folder named after the one it was made in.
    private func copyPath(_ journal: MoveJournal) -> String {
        "\(journal.to)/projects/\(ClaudeService.mangle(journal.cwd))/\(journal.newSession).jsonl"
    }

    /// The session has its conversation open. Its record alone does not say so: Claude Code
    /// writes one before it has looked for the conversation, takes it back when there is none,
    /// and adds a status once it is through with everything it asks before a session. A
    /// version that writes no status is believed once it has lasted.
    static func isOpen(_ session: String, in configDir: String, now: Date = Date()) -> Bool {
        SessionRegistry.sessions(configDir: configDir).contains { record in
            record.sessionId == session
                && (record.status != nil || record.startedAt.map { now.timeIntervalSince($0) > 3 } ?? false)
        }
    }

    /// Has the supervisor of `run` start `command`, and waits until `session` is open. nil: it
    /// is. Otherwise what went wrong.
    private func start(_ command: SupervisedCommand, session: String, in configDir: String, run: String) async -> String? {
        let starts = runs.run(run)?.starts ?? 0
        do { try runs.setNext(command, for: run) } catch { return String(describing: error) }
        var failure: String?
        let isUp = await wait(patience.start, every: 20_000_000) {
            if Self.isOpen(session, in: configDir) { return true }
            guard let state = runs.run(run), state.supervisor.isRunning else {
                failure = "The terminal was closed."
                return true
            }
            if state.starts > starts, state.child == nil, let code = state.lastExit {
                failure = "Claude Code ended at once (\(code))."
                return true
            }
            return false
        }
        if let failure { return failure }
        return isUp ? nil : "Claude Code did not open the conversation in \(Int(patience.start)) seconds."
    }
}

/// Why a session is not moved, or not any more running, in words for the user.
public enum MoveProblem: Error, Sendable, Equatable, CustomStringConvertible {
    case notInTerminal
    case notRunningOnce
    case fromInside
    case suspended
    case alreadyThere(String)
    case alreadyMoving
    case nothingSaid
    case notOnALogin
    case signedOut(String)
    case notReady(String, AccountReadiness.Obstacle)
    case cannotStay(TerminalPlace.Obstacle)
    case cannotCopy(String)
    case didNotEnd
    /// Ended, and not running anywhere. `resume` opens it by hand.
    case lost(String, resume: String)

    public var description: String {
        switch self {
        case .notInTerminal:
            return "Only a session in a terminal can be moved. This one runs in the background or in another app."
        case .notRunningOnce:
            return "This session is not running, or is open twice. Close all but one and try again."
        case .fromInside:
            return "A session cannot move itself. Run this in another terminal."
        case .suspended:
            return "This session is suspended. Bring it back with fg and try again."
        case .alreadyThere(let account):
            return "This session already runs as \(account)."
        case .alreadyMoving:
            return "This session is being moved already."
        case .nothingSaid:
            return "There is no conversation to move yet."
        case .notOnALogin:
            return "This session runs on an API key or a cloud provider, not on an account."
        case .signedOut(let account):
            return "\(account) is signed out. Sign in and try again."
        case .notReady(let account, .neverOpened):
            return "Claude Code has not been opened as \(account) yet. Open it once as \(account) and try again."
        case .notReady(let account, .untrusted(let folder)):
            if folder == NSHomeDirectory() {
                return "Claude Code asks about the home folder at every start, so a session there cannot be moved."
            }
            return "Open \((folder as NSString).abbreviatingWithTildeInPath) once as \(account):"
                + " Claude Code has to be told there that you trust the folder."
        case .notReady(let account, .bypassNotAccepted):
            return "Start Claude Code once as \(account) with --dangerously-skip-permissions and accept its warning."
        case .cannotStay(let obstacle):
            return "This session cannot be started again in place. \(obstacle.sentence) It can open in a new tab."
        case .cannotCopy(let words):
            return "Claude Code cannot copy this conversation: \(words)"
        case .didNotEnd:
            return "The session did not end, so it was not moved."
        case .lost(let reason, let resume):
            return "\(reason) To open it: \(resume)"
        }
    }
}
