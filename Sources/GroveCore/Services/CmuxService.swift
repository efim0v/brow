// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Foundation

public struct CmuxWorkspace: Sendable, Equatable {
    public let id: String
    public let title: String
    public let currentDirectory: String

    public init(id: String, title: String, currentDirectory: String) {
        self.id = id
        self.title = title
        self.currentDirectory = currentDirectory
    }

    /// Whether it is in `folder` (canonical), or below it when `deep`.
    func isIn(_ folder: String, deep: Bool) -> Bool {
        let directory = canonicalPath(currentDirectory)
        return directory == folder || deep && directory.hasPrefix(folder + "/")
    }

    /// The workspace that is in `folder`; without one, the first that is below it.
    public static func nearest(to folder: String, among workspaces: [CmuxWorkspace]) -> CmuxWorkspace? {
        let folder = canonicalPath(folder)
        return workspaces.first { $0.isIn(folder, deep: false) } ?? workspaces.first { $0.isIn(folder, deep: true) }
    }
}

/// Process-wide memory of which cmux backend is in use. Set to AppleScript
/// when the control socket denies Grove; cleared whenever the socket answers
/// again (after the user restarts cmux in "automation" mode the socket
/// silently resumes — listWorkspaces re-probes it on every call). Shared
/// because AppState constructs a fresh CmuxService per interaction.
final class CmuxBackendState: @unchecked Sendable {
    static let shared = CmuxBackendState()
    private let lock = NSLock()
    private var fallback = false

    var useAppleScript: Bool {
        get { lock.lock(); defer { lock.unlock() }; return fallback }
        set { lock.lock(); fallback = newValue; lock.unlock() }
    }
}

/// One terminal surface of cmux: where it is, and the device its shell is on.
public struct CmuxSurface: Sendable, Equatable {
    public let id: String
    public let workspaceId: String
    /// `/dev/ttys008`; nil until its shell has started.
    public let tty: String?

    public init(id: String, workspaceId: String, tty: String?) {
        self.id = id
        self.workspaceId = workspaceId
        self.tty = tty
    }
}

public struct CmuxService: Sendable {
    private let runner: any CommandRunning
    private let cmuxPath: String?
    /// cmux's own config file used to resolve automation.socketPassword;
    /// nil = the real ~/.config/cmux locations. Test seam.
    private let configFile: String?
    /// Raw-socket denial probe (see readSocketGreeting). Test seam.
    private let socketGreeting: @Sendable (String) -> String?
    // BACKEND SEAM. The unix-socket CLI is the primary backend; `scripting`
    // (AppleScript, see CmuxAppleScript) is the fallback used while
    // `backend.useAppleScript` is set after a socket access denial.
    // NOTE for the future: this seam is where other terminal providers
    // (Terminal.app, iTerm2, Ghostty) plug in later — they would implement
    // CmuxScripting-like backends selected by configuration instead of by
    // denial fallback.
    private let scripting: any CmuxScripting
    private let backend: CmuxBackendState

    /// Socket refusal carried internally so each public operation can flip to
    /// the AppleScript backend; never escapes the public API.
    private struct SocketDenied: Error { let line: String }

    static let fallbackPath = "/Applications/cmux.app/Contents/Resources/bin/cmux"
    static let bundleID = "com.cmuxterm.app"

    public init(runner: any CommandRunning = ProcessRunner(), cmuxPath: String? = nil) {
        self.init(runner: runner, cmuxPath: cmuxPath, configFile: nil,
                  socketGreeting: { Self.readSocketGreeting(path: $0) },
                  scripting: CmuxAppleScript(), backend: .shared)
    }

    /// Full-seam init for tests: configFile feeds password resolution,
    /// socketGreeting replaces the raw-socket denial probe, scripting/backend
    /// replace the AppleScript fallback (tests MUST pass a fresh
    /// CmuxBackendState, never .shared, to stay hermetic).
    init(runner: any CommandRunning, cmuxPath: String?, configFile: String?,
         socketGreeting: @escaping @Sendable (String) -> String?,
         scripting: any CmuxScripting, backend: CmuxBackendState) {
        self.runner = runner
        self.cmuxPath = cmuxPath
        self.configFile = configFile
        self.socketGreeting = socketGreeting
        self.scripting = scripting
        self.backend = backend
    }

