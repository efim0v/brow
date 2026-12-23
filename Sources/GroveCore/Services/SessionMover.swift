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
        /// Where a move is written down for good: the session's questions, its place in the lists
        /// and its queue follow what stands there.
        public var store: HarnessStore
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

        public init(folders: SessionFolders, store: HarnessStore, claude: String = ClaudeService.claudeExecutable(), tool: URL,
                    home: String = NSHomeDirectory(), runner: any CommandRunning = ProcessRunner(),
                    terminals: any TerminalTyping = TerminalApps(),
                    place: @escaping @Sendable (Int32, String?) throws -> TerminalPlace = { try TerminalPlace.of($0, surfaceHint: $1) },
                    environment: @escaping @Sendable (AccountConfig) -> [String: String] = { _ in [:] },
                    canonicalDir: String? = nil) {
            self.folders = folders
            self.store = store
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
        /// How long a transcript has to stand still before its session is killed.
        var still: TimeInterval = 2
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
    private var queues: AccountQueueStore { AccountQueueStore(folders: setup.folders) }

    public init(_ setup: Setup) { self.setup = setup }

    // MARK: - Before

    /// A move that has been checked and not begun.
    public struct Plan: Sendable {
        public let session: RegisteredSession
        public let from: AccountConfig
        public let to: AccountConfig
        /// The first session of the conversation: its name through every move.
        public let root: String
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
        /// The conversation has an account queue.
        let isQueued: Bool
        /// Where a new tab opens when the session cannot stay.
        let app: TerminalPlace.App?
        /// What only the user can take along or start again, in words: to be said before the
        /// session is ended.
        public internal(set) var losses: [String] = []
        /// What the session's process was started with, by the user or by an earlier move. nil for
        /// a session without a process: `flags` say all there is to know.
        var given: SessionSettings.Given?
        /// Those of `losses` that are as true after the move, for its journal.
        var notes: [String] = []
    }

    /// Checks everything a move of `session` to `target` depends on, without touching the
    /// session. Throws `MoveProblem` when it cannot be done, in words for the user.
    /// `newTab`: a session whose place Brow cannot type into opens in a new tab instead.
    public func plan(_ session: RegisteredSession, to target: AccountConfig, accounts: [AccountConfig],
                     newTab: Bool = false) async throws -> Plan {
        guard session.kind == nil || session.kind == "interactive" else { throw MoveProblem.notInTerminal }
        guard !session.hasBackgroundTwin else { throw MoveProblem.halfInBackground }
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
            return Self.goesAlong(name) || [Self.surfaceVariable, Launch.variable].contains(name)
        }) else { throw MoveProblem.notRunningOnce }
        // `node …/cli.js --resume …`: the runtime's script is not a prompt.
        let own = Array(arguments.argv.dropFirst(arguments.argv.dropFirst().first?.hasSuffix(".js") == true ? 2 : 1))
        guard !ClaudeLaunchFlags(arguments: own).isHeadless else { throw MoveProblem.notInTerminal }
        let flags = arguments.environment[Launch.variable].flatMap { Launch($0, of: own) }?.flags ?? ClaudeLaunchFlags(arguments: own)

        guard let transcript = transcript(of: session) else { throw MoveProblem.nothingSaved }
        let state = TranscriptState.read(path: transcript, since: process.startDate)
        guard state.credential.map({ $0 == "login" }) ?? !hasKey else { throw MoveProblem.notOnALogin }
        let cwd = folder(of: session, transcript: transcript)

        let run = runs.supervising(session.pid)
        var place: TerminalPlace?
        var app: TerminalPlace.App?
        if run == nil {
            do {
                let found = try setup.place(session.pid, arguments.environment[Self.surfaceVariable])
                app = found.app
                if await setup.terminals.canReach(found) { place = found }
                else if !newTab { throw TerminalPlace.Obstacle.unknownTerminal(name: found.app.name) }
            } catch let obstacle as TerminalPlace.Obstacle {
                guard newTab else { throw MoveProblem.cannotStay(obstacle) }
            }
        }

        // The mode it will be started in, which may not be the one it was started with.
        let readiness = AccountReadiness.of(configDir: target.configDir, folder: cwd, skipsPermissions: flags.needsBypass(now: state.now),
                                            addedFolders: flags.values(of: "--add-dir"),
                                            readsServers: !flags.kept.contains("--strict-mcp-config"),
                                            codeMode: arguments.environment[AccountReadiness.codeMode], previous: from.configDir, home: setup.home)
        if let obstacle = readiness.obstacles.first { throw MoveProblem.notReady(target.name, obstacle) }
        let name = (cwd as NSString).lastPathComponent
        var plan = Plan(session: session, from: from, to: target, root: try setup.store.conversations().root(of: session.sessionId), process: process,
                        transcript: transcript, cwd: cwd, flags: flags,
                        title: state.title ?? session.name.flatMap(TranscriptTail.oneLine) ?? name,
                        place: place, run: run, carried: arguments.environment.filter { Self.goesAlong($0.key) },
                        hasCmuxHooks: hasCmuxHooks, asksAboutChrome: readiness.asksAboutChrome,
                        isQueued: queues.queue(for: session.sessionId) != nil, app: app,
                        given: SessionSettings.Given(arguments: own, folder: cwd))
        plan.notes = settings(plan, as: target, isCopy: true, now: state.now).left.map {
            "\(($0 as NSString).lastPathComponent) is not open in the new session. Add it with /add-dir."
        }
        plan.losses += plan.notes + readiness.questions.map { $0.words(as: target.name) }
        let checked = plan
        async let login = signedIn(target)
        async let rehearsal = copy(checked, as: nil)
        guard try await login else { throw MoveProblem.signedOut(target.name) }
        if let failure = await rehearsal { throw MoveProblem.cannotCopy(failure) }
        return plan
    }

    /// Variables that sign Claude Code in past its folder. A session on one of them is not on
    /// an account Brow could change, and a copy must not pick one up.
    static let loginVariables: Set<String> = [
        "ANTHROPIC_API_KEY", "ANTHROPIC_AUTH_TOKEN", "ANTHROPIC_PROFILE", "ANTHROPIC_IDENTITY_TOKEN", "ANTHROPIC_IDENTITY_TOKEN_FILE",
        "CLAUDE_CODE_OAUTH_TOKEN", "CLAUDE_CODE_USE_BEDROCK", "CLAUDE_CODE_USE_VERTEX", "CLAUDE_CODE_USE_FOUNDRY",
    ]
    /// What a session sets for the processes under it, and says about itself.
    static let sessionVariables: Set<String> = [
        "CLAUDECODE", "CLAUDE_CODE_SESSION_ID", "CLAUDE_CODE_ENTRYPOINT", "CLAUDE_CODE_EXECPATH", "CLAUDE_CODE_SSE_PORT",
        "CLAUDE_CODE_CHILD_SESSION", "CLAUDE_CODE_PARENT_SESSION_ID", "CLAUDE_CODE_MESSAGING_SOCKET",
        "CLAUDE_CODE_REMOTE_SESSION_ID",
    ]
    /// The rest of the variables that change how one session behaves, by the documentation of
    /// 2.1.356.
    private static let switches: Set<String> = [
        "MAX_THINKING_TOKENS", "MAX_MCP_OUTPUT_TOKENS", "MCP_TIMEOUT", "MCP_TOOL_TIMEOUT", "ENABLE_TOOL_SEARCH", "USE_BUILTIN_RIPGREP",
        "BASH_DEFAULT_TIMEOUT_MS", "BASH_MAX_TIMEOUT_MS", "BASH_MAX_OUTPUT_LENGTH", "CLAUDE_BASH_MAINTAIN_PROJECT_WORKING_DIR",
        "CLAUDE_AUTOCOMPACT_PCT_OVERRIDE", "CLAUDE_ENV_FILE", "ANTHROPIC_MODEL", "ANTHROPIC_SMALL_FAST_MODEL",
    ]
    private static let surfaceVariable = "CMUX_SURFACE_ID"

    /// The user's own switches for this one session (`CLAUDE_CODE_MAX_OUTPUT_TOKENS=… claude`),
    /// which the shell it is started from does not have. Nothing that could be a secret.
    static func goesAlong(_ name: String) -> Bool {
        if name == "CMUX_CLAUDE_HOOK_CMUX_BIN" || switches.contains(name) || name.hasPrefix("DISABLE_") { return true }
        if name.hasPrefix("ANTHROPIC_DEFAULT_"), name.hasSuffix("_MODEL") { return true }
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
    ///
    /// `transcript`: the path to copy from. Of a transcript that lies outside the account's own
    /// `projects`, Claude Code leaves the scheduled jobs and the goal behind (`lend`).
    private func copy(_ plan: Plan, from transcript: String? = nil, as id: String?) async -> String? {
        var arguments = ["-p", "--resume", transcript ?? plan.transcript, "--fork-session", "--output-format", "json",
                         // None of the user's servers and hooks is needed for this, and each takes time.
                         "--strict-mcp-config", "--settings", #"{"disableAllHooks":true}"#]
        arguments += id.map { ["--session-id", $0] } ?? ["--no-session-persistence"]
        do {
            let result = try await claude(arguments + ["/rename " + plan.title], as: plan.to, cwd: plan.cwd, with: plan.carried, timeout: 60)
            if result.exitCode == 0 { return nil }
            let words = result.stderr.split(separator: "\n").last { !$0.hasPrefix("Warning:") }
            return words.map(String.init) ?? "claude ended with \(result.exitCode)"
        } catch {
            return String(describing: error)
        }
    }

    private func claude(_ arguments: [String], as account: AccountConfig, cwd: String, with carried: [String: String] = [:],
                        timeout: TimeInterval) async throws -> ProcessResult {
        // This may itself run inside a session, or a shell with a key of its own.
        let unset = Self.loginVariables.union(Self.sessionVariables).union([ProcessArguments.configDirName]).sorted()
        let set = carried.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }
            + (accountFolder(account).map { [ProcessArguments.configDirName + "=" + $0] } ?? [])
        return try await setup.runner.run("/usr/bin/env", unset.flatMap { ["-u", $0] } + set + [setup.claude] + arguments,
                                          cwd: cwd, env: nil, timeout: timeout)
    }

    /// nil for the default account, whose login Claude Code finds only with the variable unset.
    private func accountFolder(_ account: AccountConfig) -> String? {
        let dir = AccountQueue.key(account.configDir)
        return isDefaultClaudeDir(dir, home: setup.home) ? nil : dir
    }

    // MARK: - The commands

    /// What the user started a session with, in a variable of the session Brow started for them:
    /// its command line also has what Brow added, which must not pass for the user's own at the
    /// next move.
    struct Launch: Codable, Equatable {
        static let variable = "BROW_LAUNCH"
        let session: String
        let flags: ClaudeLaunchFlags

        init(session: String, flags: ClaudeLaunchFlags) {
            self.session = session
            self.flags = flags
        }

        /// nil when it is another session's: everything a session starts inherits its variables.
        init?(_ text: String, of arguments: [String]) {
            guard let launch = try? JSONDecoder().decode(Launch.self, from: Data(text.utf8)),
                  let index = arguments.firstIndex(of: "--resume"), arguments[(index + 1)...].first == launch.session else { return nil }
            self = launch
        }

        var text: String? {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
            return (try? encoder.encode(self)).map { String(decoding: $0, as: UTF8.self) }
        }
    }

    /// How `sessionId` is started under `account`, as the session was started before.
    private func command(_ plan: Plan, sessionId: String, as account: AccountConfig, run: String,
                         now: ClaudeLaunchFlags.Now) -> SupervisedCommand {
        var arguments = plan.flags.arguments(resuming: sessionId, now: now)
        if account.configDir == plan.to.configDir, plan.asksAboutChrome,
           !plan.flags.kept.contains(where: { $0 == "--chrome" || $0 == "--no-chrome" }) {
            // The account has not been asked yet, and the question would stand in the way.
            arguments.append("--no-chrome")
        }
        let isCopy = sessionId != plan.session.sessionId
        let added = settings(plan, as: account, isCopy: isCopy, now: now)
        let settings = added.settings.merging(plan.isQueued ? LaunchSettings.whenQueued : [:]) { $1 }
        if !settings.isEmpty, let all = try? LaunchSettings.adding(settings, to: arguments, in: plan.cwd,
                                                                   file: runs.settingsFile(run, session: sessionId)) {
            arguments = all
        }
        arguments += added.flags
        let worktree = isCopy ? self.worktree(plan, now: now) : nil
        if let worktree { arguments += ["--worktree", worktree.name] }
        var set = plan.carried.merging(setup.environment(account)) { $1 }
        set[ProcessArguments.configDirName] = accountFolder(account)
        // Versions before 0.6 named the conversation's first list to every copy; now each has its own.
        if isCopy, set[Self.taskList] == plan.root { set[Self.taskList] = nil }
        set[Launch.variable] = Launch(session: sessionId, flags: plan.flags.brought(to: now)).text
        let unset = Self.loginVariables.union(Self.sessionVariables).union([ProcessArguments.configDirName, Self.taskList]).sorted()
        var command = SupervisedCommand(executable: setup.claude, arguments: arguments, set: set, unset: unset,
                                        cwd: worktree?.origin ?? plan.cwd)
        if plan.hasCmuxHooks { command = Self.withCmuxHooks(command) }
        return command
    }

    /// What the session has to be given under `account` to go on as it is. `left`: the folders
    /// open in it that the account does not trust. Claude Code would not ask about a folder that
    /// is named in a setting, so nobody would have agreed to it; the original has its user's yes.
    private func settings(_ plan: Plan, as account: AccountConfig, isCopy: Bool,
                          now: ClaudeLaunchFlags.Now) -> (settings: [String: Any], flags: [String], left: [String]) {
        let own = SessionSettings.Given(arguments: plan.flags.kept, folder: plan.cwd)
        let mine = SessionSettings(configDir: AccountQueue.key(plan.session.configDir), folder: plan.cwd, given: plan.given ?? own)
        let theirs = SessionSettings(configDir: AccountQueue.key(account.configDir), folder: plan.cwd, given: own)
        let open = mine.folders(missingFrom: theirs, now: now)
        let trusted = isCopy ? AccountReadiness.trusted(open, configDir: account.configDir, home: setup.home) : open
        let added = mine.added(to: theirs, now: now, folders: trusted)
        return (added.settings, added.flags, open.filter { !trusted.contains($0) })
    }

    /// How to come back to the worktree Claude Code has made for the session. The copy is a
    /// conversation of its own, which knows of no worktree; the original goes back to it by itself.
    private func worktree(_ plan: Plan, now: ClaudeLaunchFlags.Now) -> (name: String, origin: String)? {
        guard let worktree = now.worktree, let name = worktree.name, access(worktree.origin, X_OK) == 0,
              AccountReadiness.realPath(worktree.path) == AccountReadiness.realPath(plan.cwd) else { return nil }
        return (name, worktree.origin)
    }

    private static let taskList = "CLAUDE_CODE_TASK_LIST_ID"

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
        guard let lock = try journals.lock(plan.root) else { throw MoveProblem.alreadyMoving }
        defer { withExtendedLifetime(lock) {} }

        // The session as it is now, a moment after it was checked.
        guard let session = SessionRegistry.sessions(configDir: plan.session.configDir).first(where: { $0.pid == plan.session.pid }),
              session.sessionId == plan.session.sessionId, plan.process.isRunning else { throw MoveProblem.notRunningOnce }
        let before = TranscriptState.read(path: plan.transcript, since: plan.process.startDate)
        let openWork = OpenWork.read(transcript: plan.transcript, since: plan.process.startDate)
        // A turn that is over, with a command still running behind it, goes on when the session
        // is the one that started the command: its transcript says so, once it is complete.
        let works = openWork.isWaitedFor ? true : Self.isWorking(session, turn: before.turn)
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
            mover: .current, root: plan.root, oldSession: session.sessionId, newSession: newSession, old: plan.process,
            from: AccountQueue.key(session.configDir), to: AccountQueue.key(plan.to.configDir), cwd: plan.cwd,
            transcript: plan.transcript, place: plan.place, run: run, wasWorking: wasWorking,
            original: command(plan, sessionId: session.sessionId, as: plan.from, run: run, now: before.now),
            copy: command(plan, sessionId: newSession, as: plan.to, run: run, now: before.now))
        try enter(.planned, &journal, progress)

        // From here on a supervisor whose session ends waits instead of ending with it, and
        // starts the original by itself if this process goes away.
        let message = "Moving this session to \(plan.to.name)…"
        try hold(run, message, fallback: Self.prompted(journal.original!, wasWorking ? ContinuePrompt(moved: false, work: openWork).text : nil))
        try enter(.ending, &journal, progress)
        guard await end(plan.process, writing: plan.transcript) else {
            journal.problem = "The session did not end."
            try finish(.kept, &journal, progress)
            throw MoveProblem.didNotEnd
        }
        let own = placeInAccount(journal)
        journal.lent = access(own, F_OK) == 0 ? nil : own
        try enter(.ended, &journal, progress)

        // The transcript is complete now, and says what the flags of the start may not.
        let after = TranscriptState.read(path: plan.transcript, since: plan.process.startDate)
        let commands = shells.isEmpty ? [] : TranscriptState.backgroundCommands(transcript: plan.transcript, running: shells)
        var stopped = ContinuePrompt(moved: false, work: .left(by: journal), stoppedCommands: commands)
        journal.original = command(plan, sessionId: session.sessionId, as: plan.from, run: run, now: after.now)
        journal.copy = command(plan, sessionId: newSession, as: plan.to, run: run, now: after.now)
        let isToGoOn = goesOn(!commands.isEmpty)
        var original = Self.prompted(journal.original!, isToGoOn ? stopped.text : nil)
        try? hold(run, message, fallback: original)

        async let seat = seat(run, in: plan.run == nil ? plan.place : nil, isSeated: plan.run != nil,
                              title: plan.title, cwd: plan.cwd, app: plan.app)
        let failure = await copy(plan, from: lend(journal), as: newSession)
        takeBack(&journal)
        if isToGoOn {
            // Not sooner: servers of the session's own take a moment to follow it.
            stopped.leftRunning = Self.leftRunning(by: session.sessionId)
            original = Self.prompted(journal.original!, stopped.text)
        }
        stopped.moved = true
        let copied = Self.prompted(journal.copy!, isToGoOn ? stopped.text : nil)
        let isSeated = await seat
        guard isSeated else { throw try lose(&journal, "There was no terminal to start the session in.", progress) }
        if let failure {
            return try await goBack(&journal, original, because: "Claude Code did not copy the conversation: \(failure)", progress)
        }
        do {
            try enter(.copied, &journal, progress)
            let notes = plan.notes + takeAlong(journal)
            journal.notes = notes.isEmpty ? nil : notes
            try record(journal)
            try enter(.starting, &journal, progress)
        } catch {
            return try await goBack(&journal, original, because: String(describing: error), progress)
        }
        if let failure = await start(copied, session: newSession, in: journal.to, run: run) {
            return try await goBack(&journal, original, because: failure, progress)
        }
        try finish(.moved, &journal, progress)
        return journal
    }

    /// From here on the conversation is the copy's: its questions, its queue, its place in the
    /// lists. Before the copy starts, so that the first thing it asks for is there already.
    private func record(_ journal: MoveJournal) throws {
        try setup.store.recordMove(from: journal.oldSession, to: journal.newSession)
        try queues.follow(from: journal.oldSession, to: journal.newSession)
    }

    /// The copy runs: what the old session says after this would be another conversation.
    private func recordEnd(_ journal: MoveJournal) {
        try? setup.store.finishMove(from: journal.oldSession, to: journal.newSession)
        try? queues.follow(from: journal.oldSession, to: journal.newSession)
    }

    private func unrecord(_ journal: MoveJournal) {
        guard (try? setup.store.conversations())?.moves[journal.oldSession]?.to == journal.newSession else { return }
        try? setup.store.cancelMove(from: journal.oldSession)
        try? queues.follow(from: journal.newSession, to: journal.oldSession)
    }

    /// Starts the original again where the copy was to run.
    private func goBack(_ journal: inout MoveJournal, _ original: SupervisedCommand, because reason: String,
                        _ progress: Progress) async throws -> MoveJournal {
        journal.problem = reason
        try? enter(.returning, &journal, progress)
        // The copy may be up and stuck: it goes first. It is this move's own, by its run.
        if let copy = runs.run(journal.run)?.child, copy != journal.old { _ = await end(copy, writing: copyPath(journal)) }
        unrecord(journal)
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
        for folder in [String(path.dropLast(".jsonl".count)), "\(journal.to)/tasks/\(journal.newSession)"] {
            try? FileManager.default.removeItem(atPath: folder)
        }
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
        takeBack(&journal)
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
            unrecord(journal)
            discardCopy(journal)
            journal.problem = journal.problem ?? "Brow was closed in the middle of the move."
            return try finish(.returned, &journal, quiet)
        }
        // Nothing runs. Go on to the end where the copy is whole, back otherwise; but only in
        // the shell the session has left, and only while its user may still be waiting for it.
        let isRecent = now.timeIntervalSince1970 - journal.at < Self.recoverWithin
        let hasCopy = [.copied, .starting].contains(journal.step) && access(copyPath(journal), R_OK) == 0
        if isRecent, let place = journal.place, place.isAtPrompt, let original = journal.original, let copy = journal.copy {
            let wasWorking = journal.wasWorking
            let work = OpenWork.left(by: journal)
            let prompt = { (moved: Bool) in wasWorking ? ContinuePrompt(moved: moved, work: work).text : nil }
            let back = Self.prompted(original, prompt(false))
            try hold(journal.run, "Starting this session again…", fallback: back)
            if await seat(journal.run, in: place, isSeated: false, title: "", cwd: journal.cwd, app: nil, inNewTab: false) {
                if hasCopy, (try? record(journal)) != nil,
                   await start(Self.prompted(copy, prompt(true)), session: newSession, in: to, run: id) == nil {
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

    /// What the session's commands had started and left on its own (`nohup … &`, a daemon): it
    /// runs on, and still says in its environment whose it was. Of a family only its head.
    private static func leftRunning(by session: String) -> [ContinuePrompt.LeftProcess] {
        let own = ProcessTable.userProcesses().compactMap { process -> (process: (pid: pid_t, ppid: pid_t, name: String), command: String)? in
            guard let arguments = ProcessTable.arguments(of: process.pid, keeping: { $0 == "CLAUDE_CODE_SESSION_ID" }),
                  arguments.environment["CLAUDE_CODE_SESSION_ID"] == session else { return nil }
            return (process, arguments.argv.joined(separator: " "))
        }
        let pids = Set(own.map(\.process.pid))
        return own.filter { !pids.contains($0.process.ppid) }.map { .init(pid: $0.process.pid, command: $0.command) }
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
        if step == .moved { recordEnd(journal) }
        journal.original = nil
        journal.copy = nil
        runs.clearHold(journal.run)
        // No supervisor has come up that would do it at its end.
        if runs.run(journal.run) == nil { runs.forget(journal.run) }
        try enter(step, &journal, progress)
    }

    private func lose(_ journal: inout MoveJournal, _ reason: String, _ progress: Progress) throws -> MoveProblem {
        let how = resume(journal)
        unrecord(journal)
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
    /// so it is the process that is waited for. `transcript`: what it may still be writing, which
    /// a kill would cut off.
    private func end(_ process: ProcessIdentity, writing transcript: String) async -> Bool {
        for (signal, patience) in [(SIGTERM, patience.end), (SIGHUP, patience.hangup), (SIGKILL, 2)] {
            if signal == SIGKILL { await waitUntilStill(transcript, while: process) }
            guard process.isRunning else { return true }
            guard kill(process.pid, signal) == 0 || errno == ESRCH else { return false }
            if await wait(patience, for: { !process.isRunning }) { return true }
        }
        return false
    }

    private func waitUntilStill(_ path: String, while process: ProcessIdentity) async {
        var size = FileStat(path)?.size
        for _ in 0..<15 {
            _ = await wait(patience.still, for: { !process.isRunning })
            let now = FileStat(path)?.size
            if !process.isRunning || now == size { return }
            size = now
        }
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

    // MARK: - What the copy needs from the original's account

    /// Where the target account would keep the original.
    private func placeInAccount(_ journal: MoveJournal) -> String {
        "\(journal.to)/projects/\(ClaudeService.mangle(journal.cwd))/\(journal.oldSession).jsonl"
    }

    /// The original as the target account's own: a link there for as long as it is copied,
    /// unless the accounts share the folder and it is there anyway. nil: it could not be put
    /// there, or something else by its name is, and it is copied from where it is.
    private func lend(_ journal: MoveJournal) -> String? {
        let own = placeInAccount(journal)
        if journal.lent != nil {
            try? FileManager.default.createDirectory(atPath: (own as NSString).deletingLastPathComponent, withIntermediateDirectories: true,
                                                     attributes: [.posixPermissions: 0o700])
            link(journal.transcript, own)
        }
        return FileStat(own).map { $0.inode == FileStat(journal.transcript)?.inode } == true ? own : nil
    }

    private func takeBack(_ journal: inout MoveJournal) {
        // Only what is the original's other name.
        if let own = journal.lent, let link = FileStat(own), link.links > 1, link.inode == FileStat(journal.transcript)?.inode { unlink(own) }
        journal.lent = nil
    }

    /// Everything Claude Code keeps beside a transcript and does not copy: without it the
    /// conversation cannot take up its subagents and workflows again, nor read the long outputs it
    /// was only given the path of. Also its task list. (The notes of the project's memory stay
    /// where they are: `SessionSettings`.) Returns what could not be taken along, in words.
    private func takeAlong(_ journal: MoveJournal) -> [String] {
        guard access(copyPath(journal), F_OK) == 0 else { return [] }
        var notes: [String] = []
        func add(_ source: String, to target: String, but left: Set<String> = [], _ what: String) {
            let failed = Self.fill(target, from: source, but: left)
            if failed > 0 { notes.append("\(failed) of the \(what) could not be copied.") }
        }
        // Its name is in the copy, and the summary of a compaction was made for the original.
        add(String(journal.transcript.dropLast(".jsonl".count)), to: String(copyPath(journal).dropLast(".jsonl".count)),
            but: ["custom-title.json", "precompact.json"], "files beside the conversation")
        // Kept under the session's id, unless its user has named one with the variable.
        let (mine, theirs) = (journal.original?.set[Self.taskList] ?? journal.oldSession, journal.copy?.set[Self.taskList] ?? journal.newSession)
        if !mine.contains("/") { add("\(journal.from)/tasks/\(mine)", to: "\(journal.to)/tasks/\(theirs)", "tasks") }
        return notes
    }

    /// Copies into `target` whatever `source` has and it has not (clones, on APFS), and never
    /// replaces anything. Returns how many files or folders could not be copied.
    static func fill(_ target: String, from source: String, but left: Set<String> = []) -> Int {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: source),
              AccountReadiness.realPath(source) != AccountReadiness.realPath(target) else { return 0 }   // one shared folder
        do {
            try fm.createDirectory(atPath: target, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        } catch { return names.count }
        return names.filter { !left.contains($0) }.reduce(0) { failed, name in
            let (mine, theirs) = ("\(source)/\(name)", "\(target)/\(name)")
            var isFolder: ObjCBool = false
            if fm.fileExists(atPath: theirs, isDirectory: &isFolder) { return failed + (isFolder.boolValue ? fill(theirs, from: mine) : 0) }
            return failed + ((try? fm.copyItem(atPath: mine, toPath: theirs)) == nil ? 1 : 0)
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
    case halfInBackground
    case notRunningOnce
    case fromInside
    case suspended
    case alreadyThere(String)
    case alreadyMoving
    case nothingSaved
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
        case .halfInBackground:
            return "Part of this session runs in the background, and would stay behind. End it there and try again."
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
        case .nothingSaved:
            return "There is no saved conversation to move. Either nothing has been said in this session yet, or its transcript"
                + " was deleted: then it is only in the terminal, and closing the session loses it."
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
        case .notReady(let account, .unansweredServers(let names)):
            return "Open this project once as \(account): Claude Code asks there whether to use its MCP "
                + (names.count == 1 ? "server" : "servers") + " \(names.joined(separator: ", "))."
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
