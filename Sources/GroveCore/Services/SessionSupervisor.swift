// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Darwin
import Foundation
import Synchronization

/// A command for a terminal, with the folder it runs in and what it changes in the
/// environment it finds there.
public struct SupervisedCommand: Codable, Sendable, Equatable {
    /// A path, or a name looked up in `PATH`.
    public var executable: String
    public var arguments: [String]
    public var set: [String: String]
    public var unset: [String]
    /// nil: the folder the supervisor is in.
    public var cwd: String?
    /// What its user had typed and not sent (`SessionDraft`), for the input box of the session
    /// this starts. It is in the supervisor's own files and nowhere else.
    var draft: String?

    public init(executable: String, arguments: [String], set: [String: String] = [:], unset: [String] = [],
                cwd: String? = nil) {
        self.executable = executable
        self.arguments = arguments
        self.set = set
        self.unset = unset
        self.cwd = cwd
    }
}

/// How a supervisor and whoever moves its session talk: through three small files in
/// `SessionFolders.runs`, named after the run. No signal and no socket, so either side can
/// be of another version of Brow, or gone.
///
///  - `<run>.json`: the supervisor about itself, and the process it runs.
///  - `<run>.hold.json`: written by the mover before it ends the session. A supervisor whose
///    child exits then waits for the next command instead of exiting too.
///  - `<run>.next.json`: the next command, taken (and deleted) by the supervisor.
public struct SupervisorRuns: Sendable {
    public struct Run: Codable, Sendable, Equatable {
        public var v = 1
        public let id: String
        public let supervisor: ProcessIdentity
        /// What runs under it now; nil between two commands.
        public var child: ProcessIdentity?
        /// How the last child ended, as a shell counts it.
        public var lastExit: Int32?
        /// How many commands it has started or tried to.
        public var starts = 0
    }

    public struct Hold: Codable, Sendable, Equatable {
        public var v = 1
        public let mover: ProcessIdentity
        /// Seconds since 1970.
        public let at: Double
        /// The line the terminal shows meanwhile.
        public let message: String
        /// What to run when the mover is gone without having said: the session as it was.
        public let fallback: SupervisedCommand

        public init(mover: ProcessIdentity = .current, at: Date = Date(), message: String, fallback: SupervisedCommand) {
            self.mover = mover
            self.at = at.timeIntervalSince1970
            self.message = message
            self.fallback = fallback
        }
    }

    let folder: URL

    public init(folders: SessionFolders) { folder = folders.runs }

    public static func newID() -> String { String(UUID().uuidString.prefix(8)).lowercased() }

    /// A run's id goes into a file name and a command line.
    public static func isID(_ text: String) -> Bool {
        !text.isEmpty && text.count <= 36 && text.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
    }

    func runFile(_ id: String) -> URL { folder.appendingPathComponent(id + ".json") }
    func holdFile(_ id: String) -> URL { folder.appendingPathComponent(id + ".hold.json") }
    func nextFile(_ id: String) -> URL { folder.appendingPathComponent(id + ".next.json") }
    /// The settings of a session, for one whose own were in a file (`LaunchSettings`). A move has
    /// two of them at hand: the original's and the copy's.
    func settingsFile(_ id: String, session: String) -> URL { folder.appendingPathComponent("\(id).\(session).settings.json") }

    public func run(_ id: String) -> Run? { PrivateFile.read(Run.self, from: runFile(id)) }
    public func hold(_ id: String) -> Hold? { PrivateFile.read(Hold.self, from: holdFile(id)) }
    public func setHold(_ hold: Hold, for id: String) throws { try PrivateFile.write(hold, to: holdFile(id)) }
    public func clearHold(_ id: String) { PrivateFile.remove(holdFile(id)) }
    public func setNext(_ command: SupervisedCommand, for id: String) throws { try PrivateFile.write(command, to: nextFile(id)) }
    func clearNext(_ id: String) { PrivateFile.remove(nextFile(id)) }
    public func hasNext(_ id: String) -> Bool { access(nextFile(id).path, F_OK) == 0 }