    /// Explicit path wins; otherwise "cmux" when a PATH lookup finds it,
    /// otherwise the app-bundle fallback binary, otherwise bare "cmux"
    /// (ProcessRunner resolves bare names via /usr/bin/env).
    var executable: String {
        if let cmuxPath { return cmuxPath }
        let fm = FileManager.default
        let pathVar = ProcessInfo.processInfo.environment["PATH"] ?? ""
        for dir in pathVar.split(separator: ":") where !dir.isEmpty {
            if fm.isExecutableFile(atPath: "\(dir)/cmux") { return "cmux" }
        }
        if fm.isExecutableFile(atPath: Self.fallbackPath) { return Self.fallbackPath }
        return "cmux"
    }

    public func ping() async -> Bool {
        let result = await pingResult()
        if result.ok {
            backend.useAppleScript = false
            return true
        }
        // Denied (or already in fallback mode): cmux is reachable when the
        // AppleScript backend can see the running app.
        if result.denied != nil || backend.useAppleScript {
            if scripting.isAppRunning() {
                backend.useAppleScript = true
                return true
            }
        }
        return false
    }

    /// ping with the failure detail preserved (ping() collapses it to a Bool).
    /// `denied` carries the server's refusal line when the socket actively
    /// rejected us (the trigger for the AppleScript fallback).
    func pingResult() async -> (ok: Bool, detail: String?, denied: String?) {
        do {
            let result = try await runner.run(executable, ["ping"], cwd: nil, env: passwordEnv(), timeout: 10)
            if result.exitCode == 0
                && result.stdout.trimmingCharacters(in: .whitespacesAndNewlines) == "PONG" {
                return (true, nil, nil)
            }
            let firstErrorLine = result.stderr
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .split(separator: "\n").first.map(String.init) ?? ""
            return (false, "ping exit=\(result.exitCode)"
                        + (firstErrorLine.isEmpty ? "" : ": \(firstErrorLine)"),
                    denialEvidence(exitCode: result.exitCode, stdout: result.stdout, stderr: result.stderr))
        } catch {
            return (false, "ping failed: \(error)", nil)
        }
    }

    public func ensureRunning() async throws {
        var last = await pingResult()
        if last.ok {
            backend.useAppleScript = false
            return
        }
        // cmux is RUNNING but refusing us (socketControlMode "cmuxOnly"): the
        // refusal itself proves the app is alive, so the AppleScript backend
        // can serve every operation — switch over instead of failing.
        if last.denied != nil {
            backend.useAppleScript = true
            return
        }
        if backend.useAppleScript && scripting.isAppRunning() { return }
        _ = try? await runner.run("/usr/bin/open", ["-b", Self.bundleID], cwd: nil, env: nil, timeout: 10)
        let deadline = Date().addingTimeInterval(10)
        while true {
            last = await pingResult()
            if last.ok {
                backend.useAppleScript = false
                return
            }
            // A cmux we just launched comes up in "cmuxOnly" mode too.
            if last.denied != nil {
                backend.useAppleScript = true
                return
            }
            if Date() >= deadline { break }
            try? await Task.sleep(nanoseconds: 250_000_000)
        }
        // App is up but its socket never answered: AppleScript can still drive it.
        if scripting.isAppRunning() {
            backend.useAppleScript = true
            return
        }
        let detail = last.detail.map { " (last \($0))" } ?? ""
        throw GroveError.cmuxUnavailable(
            "cmux did not answer ping within 10s after launching \(Self.bundleID)\(detail)")
    }

    /// Non-nil when a failed CLI call means the server DENIED us: either the
    /// denial text surfaced directly, or the CLI's opaque "Broken pipe" hangup
    /// is confirmed as a denial by reading the socket's greeting.
    private func denialEvidence(exitCode: Int32, stdout: String, stderr: String) -> String? {
        guard exitCode != 0 else { return nil }
        let combined = stderr + "\n" + stdout
        if combined.contains("Access denied") {
            return combined.split(separator: "\n")
                .first(where: { $0.contains("Access denied") })
                .map(String.init)
        }
        if combined.contains("Failed to write to socket") || combined.contains("Broken pipe") {
            return socketDenial()
        }
        return nil
    }

