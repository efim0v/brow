// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Foundation
import GroveCore

// Pure presentation logic for the Graph tab (spec §6.2). No SwiftUI, no I/O.

// MARK: - Ref chips

/// Origin of a `%D` ref, in display priority order.
public enum RefKind: Equatable {
    case head    // "HEAD -> branch" (or detached "HEAD")
    case local   // plain local branch name
    case remote  // "origin/..." (v1 marks the conventional remote prefix only)
    case tag     // "tag: name"
}

/// One capsule chip on a commit row. `branch` is the name usable for branch
/// actions (create workspace / open Claude): the checked-out branch for HEAD
/// chips, the name without "origin/" for remote chips, nil for tags and a
/// detached HEAD.
public struct RefChip: Equatable, Identifiable {
    public var id: String { rawRef }
    /// Verbatim ref as emitted by git (`%D` component).
    public let rawRef: String
    public let kind: RefKind
    /// Display text ("dev", "origin/dev", "v0.4.0").
    public let name: String
    public let branch: String?

    public init(rawRef: String, kind: RefKind, name: String, branch: String?) {
        self.rawRef = rawRef
        self.kind = kind
        self.name = name
        self.branch = branch
    }
}

/// Classifies CommitNode.refs into chips, preserving git's order.
/// "HEAD -> x" -> head(x); bare "HEAD" -> detached head (no branch);
/// "tag: t" -> tag(t); "origin/x" -> remote (branch = x); else local.
public func refChips(_ refs: [String]) -> [RefChip] {
    refs.map { ref in
        if ref == "HEAD" {
            return RefChip(rawRef: ref, kind: .head, name: "HEAD", branch: nil)
        }
        if ref.hasPrefix("HEAD -> ") {
            let branch = String(ref.dropFirst("HEAD -> ".count))
            return RefChip(rawRef: ref, kind: .head, name: branch, branch: branch)
        }
        if ref.hasPrefix("tag: ") {
            return RefChip(rawRef: ref, kind: .tag,
                           name: String(ref.dropFirst("tag: ".count)), branch: nil)
        }
        if ref.hasPrefix("origin/") {
            return RefChip(rawRef: ref, kind: .remote, name: ref,
                           branch: String(ref.dropFirst("origin/".count)))
        }
        return RefChip(rawRef: ref, kind: .local, name: ref, branch: ref)
    }
}

/// The chips a commit row has room for: the first `limit` — the checked-out branch, then
/// local branches, remote ones and tags, git's order within each — and the rest, which the
/// row folds into "+N".
public func visibleRefChips(_ chips: [RefChip], limit: Int = 2) -> (shown: [RefChip], folded: [RefChip]) {
    let order: [RefKind] = [.head, .local, .remote, .tag]
    let sorted = order.flatMap { kind in chips.filter { $0.kind == kind } }
    return (Array(sorted.prefix(limit)), Array(sorted.dropFirst(limit)))
}

/// `name` in at most `limit` characters, cut in the middle: branch names start alike
/// ("feature/…") and end in what tells them apart.
public func middleTruncated(_ name: String, limit: Int) -> String {
    guard name.count > limit, limit > 1 else { return name }
    let tail = (limit - 1) / 2
    return name.prefix(limit - 1 - tail) + "…" + name.suffix(tail)
}

// MARK: - The lanes' column

/// How wide the lanes are drawn. Every branch alive at once takes a lane, and a busy
/// repository has dozens: past `maxWidth` the lanes move closer together, down to
/// `minSpacing`, and past that the last ones are cut off. The commits beside them keep
/// their room, and take what the lanes of their own rows leave (`textStarts`).
public struct GraphGutter: Equatable {
    /// The first lane's centre, and what is kept right of the last one.
    static let inset: CGFloat = 16
    static let maxSpacing: CGFloat = 14
    /// A dot is 7 pt across: closer than this, two neighbours are one blot.
    static let minSpacing: CGFloat = 5
    static let maxWidth: CGFloat = 280

    /// Between two lanes.
    public let spacing: CGFloat
    public let width: CGFloat

    public init(maxLane: Int) {
        let lanes = CGFloat(max(0, maxLane))
        let room = Self.maxWidth - 2 * Self.inset
        spacing = lanes == 0 ? Self.maxSpacing : min(Self.maxSpacing, max(Self.minSpacing, room / lanes))
        width = min(Self.maxWidth, 2 * Self.inset + lanes * spacing)
    }

    public init(_ nodes: [CommitNode]) {
        self.init(maxLane: nodes.map(\.lane).max() ?? 0)
    }