    /// The next command, once: whoever renames the file has it.
    func takeNext(_ id: String) -> SupervisedCommand? {
        let taken = folder.appendingPathComponent(".\(id).taken-\(getpid())")
        guard rename(nextFile(id).path, taken.path) == 0 else { return nil }
        defer { unlink(taken.path) }
        return PrivateFile.read(SupervisedCommand.self, from: taken) ?? PrivateFile.read(Hold.self, from: taken)?.fallback
    }

    /// Has the supervisor start the session as it was, at once. A new name for a file that is
    /// there already: it works on a disk that takes no new one.
    @discardableResult
    func fallBack(_ id: String) -> Bool { rename(holdFile(id).path, nextFile(id).path) == 0 }

    func record(_ run: Run) { try? PrivateFile.write(run, to: runFile(run.id)) }

    func forget(_ id: String) {
        for file in [runFile(id), holdFile(id), nextFile(id)] { PrivateFile.remove(file) }
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        for name in names where name.hasPrefix(id + ".") && name.hasSuffix(".settings.json") {
            PrivateFile.remove(folder.appendingPathComponent(name))
        }
    }

    /// Every supervisor that runs now. What dead ones left behind is deleted on the way,
    /// unless a hold there still waits for one that is being started.
    public func live() -> [Run] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        // Asked for by a mover that has gone since, and never come up.
        for id in names.filter({ $0.hasSuffix(".hold.json") }).map({ String($0.dropLast(".hold.json".count)) }) where !names.contains(id + ".json") {
            if let hold = self.hold(id), !hold.mover.isRunning, Date().timeIntervalSince1970 - hold.at > SessionSupervisor.holdLimit { forget(id) }
        }
        return names.filter { $0.hasSuffix(".json") && Self.isID(String($0.dropLast(5))) }.sorted().compactMap { name in
            guard let run = PrivateFile.read(Run.self, from: folder.appendingPathComponent(name)) else { return nil }
            if run.supervisor.isRunning { return run }
            if hold(run.id)?.mover.isRunning != true { forget(run.id) }
            return nil
        }
    }

    /// The supervisor that runs `pid`: its parent, or that one's, when a wrapper stands between
    /// them.
    ///
    /// Being further up is not enough. A session can have started another one, in a terminal of
    /// its own (a script, tmux). That one is no concern of the supervisor's: ended, it would
    /// have been waited for in vain, and the session around it taken for its copy, and ended too.
    /// Whatever a supervisor runs is in its process group, and nothing in another terminal is.
    public func supervising(_ pid: pid_t) -> Run? {
        let runs = live()
        guard !runs.isEmpty, let group = ProcessTable.kin(of: pid)?.group else { return nil }
        for ancestor in ProcessTable.ancestors(of: pid) {
            guard ancestor.group == group else { return nil }
            if let run = runs.first(where: { $0.supervisor.pid == ancestor.pid }) { return run }
        }
        return nil
    }
}

/// `brow run`: stays in a terminal between the shell and a session, so that the session can
/// be ended and started again as another one, under another account, in the same place.
///
/// It is not a terminal inside the terminal. The child shares the terminal and the process
/// group with it, so keys, the window's size and Ctrl-C reach the child as they would
/// without it, and nothing it prints passes through here. The supervisor only waits; when
/// the child stops it stops, and when the child ends it ends the same way, unless a mover
/// has told it to wait for the next command.
public final class SessionSupervisor {
    private let runs: SupervisorRuns
    private let id: String
    private let terminal: Int32 = STDIN_FILENO
    /// The terminal as the shell had left it.
    private var original: termios?
    /// The terminal has been taken over between two commands, and is to be given back.
    private var hasSwitched = false
    private var isQuiet = false
    private var hasRun = false

    /// How long a hold is believed: longer than any move takes.
    static let holdLimit: TimeInterval = 180
    /// What a session leaves switched on when it goes: the keyboard protocol, mouse and
    /// focus reports, bracketed paste, a hidden cursor, the alternate screen.
    static let reset = "\u{1B}[<u\u{1B}[?1006l\u{1B}[?1002l\u{1B}[?1004l\u{1B}[?2004l\u{1B}[?25h\u{1B}[?1049l"