    /// Runs a cmux CLI command. A denial (see denialEvidence) is thrown as the
    /// internal SocketDenied so callers can fall back to AppleScript; other
    /// failures stay GroveError.processFailed.
    private func runCmux(_ args: [String]) async throws -> ProcessResult {
        let result = try await runner.run(executable, args, cwd: nil, env: passwordEnv(), timeout: 10)
        if result.exitCode == 0 { return result }
        if let line = denialEvidence(exitCode: result.exitCode, stdout: result.stdout, stderr: result.stderr) {
            throw SocketDenied(line: line)
        }
        throw GroveError.processFailed(
            command: ([executable] + args).joined(separator: " "),
            exitCode: result.exitCode,
            stderr: result.stderr)
    }

    /// Switches to the AppleScript backend after a socket denial; throws the
    /// actionable denial message when the app is not even running (denial with
    /// no app should not happen, but a race with cmux quitting can produce it).
    private func appleScriptFallback(_ denial: SocketDenied) throws -> any CmuxScripting {
        backend.useAppleScript = true
        guard scripting.isAppRunning() else {
            throw GroveError.cmuxUnavailable(Self.denialMessage(denial.line))
        }
        return scripting
    }

    private struct WorkspaceDTO: Decodable {
        let id: String
        let title: String?
        let currentDirectory: String

        enum CodingKeys: String, CodingKey {
            case id, title
            case currentDirectory = "current_directory"
        }
    }

    /// Real cmux (>= 0.64) wraps the list in an envelope object:
    /// {"window_id": "...", "window_ref": "...", "workspaces": [...]}.
    private struct WorkspaceListEnvelope: Decodable {
        let workspaces: [WorkspaceDTO]
    }

    /// Always attempts the socket first, even in AppleScript-fallback mode:
    /// after the user restarts cmux with socketControlMode "automation" the
    /// socket starts accepting us again, and this is where Grove notices and
    /// silently switches back.
    public func listWorkspaces() async throws -> [CmuxWorkspace] {
        do {
            let result = try await runCmux(["rpc", "workspace.list", "{}"])
            let parsed = try Self.parseWorkspaceList(result.stdout)
            backend.useAppleScript = false
            return parsed
        } catch let denial as SocketDenied {
            return try await appleScriptFallback(denial).listWorkspaces()
        } catch {
            // Non-denial socket trouble while already in fallback mode: serve
            // from AppleScript rather than surfacing a socket error.
            if backend.useAppleScript, scripting.isAppRunning() {
                return try await scripting.listWorkspaces()
            }
            throw error
        }
    }

    static func parseWorkspaceList(_ stdout: String) throws -> [CmuxWorkspace] {
        let data = Data(stdout.utf8)
        let decoder = JSONDecoder()
        let dtos: [WorkspaceDTO]
        if let envelope = try? decoder.decode(WorkspaceListEnvelope.self, from: data) {
            dtos = envelope.workspaces
        } else {
            // Fallback for cmux versions that return(ed) a bare top-level array.
            do {
                dtos = try decoder.decode([WorkspaceDTO].self, from: data)
            } catch {
                throw GroveError.cmuxUnavailable("workspace.list returned unparseable JSON: \(error)")
            }
        }
        return dtos.map { CmuxWorkspace(id: $0.id, title: $0.title ?? "", currentDirectory: $0.currentDirectory) }
    }

    /// cmux constrains focus-stealing, so "--focus true" alone does not bring
    /// the app forward; an explicit `open -b` activation is required after it.
    private func activateApp() async throws {
        _ = try await runner.runOK("/usr/bin/open", ["-b", Self.bundleID], cwd: nil, env: nil, timeout: 10)
    }