    /// Between two places a commit's text can start at.
    static let textStep: CGFloat = 62
    /// How far a row looks for wider neighbours. A gap in the lanes shorter than twice this
    /// does not move the text there and back.
    static let textReach = 6

    /// Where each row's text starts: right of the lanes drawn in the rows around it. The newest
    /// commits of a busy repository cross a handful of its lanes, and beside the widest place of
    /// the whole page they began after a hand's width of nothing. In steps, so that the text
    /// stands in a few long columns and does not follow every lane; a graph of a few lanes has one.
    public func textStarts(_ nodes: [CommitNode]) -> [CGFloat] {
        let lanes = Self.topLanes(nodes)
        return lanes.indices.map { row in
            let around = lanes[max(0, row - Self.textReach)...min(lanes.count - 1, row + Self.textReach)]
            let steps = (CGFloat(around.max() ?? 0) * spacing / Self.textStep).rounded(.up)
            return min(width, 2 * Self.inset + max(1, steps) * Self.textStep)
        }
    }

    /// The last lane drawn in each row, by a commit or by a link passing through: a link keeps
    /// the higher of its two lanes from the commit down to its parent (`GraphLanesCanvas`).
    static func topLanes(_ nodes: [CommitNode]) -> [Int] {
        let rowOf = Dictionary(nodes.enumerated().map { ($0.element.hash, $0.offset) },
                               uniquingKeysWith: { first, _ in first })
        /// The last row each lane is drawn in, so far.
        var ends: [Int] = []
        func draw(_ lane: Int, to row: Int) {
            while ends.count <= lane { ends.append(-1) }
            ends[lane] = max(ends[lane], row)
        }
        return nodes.enumerated().map { row, node in
            draw(node.lane, to: row)
            for parent in node.parents {
                guard let parentRow = rowOf[parent] else { continue }
                draw(max(node.lane, nodes[parentRow].lane), to: parentRow)
            }
            return ends.lastIndex { $0 >= row } ?? 0
        }
    }
}

// MARK: - Branch -> workspace-name prefill

/// Default workspace name when creating from a branch: the leaf path component
/// ("feat/media-upload" -> "media-upload"), with every character outside
/// GroveCore's ^[A-Za-z0-9._-]+$ name rule replaced by "-". Empty leaves
/// (e.g. branch "/") fall back to "workspace".
public func sanitizedWorkspaceName(fromBranch branch: String) -> String {
    let leaf = branch.split(separator: "/").last.map(String.init) ?? ""
    let sanitized = String(leaf.map { char -> Character in
        if let scalar = char.unicodeScalars.first, char.unicodeScalars.count == 1 {
            let v = scalar.value
            let allowed = (v >= 0x30 && v <= 0x39) || (v >= 0x41 && v <= 0x5A)
                || (v >= 0x61 && v <= 0x7A) || char == "." || char == "_" || char == "-"
            if allowed { return char }
        }
        return "-"
    })
    return sanitized.isEmpty ? "workspace" : sanitized
}

// MARK: - Graph repo auto-selection

/// Repo the Graph tab should auto-load: the snapshot's first repo when the
/// current selection is nil or STALE (not among the snapshot's repos — e.g.
/// left over from a previously selected project, v1.2.1 fix 1); nil when the
/// selection is still valid or there is nothing to select (no reload needed).
public func graphAutoSelectRepo(current: String?, repos: [RepoInfo]) -> RepoInfo? {
    if let current, repos.contains(where: { $0.path == current }) { return nil }
    return repos.first
}

// MARK: - Branch -> existing worktree lookup

/// Where a branch is already checked out, for "Open Claude in worktree of this
/// branch" (spec §6.2). cwd is the workspace UMBRELLA (sessions live there)
/// or the loose worktree path itself.
public struct WorktreeLocation: Equatable {
    public let cwd: String
    public let title: String

    public init(cwd: String, title: String) {
        self.cwd = cwd
        self.title = title
    }
}

/// First match wins: workspaces in snapshot order (any repo state on the
/// branch), then loose worktrees. nil = branch not checked out anywhere.
public func worktreeLocation(forBranch branch: String,
                             in snapshot: ProjectSnapshot) -> WorktreeLocation? {
    for workspace in snapshot.workspaces {
        if workspace.repos.contains(where: { $0.entry.branch == branch }) {
            return WorktreeLocation(cwd: workspace.umbrellaPath, title: workspace.name)
        }
    }
    for loose in snapshot.loose where loose.entry.branch == branch {
        return WorktreeLocation(cwd: loose.entry.path,
                                title: (loose.entry.path as NSString).lastPathComponent)
    }
    return nil
}