    /// The child signals go on to, for the handler, which can reach nothing else. Both atomic: a
    /// signal comes at any moment, and one that found a plain variable just being set would end
    /// the run, by Swift's check for overlapping access.
    private static let child = Atomic<pid_t>(0)
    /// The signal that ends the run itself: SIGHUP, the terminal is gone; or SIGTERM with no
    /// child to hand it to.
    private static let stopSignal = Atomic<Int32>(0)
    private static var isStopped: Bool { stopSignal.load(ordering: .sequentiallyConsistent) != 0 }

    /// A draft on its way into a session's input box, key by key.
    private struct Typing: Sendable {
        /// The session's process; 0: nothing is typed, or nothing more.
        var reader: pid_t = 0
        /// The session may not have read all of it yet.
        var isUnread = false
    }
    private static let typing = Mutex(Typing())

    public init(runs: SupervisorRuns, id: String) {
        self.runs = runs
        self.id = id
    }

    /// Runs `command`, or, without one, whatever a mover has left or will leave for this id.
    /// Returns the exit code to end with; ends by the child's own signal itself.
    public func run(_ command: SupervisedCommand?) -> Int32 {
        guard let me = ProcessIdentity(pid: getpid()) else { return 1 }
        var state = SupervisorRuns.Run(id: id, supervisor: me)
        var attributes = termios()
        if tcgetattr(terminal, &attributes) == 0 { original = attributes }
        takeSignals()
        runs.record(state)
        defer { runs.forget(id) }

        let isExpected = runs.hold(id) != nil || runs.hasNext(id)
        var next = command ?? (isExpected ? wait(startedWaiting: Date()) : nil)
        if next == nil, command == nil, !Self.isStopped {
            restoreTerminal()
            // Called off, it is for the one who did it to say why.
            if !isExpected { complain("nothing to run for \(id)") }
            return 1
        }
        while let current = next {
            let started = Date()
            var error: Int32 = 0
            state.starts += 1
            guard let pid = spawn(current, error: &error) else {
                state.lastExit = 127
                runs.record(state)
                // A move still under way may have something else to try.
                if let other = afterExit(childStarted: started, code: nil) { next = other; continue }
                restoreTerminal()
                complain("\(current.executable): \(String(cString: strerror(error)))")
                return 127
            }
            state.child = ProcessIdentity(pid: pid)
            state.lastExit = nil
            runs.record(state)
            if let draft = current.draft { type(draft, for: current, pid) }
            let status = follow(pid)
            state.child = nil
            state.lastExit = Self.shellCode(status)
            runs.record(state)
            next = Self.isStopped ? nil : afterExit(childStarted: started, code: state.lastExit)
            if next == nil {
                restoreTerminal()
                runs.forget(id)                 // the child's signal may end this process at once
                return end(like: status)
            }
        }
        restoreTerminal()
        return 128 + Self.stopSignal.load(ordering: .sequentiallyConsistent)
    }

    // MARK: - The child