    public func newWorkspace(name: String, cwd: String, command: String?, focus: Bool) async throws {
        if backend.useAppleScript, scripting.isAppRunning() {
            try await scripting.newWorkspace(cwd: cwd, command: command, focus: focus)
        } else {
            do {
                var args = ["new-workspace", "--name", name, "--cwd", cwd]
                if let command { args += ["--command", command] }
                args += ["--focus", focus ? "true" : "false"]
                _ = try await runCmux(args)
            } catch let denial as SocketDenied {
                try await appleScriptFallback(denial)
                    .newWorkspace(cwd: cwd, command: command, focus: focus)
            }
        }
        if focus { try await activateApp() }
    }

    public func selectWorkspace(_ idOrRef: String) async throws {
        // "as:" ids were minted by the AppleScript backend's list — they route
        // back to it even if the socket has resumed in the meantime.
        if let tabId = CmuxAppleScript.tabId(fromNamespaced: idOrRef) {
            try await scripting.selectWorkspace(tabId: tabId)
        } else if backend.useAppleScript, scripting.isAppRunning() {
            // Socket workspace ids ARE the AppleScript tab ids (verified
            // against cmux 0.64.4), so ids from claudeSessionWorkspaceMap or a
            // pre-fallback list keep working across the backend switch.
            try await scripting.selectWorkspace(tabId: idOrRef)
        } else {
            do {
                _ = try await runCmux(["select-workspace", "--workspace", idOrRef])
            } catch let denial as SocketDenied {
                try await appleScriptFallback(denial).selectWorkspace(tabId: idOrRef)
            }
        }
        try await activateApp()
    }

    public func closeWorkspace(_ idOrRef: String) async throws {
        if let tabId = CmuxAppleScript.tabId(fromNamespaced: idOrRef) {
            try await scripting.closeWorkspace(tabId: tabId)
        } else if backend.useAppleScript, scripting.isAppRunning() {
            try await scripting.closeWorkspace(tabId: idOrRef)
        } else {
            do {
                _ = try await runCmux(["close-workspace", "--workspace", idOrRef])
            } catch let denial as SocketDenied {
                try await appleScriptFallback(denial).closeWorkspace(tabId: idOrRef)
            }
        }
    }

