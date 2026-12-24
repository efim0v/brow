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
        var copy: TimeInterval = 60
        var login: TimeInterval = 20
        var end: TimeInterval = 10
        /// How long a transcript has to stand still before its session is killed.
        var still: TimeInterval = 2
        var hangup: TimeInterval = 7
        var prompt: TimeInterval = 10
        var seat: TimeInterval = 4
        var start: TimeInterval = 30
        /// The same where Claude Code puts a question to the user first.
        var answer: TimeInterval = 600
    }

    /// A move left behind longer ago than this is not taken up again: the user has seen the
    /// session gone, and has gone on somehow.
    static let recoverWithin: TimeInterval = 15 * 60

    let setup: Setup
    var patience = Patience()
    var runs: SupervisorRuns { SupervisorRuns(folders: setup.folders) }
    var journals: MoveJournals { MoveJournals(folders: setup.folders) }
    var queues: AccountQueueStore { AccountQueueStore(folders: setup.folders) }
    /// What is known of the `claude` that makes the copies.
    public var trial: CopyRehearsal { CopyRehearsal(folders: setup.folders, claude: setup.claude, runner: setup.runner) }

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
        /// The terminal its input box is on, to read it there.
        var screen: TerminalPlace?
    }

    /// Checks everything a move of `session` to `target` depends on, without touching the
    /// session. Throws `MoveProblem` when it cannot be done, in words for the user.
    /// `newTab`: a session whose place Brow cannot type into opens in a new tab instead.
    public func plan(_ session: RegisteredSession, to target: AccountConfig, accounts: [AccountConfig],
                     newTab: Bool = false) async throws -> Plan {
        let checked = try await check(session, for: target, accounts: accounts, newTab: newTab)
        async let login = signedIn(target)
        async let rehearsal = copy(checked, as: nil)
        async let alarm = trial.alarm()
        guard try await login else { throw MoveProblem.signedOut(target.name) }
        if let failure = await rehearsal { throw MoveProblem.cannotCopy(failure) }
        var plan = checked
        if let alarm = await alarm { plan.losses.insert(alarm, at: 0) }
        return plan
    }

    /// `Plan.losses` for the question before a move, without the seconds Claude Code takes to
    /// rehearse the copy. Nothing for a session that cannot be moved: the move says why.
    public func losses(_ session: RegisteredSession, to target: AccountConfig, accounts: [AccountConfig]) async -> [String] {
        (try? await check(session, for: target, accounts: accounts, newTab: true))?.losses ?? []
    }

    /// The checks of `plan` that Brow makes itself.
    private func check(_ session: RegisteredSession, for target: AccountConfig, accounts: [AccountConfig], newTab: Bool) async throws -> Plan {
        guard session.kind == nil || session.kind == "interactive" else { throw MoveProblem.notInTerminal }
        guard !session.hasBackgroundTwin, !Self.wentToBackground(session.sessionId, configDir: session.configDir) else {
            throw MoveProblem.halfInBackground
        }
        // An account may have several folders. The session comes back to the one it ran in: there is
        // its conversation, and maybe in no other.
        let owner = accounts.first { $0.allConfigDirs.map(AccountQueue.key).contains(AccountQueue.key(session.configDir)) }
        let from = AccountConfig(name: owner?.name ?? (session.configDir as NSString).lastPathComponent, configDir: session.configDir)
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
            return Self.goesAlong(name) || [Self.surfaceVariable, Launch.variable, "PWD"].contains(name)
        }) else { throw MoveProblem.notRunningOnce }
        // `node …/cli.js --resume …`: the runtime's script is not a prompt.
        let own = Array(arguments.argv.dropFirst(arguments.argv.dropFirst().first?.hasSuffix(".js") == true ? 2 : 1))
        guard !ClaudeLaunchFlags(arguments: own).isHeadless else { throw MoveProblem.notInTerminal }
        var flags = arguments.environment[Launch.variable].flatMap { Launch($0, of: own) }?.flags ?? ClaudeLaunchFlags(arguments: own)

        guard let transcript = session.transcript else { throw MoveProblem.nothingSaved }
        let state = TranscriptState.read(path: transcript, since: process.startDate)
        guard state.credential.map({ $0 == "login" }) ?? !hasKey else { throw MoveProblem.notOnALogin }
        let cwd = folder(of: session, transcript: transcript)
        // The shell's folder as the process found it: relative paths among its flags start there.
        let gone = flags.resolveFiles(in: [arguments.environment["PWD"], cwd, session.cwd].compactMap { $0 })
        if let gone = gone.first { throw MoveProblem.fileGone(gone) }

        let run = runs.supervising(session.pid)
        let surface = arguments.environment[Self.surfaceVariable]
        var screen = run.flatMap { try? setup.place($0.supervisor.pid, surface) }
        var place: TerminalPlace?
        var app: TerminalPlace.App?
        if run == nil {
            do {
                let found = try setup.place(session.pid, surface)
                (app, screen) = (found.app, found)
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
                        given: SessionSettings.Given(arguments: own, folder: cwd), screen: screen)
        plan.losses = Self.losses(of: process, transcript: transcript)
        if await draft(of: plan) == .unknown { plan.losses.append("Anything typed and not sent is lost. Send it or copy it first.") }
        plan.losses += readiness.questions.map { $0.words(as: target.name) }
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

    /// The folder a session has to be started in to find its transcript: the one the
    /// transcript's own folder is named after.
    private func folder(of session: RegisteredSession, transcript: String) -> String {
        let name = ((transcript as NSString).deletingLastPathComponent as NSString).lastPathComponent
        let candidates: [String] = [session.cwd, TranscriptCwds.head(ofTranscriptAt: transcript)?.cwd,
                          ProcessTable.workingDirectory(of: session.pid)].compactMap { $0 }
        return candidates.first { ClaudeService.mangle($0) == name && access($0, X_OK) == 0 } ?? session.cwd
    }

    /// A session sent to the background goes on there under another id, and says from which.
    static func wentToBackground(_ session: String, configDir: String) -> Bool {
        let jobs = AccountQueue.key(configDir) + "/jobs"
        return ((try? FileManager.default.contentsOfDirectory(atPath: jobs)) ?? []).contains { name in
            guard let data = FileManager.default.contents(atPath: "\(jobs)/\(name)/state.json"),
                  let job = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return false }
            return job["movedFromSessionId"] as? String == session
        }
    }

    /// What ending the session in `process` takes from its user, each in a sentence: what nobody
    /// can take up again but them. For the question before a move, next to what is stopped and
    /// taken up again. Reads the transcript's end and asks the kernel: not for the main thread.
    public static func losses(of process: ProcessIdentity, transcript: String) -> [String] {
        var losses: [String] = []
        let work = OpenWork.read(transcript: transcript, since: process.startDate)
        let isInTool = TranscriptTail.preview(path: transcript)?.turn == .tool
        let cut = CutOff.read(transcript: transcript, since: process.startDate, ending: nil, shells: shells(under: process.pid),
                              hasOthers: !work.agents.isEmpty || work.hasWorkflows || isInTool)
        for command in cut.usersCommands {
            losses.append("Your command “\(ContinuePrompt.line(command, 60))” stops. Start it again yourself.")
        }
        return losses
    }

    /// What stands in the session's input box. Its terminal is only read when it may be anything.
    private func draft(of plan: Plan) async -> SessionDraft {
        guard Self.mayHaveDraft(plan.process.pid, transcript: plan.transcript) else { return .nothing }
        guard let screen = plan.screen, let text = await setup.terminals.screen(of: screen) else { return .unknown }
        return SessionDraft(screen: text)
    }

    /// Whether there may be text in the session's input box: a key was read from its terminal
    /// after the last prompt was sent. false is certain. Claude Code also reads there that its
    /// window was clicked, so true is not.
    static func mayHaveDraft(_ pid: Int32, transcript: String) -> Bool {
        guard let key = lastKey(of: pid) else { return false }
        let prompts = TranscriptMessages().read(transcript, reach: .far)?.messages.all.filter { $0.author == .you } ?? []
        return prompts.compactMap(\.at).max().map { key.timeIntervalSince($0) > 3 } ?? true
    }

    /// When the process's terminal was last read from: when its user last typed there. A move
    /// that nobody has asked for just now should wait while somebody is typing.
    public static func lastKey(of pid: Int32) -> Date? {
        var info = stat()
        guard let terminal = SessionRegistry.terminal(of: pid), stat(terminal, &info) == 0 else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(info.st_atimespec.tv_sec) + TimeInterval(info.st_atimespec.tv_nsec) / 1_000_000_000)
    }

    func signedIn(_ account: AccountConfig) async throws -> Bool {
        let result: ProcessResult
        do { result = try await claude(["auth", "status"], as: account, cwd: setup.home, timeout: patience.login) } catch GroveError.timeout {
            throw MoveProblem.noAnswer(seconds: Int(patience.login))
        }
        let status = (try? JSONSerialization.jsonObject(with: Data(result.stdout.utf8))) as? [String: Any]
        return status?["loggedIn"] as? Bool == true
    }

    /// Has Claude Code copy the conversation to `id` under the plan's account; without an id
    /// it only goes through the motions and keeps nothing. No prompt is sent: `/rename` is
    /// answered without a model. nil: it worked. Otherwise what Claude Code said.
    ///
    /// `transcript`: the path to copy from. Of a transcript that lies outside the account's own
    /// `projects`, Claude Code leaves the scheduled jobs and the goal behind (`lend`).
    func copy(_ plan: Plan, from transcript: String? = nil, as id: String?) async -> String? {
        var arguments = ["-p", "--resume", transcript ?? plan.transcript, "--fork-session", "--output-format", "json"] + ClaudeLaunchFlags.onItsOwn
        arguments += id.map { ["--session-id", $0] } ?? ["--no-session-persistence"]
        do {
            // Without the variable, which is the Agent SDK's, a copy made this way has none of the
            // points `/rewind` goes back to.
            let result = try await claude(arguments + ["/rename " + plan.title], as: plan.to, cwd: plan.cwd,
                                          with: plan.carried.merging(["CLAUDE_CODE_ENABLE_SDK_FILE_CHECKPOINTING": "1"]) { $1 }, timeout: patience.copy)
            if result.exitCode == 0 {
                // It says so too when it had nowhere to write.
                guard let id, access(copyPath(of: id, in: AccountQueue.key(plan.to.configDir), cwd: plan.cwd), R_OK) != 0 else { return nil }
                return "it wrote nothing in \(plan.to.name)'s folder."
            }
            let words = result.stderr.split(separator: "\n").last { !$0.hasPrefix("Warning:") }
            return words.map(String.init) ?? "claude ended with \(result.exitCode)"
        } catch GroveError.timeout {
            return "it took longer than \(Int(patience.copy)) seconds"
        } catch {
            return error.inWords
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
    func command(_ plan: Plan, sessionId: String, as account: AccountConfig, run: String,
                         now: ClaudeLaunchFlags.Now) -> SupervisedCommand {
        var arguments = plan.flags.arguments(resuming: sessionId, now: now)
        if account.configDir == plan.to.configDir, plan.asksAboutChrome,
           !plan.flags.kept.contains(where: { $0 == "--chrome" || $0 == "--no-chrome" }) {
            // The account has not been asked yet, and the question would stand in the way.
            arguments.append("--no-chrome")
        }
        let isCopy = sessionId != plan.session.sessionId
        let added = settings(plan, as: account, now: now)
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

    /// What the session has to be given under `account` to go on as it is. A folder added on the
    /// way has its user's yes for this conversation, whatever the account itself trusts.
    private func settings(_ plan: Plan, as account: AccountConfig, now: ClaudeLaunchFlags.Now) -> (settings: [String: Any], flags: [String]) {
        let own = SessionSettings.Given(arguments: plan.flags.kept, folder: plan.cwd)
        let mine = SessionSettings(configDir: AccountQueue.key(plan.session.configDir), folder: plan.cwd, given: plan.given ?? own)
        let theirs = SessionSettings(configDir: AccountQueue.key(account.configDir), folder: plan.cwd, given: own)
        return mine.added(to: theirs, now: now, folders: mine.folders(missingFrom: theirs, now: now))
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

    /// The command with the session's next prompt, right behind the session's id, and what its
    /// user had begun to type.
    static func prompted(_ command: SupervisedCommand, _ prompt: String?, draft: String? = nil) -> SupervisedCommand {
        var command = command
        command.draft = draft
        guard let prompt, let index = command.arguments.firstIndex(of: "--resume"), index + 1 < command.arguments.count else { return command }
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
        let shells = Self.shells(under: session.pid)
        // A shell that no call in the transcript explains is an agent's, or, while Claude waits for
        // a tool, one of its own: the user's have to wait until it is through.
        let hasOthers = !openWork.agents.isEmpty || openWork.hasWorkflows || before.turn == .tool
        let cutBefore = CutOff.read(transcript: plan.transcript, since: plan.process.startDate, ending: nil, shells: shells, hasOthers: hasOthers)
        let isBusy = openWork.isWaitedFor || Self.isWorking(session, turn: before.turn)
        let goesOn = { (cut: CutOff) -> Bool in
            switch continuing {
            case .always: return true
            case .never: return false
            case .ifWorking: return isBusy || !cut.isEmpty
            }
        }
        // A command of the user's own keeps a session busy whose turn is long over: it is told of
        // the command, and has nothing to go on with.
        let hasTurn = continuing == .always || openWork.isWaitedFor || Self.isWorking(session, turn: before.turn, hasOwnCommand: !cutBefore.usersCommands.isEmpty)
        let wasWorking = goesOn(cutBefore)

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
        let images = Self.images(of: session.sessionId, cwd: plan.cwd, tmp: plan.carried["CLAUDE_CODE_TMPDIR"])
        func prompt(_ cut: CutOff, work: OpenWork) -> ContinuePrompt {
            ContinuePrompt(moved: false, work: work, stoppedCommands: cut.commands, usersCommands: cut.usersCommands,
                           messages: cut.messages, images: images, isWorking: hasTurn || !cut.commands.isEmpty)
        }
        // At the last moment: its user may be typing.
        let draft = await draft(of: plan).text
        do {
            try hold(run, message, fallback: Self.prompted(journal.original!, wasWorking ? prompt(cutBefore, work: openWork).text : nil, draft: draft))
            try enter(.ending, &journal, progress)
        } catch {
            // It goes on running. Held, it would come back when its user leaves it.
            journal.problem = error.inWords
            finish(.kept, &journal, progress)
            throw error
        }
        guard await end(plan.process, writing: plan.transcript) else {
            journal.problem = "The session did not end."
            finish(.kept, &journal, progress)
            throw MoveProblem.didNotEnd
        }
        // Nothing below may leave by an error: the session runs nowhere now. A journal that takes
        // no more entries is no reason to leave it so.
        let own = placeInAccount(journal)
        journal.lent = access(own, F_OK) == 0 ? nil : own
        note(.ended, &journal, progress)

        // The transcript is complete now, and says what the flags of the start may not.
        let after = TranscriptState.read(path: plan.transcript, since: plan.process.startDate)
        let cut = CutOff.read(transcript: plan.transcript, since: plan.process.startDate, ending: journal.ending, shells: shells, hasOthers: hasOthers)
        var stopped = prompt(cut, work: .left(by: journal))
        journal.original = command(plan, sessionId: session.sessionId, as: plan.from, run: run, now: after.now)
        journal.copy = command(plan, sessionId: newSession, as: plan.to, run: run, now: after.now)
        let isToGoOn = goesOn(cut)
        var original = Self.prompted(journal.original!, isToGoOn ? stopped.text : nil, draft: draft)
        try? hold(run, message, fallback: original)

        async let seat = seat(run, in: plan.run == nil ? plan.place : nil, isSeated: plan.run != nil,
                              title: plan.title, cwd: plan.cwd, app: plan.app)
        let failure = await copy(plan, from: lend(journal), as: newSession)
        takeBack(&journal)
        if isToGoOn {
            // Not sooner: servers of the session's own take a moment to follow it.
            stopped.leftRunning = Self.leftRunning(by: session.sessionId)
            original = Self.prompted(journal.original!, stopped.text, draft: draft)
        }
        let isSeated = await seat
        guard isSeated else { throw lose(&journal, "There was no terminal to start the session in.", progress) }
        // True of either of the two; what the copy lacks is of no interest to who has the original.
        let dropped = Self.notes(on: cut, isTold: isToGoOn)
        if let failure {
            return try await goBack(&journal, original, because: "Claude Code did not copy the conversation: \(failure)", notes: dropped, progress)
        }
        do {
            note(.copied, &journal, progress)
            takeAlong(&journal)
            // Where the conversation goes on is written down, or it does not go: its questions and
            // its queue would stay with the original.
            try record(journal)
            note(.starting, &journal, progress)
        } catch {
            return try await goBack(&journal, original, because: error.inWords, notes: dropped, progress)
        }
        stopped.moved = true
        look(at: &journal, telling: &stopped)
        if isToGoOn, stopped.work.hasWait { forgetWaits(journal) }
        if !dropped.isEmpty { journal.notes = (journal.notes ?? []) + dropped }
        let next = Self.prompted(journal.copy!, isToGoOn ? stopped.text : nil, draft: draft)
        if let failure = await start(next, session: newSession, in: journal.to, run: run) {
            return try await goBack(&journal, original, because: failure, notes: dropped, progress)
        }
        finish(.moved, &journal, progress)
        return journal
    }

    /// Looks at what Claude Code has made of the conversation. What the copy lacks its user is
    /// told (`notes`), what it has it is told itself.
    func look(at journal: inout MoveJournal, telling prompt: inout ContinuePrompt) {
        let copied = CopiedConversation.compare(original: journal.transcript, copy: copyPath(journal))
        let left = Self.notes(on: copied)
        if !left.isEmpty { journal.notes = (journal.notes ?? []) + left }
        prompt.hasJobs = copied.kept.contains(.jobs)
        if copied.lost.contains(.goal) { prompt.work.goal = nil }
        let folder = filesFolder(journal)
        if prompt.work.hasWorkflows || access(folder + "/tool-results", F_OK) == 0 { prompt.filesFolder = folder }
    }

    /// What the user has to be told of a copy, each in a sentence.
    private static func notes(on copied: CopiedConversation) -> [String] {
        var notes: [String] = []
        if copied.lost.contains(.jobs) { notes.append("The scheduled jobs did not come along. Have Claude create them again.") }
        if copied.lost.contains(.goal) { notes.append("The goal did not come along. Set it again with /goal.") }
        if copied.lost.contains(.points) { notes.append("The points /rewind goes back to did not come along.") }
        return notes
    }

    /// … and of what was still to be done. No words of theirs: the journal keeps this. `isTold`:
    /// the session is told, and says so itself.
    private static func notes(on cut: CutOff, isTold: Bool) -> [String] {
        var notes: [String] = []
        for command in cut.waitingCommands { notes.append("\(command), which you had typed ahead, did not run. Type it again.") }
        guard !isTold else { return notes }
        if !cut.messages.isEmpty {
            notes.append("What you had typed ahead did not reach Claude: \(cut.messages.count) message\(cut.messages.count == 1 ? "" : "s"). Send it again.")
        }
        if !cut.usersCommands.isEmpty { notes.append("A command you had started with ! was stopped. Start it again.") }
        return notes
    }

    /// The pictures pasted into a session, by their number, where Claude Code puts them. They stay
    /// when it ends, until the system clears its temporary folder.
    private static func images(of session: String, cwd: String, tmp: String?) -> [Int: String] {
        let folder = "\(tmp ?? "/private/tmp")/claude-\(getuid())/\(ClaudeService.mangle(cwd))/\(session)/images"
        return ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []).reduce(into: [:]) {
            if let number = Int(($1 as NSString).deletingPathExtension) { $0[number] = "\(folder)/\($1)" }
        }
    }

    /// From here on the conversation is the copy's: its questions, its queue, its place in the
    /// lists. Before the copy starts, so that the first thing it asks for is there already.
    func record(_ journal: MoveJournal) throws {
        try setup.store.recordMove(from: journal.oldSession, to: journal.newSession)
        try queues.follow(from: journal.oldSession, to: journal.newSession)
    }

    /// The copy runs: what the old session says after this would be another conversation.
    private func recordEnd(_ journal: MoveJournal) {
        try? setup.store.finishMove(from: journal.oldSession, to: journal.newSession)
        try? queues.follow(from: journal.oldSession, to: journal.newSession)
    }

    func unrecord(_ journal: MoveJournal) {
        guard (try? setup.store.conversations())?.moves[journal.oldSession]?.to == journal.newSession else { return }
        try? setup.store.cancelMove(from: journal.oldSession)
        try? queues.follow(from: journal.newSession, to: journal.oldSession)
    }

    /// Starts the original again where the copy was to run.
    private func goBack(_ journal: inout MoveJournal, _ original: SupervisedCommand, because reason: String, notes: [String] = [],
                        _ progress: Progress) async throws -> MoveJournal {
        (journal.problem, journal.notes) = (reason, notes.isEmpty ? nil : notes)
        try? enter(.returning, &journal, progress)
        // The copy may be up and stuck: it goes first. It is this move's own, by its run.
        // By its start as well: whatever ran there before the session was asked to end is not.
        if let copy = runs.run(journal.run)?.child, copy != journal.old, let ending = journal.ending, copy.startDate >= ending {
            _ = await end(copy, writing: copyPath(journal))
        }
        unrecord(journal)
        if let failure = await start(original, session: journal.oldSession, in: journal.from, run: journal.run) {
            throw lose(&journal, "\(reason) Then the session did not start again: \(failure)", progress)
        }
        discardCopy(journal)
        finish(.returned, &journal, progress)
        return journal
    }

    /// Deletes the copy of a move that did not happen, unless something was said in it. The
    /// original is still there, and two of one conversation would only confuse. The mirror's
    /// link goes too, or the mirror would bring the copy back.
    func discardCopy(_ journal: MoveJournal) {
        guard !isInUse(journal) else { return }
        // The transcript itself, what lies beside it, and its second name in the mirror.
        try? TranscriptMirror().purge(sessionId: journal.newSession, accounts: [MirrorAccount(key: accountKey(journal.to), configDir: journal.to)],
                                      canonicalDir: setup.canonicalDir)
        // Nor does what came with it stay; but what somebody has used there since does.
        for added in (journal.added ?? []).reversed() {
            guard let source = added.source else { rmdir(added.path); continue }
            if FileManager.default.contentsEqual(atPath: source, andPath: added.path) { try? FileManager.default.removeItem(atPath: added.path) }
        }
    }

    /// Something was said in the copy since it was made. A journal that could not be written to the
    /// end does not know when that was: then it is what the original does not have.
    private func isInUse(_ journal: MoveJournal) -> Bool {
        guard let said = TranscriptTail.preview(path: copyPath(journal))?.at else { return false }
        if let copied = journal.times[MoveJournal.Step.copied.rawValue] { return said.timeIntervalSince1970 > copied }
        guard journal.isRecovered == true else { return false }
        return TranscriptTail.preview(path: journal.transcript)?.at.map { said > $0 } ?? true
    }

    // MARK: - After a crash

    /// Settles every move that nobody carries on: at the start of Brow, and before a new move.
    /// Returns the journals it settled, each at one of the four ends.
    public func recover(now: Date = Date()) async -> [MoveJournal] {
        var settled: [MoveJournal] = []
        for journal in journals.all(now: now) where !journal.step.isOver {
            // A move under way holds its lock. Whether its process still runs says less: it may be
            // this one, with a move behind it whose last word did not get onto the disk.
            guard let lock = try? journals.lock(journal.root) else { continue }
            defer { withExtendedLifetime(lock) {} }
            guard var journal = journals.latest(journal), !journal.step.isOver else { continue }
            await settle(&journal, now: now)
            if journal.step.isOver { settled.append(journal) }
        }
        return settled
    }

    private func settle(_ journal: inout MoveJournal, now: Date) async {
        let quiet: Progress = { _ in }
        journal.isRecovered = true
        takeBack(&journal)
        // It had not been asked to end. When it is gone all the same, its user has left it.
        if journal.step == .planned, !journal.wasClosed { return finish(.kept, &journal, quiet) }
        // Asked to end or not, it is still there: give it the time an end takes.
        if journal.old.isRunning {
            let old = journal.old
            guard journal.step == .ending, await wait(patience.end, for: { !old.isRunning }) else {
                return finish(.kept, &journal, quiet)
            }
        }
        // A supervisor without its mover starts the original again by itself, in a moment.
        let (id, from, to, oldSession, newSession) = (journal.run, journal.from, journal.to, journal.oldSession, journal.newSession)
        if runs.run(id)?.supervisor.isRunning == true {
            // Its mover may still be there, and have given up on it.
            if runs.run(id)?.child == nil, !runs.hasNext(id) { runs.fallBack(id) }
            _ = await wait(patience.start, every: 50_000_000) {
                Self.isOpen(oldSession, in: from) || Self.isOpen(newSession, in: to) || runs.run(id)?.supervisor.isRunning != true
            }
        }
        if Self.isOpen(newSession, in: to) { return finish(.moved, &journal, quiet) }
        // By this supervisor, or by the user in the meantime.
        if Self.isOpen(oldSession, in: from) {
            unrecord(journal)
            discardCopy(journal)
            journal.problem = journal.problem ?? "Brow was closed in the middle of the move."
            return finish(.returned, &journal, quiet)
        }
        // The copy had come up after all, and its user is through with it for now.
        if isInUse(journal) { return finish(.moved, &journal, quiet) }
        // Nothing runs. Go on to the end where the copy is whole, back otherwise; but only in
        // the shell the session has left, and only while its user may still be waiting for it.
        let isRecent = now.timeIntervalSince1970 - journal.at < Self.recoverWithin
        let hasCopy = [.copied, .starting].contains(journal.step) && access(copyPath(journal), R_OK) == 0
        if isRecent, let place = journal.place, place.isAtPrompt, let original = journal.original, let copy = journal.copy {
            let work = OpenWork.left(by: journal)
            let cut = CutOff.read(transcript: journal.transcript, since: journal.old.startDate, ending: journal.ending, shells: [], hasOthers: true)
            let wasWorking = journal.wasWorking || !cut.isEmpty
            let images = Self.images(of: oldSession, cwd: journal.cwd, tmp: original.set["CLAUDE_CODE_TMPDIR"])
            let prompt = { (moved: Bool) in
                wasWorking ? ContinuePrompt(moved: moved, work: work, stoppedCommands: cut.commands, messages: cut.messages, images: images).text : nil
            }
            // The hold of the move that was cut off, unless its supervisor has gone with it.
            let draft = runs.hold(id)?.fallback.draft
            let back = Self.prompted(original, prompt(false), draft: draft)
            try? hold(journal.run, "Starting this session again…", fallback: back)
            if await seat(journal.run, in: place, isSeated: false, title: "", cwd: journal.cwd, app: nil, inNewTab: false) {
                if hasCopy, (try? record(journal)) != nil,
                   await start(Self.prompted(copy, prompt(true), draft: draft), session: newSession, in: to, run: id) == nil {
                    return finish(.moved, &journal, quiet)
                }
                let reason = "Brow was closed in the middle of the move."
                _ = try? await goBack(&journal, back, because: reason, quiet)
                if journal.step.isOver { return }
            }
        }
        // It was closed before, and is so again: nothing has been taken from it.
        if journal.wasClosed { return await giveUp(&journal, because: "Brow was closed before the session was open.", quiet) }
        _ = lose(&journal, "Brow was closed in the middle of the move.", quiet)
    }

    /// true: in the middle of something, false: waiting for its user. `hasOwnCommand`: the user
    /// runs a command in it ("!"), which makes it busy whatever its turn is.
    static func isWorking(_ session: RegisteredSession, turn: SessionPreview.Turn, hasOwnCommand: Bool = false) -> Bool {
        switch session.status {
        case .busy: return !hasOwnCommand || turn == .working || turn == .tool || turn == .failed
        // Its turn is over, and it goes on by itself when what it started in the background is
        // done. What that is may be nowhere to be found; that it waits is certain.
        case .shell: return true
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
    static func shells(under pid: pid_t) -> [String] {
        ProcessTable.userProcesses().filter { $0.ppid == pid && TerminalPlace.shells.contains($0.name) }
            .compactMap { ProcessTable.arguments(of: $0.pid, keeping: { _ in false })?.argv }
            .filter { $0.count > 2 && $0[1] == "-c" }.map { $0[2] }
    }

    func hold(_ run: String, _ message: String, fallback: SupervisedCommand) throws {
        try runs.setHold(SupervisorRuns.Hold(message: message, fallback: fallback), for: run)
    }

    func enter(_ step: MoveJournal.Step, _ journal: inout MoveJournal, _ progress: Progress) throws {
        journal.step = step
        if step == .planned { journal.claude = ClaudeService.version(of: setup.claude) }
        journal.at = Date().timeIntervalSince1970
        journal.times[step.rawValue] = journal.at
        try journals.write(journal)
        progress(step)
    }

    /// `enter`, from the moment on when the session has ended: a full disk stops the journal, and
    /// nothing else. What is missing in it `recover` finds out by looking at what runs.
    func note(_ step: MoveJournal.Step, _ journal: inout MoveJournal, _ progress: Progress) {
        do { try enter(step, &journal, progress) } catch { progress(step) }
    }

    func finish(_ step: MoveJournal.Step, _ journal: inout MoveJournal, _ progress: Progress) {
        if step == .moved { recordEnd(journal) }
        journal.original = nil
        journal.copy = nil
        journal.added = nil
        runs.clearHold(journal.run)
        // Whatever is still there to be started would start when this session ends.
        runs.clearNext(journal.run)
        // No supervisor has come up that would do it at its end.
        if runs.run(journal.run) == nil { runs.forget(journal.run) }
        note(step, &journal, progress)
        if step == .moved { learn(from: &journal) }
    }

    private func lose(_ journal: inout MoveJournal, _ reason: String, _ progress: Progress) -> MoveProblem {
        let how = resume(journal)
        unrecord(journal)
        discardCopy(journal)
        journal.problem = reason
        finish(.lost, &journal, progress)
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
    func end(_ process: ProcessIdentity, writing transcript: String) async -> Bool {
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

    func wait(_ limit: TimeInterval, every step: UInt64 = 10_000_000, for condition: () -> Bool) async -> Bool {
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
    func placeInAccount(_ journal: MoveJournal) -> String {
        "\(journal.to)/projects/\(ClaudeService.mangle(journal.cwd))/\(journal.oldSession).jsonl"
    }

    /// The original as the target account's own: a link there for as long as it is copied,
    /// unless the accounts share the folder and it is there anyway. Between two disks there is no
    /// such link, and a copy does as well. nil: it could not be put there, or something else by
    /// its name is, and it is copied from where it is. The old versions of the files it has
    /// changed are lent with it, or the copy would have no points to go back to.
    func lend(_ journal: MoveJournal) -> String? {
        let own = placeInAccount(journal)
        if journal.lent != nil {
            try? FileManager.default.createDirectory(atPath: (own as NSString).deletingLastPathComponent, withIntermediateDirectories: true,
                                                     attributes: [.posixPermissions: 0o700])
            if link(journal.transcript, own) != 0, errno != EEXIST { lendCopy(journal, as: own) }
        }
        let (mine, theirs) = Self.fileHistories(journal)
        if access(mine, F_OK) == 0, FileStat(theirs) == nil {
            try? FileManager.default.createDirectory(atPath: (theirs as NSString).deletingLastPathComponent, withIntermediateDirectories: true,
                                                     attributes: [.posixPermissions: 0o700])
            symlink(mine, theirs)
        }
        guard let there = FileStat(own) else { return nil }
        return there.inode == FileStat(journal.transcript)?.inode || Self.isLent(own, by: journal) ? own : nil
    }

    /// Marked before it gets its name: whatever happens then, the copy is known for what it is.
    func lendCopy(_ journal: MoveJournal, as own: String) {
        let draft = Self.lentDraft(journal, own)
        let id = Data(journal.id.utf8)
        guard copyfile(journal.transcript, draft, nil, copyfile_flags_t(COPYFILE_CLONE | COPYFILE_EXCL)) == 0,
              id.withUnsafeBytes({ setxattr(draft, Self.lentMark, $0.baseAddress, $0.count, 0, XATTR_NOFOLLOW) }) == 0,
              renamex_np(draft, own, UInt32(RENAME_EXCL)) == 0 else { unlink(draft); return }
    }

    private static let lentMark = "brow.lent"
    private static func lentDraft(_ journal: MoveJournal, _ own: String) -> String {
        (own as NSString).deletingLastPathComponent + "/.\(journal.id).lent"
    }

    private static func isLent(_ path: String, by journal: MoveJournal) -> Bool {
        var id = [UInt8](repeating: 0, count: 64)
        let count = getxattr(path, lentMark, &id, id.count, 0, XATTR_NOFOLLOW)
        return count > 0 && id.prefix(count).elementsEqual(journal.id.utf8)
    }

    /// Where both accounts keep the old versions of the files the original has changed.
    private static func fileHistories(_ journal: MoveJournal) -> (mine: String, theirs: String) {
        ("\(journal.from)/file-history/\(journal.oldSession)", "\(journal.to)/file-history/\(journal.oldSession)")
    }

    func takeBack(_ journal: inout MoveJournal) {
        if let own = journal.lent { unlink(Self.lentDraft(journal, own)) }
        // Only what is the original's other name.
        if let own = journal.lent, let link = FileStat(own),
           (link.links > 1 && link.inode == FileStat(journal.transcript)?.inode) || Self.isLent(own, by: journal) { unlink(own) }
        let (mine, theirs) = Self.fileHistories(journal)
        if mine != theirs, (try? FileManager.default.destinationOfSymbolicLink(atPath: theirs)) == mine { unlink(theirs) }
        journal.lent = nil
    }

    /// Everything Claude Code keeps beside a transcript and does not copy: without it the
    /// conversation cannot take up its subagents and workflows again, nor read the long outputs it
    /// was only given the path of. Also its task list. (The notes of the project's memory stay
    /// where they are: `SessionSettings`.) What could not be taken along is in the journal's
    /// notes, in words.
    func takeAlong(_ journal: inout MoveJournal) {
        guard access(copyPath(journal), F_OK) == 0 else { return }
        var notes: [String] = []
        // The copy's own files go with it when it goes.
        var ofTheCopy: [MoveJournal.Added] = [], added: [MoveJournal.Added] = []
        func add(_ source: String, to target: String, but left: Set<String> = [], _ what: String, _ list: inout [MoveJournal.Added]) {
            let failed = Self.fill(target, from: source, but: left, &list)
            if failed > 0 { notes.append("\(failed) of the \(what) could not be copied.") }
        }
        // Its name is in the copy, and the summary of a compaction was made for the original.
        add(String(journal.transcript.dropLast(".jsonl".count)), to: String(copyPath(journal).dropLast(".jsonl".count)),
            but: ["custom-title.json", "precompact.json"], "files beside the conversation", &ofTheCopy)
        // Kept under the session's id, unless its user has named one with the variable.
        let (mine, theirs) = (journal.original?.set[Self.taskList] ?? journal.oldSession, journal.copy?.set[Self.taskList] ?? journal.newSession)
        if !mine.contains("/") { add("\(journal.from)/tasks/\(mine)", to: "\(journal.to)/tasks/\(theirs)", "tasks", &added) }
        journal.notes = notes.isEmpty ? nil : notes
        journal.added = added.isEmpty ? nil : added
    }

    /// For a copy that is told to call `wait` again. From its note of the old one Claude Code would go
    /// on with that, take Brow's server for another one under another account, and tell the copy not
    /// to call the tool again.
    func forgetWaits(_ journal: MoveJournal) {
        let folder = filesFolder(journal) + "/mcp-tasks", fm = FileManager.default
        for name in (try? fm.contentsOfDirectory(atPath: folder)) ?? [] {
            guard let data = fm.contents(atPath: "\(folder)/\(name)"),
                  let note = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  note["serverName"] as? String == "plugin:\(ClaudePlugin.name):brow" else { continue }
            try? fm.removeItem(atPath: "\(folder)/\(name)")
        }
    }

    /// Copies into `target` whatever `source` has and it has not (clones, on APFS), and never
    /// replaces anything. Returns how many files or folders could not be copied; what was goes
    /// into `added`.
    static func fill(_ target: String, from source: String, but left: Set<String> = [], _ added: inout [MoveJournal.Added]) -> Int {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: source),
              AccountReadiness.realPath(source) != AccountReadiness.realPath(target) else { return 0 }   // one shared folder
        do {
            var made: [String] = []
            var missing = target
            while !fm.fileExists(atPath: missing), missing.count > 1 {
                made.append(missing)
                missing = (missing as NSString).deletingLastPathComponent
            }
            try fm.createDirectory(atPath: target, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            added += made.reversed().map { .init(path: $0) }
        } catch { return names.count }
        return names.filter { !left.contains($0) }.reduce(0) { failed, name in
            let (mine, theirs) = ("\(source)/\(name)", "\(target)/\(name)")
            var isFolder: ObjCBool = false
            if fm.fileExists(atPath: theirs, isDirectory: &isFolder) { return failed + (isFolder.boolValue ? fill(theirs, from: mine, &added) : 0) }
            // A folder with all that is in it, at once: thousands of files in the time of one.
            if clonefile(mine, theirs, UInt32(CLONE_NOFOLLOW)) != 0 {
                // Another disk, or something in it that cannot be read: file by file, and only that is left out.
                if fm.fileExists(atPath: mine, isDirectory: &isFolder), isFolder.boolValue, FileStat(mine)?.isLink == false {
                    return failed + fill(theirs, from: mine, &added)
                }
                guard (try? fm.copyItem(atPath: mine, toPath: theirs)) != nil else { return failed + 1 }
            }
            added.append(.init(source: mine, path: theirs))
            return failed
        }
    }

    /// The folder beside the copy.
    private func filesFolder(_ journal: MoveJournal) -> String { String(copyPath(journal).dropLast(".jsonl".count)) }

    /// Where Claude Code puts the copy: in the folder named after the one it was made in.
    func copyPath(_ journal: MoveJournal) -> String { copyPath(of: journal.newSession, in: journal.to, cwd: journal.cwd) }

    private func copyPath(of session: String, in configDir: String, cwd: String) -> String {
        "\(configDir)/projects/\(ClaudeService.mangle(cwd))/\(session).jsonl"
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

    /// Has the supervisor of `run` start `command`, and waits until `session` is open, for
    /// `limit` at most. nil: it is. Otherwise what went wrong.
    func start(_ command: SupervisedCommand, session: String, in configDir: String, run: String, within limit: TimeInterval? = nil) async -> String? {
        let limit = limit ?? patience.start
        let starts = runs.run(run)?.starts ?? 0
        do { try runs.setNext(command, for: run) } catch { return error.inWords }
        var failure: String?
        let isUp = await wait(limit, every: 20_000_000) {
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
        return isUp ? nil : "Claude Code did not open the conversation in \(Int(limit)) seconds."
    }
}

/// Why a session is not moved, or not any more running, in words for the user.
public enum MoveProblem: Error, Sendable, Equatable, CustomStringConvertible {
    case notInTerminal
    case halfInBackground
    case notRunningOnce
    /// Asked to be opened, and open already.
    case isRunning
    /// The folder it ran in.
    case folderGone(String)
    case fromInside
    case suspended
    /// A file the session was started with, as it was given.
    case fileGone(String)
    case alreadyThere(String)
    case alreadyMoving
    /// Closed, and somebody is opening it just now.
    case alreadyOpening
    case nothingSaved
    /// A closed session without a transcript Claude Code could open it from.
    case nothingToOpen
    case notOnALogin
    case signedOut(String)
    case notReady(String, AccountReadiness.Obstacle)
    case cannotStay(TerminalPlace.Obstacle)
    case cannotCopy(String)
    case noAnswer(seconds: Int)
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
        case .isRunning:
            return "This session is running already."
        case .folderGone(let folder):
            return "The folder \((folder as NSString).abbreviatingWithTildeInPath) is not there any more."
        case .fromInside:
            return "A session cannot move itself. Run this in another terminal."
        case .suspended:
            return "This session is suspended. Bring it back with fg and try again."
        case .fileGone(let file):
            return "\((file as NSString).lastPathComponent), which this session was started with, is gone. Without it the session cannot"
                + " start again."
        case .alreadyThere(let account):
            return "This session already runs on \(account)."
        case .alreadyMoving:
            return "This session is being moved already."
        case .alreadyOpening:
            return "This session is being opened already."
        case .nothingSaved:
            return "There is no saved conversation to move. Either nothing has been said in this session yet, or its transcript"
                + " was deleted: then it is only in the terminal, and closing the session loses it."
        case .nothingToOpen:
            return "There is no transcript of this session that can be opened."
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
        case .notReady(let account, .brokenLink):
            return "The folder \(account) keeps this project's sessions in is a link that leads nowhere."
                + " Repair it on the card of \(account) in Brow's Settings, and try again."
        case .cannotStay(let obstacle):
            return "This session cannot be started again in place. \(obstacle.sentence) It can open in a new tab."
        case .cannotCopy(let words):
            return "Claude Code cannot copy this conversation: \(words)"
        case .noAnswer(let seconds):
            return "Claude Code did not answer in \(seconds) seconds. Try again."
        case .didNotEnd:
            return "The session did not end, so it was not moved."
        case .lost(let reason, let resume):
            return "\(reason) To open it: \(resume)"
        }
    }
}
