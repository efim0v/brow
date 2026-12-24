// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import CoreServices
import Darwin
import Foundation

/// Where a running session sits: the terminal device, the app that shows it, and the shell
/// that will have the terminal back once the session ends.
public struct TerminalPlace: Codable, Sendable, Equatable {
    public enum App: String, Codable, Sendable, Equatable {
        case cmux, terminal, iTerm

        public var name: String {
            switch self {
            case .cmux: return "cmux"
            case .terminal: return "Terminal"
            case .iTerm: return "iTerm2"
            }
        }
    }

    /// `/dev/ttys008`.
    public let tty: String
    public let app: App
    public let shell: ProcessIdentity
    /// The surface the session says it is on, from its environment: a hint, since a shell
    /// started from another surface's inherits that one's.
    public let surfaceHint: String?

    public init(tty: String, app: App, shell: ProcessIdentity, surfaceHint: String? = nil) {
        self.tty = tty
        self.app = app
        self.shell = shell
        self.surfaceHint = surfaceHint
    }

    /// Why a session cannot be started again where it is.
    public enum Obstacle: Error, Sendable, Equatable {
        /// No terminal at all: an editor's panel, a background session.
        case noTerminal
        /// The session is the terminal's own command: with it gone, nothing takes the next one.
        case noShell(parent: String)
        /// A terminal Brow has no way to type into. `name`: the app, as far as it is known.
        case unknownTerminal(name: String?)

        public var sentence: String {
            switch self {
            case .noTerminal:
                return "It does not run in a terminal."
            case .noShell(let parent):
                return "It was not started from a shell (\(parent) started it), so nothing would be left there to start it again."
            case .unknownTerminal(let name):
                return "Brow cannot type into \(name ?? "this terminal")."
            }
        }
    }

    static let shells: Set<String> = ["zsh", "bash", "fish", "sh", "ksh", "tcsh", "csh", "dash", "nu", "elvish", "xonsh"]

    /// The place of the process `pid`. `kin`, `ancestors`, `path` and `tty` are the process
    /// table's.
    public static func of(_ pid: pid_t, surfaceHint: String? = nil,
                          kin: (pid_t) -> ProcessTable.Kin? = { ProcessTable.kin(of: $0) },
                          ancestors: (pid_t) -> [ProcessTable.Kin] = { ProcessTable.ancestors(of: $0) },
                          path: (pid_t) -> String? = { ProcessTable.executablePath(of: $0) },
                          tty: (pid_t) -> String? = { SessionRegistry.terminal(of: $0) },
                          identity: (pid_t) -> ProcessIdentity? = { ProcessIdentity(pid: $0) }) throws -> TerminalPlace {
        guard let me = kin(pid), let tty = tty(pid) else { throw Obstacle.noTerminal }
        let chain = ancestors(pid)
        guard let parent = chain.first else { throw Obstacle.noTerminal }
        // An interactive shell gives every command a process group of its own. A script does
        // not, and does not come back to a prompt either.
        let name = parent.name.hasPrefix("-") ? String(parent.name.dropFirst()) : parent.name
        guard shells.contains(name), me.group != parent.group, let shell = identity(parent.pid) else {
            throw Obstacle.noShell(parent: parent.name)
        }
        // The app is the last one in the chain that lives in a bundle: launchd started it.
        // iTerm2 keeps its shells under a server of its own, which outlives the app.
        let bundle = chain.reversed().compactMap { path($0.pid) }
            .first { $0.contains(".app/Contents/MacOS/") || $0.contains("/iTermServer") }
        guard let app = bundle.flatMap(App.init(executable:)) else {
            throw Obstacle.unknownTerminal(name: bundle.flatMap(Self.appName) ?? chain.last?.name)
        }
        return TerminalPlace(tty: tty, app: app, shell: shell, surfaceHint: app == .cmux ? surfaceHint : nil)
    }