    /// The surface whose terminal is `tty` (`/dev/ttys008`); nil when cmux has none there.
    /// `hint`: a surface id the process inside carries in its environment
    /// (`CMUX_SURFACE_ID`). It decides only when cmux refuses the socket: its AppleScript
    /// dictionary knows no terminal devices.
    public func surface(tty: String, hint: String? = nil) async throws -> CmuxSurface? {
        do {
            return try Self.parseSurfaces(try await runCmux(["rpc", "system.tree", #"{"all":true}"#]).stdout)
                .first { $0.tty == tty }
        } catch let denial as SocketDenied {
            _ = try appleScriptFallback(denial)
            return hint.map { CmuxSurface(id: $0, workspaceId: "", tty: tty) }
        }
    }

    static func parseSurfaces(_ stdout: String) throws -> [CmuxSurface] {
        struct Tree: Decodable {
            struct Window: Decodable { let workspaces: [Workspace] }
            struct Workspace: Decodable { let id: String; let panes: [Pane] }
            struct Pane: Decodable { let surfaces: [Surface] }
            struct Surface: Decodable { let id: String; let tty: String? }
            let windows: [Window]
        }
        let tree: Tree
        do { tree = try JSONDecoder().decode(Tree.self, from: Data(stdout.utf8)) } catch {
            throw GroveError.cmuxUnavailable("system.tree returned unparseable JSON: \(error)")
        }
        return tree.windows.flatMap(\.workspaces).flatMap { workspace in
            workspace.panes.flatMap(\.surfaces).map { surface in
                let tty = surface.tty.flatMap { $0.isEmpty ? nil : $0.hasPrefix("/") ? $0 : "/dev/" + $0 }
                return CmuxSurface(id: surface.id, workspaceId: workspace.id, tty: tty)
            }
        }
    }

    /// The text `surface` shows.
    public func screen(of surface: CmuxSurface) async throws -> String {
        // Its AppleScript has no word for it.
        guard !surface.workspaceId.isEmpty else { throw GroveError.cmuxUnavailable("cmux keeps its socket to its own terminals") }
        return try await runCmux(["read-screen", "--workspace", surface.workspaceId, "--surface", surface.id]).stdout
    }

    /// Types `line` and Return into `surface`, wherever it is and without selecting it or
    /// bringing cmux forward. Ctrl-U first: keys the user hit in the meantime are not a part
    /// of the line. The caller makes sure a shell is at its prompt there.
    public func type(_ line: String, into surface: CmuxSurface) async throws {
        // Known by its hint alone, from a socket that refused.
        guard !surface.workspaceId.isEmpty else { return try await scripting.type(line, terminalId: surface.id) }
        do {
            let request = ["workspace_id": surface.workspaceId, "surface_id": surface.id, "text": "\u{15}\(line)\r"]
            let data = try JSONSerialization.data(withJSONObject: request, options: [.sortedKeys, .withoutEscapingSlashes])
            // Not `cmux send`: it turns `\n` and `\t` written out in the text into keys.
            _ = try await runCmux(["rpc", "surface.send_text", String(decoding: data, as: UTF8.self)])
        } catch let denial as SocketDenied {
            try await appleScriptFallback(denial).type(line, terminalId: surface.id)
        }
    }

    /// Claude session id -> cmux workspace id, from cmux's hook registry
    /// (~/.cmuxterm/claude-hook-sessions.json). Lets "go to session" target the
    /// exact cmux workspace hosting that session. Missing/corrupt file -> empty map.
    public func claudeSessionWorkspaceMap(hookFile: String? = nil) -> [String: String] {
        let path = expandTilde(hookFile ?? "~/.cmuxterm/claude-hook-sessions.json")
        guard let data = FileManager.default.contents(atPath: path),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return [:]
        }
        var map: [String: String] = [:]
        // Current format: { "activeSessionsByWorkspace": { "<workspaceId>":
        //   { "sessionId": "...", "updatedAt": … } }, "sessions": {…}, "version": n }.
        // Invert workspace→activeSession into sessionId→workspaceId.
        if let active = obj["activeSessionsByWorkspace"] as? [String: Any] {
            for (workspaceId, value) in active {
                if let dict = value as? [String: Any], let sid = dict["sessionId"] as? String {
                    map[sid] = workspaceId
                }
            }
        }
        // Legacy flat format: { "<sessionId>": { "workspaceId": "..." } }.
        for (sessionId, value) in obj where sessionId != "activeSessionsByWorkspace"
            && sessionId != "sessions" && sessionId != "version" {
            if let dict = value as? [String: Any], let ws = dict["workspaceId"] as? String {
                map[sessionId] = ws
            }
        }
        return map
    }

    /// The live cmux workspace whose current_directory best matches `cwd` — exact
    /// first, then the closest ancestor/descendant (a worktree umbrella vs a repo
    /// subdir). This is the robust "go to session" path when the hook registry
    /// doesn't list the session (cmux only tracks the ACTIVE session per workspace).
    /// nil when nothing matches or the workspace list can't be fetched.
    public func workspaceForCwd(_ cwd: String) async -> CmuxWorkspace? {
        guard !cwd.isEmpty, let workspaces = try? await listWorkspaces() else { return nil }
        let target = Self.normalizePath(cwd)
        if let exact = workspaces.first(where: { Self.normalizePath($0.currentDirectory) == target }) {
            return exact
        }
        return workspaces
            .filter { ws in
                let d = Self.normalizePath(ws.currentDirectory)
                return !d.isEmpty && (target.hasPrefix(d + "/") || d.hasPrefix(target + "/"))
            }
            .max { Self.normalizePath($0.currentDirectory).count < Self.normalizePath($1.currentDirectory).count }
    }

    /// Expands `~` and strips trailing slashes so two paths compare equal.
    static func normalizePath(_ path: String) -> String {
        var s = expandTilde(path)
        while s.count > 1 && s.hasSuffix("/") { s.removeLast() }
        return s
    }
}

// MARK: - Socket access control (cmux denies external clients by default)
//
// cmux's control socket enforces automation.socketControlMode (default
// "cmuxOnly"): the server only accepts clients whose process ancestry traces
// into the cmux app. Brow launched from Finder/Dock/`open` descends from
// launchd, so EVERY CLI call is rejected — the server writes one
// "ERROR: Access denied — only processes started inside cmux can connect"
// line and hangs up, which the CLI reports only as "Failed to write to socket
// (Broken pipe, errno 32)". The same commands work from any cmux-hosted
// terminal, which is what made this bug look context-dependent.
// Sanctioned ways in: socketControlMode "automation" (allow same-user external
// clients) or "password" + automation.socketPassword (Brow forwards it via
// CMUX_SOCKET_PASSWORD automatically, see passwordEnv()).
// Diagnostic: `Brow --cmux-probe <outFile>` (see CmuxProbe).
extension CmuxService {
    /// cmux control socket path, mirroring the CLI's resolution:
    /// CMUX_SOCKET_PATH, legacy CMUX_SOCKET, else the app-support default.
    static func controlSocketPath(
        env: [String: String] = ProcessInfo.processInfo.environment
    ) -> String {
        if let path = env["CMUX_SOCKET_PATH"], !path.isEmpty { return path }
        if let path = env["CMUX_SOCKET"], !path.isEmpty { return path }
        return NSHomeDirectory() + "/Library/Application Support/cmux/cmux.sock"
    }

    /// Non-nil when the cmux server actively REFUSED our connection (it
    /// answers with an ERROR line and hangs up); nil when cmux is simply not
    /// running or accepts us.
    private func socketDenial() -> String? {
        guard let line = socketGreeting(Self.controlSocketPath()),
              line.hasPrefix("ERROR") else { return nil }
        return line
    }

    static func denialMessage(_ serverLine: String) -> String {
        serverLine
            + " — Brow runs outside cmux, and cmux's socket control mode"
            + " (automation.socketControlMode, default \"cmuxOnly\") blocks external"
            + " clients. In cmux: Settings > Automation > Socket control mode ->"
            + " \"Automation\" (allows clients from your user account), or set a"
            + " socket password there (Brow picks it up from ~/.config/cmux/cmux.json"
            + " automatically). cmux applies the mode when its CLI listener starts:"
            + " after changing it, run cmux's \"Restart CLI Listener\" palette command"
            + " or restart cmux."
    }

    /// Connects to the unix socket and reads for up to 1s WITHOUT writing.
    /// cmux rejects unauthorized peers by immediately writing one "ERROR: ..."
    /// line and closing; authorized connections stay silent (the server waits
    /// for a request), which lands in the read timeout -> nil. nil also when
    /// the socket is absent/refusing (cmux not running).
    static func readSocketGreeting(path: String) -> String? {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let fits = withUnsafeMutableBytes(of: &addr.sun_path) { raw -> Bool in
            let bytes = Array(path.utf8)
            guard bytes.count < raw.count else { return false }
            raw.copyBytes(from: bytes)
            return true
        }
        guard fits else { return nil }
        let connected = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard connected == 0 else { return nil }
        var tv = timeval(tv_sec: 1, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        var buffer = [UInt8](repeating: 0, count: 4096)
        let got = read(fd, &buffer, buffer.count)
        guard got > 0 else { return nil }
        return String(decoding: buffer[0..<got], as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// CMUX_SOCKET_PASSWORD sourced from cmux's own config
    /// (automation.socketPassword) so "password" socket-control mode works
    /// with zero Grove-side configuration. nil (inherit unchanged environment)
    /// when no password is configured.
    private func passwordEnv() -> [String: String]? {
        guard let password = Self.socketPassword(configFile: configFile) else { return nil }
        return ["CMUX_SOCKET_PASSWORD": password]
    }

    static func socketPassword(configFile: String?) -> String? {
        let candidates = configFile.map { [$0] } ?? [
            expandTilde("~/.config/cmux/cmux.json"),
            expandTilde("~/.config/cmux/settings.json"),
        ]
        for path in candidates {
            guard let data = FileManager.default.contents(atPath: path),
                  let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  let automation = object["automation"] as? [String: Any],
                  let password = automation["socketPassword"] as? String,
                  !password.isEmpty
            else { continue }
            return password
        }
        return nil
    }
}
