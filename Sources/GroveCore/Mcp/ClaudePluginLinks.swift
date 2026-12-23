// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Foundation

/// The two paths in Brow's folder that accounts know: `bin/brow`, the tool their hooks and
/// their tool server run, and `claude-plugin`, the plugin. So an account needs no change when
/// the app is updated or moved, and new sessions have the new texts at once.
///
/// The plugin is a link into Brow.app: without the app it leads nowhere, and Claude Code minds
/// that as little as no plugin. The tool is a link to the copy that sessions run under
/// (`SupervisorTool`). In an app just updated macOS stops every program until the user has let
/// it through, and sessions start hooks all the time: each would put up a warning.
public struct ClaudePluginLinks: Sendable {
    public let folder: String

    public init(folder: String = HarnessFolder.live().root.path) { self.folder = folder }

    public var tool: String { folder + "/bin/brow" }
    public var plugin: String { folder + "/claude-plugin" }

    public enum Failure: Error, Equatable, LocalizedError {
        /// Something of the user's, or of nobody's, is where the link goes. Left alone.
        case inTheWay(String)

        public var errorDescription: String? {
            switch self { case .inTheWay(let path): return "\(path) is not a link Brow made; move it away" }
        }
    }

    /// Points both at `app`. Called at every launch. An app without them (a build that was
    /// never packed) changes nothing, and neither does one that will be gone soon, as long as
    /// the links lead somewhere: opened inside a disk image, or where macOS puts a fresh
    /// download to run it (`AppTranslocation`).
    public func point(to app: URL) throws {
        let contents = app.appendingPathComponent("Contents")
        let (shipped, texts) = (contents.appendingPathComponent("Helpers/brow"), contents.appendingPathComponent("Resources/claude-plugin"))
        let files = FileManager.default
        guard files.fileExists(atPath: shipped.path), files.fileExists(atPath: texts.path) else { return }
        let isPassing = app.path.hasPrefix("/Volumes/") || app.path.contains("/AppTranslocation/")
        if isPassing, files.fileExists(atPath: tool), files.fileExists(atPath: plugin) { return }
        try files.createDirectory(atPath: folder + "/bin", withIntermediateDirectories: true)
        let sessions = SessionFolders(root: URL(fileURLWithPath: folder + "/sessions", isDirectory: true))
        try Self.link(tool, to: SupervisorTool.install(shipped, in: sessions).path)
        try Self.link(plugin, to: texts.path)
    }

    private static func link(_ path: String, to target: String) throws {
        let files = FileManager.default
        if let now = try? files.destinationOfSymbolicLink(atPath: path) {
            if now == target { return }
        } else if files.fileExists(atPath: path) {
            throw Failure.inTheWay(path)
        }
        // In one step: a session that starts now finds the old one or the new one.
        let new = path + ".new"
        try? files.removeItem(atPath: new)
        try files.createSymbolicLink(atPath: new, withDestinationPath: target)
        guard rename(new, path) == 0 else {
            try? files.removeItem(atPath: new)
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: path])
        }
    }
}
