// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import XCTest
@testable import GroveCore

/// The plugin in and out of an account, against a stand-in for `claude` that answers and keeps
/// its files the way Claude Code 2.1.356 was seen to.
final class ClaudePluginTests: XCTestCase {
    private var root = ""
    private var claude: String { root + "/bin/claude" }
    private var folder: String { root + "/Library/Application Support/Brow/claude-plugin" }

    override func setUpWithError() throws {
        root = try Fixture.tempDir("claude-plugin").path
        for dir in [root + "/bin", folder] { try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true) }
        let script = #"""
        #!/usr/bin/python3 -I
        import json, os, sys
        root = os.path.dirname(os.path.dirname(os.path.abspath(sys.argv[0]))); a = sys.argv[1:]
        own = os.environ.get('CLAUDE_CONFIG_DIR'); dir = own or root + '/.claude'
        open(root + '/calls.log', 'a').write((os.path.basename(own) if own else 'unset') + '|' + ' '.join(a) + '\n')
        def flag(name): return os.path.exists(root + '/' + name)
        def end(ok, text):
            print(json.dumps({'outcome': 'ok' if ok else 'failed', 'message': text}))
            if not ok: print('✘ Failed: ' + text, file=sys.stderr)
            sys.exit(0 if ok else 1)
        def load(path): return json.load(open(path)) if os.path.exists(path) else {}
        version = open(root + '/version').read() if flag('version') else '2.1.356'
        if a == ['--version']: print(version + ' (Claude Code)'); sys.exit()
        state = dir + '/plugin.json'; there = load(state)
        file = dir + '/settings.json'; settings = load(file); known = settings.setdefault('extraKnownMarketplaces', {}); on = settings.setdefault('enabledPlugins', {})
        if a[0] == 'plugin' and version.startswith('2.0.'): print("error: unknown command '" + a[1] + "'", file=sys.stderr); sys.exit(1)
        if a[:2] == ['plugin', 'list']:
            # What the folder it was started in says counts for more.
            here = load(os.getcwd() + '/.claude/settings.json').get('enabledPlugins', {})
            if there: there['enabled'] = here.get('brow@brow-app', on.get('brow@brow-app', False))
            print(json.dumps([{'id': 'spinner@builtin', 'enabled': True}] + ([there] if there else [])))
        elif a[:2] == ['plugin', 'install']:
            if not os.access(dir, os.W_OK): end(False, "EACCES: permission denied, mkdir '" + dir + "/plugins'")
            if there and there.get('readFromFolder') != a[4]: end(False, 'Marketplace "brow-app" is already added from a different source')
            known['brow-app'] = {'source': {'source': 'directory', 'path': a[4]}}; json.dump(settings, open(file, 'w'))
            if flag('half'): end(False, 'ENOTDIR: not a directory')
            on['brow@brow-app'] = True; json.dump(settings, open(file, 'w'))
            json.dump({'id': 'brow@brow-app', 'version': '0.5.9', 'readFromFolder': a[4], 'folderVersion': '0.6.0'}, open(state, 'w')); end(True, 'Successfully installed plugin')
        elif a[:3] == ['plugin', 'marketplace', 'remove']:
            if 'brow-app' not in known: end(False, "Marketplace 'brow-app' not found")
            if flag('stuck'): end(False, 'disk is full')
            del known['brow-app']; on.pop('brow@brow-app', 0); json.dump(settings, open(file, 'w'))
            if there: os.remove(state)
            end(True, 'Successfully removed marketplace')
        elif a[:2] == ['mcp', 'remove']:
            file = (dir if own else root) + '/.claude.json'; o = json.load(open(file)); del o['mcpServers'][a[2]]; json.dump(o, open(file, 'w'))
        """#
        FileManager.default.createFile(atPath: claude, contents: Data(script.utf8), attributes: [.posixPermissions: 0o755])
    }

    private var plugin: ClaudePlugin { ClaudePlugin(folder: folder, version: "0.6.0", claude: claude, home: root) }

    private func account(_ name: String = "work", servers: [String: Any]? = nil) throws -> String {
        let dir = root + "/.claude-accounts/" + name
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        var object: [String: Any] = ["oauthAccount": ["organizationUuid": "org"]]
        object["mcpServers"] = servers
        try JSONSerialization.data(withJSONObject: object).write(to: URL(fileURLWithPath: dir + "/.claude.json"))
        return dir
    }

    private func entry(_ dir: String, _ change: (inout [String: Any]) -> Void) throws {
        var entry: [String: Any] = ["id": "brow@brow-app", "enabled": true, "readFromFolder": folder, "folderVersion": "0.6.0"]
        change(&entry)
        try JSONSerialization.data(withJSONObject: entry).write(to: URL(fileURLWithPath: dir + "/plugin.json"))
        try switched(on: entry["enabled"] as? Bool ?? true, in: dir)
    }

    private func switched(on: Bool, in dir: String) throws {
        try JSONSerialization.data(withJSONObject: ["extraKnownMarketplaces": ["brow-app": ["source": "directory"]], "enabledPlugins": ["brow@brow-app": on]])
            .write(to: URL(fileURLWithPath: dir + "/settings.json"))
    }

    private func settings(_ dir: String) -> [String: [String: Any]] { McpFiles.object(dir + "/settings.json") as? [String: [String: Any]] ?? [:] }

    private func calls(_ word: String = "") -> [String] {
        (try? String(contentsOfFile: root + "/calls.log", encoding: .utf8))?.split(separator: "\n").map(String.init).filter { word.isEmpty || $0.contains(word) } ?? []
    }

    private func failure(_ body: () async throws -> Void) async -> ClaudePlugin.Failure? {
        do { try await body() } catch { return error as? ClaudePlugin.Failure }
        XCTFail("must fail")
        return nil
    }

    func testInAndOutOfOneAccount() async throws {
        let dir = try account()
        var state = try await plugin.state(configDir: dir)
        XCTAssertEqual(state, .missing)
        state = try await plugin.install(configDir: dir)
        XCTAssertEqual(state, .inStep, "by the version in the folder; Claude Code's own record lags behind")
        XCTAssertEqual(calls("install"), ["work|plugin install brow --marketplace \(folder) --json"])
        try await plugin.install(configDir: dir)
        XCTAssertEqual(calls("install").count, 1, "there already")
        try await plugin.uninstall(configDir: dir)
        state = try await plugin.state(configDir: dir)
        XCTAssertEqual(state, .missing)
        try await plugin.uninstall(configDir: dir)
        XCTAssertEqual(calls("marketplace remove").count, 1, "nothing to take out")
    }

    /// `plugin install` would switch it on again without a word.
    func testWhatTheUserSwitchedOffStaysOff() async throws {
        let dir = try account()
        try entry(dir) { $0["enabled"] = false }
        let state = try await plugin.install(configDir: dir)
        XCTAssertEqual(state, .switchedOff)
        XCTAssertEqual(calls("install"), [])
    }

    /// Started in the home folder, Claude Code takes the default account's settings for a
    /// project's, and they count for more than the account's own.
    func testOneAccountsSwitchIsNotTakenForAnothers() async throws {
        let (first, work) = (root + "/.claude", try account())
        try FileManager.default.createDirectory(atPath: first, withIntermediateDirectories: true)
        for dir in [first, work] { try entry(dir) { _ in } }
        let before = FileManager.default.currentDirectoryPath
        defer { _ = FileManager.default.changeCurrentDirectoryPath(before) }
        XCTAssertTrue(FileManager.default.changeCurrentDirectoryPath(root), "an app that was opened from there")
        for (isOnInFirst, isOnInWork) in [(false, true), (true, false)] {
            try switched(on: isOnInFirst, in: first)
            try switched(on: isOnInWork, in: work)
            let states = [try await plugin.state(configDir: first), try await plugin.state(configDir: work)]
            XCTAssertEqual(states, [isOnInFirst ? .inStep : .switchedOff, isOnInWork ? .inStep : .switchedOff])
        }
    }

    /// The user has taken only the plugin out, or an installation has ended half way.
    func testBrowsFolderGoesFromTheAccountWithoutThePluginToo() async throws {
        let dir = try account()
        try await plugin.install(configDir: dir)
        try FileManager.default.removeItem(atPath: dir + "/plugin.json")
        try await plugin.uninstall(configDir: dir)
        XCTAssertEqual(settings(dir)["extraKnownMarketplaces"]?.isEmpty, true)

        FileManager.default.createFile(atPath: root + "/half", contents: nil)
        let half = try account("half")
        let failure = await failure { try await plugin.install(configDir: half) }
        XCTAssertEqual(failure, .refused("Claude Code said: ENOTDIR: not a directory"))
        XCTAssertEqual(settings(half)["extraKnownMarketplaces"]?.isEmpty, true, "it is not left behind")
    }

    func testAnotherFolderOrABrokenOneIsReplaced() async throws {
        let changes: [(inout [String: Any]) -> Void] = [{ $0["readFromFolder"] = "/old/claude-plugin" },
                                                        { $0["readFromFolder"] = nil; $0["errors"] = ["Marketplace brow-app failed to load: cache-miss"] }]
        for (index, change) in changes.enumerated() {
            let dir = try account("a\(index)")
            try entry(dir, change)
            let before = try await plugin.state(configDir: dir)
            XCTAssertEqual(before, index == 0 ? .otherVersion("0.6.0") : .broken("Marketplace brow-app failed to load: cache-miss"))
            let after = try await plugin.install(configDir: dir)
            XCTAssertEqual(after, .inStep)
        }
    }

    /// Brow's links lead to another copy of the app: installing again would change nothing.
    func testTheRightFolderWithAnotherVersionIsLeftAlone() async throws {
        let dir = try account()
        try entry(dir) { $0["folderVersion"] = "0.7.0" }
        let state = try await plugin.install(configDir: dir)
        XCTAssertEqual(state, .otherVersion("0.7.0"))
        XCTAssertEqual(calls("install") + calls("remove"), [])
    }

    func testAnOldClaudeCodeIsToldInWords() async throws {
        let dir = try account()
        try Data("2.1.99".utf8).write(to: URL(fileURLWithPath: root + "/version"))
        let failure = await failure { try await plugin.install(configDir: dir) }
        XCTAssertEqual(failure, .tooOld("2.1.99"), "compared as numbers, not as text")
        XCTAssertEqual(failure?.errorDescription, "Claude Code 2.1.99 is too old for this. Run `claude update`: it needs 2.1.292 or later.")
        XCTAssertEqual(calls("install"), [])
        // One that has never heard of `plugin list`.
        try Data("2.0.60".utf8).write(to: URL(fileURLWithPath: root + "/version"))
        let older = await self.failure { _ = try await plugin.state(configDir: dir) }
        XCTAssertEqual(older, .tooOld("2.0.60"))
        try Data("2.1.292".utf8).write(to: URL(fileURLWithPath: root + "/version"))
        let state = try await plugin.install(configDir: dir)
        XCTAssertEqual(state, .inStep)
    }

    func testAFailureIsToldInClaudeCodesWords() async throws {
        let dir = try account()
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: dir)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir) }
        let locked = await failure { try await plugin.install(configDir: dir) }
        XCTAssertEqual(locked, .refused("Claude Code said: EACCES: permission denied, mkdir '\(dir)/plugins'"))

        let stuck = try account("stuck")
        try entry(stuck) { _ in }
        FileManager.default.createFile(atPath: root + "/stuck", contents: nil)
        let kept = await failure { try await plugin.uninstall(configDir: stuck) }
        XCTAssertEqual(kept, .refused("Claude Code said: disk is full"))

        let nowhere = ClaudePlugin(folder: folder, claude: "no-such-claude-anywhere", home: root)
        let gone = await failure { try await nowhere.install(configDir: stuck) }
        XCTAssertEqual(gone, .noClaude("no-such-claude-anywhere"))
        let folder = await failure { try await plugin.install(configDir: root + "/none") }
        XCTAssertEqual(folder, .noFolder(root + "/none"), "Claude Code would make it")
    }

    /// The tool from Homebrew runs before the app was ever opened. Nothing in the account is touched
    /// for a plugin that is not there yet.
    func testWithoutTheAppTheUserIsToldToOpenIt() async throws {
        try FileManager.default.removeItem(atPath: folder)
        let (fresh, before) = (try account("fresh", servers: ["brow": ["type": "stdio", "command": "/opt/old/brow", "args": ["mcp"]]]), try account("before"))
        try entry(before) { $0["readFromFolder"] = "/old/claude-plugin" }
        for dir in [fresh, before] {
            let failure = await failure { try await plugin.install(configDir: dir) }
            XCTAssertEqual(failure?.errorDescription, "Open Brow once first: the plugin comes with the app.")
        }
        XCTAssertEqual(calls("install") + calls("remove"), [])
    }

    /// With settings it cannot read, Claude Code lists no plugin. That is not "missing".
    func testSettingsThatCannotBeReadAreSaidToBe() async throws {
        let dir = try account()
        try Data(#"{"theme": "#.utf8).write(to: URL(fileURLWithPath: dir + "/settings.json"))
        for act in [{ _ = try await self.plugin.state(configDir: dir) }, { try await self.plugin.install(configDir: dir) },
                    { try await self.plugin.uninstall(configDir: dir) }] as [() async throws -> Void] {
            let failure = await failure(act)
            XCTAssertEqual(failure, .unreadable(dir + "/settings.json"))
        }
        XCTAssertEqual(calls("install") + calls("remove"), [])
    }

    /// With both, Claude Code drops the plugin's server.
    func testTheServerEntryOfABrowBeforeGoes() async throws {
        let old: [String: Any] = ["type": "stdio", "command": "/opt/old/brow", "args": ["mcp"]]
        for name in ["on", "off"] {
            let dir = try account(name, servers: ["brow": old, "notes": ["command": "npx"]])
            if name == "on" { try await plugin.install(configDir: dir) } else { try await plugin.uninstall(configDir: dir) }
            XCTAssertEqual((McpFiles.object(dir + "/.claude.json")["mcpServers"] as? [String: Any])?.keys.sorted(), ["notes"])
        }
        let other = try account("other", servers: ["brow": ["command": "npx", "args": ["brow-lamination"]]])
        try await plugin.install(configDir: other)
        XCTAssertEqual(calls("other|mcp"), [], "a server of the user's that has the same name")
    }

    /// Named `~/.claude`, the default account would be another login to Claude Code.
    func testTheDefaultAccountIsNamedByNothing() async throws {
        let dir = root + "/.claude"
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        try await plugin.install(configDir: dir)
        XCTAssertFalse(calls().isEmpty)
        XCTAssertTrue(calls().allSatisfy { $0.hasPrefix("unset|") }, "\(calls())")
    }

    // MARK: - The two links

    private func app(_ name: String) throws -> URL {
        let app = URL(fileURLWithPath: root + "/" + name)
        try FileManager.default.createDirectory(at: app.appendingPathComponent("Contents/Resources/claude-plugin"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: app.appendingPathComponent("Contents/Helpers"), withIntermediateDirectories: true)
        try Data(name.utf8).write(to: app.appendingPathComponent("Contents/Helpers/brow"))
        return app
    }

    func testTheLinksFollowTheApp() throws {
        let links = ClaudePluginLinks(folder: root + "/Application Support/Brow")
        func tool() -> String? { FileManager.default.contents(atPath: links.tool).map { String(decoding: $0, as: UTF8.self) } }
        try links.point(to: URL(fileURLWithPath: root + "/never-packed.app"))
        XCTAssertNil(tool())
        let first = try app("one/Brow.app")
        try links.point(to: first)
        XCTAssertEqual(tool(), "one/Brow.app")
        XCTAssertTrue(FileManager.default.fileExists(atPath: links.plugin))

        try links.point(to: try app("AppTranslocation/Brow.app"))
        XCTAssertEqual(tool(), "one/Brow.app", "that place is gone when the app quits")
        try FileManager.default.removeItem(at: first)
        try links.point(to: try app("two/Brow.app"))
        XCTAssertEqual(tool(), "two/Brow.app", "moved, or updated by hand")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: links.folder + "/bin"), ["brow"])
    }

    /// `brew upgrade` puts the new app there and marks it, and macOS stops what is in it until the
    /// user has opened it once. Open sessions go on calling the tool meanwhile.
    func testAnAppJustReplacedDoesNotReachTheToolUntilItIsOpened() throws {
        let links = ClaudePluginLinks(folder: root + "/Brow")
        let app = try app("Brow.app"), shipped = app.appendingPathComponent("Contents/Helpers/brow")
        let mark = Array("0081;0;Homebrew;".utf8)
        XCTAssertEqual(setxattr(shipped.path, "com.apple.quarantine", mark, mark.count, 0, 0), 0)
        try links.point(to: app)
        XCTAssertEqual(getxattr(links.tool, "com.apple.quarantine", nil, 0, 0, 0), -1)
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: links.tool))

        try Data("the next one".utf8).write(to: shipped)
        XCTAssertEqual(FileManager.default.contents(atPath: links.tool), Data("Brow.app".utf8))
        try links.point(to: app)
        XCTAssertEqual(FileManager.default.contents(atPath: links.tool), Data("the next one".utf8))
    }

    /// Another version's command-line tool clears old copies away, and knows only its own.
    func testTheToolOfTheHooksIsNeverClearedAway() throws {
        let links = ClaudePluginLinks(folder: root + "/Brow")
        try links.point(to: try app("Brow.app"))
        let other = URL(fileURLWithPath: root + "/other")
        try Data("other".utf8).write(to: other)
        _ = try SupervisorTool.install(other, in: SessionFolders(root: URL(fileURLWithPath: links.folder + "/sessions")),
                                       now: Date().addingTimeInterval(SupervisorTool.keep * 2))
        XCTAssertEqual(FileManager.default.contents(atPath: links.tool), Data("Brow.app".utf8))
    }

    func testAFileThatIsNoLinkOfBrowsIsLeftAlone() throws {
        let links = ClaudePluginLinks(folder: root + "/Brow")
        try FileManager.default.createDirectory(atPath: links.plugin, withIntermediateDirectories: true)
        XCTAssertThrowsError(try links.point(to: try app("Brow.app"))) { XCTAssertEqual($0 as? ClaudePluginLinks.Failure, .inTheWay(links.plugin)) }
    }
}
