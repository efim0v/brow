// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import XCTest
@testable import GroveCore

final class TerminalPlaceTests: XCTestCase {
    /// session 10 ← zsh 9 ← login 8 ← the terminal 7, unless said otherwise.
    private func place(shell: String = "-zsh", app: String = "/Applications/cmux.app/Contents/MacOS/cmux",
                       ownGroup: Bool = true, tty: String? = "/dev/ttys008") throws -> TerminalPlace {
        func kin(_ pid: pid_t, _ parent: pid_t, _ group: pid_t, _ name: String) -> ProcessTable.Kin {
            .init(pid: pid, parent: parent, group: group, name: name, isStopped: false)
        }
        let chain = [kin(9, 8, 9, shell), kin(8, 7, 8, "login"), kin(7, 1, 7, "app")]
        return try TerminalPlace.of(10, surfaceHint: "S-1", kin: { _ in kin(10, 9, ownGroup ? 10 : 9, "claude") },
                                    ancestors: { _ in chain }, path: { $0 == 7 ? app : "/bin/zsh" }, tty: { _ in tty },
                                    identity: { ProcessIdentity(pid: $0, startedAt: 5) })
    }

    func testTheAppIsFoundAboveTheShell() throws {
        XCTAssertEqual(try place(), TerminalPlace(tty: "/dev/ttys008", app: .cmux, shell: .init(pid: 9, startedAt: 5), surfaceHint: "S-1"))
        let terminal = try place(app: "/System/Applications/Utilities/Terminal.app/Contents/MacOS/Terminal")
        XCTAssertEqual(terminal.app, .terminal)
        XCTAssertNil(terminal.surfaceHint, "a cmux id a shell has inherited means nothing in another app")
        // iTerm2 keeps its shells under a server that outlives it.
        XCTAssertEqual(try place(app: "/Users/demo/Library/Application Support/iTerm2/iTermServer-3.6.2").app, .iTerm)
    }

    func testAPlaceBrowCannotTypeIntoIsNamed() {
        func obstacle(_ make: @autoclosure () throws -> TerminalPlace) -> TerminalPlace.Obstacle? {
            do { _ = try make(); return nil } catch { return error as? TerminalPlace.Obstacle }
        }
        XCTAssertEqual(obstacle(try place(app: "/Applications/Ghostty.app/Contents/MacOS/ghostty")), .unknownTerminal(name: "Ghostty"))
        XCTAssertEqual(obstacle(try place(shell: "tmux")), .noShell(parent: "tmux"))
        XCTAssertEqual(obstacle(try place(shell: "bash", ownGroup: false)), .noShell(parent: "bash"), "a script does not come back to a prompt")
        XCTAssertEqual(obstacle(try place(tty: nil)), .noTerminal)
        XCTAssertEqual(TerminalPlace.Obstacle.unknownTerminal(name: "Ghostty").sentence, "Brow cannot type into Ghostty.")
    }

    /// The gate before anything is typed, on a real shell: open at its prompt, shut while a
    /// program has the terminal.
    func testOnlyAShellAtItsPromptCountsAsOne() throws {
        let terminal = try PtySession("/bin/zsh", ["-f", "-i"], environment: ["PATH": "/usr/bin:/bin", "TERM": "xterm"])
        let place = TerminalPlace(tty: terminal.tty, app: .cmux, shell: try XCTUnwrap(ProcessIdentity(pid: terminal.pid)))
        eventually { place.isAtPrompt }
        terminal.send("perl -e '$|=1; print qq(up\\n); sleep 30'\r")
        terminal.wait(for: "up\r\n")
        XCTAssertFalse(place.isAtPrompt)
        // Raw mode is what a shell's prompt has too: the terminal must also be the shell's own.
        terminal.send("\u{3}")
        eventually { place.isAtPrompt }
        terminal.send("stty raw; perl -e '$|=1; print qq(raw\\n); sleep 30'\r")
        terminal.wait(for: "raw\n")
        XCTAssertFalse(place.isAtPrompt)
        XCTAssertFalse(TerminalPlace(tty: terminal.tty, app: .cmux, shell: .init(pid: terminal.pid, startedAt: 1)).isAtPrompt,
                       "another process under the shell's old number")
    }

    // MARK: - Typing