    /// `/Applications/Ghostty.app/Contents/MacOS/ghostty` → "Ghostty".
    static func appName(_ executable: String) -> String? {
        guard let end = executable.range(of: ".app/Contents/MacOS/") else { return nil }
        return executable[..<end.lowerBound].split(separator: "/").last.map(String.init)
    }

    /// The shell is at its prompt: nothing it started holds the terminal, and its line editor
    /// is reading keys. Only then does a typed line reach the shell and not another program.
    ///
    /// Both halves are needed. A shell gets the terminal back a moment before its line editor
    /// is on (it runs the prompt's hooks first), and what is typed in between is shown twice.
    public var isAtPrompt: Bool {
        guard shell.isRunning, let group = ProcessTable.kin(of: shell.pid)?.group,
              ProcessTable.foregroundGroup(of: shell.pid) == group else { return false }
        let device = open(tty, O_RDONLY | O_NOCTTY | O_NONBLOCK | O_CLOEXEC)
        guard device >= 0 else { return false }
        defer { close(device) }
        var modes = termios()
        return tcgetattr(device, &modes) == 0 && modes.c_lflag & tcflag_t(ICANON) == 0
    }
}

extension TerminalPlace.App {
    init?(executable path: String) {
        if path.contains("/iTermServer") { self = .iTerm; return }
        switch TerminalPlace.appName(path)?.lowercased() {
        case "cmux": self = .cmux
        case "terminal": self = .terminal
        case "iterm", "iterm2": self = .iTerm
        default: return nil
        }
    }
}

/// Gives a terminal a line to run. A test puts its own here.
public protocol TerminalTyping: Sendable {
    /// Whether the place can still be found in its app: asked before a session is ended.
    func canReach(_ place: TerminalPlace) async -> Bool
    /// Types `line` and Return where the shell is. Selects nothing and activates nothing.
    func type(_ line: String, in place: TerminalPlace) async throws
    /// The text the terminal shows. nil: there is no way to it, or macOS would ask its user first.
    func screen(of place: TerminalPlace) async -> String?
    /// Runs `line` in a new tab of the same app, in the background.
    func openTab(running line: String, title: String, cwd: String, app: TerminalPlace.App?) async throws
}

extension TerminalTyping {
    public func screen(of place: TerminalPlace) async -> String? { nil }
}

public struct TerminalApps: TerminalTyping {
    private let cmux: CmuxService

    public init(cmux: CmuxService = CmuxService()) { self.cmux = cmux }

    public func canReach(_ place: TerminalPlace) async -> Bool {
        switch place.app {
        case .cmux:
            return ((try? await cmux.surface(tty: place.tty, hint: place.surfaceHint)) ?? nil) != nil
        case .terminal, .iTerm:
            guard let script = Self.script(for: place.app, tty: place.tty, line: nil) else { return false }
            return await Self.run(script) == "ok"
        }
    }

    public func type(_ line: String, in place: TerminalPlace) async throws {
        switch place.app {
        case .cmux:
            guard let surface = try await cmux.surface(tty: place.tty, hint: place.surfaceHint) else {
                throw GroveError.cmuxUnavailable("cmux has no terminal on \(place.tty) any more")
            }
            try await cmux.type(line, into: surface)
        case .terminal, .iTerm:
            guard let script = Self.script(for: place.app, tty: place.tty, line: line), await Self.run(script) == "ok" else {
                throw GroveError.io("\(place.app.name) did not take a command on \(place.tty)")
            }
        }
    }

    public func screen(of place: TerminalPlace) async -> String? {
        switch place.app {
        case .cmux:
            guard let surface = try? await cmux.surface(tty: place.tty, hint: place.surfaceHint) else { return nil }
            return try? await cmux.screen(of: surface)
        case .terminal, .iTerm:
            guard Self.mayTell(place.app), let script = Self.screenScript(for: place.app, tty: place.tty) else { return nil }
            let text = await Self.run(script)
            return text.isEmpty ? nil : text
        }
    }

