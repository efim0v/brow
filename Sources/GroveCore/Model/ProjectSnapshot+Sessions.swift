// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

public extension ProjectSnapshot {
    /// The same project with each of its sessions as `change` gives it, newest first again; nil
    /// when that changes none.
    func replacingSessions(_ change: (ClaudeSession) -> ClaudeSession) -> ProjectSnapshot? {
        var isChanged = false
        func replaced(_ sessions: [ClaudeSession]) -> [ClaudeSession] {
            let next = sessions.map(change)
            if next == sessions { return sessions }
            isChanged = true
            return next.sorted { $0.lastActivity > $1.lastActivity }
        }
        let workspaces = workspaces.map {
            FeatureWorkspace(name: $0.name, umbrellaPath: $0.umbrellaPath, repos: $0.repos, nestedWorktrees: $0.nestedWorktrees,
                             parentName: $0.parentName, sessions: replaced($0.sessions), liveProcesses: $0.liveProcesses,
                             cmuxWorkspaces: $0.cmuxWorkspaces)
        }
        let loose = loose.map {
            LooseWorktree(repo: $0.repo, entry: $0.entry, meta: $0.meta, sessions: replaced($0.sessions),
                          liveProcesses: $0.liveProcesses, cmuxWorkspaces: $0.cmuxWorkspaces)
        }
        return isChanged
            ? ProjectSnapshot(project: project, repos: repos, workspaces: workspaces, loose: loose, errors: errors) : nil
    }
}