    func testTheScriptsTypeAtOneTerminalAndBringNothingForward() throws {
        for app in [TerminalPlace.App.terminal, .iTerm] {
            let script = try XCTUnwrap(TerminalApps.script(for: app, tty: "/dev/ttys008", line: #"say "hi" \o/"#))
            XCTAssertTrue(script.contains(#""/dev/ttys008""#))
            XCTAssertTrue(script.contains(#""say \"hi\" \\o/""#), script)
            for word in ["activate", "select", "frontmost"] { XCTAssertFalse(script.contains(word), "\(app): \(word)") }
            XCTAssertNil(TerminalApps.script(for: app, tty: "/dev/ttys008\" & (do shell script \"x\")", line: "x"))
        }
        XCTAssertFalse(TerminalApps.newTabInITerm(line: "x").contains("activate"))
    }

    func testTheScriptsReadOneTerminalAndBringNothingForward() throws {
        for (app, words) in [(TerminalPlace.App.terminal, "contents of tab i of w"), (.iTerm, "text of s")] {
            let script = try XCTUnwrap(TerminalApps.screenScript(for: app, tty: "/dev/ttys008"))
            XCTAssertTrue(script.contains(#"is "/dev/ttys008" then return \#(words)"#), script)
            for word in ["activate", "select", "frontmost", "do script", "write"] { XCTAssertFalse(script.contains(word), "\(app): \(word)") }
            XCTAssertNil(TerminalApps.screenScript(for: app, tty: "/dev/ttys008\" & (do shell script \"x\")"))
        }
    }

    private let tree = """
    {"windows":[{"id":"W","workspaces":[
      {"id":"WS-1","panes":[{"surfaces":[{"id":"S-1","tty":"ttys003"},{"id":"S-2","tty":null}]}]},
      {"id":"WS-2","panes":[{"surfaces":[{"id":"S-3","tty":"ttys008"}]}]}]}]}
    """

    private func cmux(_ results: [ProcessResult], greeting: String? = nil, scripting: MockScripting = MockScripting(running: false))
        -> (CmuxService, MockRunner) {
        let runner = MockRunner(results: results)
        return (CmuxService(runner: runner, cmuxPath: "/opt/cmux/bin/cmux", configFile: "/nonexistent/cmux.json",
                            socketGreeting: { _ in greeting }, scripting: scripting, backend: CmuxBackendState()), runner)
    }

    func testCmuxIsTypedIntoByTheTerminalsDevice() async throws {
        let (cmux, runner) = cmux([ProcessResult(exitCode: 0, stdout: tree, stderr: "")])
        let found = try await cmux.surface(tty: "/dev/ttys008")
        XCTAssertEqual(found, CmuxSurface(id: "S-3", workspaceId: "WS-2", tty: "/dev/ttys008"))
        try await cmux.type("brow run ab12", into: XCTUnwrap(found))
        XCTAssertEqual(runner.invocations.map(\.args), [
            ["rpc", "system.tree", #"{"all":true}"#],
            ["rpc", "surface.send_text", #"{"surface_id":"S-3","text":"\u0015brow run ab12\r","workspace_id":"WS-2"}"#],
        ], "no selecting, no focus")
    }

    func testCmuxIsReadByTheTerminalsDevice() async throws {
        let (cmux, runner) = cmux([ProcessResult(exitCode: 0, stdout: tree, stderr: ""), ProcessResult(exitCode: 0, stdout: "❯ ahoy\n", stderr: "")])
        let place = TerminalPlace(tty: "/dev/ttys008", app: .cmux, shell: .current)
        let screen = await TerminalApps(cmux: cmux).screen(of: place)
        XCTAssertEqual(screen, "❯ ahoy\n")
        XCTAssertEqual(runner.invocations.last?.args, ["read-screen", "--workspace", "WS-2", "--surface", "S-3"])
    }

    /// Its AppleScript can type there and cannot read.
    func testWithTheSocketClosedNothingIsRead() async throws {
        let denied = ProcessResult(exitCode: 1, stdout: "", stderr: "Error: Failed to write to socket (Broken pipe, errno 32)\n")
        let (cmux, _) = cmux([denied, denied], greeting: "ERROR: Access denied — only processes started inside cmux can connect",
                             scripting: MockScripting(running: true))
        let screen = await TerminalApps(cmux: cmux).screen(of: TerminalPlace(tty: "/dev/ttys008", app: .cmux, shell: .current, surfaceHint: "S-3"))
        XCTAssertNil(screen)
    }

    func testWithTheSocketClosedTheSurfaceTheSessionNamedIsTypedInto() async throws {
        let denied = ProcessResult(exitCode: 1, stdout: "", stderr: "Error: Failed to write to socket (Broken pipe, errno 32)\n")
        let scripting = MockScripting(running: true)
        let (cmux, _) = cmux([denied, denied], greeting: "ERROR: Access denied — only processes started inside cmux can connect", scripting: scripting)
        let found = try await cmux.surface(tty: "/dev/ttys008", hint: "S-3")
        try await cmux.type("brow run ab12", into: XCTUnwrap(found))
        XCTAssertEqual(scripting.calls, [.type(line: "brow run ab12", terminalId: "S-3")])
        let unknown = try await cmux.surface(tty: "/dev/ttys008")
        XCTAssertNil(unknown)
    }
}
