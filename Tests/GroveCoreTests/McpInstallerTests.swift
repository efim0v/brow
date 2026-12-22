// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import XCTest
@testable import GroveCore

/// `brow mcp` in and out of an account, against a stand-in for `claude` that keeps its
/// `mcpServers` the way Claude Code 2.1.355 was seen to.
final class McpInstallerTests: XCTestCase {
    private var root = ""
    private var claude: String { root + "/bin/claude" }
    private var log: String { root + "/calls.log" }
    private let command = "/Users/me/Library/Application Support/Brow/bin/brow"

    override func setUpWithError() throws {
        root = try Fixture.tempDir("mcp-install").path
        try FileManager.default.createDirectory(atPath: root + "/bin", withIntermediateDirectories: true)
        let script = #"""
        #!/bin/zsh
        # argv: mcp add --scope user <name> -- <command> <args...> | mcp remove <name> --scope user
        #       mcp add-json <name> <json> --scope user
        root=${0:h:h}
        print -r -- "${CLAUDE_CONFIG_DIR-unset}|$*" >> $root/calls.log
        [[ -e $root/broken ]] && { print -u2 "disk is full"; exit 1 }
        file=${CLAUDE_CONFIG_DIR:-$root}/.claude.json
        [[ -e $root/broken-add && $2 == add ]] && { print -u2 "disk is full"; exit 1 }
        if [[ $2 == add-json ]]; then
            [[ -e $root/broken-add-json ]] && exit 1
            plutil -extract mcpServers json -o /dev/null $file 2>/dev/null || plutil -insert mcpServers -json '{}' $file
            plutil -insert mcpServers.$3 -json "$4" $file
        elif [[ $2 == add ]]; then
            plutil -extract mcpServers.$5 json -o /dev/null $file 2>/dev/null && { print -u2 "MCP server $5 already exists in user config"; exit 1 }
            plutil -extract mcpServers json -o /dev/null $file 2>/dev/null || plutil -insert mcpServers -json '{}' $file
            plutil -insert mcpServers.$5 -json "{\"type\":\"stdio\",\"command\":\"$7\",\"args\":[\"$8\"],\"env\":{}}" $file
        else
            plutil -remove mcpServers.$3 $file
        fi
        """#
        FileManager.default.createFile(atPath: claude, contents: Data(script.utf8), attributes: [.posixPermissions: 0o755])
    }

    private func account(_ name: String = "work", servers: [String: Any]? = nil) throws -> String {
        let dir = root + "/.claude-accounts/" + name
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        var object: [String: Any] = ["oauthAccount": ["organizationUuid": "org"]]
        object["mcpServers"] = servers
        try JSONSerialization.data(withJSONObject: object).write(to: URL(fileURLWithPath: dir + "/.claude.json"))
        return dir
    }

    private var installer: McpInstaller { McpInstaller(command: command, claude: claude, home: root) }
    private func calls() -> [String] { (try? String(contentsOfFile: log, encoding: .utf8))?.split(separator: "\n").map(String.init) ?? [] }

    func testInAndOutOfOneAccount() async throws {
        let dir = try account()
        XCTAssertEqual(installer.state(configDir: dir), .missing)
        try await installer.install(configDir: dir)
        XCTAssertEqual(installer.state(configDir: dir), .installed)
        XCTAssertEqual(calls(), ["\(dir)|mcp add --scope user brow -- \(command) mcp"], "nothing about the account is in the entry")

        try await installer.install(configDir: dir)
        XCTAssertEqual(calls().count, 1, "there already: Claude Code is not even asked")

        try await installer.uninstall(configDir: dir)
        XCTAssertEqual(installer.state(configDir: dir), .missing)
        try await installer.uninstall(configDir: dir)
        XCTAssertEqual(calls().count, 2)
        XCTAssertNotNil(McpFiles.object(dir + "/.claude.json")["oauthAccount"], "the rest of the file is as it was")
    }

    func testAnOlderBrowsEntryIsReplaced() async throws {
        let dir = try account(servers: ["brow": ["type": "stdio", "command": "/opt/old/brow", "args": ["mcp"], "env": [:] as [String: Any]] as [String: Any]])
        XCTAssertEqual(installer.state(configDir: dir), .otherVersion("/opt/old/brow"))
        try await installer.install(configDir: dir)
        XCTAssertEqual(installer.state(configDir: dir), .installed)
    }

    /// Claude Code cannot replace a server, only take it out and put another in.
    func testAnEntryThatCouldNotBeReplacedIsPutBack() async throws {
        let old: [String: Any] = ["type": "stdio", "command": "/opt/old app/brow", "args": ["mcp", "--x"], "env": ["A": "b \"c\""]]
        let dir = try account(servers: ["brow": old])
        FileManager.default.createFile(atPath: root + "/broken-add", contents: nil)
        do { try await installer.install(configDir: dir); XCTFail("must fail") } catch {
            XCTAssertEqual(error as? McpInstaller.Failure,
                           .refused("claude mcp add did not work (exit 1): disk is full; the earlier version is back in its place"))
        }
        let now = (McpFiles.object(dir + "/.claude.json")["mcpServers"] as? [String: Any])?["brow"] as? NSDictionary
        XCTAssertEqual(now, old as NSDictionary, "whatever was in it")

        FileManager.default.createFile(atPath: root + "/broken-add-json", contents: nil)
        do { try await installer.install(configDir: dir); XCTFail("must fail") } catch {
            XCTAssertEqual(error as? McpInstaller.Failure,
                           .refused("claude mcp add did not work (exit 1): disk is full; the earlier version could not be put back, install again"))
        }
    }

    /// "Missing" would let `remove` say it is done while the server is still there.
    func testAFileThatCannotBeReadIsNotAnAccountWithoutTheServer() async throws {
        let dir = try account()
        try Data(#"{"mcpServers":{"brow":{"comm"#.utf8).write(to: URL(fileURLWithPath: dir + "/.claude.json"))
        XCTAssertEqual(installer.state(configDir: dir), .unreadable)
        for act in [installer.install, installer.uninstall] {
            do { try await act(dir); XCTFail("must refuse") } catch {
                XCTAssertEqual(error as? McpInstaller.Failure, .unreadable(dir + "/.claude.json"))
            }
        }
        XCTAssertEqual(calls(), [])
    }

    func testAFileCaughtInAWriteIsReadAgain() throws {
        let file = URL(fileURLWithPath: try account() + "/.claude.json")
        let whole = try Data(contentsOf: file)
        try whole.prefix(20).write(to: file)
        XCTAssertNotNil(try McpFiles.read(file.path, pause: { try? whole.write(to: file) })?["oauthAccount"])
        XCTAssertNil(try McpFiles.read(root + "/none.json", pause: { XCTFail("nothing to wait for") }))
    }

    func testAnEntryWithAnythingAddedIsNotTheSame() throws {
        let entry: [String: Any] = ["type": "stdio", "command": command, "args": ["mcp"], "env": ["A": "b"]]
        XCTAssertEqual(installer.state(configDir: try account(servers: ["brow": entry])), .otherVersion(command))
    }

    func testSomeoneElsesServerIsLeftAlone() async throws {
        let dir = try account(servers: ["brow": ["type": "stdio", "command": "npx", "args": ["brow-lamination"]] as [String: Any]])
        XCTAssertEqual(installer.state(configDir: dir), .someoneElses)
        for act in [installer.install, installer.uninstall] {
            do { try await act(dir); XCTFail("must refuse") } catch { XCTAssertEqual(error as? McpInstaller.Failure, .someoneElses) }
        }
        XCTAssertEqual(calls(), [])
    }

    /// Named `~/.claude`, the default account would be another login to Claude Code.
    func testTheDefaultAccountIsNamedByNothing() async throws {
        let dir = root + "/.claude"
        let runner = MockRunner(results: [])
        let installer = McpInstaller(command: command, claude: claude, runner: runner, home: root)
        try? await installer.install(configDir: dir)
        let call = try XCTUnwrap(runner.invocations.first)
        XCTAssertEqual(call.executable, "/usr/bin/env")
        XCTAssertEqual(Array(call.args.prefix(5)), ["-u", "CLAUDE_CONFIG_DIR", claude, "mcp", "add"])
        XCTAssertNil(call.env)
        try Data(#"{"hasCompletedOnboarding":true}"#.utf8).write(to: URL(fileURLWithPath: root + "/.claude.json"))
        try await self.installer.install(configDir: dir)
        XCTAssertEqual(calls().first?.hasPrefix("unset|"), true)
        XCTAssertEqual(self.installer.state(configDir: dir), .installed, "its file is beside the folder, not in it")
    }

    func testAFailureIsToldInClaudeCodesWords() async throws {
        let dir = try account()
        FileManager.default.createFile(atPath: root + "/broken", contents: nil)
        do { try await installer.install(configDir: dir); XCTFail("must fail") } catch {
            XCTAssertEqual(error as? McpInstaller.Failure, .refused("claude mcp add did not work (exit 1): disk is full"))
        }
        let nowhere = McpInstaller(command: command, claude: "no-such-claude-anywhere", home: root)
        do { try await nowhere.install(configDir: dir); XCTFail("must fail") } catch {
            XCTAssertEqual(error as? McpInstaller.Failure, .noClaude("no-such-claude-anywhere"))
        }
    }
}