    private func spawn(_ command: SupervisedCommand, error: inout Int32) -> pid_t? {
        var environment = ProcessInfo.processInfo.environment
        command.unset.forEach { environment[$0] = nil }
        environment.merge(command.set) { $1 }

        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        var defaults = sigset_t()
        sigemptyset(&defaults)
        for signal in [SIGINT, SIGQUIT, SIGTSTP, SIGTTIN, SIGTTOU, SIGTERM, SIGHUP, SIGPIPE, SIGCHLD] {
            sigaddset(&defaults, signal)
        }
        var mask = sigset_t()
        sigemptyset(&mask)
        posix_spawnattr_setsigdefault(&attributes, &defaults)
        posix_spawnattr_setsigmask(&attributes, &mask)
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK))
        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        if let cwd = command.cwd { posix_spawn_file_actions_addchdir(&actions, cwd) }

        let argv = ([command.executable] + command.arguments).map { strdup($0) } + [nil]
        let envp = environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { (argv + envp).forEach { free($0) } }
        var pid: pid_t = 0
        error = command.executable.contains("/")
            ? posix_spawn(&pid, command.executable, &actions, &attributes, argv, envp)
            : posix_spawnp(&pid, command.executable, &actions, &attributes, argv, envp)
        guard error == 0 else { return nil }
        Self.child.store(pid, ordering: .sequentiallyConsistent)
        // One that came while it was being started was meant for it too.
        if Self.isStopped { kill(pid, Self.stopSignal.load(ordering: .sequentiallyConsistent)) }
        hasRun = true
        isQuiet = false
        return pid
    }

    /// Writes `draft` into the input box of the session `command` has started, once there is one.
    /// By the terminal, which takes keys from any process in it, and not by an option of Claude
    /// Code's: a process's arguments are for everybody to read.
    private func type(_ draft: String, for command: SupervisedCommand, _ pid: pid_t) {
        guard let flag = command.arguments.firstIndex(of: "--resume"), let session = command.arguments.dropFirst(flag + 1).first else { return }
        let configDir = command.set[ProcessArguments.configDirName] ?? NSHomeDirectory() + "/.claude"
        Self.typing.withLock { $0 = Typing(reader: pid) }
        let terminal = terminal, isWanted = { @Sendable in Self.typing.withLock { $0.reader == pid } }
        let unread = { @Sendable () -> Int32 in
            var count: Int32 = 0
            return ioctl(terminal, Self.unreadKeys, &count) == 0 ? count : 0
        }
        Thread.detachNewThread {
            // Keys that come before the session has a status are lost: it is loading still, or
            // asks its user something first.
            let deadline = Date().addingTimeInterval(Self.holdLimit)
            while !SessionRegistry.sessions(configDir: configDir).contains(where: { $0.sessionId == session && $0.status != nil }) {
                guard isWanted(), Date() < deadline else { return }
                usleep(50_000)
            }
            for var key in SessionDraft.keys(for: draft) {
                // The terminal keeps about a thousand, and drops the ones after them.
                while unread() > 512, isWanted() { usleep(2_000) }
                let isTyped = Self.typing.withLock { typing in
                    guard typing.reader == pid, ioctl(terminal, TIOCSTI, &key) == 0 else { return false }
                    typing.isUnread = true
                    return true
                }
                guard isTyped else { return }
            }
            while unread() > 0, isWanted() { usleep(2_000) }
            Self.typing.withLock { if $0.reader == pid { $0 = Typing() } }
        }
    }

    /// Before anybody else reads the terminal: what the session has not read of its draft goes.
    /// The shell would run it, line by line.
    private func dropDraft(_ typing: inout Typing) {
        guard typing.isUnread else { return }
        tcflush(terminal, TCIFLUSH)
        typing = Typing()
    }

    /// `FIONREAD`, which Swift does not import.
    private static let unreadKeys: UInt = 0x4004_667F

    /// Waits for the child's end, stopping and going on with it.
    private func follow(_ pid: pid_t) -> Int32 {
        defer { Self.child.store(0, ordering: .sequentiallyConsistent) }
        while true {
            var status: Int32 = 0
            let got = waitpid(pid, &status, WUNTRACED)
            if got < 0 {
                if errno == EINTR { continue }
                return 0
            }
            guard status & 0x7F == 0x7F else {                      // WIFSTOPPED
                Self.typing.withLock { dropDraft(&$0); $0 = Typing() }
                return status
            }
            // Ctrl-Z, or the session stopping itself: the shell watches this process, not the
            // child, so this one stops as well, by the same signal. `fg` wakes the whole group.
            // Under the lock: until then nothing is typed.
            Self.typing.withLock { dropDraft(&$0); stop(by: (status >> 8) & 0xFF) }
            if ProcessTable.kin(of: pid)?.isStopped == true { kill(pid, SIGCONT) }
        }
    }

    private func stop(by number: Int32) {
        guard number != SIGSTOP else { kill(getpid(), SIGSTOP); return }
        signal(number, SIG_DFL)
        kill(getpid(), number)
        signal(number, SIG_IGN)
    }

    private func takeSignals() {
        // Typed at the terminal, these reach the child by themselves, and what it does about
        // them is its own business.
        for number in [SIGINT, SIGQUIT, SIGTSTP, SIGTTIN, SIGTTOU] { signal(number, SIG_IGN) }
        // Sent to this process, they are meant for the session. Both numbers are made before the
        // first can come: that takes a lock, which a handler must not wait for.
        Self.child.store(0, ordering: .sequentiallyConsistent)
        Self.stopSignal.store(0, ordering: .sequentiallyConsistent)
        for number in [SIGTERM, SIGHUP] {
            signal(number) { received in
                let child = SessionSupervisor.child.load(ordering: .sequentiallyConsistent)
                if child == 0 || received == SIGHUP { SessionSupervisor.stopSignal.store(received, ordering: .sequentiallyConsistent) }
                if child > 0 { kill(child, received) }
            }
        }
    }

    /// Ends as the child did, so that the shell sees what it would have seen without a
    /// supervisor.
    private func end(like status: Int32) -> Int32 {
        let number = status & 0x7F
        guard number != 0 else { return (status >> 8) & 0xFF }
        var limit = rlimit(rlim_cur: 0, rlim_max: 0)
        setrlimit(RLIMIT_CORE, &limit)
        signal(number, SIG_DFL)
        kill(getpid(), number)
        usleep(100_000)
        return 128 + number
    }

    static func shellCode(_ status: Int32) -> Int32 {
        let number = status & 0x7F
        return number == 0 ? (status >> 8) & 0xFF : 128 + number
    }

    // MARK: - Between two commands

    /// How a session ends that a mover has ended (`SessionMover.end`), as a shell counts it.
    static let ended: Set<Int32> = [128 + SIGTERM, 128 + SIGHUP, 128 + SIGKILL]

    /// What to run now that the child has ended; nil: nothing, this was the end. `code`: how it
    /// ended, nil when it did not even start.
    private func afterExit(childStarted: Date, code: Int32?) -> SupervisedCommand? {
        guard let hold = runs.hold(id) else { return take() }
        let age = Date().timeIntervalSince1970 - hold.at
        guard age < Self.holdLimit else { return nil }
        if let code, !hold.mover.isRunning, !runs.hasNext(id) {
            // A mover that died after its new session was up has left the hold behind. The child
            // that ends now is not the one it was holding for.
            if childStarted.timeIntervalSince1970 > hold.at { return nil }
            // And one that died before it had ended the session: its user has left it.
            if !Self.ended.contains(code) { return nil }
        }
        return wait(startedWaiting: Date())
    }

    /// The next command: the mover's, or the session as it was once the mover is gone.
    private func wait(startedWaiting: Date) -> SupervisedCommand? {
        quietTerminal()
        var shown: String?
        var looks = 0
        defer { if shown != nil { say("\r\u{1B}[2K") } }
        while !Self.isStopped {
            if let next = take() { return next }
            // Let go without a command: the move was called off, and nothing is left to run.
            guard let hold = runs.hold(id) else { return take() }
            if shown != hold.message {
                shown = hold.message
                say("\r\u{1B}[2K" + hold.message)
            }
            looks += 1
            let late = Date().timeIntervalSince(startedWaiting) > Self.holdLimit
            if late || (looks % 10 == 0 && !hold.mover.isRunning) {
                runs.clearHold(id)
                return take() ?? hold.fallback
            }
            usleep(50_000)
        }
        return nil
    }

    private func take() -> SupervisedCommand? {
        guard runs.hasNext(id), let next = runs.takeNext(id) else { return nil }
        quietTerminal()
        return next
    }

    /// Clears what the ended session left switched on, and keeps keys typed meanwhile for the
    /// next one instead of echoing them. Ctrl-C and Ctrl-Z do nothing here.
    private func quietTerminal() {
        guard !isQuiet, var attributes = original else { return }
        isQuiet = true
        hasSwitched = true
        if hasRun { say(Self.reset) }
        attributes.c_lflag &= ~tcflag_t(ECHO | ICANON)
        withUnsafeMutableBytes(of: &attributes.c_cc) { $0[Int(VMIN)] = 1; $0[Int(VTIME)] = 0 }
        tcsetattr(terminal, TCSANOW, &attributes)
    }

    /// The shell gets its terminal back as it was. Only after a switch: otherwise what the
    /// session has done to it is between the two of them, as it would be without a supervisor.
    private func restoreTerminal() {
        guard hasSwitched, var attributes = original else { return }
        tcsetattr(terminal, TCSANOW, &attributes)
    }

    /// For the terminal; nothing when there is none.
    private func say(_ text: String) {
        guard original != nil else { return }
        _ = text.withCString { write(STDOUT_FILENO, $0, strlen($0)) }
    }

    private func complain(_ text: String) {
        FileHandle.standardError.write(Data("brow run: \(text)\n".utf8))
    }
}
