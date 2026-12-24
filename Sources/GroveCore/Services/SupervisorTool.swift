// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import CryptoKit
import Foundation

/// The copy of the `brow` tool that sessions run under.
///
/// A supervisor lives as long as its session, for days, and Brow is replaced under it
/// meanwhile. So sessions do not run under the tool inside the app: they run under a copy
/// named after its own contents, which an update never touches. A new version makes a new
/// copy next to it, and copies nothing runs any more go away in time.
public enum SupervisorTool {
    /// An unused copy may still be in some shell's history.
    static let keep: TimeInterval = 30 * 24 * 3600

    /// The tool as this program ships it: in the app's `Contents/Helpers`, or the running
    /// command-line tool itself. nil in a program that has neither (a test).
    public static func shipped(bundle: URL = Bundle.main.bundleURL,
                               executable: String? = ProcessTable.executablePath(of: getpid())) -> URL? {
        let helper = bundle.appendingPathComponent("Contents/Helpers/brow")
        if FileManager.default.isExecutableFile(atPath: helper.path) { return helper }
        guard let executable else { return nil }
        let name = (executable as NSString).lastPathComponent
        guard name == ToolName.primary || name.hasPrefix(ToolName.primary + "-") else { return nil }
        return URL(fileURLWithPath: executable)
    }

    /// The copy of `source` in `folders.bin`, made if it is not there yet.
    public static func install(_ source: URL, in folders: SessionFolders, now: Date = Date()) throws -> URL {
        guard let data = FileManager.default.contents(atPath: source.path), !data.isEmpty else {
            throw GroveError.io("cannot read \(source.path)")
        }
        let digest = SHA256.hash(data: data).prefix(6).map { String(format: "%02x", $0) }.joined()
        let copy = folders.bin.appendingPathComponent("brow-" + digest)
        if FileManager.default.contents(atPath: copy.path) != data {
            // The bytes and nothing else: an app that came as a download carries a mark that
            // would keep a copy of its tool from starting.
            try PrivateFile.write(data, to: copy, mode: 0o700)
        }
        prune(folders, keeping: copy, now: now)
        return copy
    }

    /// The folders a copy belongs to, by where it is: what it was started for is there, and
    /// not where the environment of the shell it was typed into may point. nil for any other
    /// executable.
    public static func folders(ofCopyAt executable: String?) -> SessionFolders? {
        guard let executable, (executable as NSString).lastPathComponent.hasPrefix("brow-") else { return nil }
        let bin = URL(fileURLWithPath: executable).deletingLastPathComponent()
        guard bin.lastPathComponent == "bin" else { return nil }
        return SessionFolders(root: bin.deletingLastPathComponent())
    }

    private static func prune(_ folders: SessionFolders, keeping copy: URL, now: Date) {
        let fm = FileManager.default
        // Where the accounts' hooks find the tool (`ClaudePluginLinks`): it may be of another version.
        let hooks = folders.root.deletingLastPathComponent().appendingPathComponent("bin/brow").path
        let used = Set((SupervisorRuns(folders: folders).live().compactMap { ProcessTable.executablePath(of: $0.supervisor.pid) } + [hooks])
            .map(AccountReadiness.realPath))
        for name in (try? fm.contentsOfDirectory(atPath: folders.bin.path)) ?? [] where name.hasPrefix("brow-") {
            let path = folders.bin.appendingPathComponent(name).path
            guard name != copy.lastPathComponent, !used.contains(AccountReadiness.realPath(path)),
                  let made = (try? fm.attributesOfItem(atPath: path))?[.modificationDate] as? Date,
                  now.timeIntervalSince(made) > keep else { continue }
            unlink(path)
        }
    }

    /// `command`, a shell command that starts a session, run under a supervisor: for a session
    /// Brow starts with an account queue, so that it can be moved later without typing anything
    /// into its terminal. A session without a queue is started as it is; when it is moved after
    /// all, the supervisor is typed into its shell (`SessionMover.seat`). `command` is one simple
    /// command, with assignments in front of it at most, as `ClaudeService.launchCommand` makes
    /// them.
    public static func supervised(_ command: String, tool: URL) -> String {
        // `env` reads the assignments, which only a shell would.
        "\(shellQuote(tool.path)) run -- /usr/bin/env \(command)"
    }
}