    /// Whether macOS lets Brow send the app events. A session that runs under Brow's supervisor is
    /// moved without any, and must not be the first to ask for it.
    private static func mayTell(_ app: TerminalPlace.App) -> Bool {
        let target = NSAppleEventDescriptor(bundleIdentifier: app == .iTerm ? "com.googlecode.iterm2" : "com.apple.Terminal")
        return AEDeterminePermissionToAutomateTarget(target.aeDesc, typeWildCard, typeWildCard, false) == noErr
    }

    public func openTab(running line: String, title: String, cwd: String, app: TerminalPlace.App?) async throws {
        switch app {
        case .cmux:
            try await cmux.newWorkspace(name: title, cwd: cwd, command: line, focus: false)
        case .iTerm:
            guard await Self.run(Self.newTabInITerm(line: "cd \(shellQuote(cwd)) && \(line)")) == "ok" else {
                throw GroveError.io("iTerm2 did not open a tab")
            }
        case .terminal, nil:
            guard TerminalFocus.launchInTerminal(command: line, cwd: cwd, activate: false) else {
                throw GroveError.io("Terminal did not open a tab")
            }
        }
    }

    private static func run(_ script: String) async -> String {
        await Task.detached { TerminalFocus.runOsascript(script) }.value
    }

    /// Finds the tab whose terminal is `tty` and types `line` there, or only finds it. No
    /// `activate`: the app stays where it is.
    static func script(for app: TerminalPlace.App, tty: String, line: String?) -> String? {
        guard TerminalFocus.isTTY(tty) else { return nil }
        let device = CmuxAppleScript.appleScriptLiteral(tty)
        let text = line.map(CmuxAppleScript.appleScriptLiteral)
        switch app {
        case .cmux:
            return nil
        case .terminal:
            return """
            tell application "Terminal"
              repeat with w in windows
                repeat with t in tabs of w
                  if tty of t is \(device) then
                    \(text.map { "do script ((ASCII character 21) & \($0)) in t" } ?? "")
                    return "ok"
                  end if
                end repeat
              end repeat
            end tell
            return "no"
            """
        case .iTerm:
            return """
            tell application "iTerm2"
              repeat with w in windows
                repeat with t in tabs of w
                  repeat with s in sessions of t
                    if tty of s is \(device) then
                      \(text.map { "tell s to write text ((ASCII character 21) & \($0))" } ?? "")
                      return "ok"
                    end if
                  end repeat
                end repeat
              end repeat
            end tell
            return "no"
            """
        }
    }

    /// Finds the tab whose terminal is `tty` and answers with what it shows.
    static func screenScript(for app: TerminalPlace.App, tty: String) -> String? {
        guard TerminalFocus.isTTY(tty) else { return nil }
        let device = CmuxAppleScript.appleScriptLiteral(tty)
        switch app {
        case .cmux:
            return nil
        case .terminal:
            // By its number: of a loop's own variable `contents` is the tab, not its text.
            return """
            tell application "Terminal"
              repeat with w in windows
                repeat with i from 1 to count of tabs of w
                  if tty of tab i of w is \(device) then return contents of tab i of w
                end repeat
              end repeat
            end tell
            return ""
            """
        case .iTerm:
            return """
            tell application "iTerm2"
              repeat with w in windows
                repeat with t in tabs of w
                  repeat with s in sessions of t
                    if tty of s is \(device) then return text of s
                  end repeat
                end repeat
              end repeat
            end tell
            return ""
            """
        }
    }

    static func newTabInITerm(line: String) -> String {
        """
        tell application "iTerm2"
          if (count of windows) is 0 then
            set w to (create window with default profile)
          else
            set w to current window
            tell w to create tab with default profile
          end if
          tell current session of w to write text \(CmuxAppleScript.appleScriptLiteral(line))
        end tell
        return "ok"
        """
    }
}
