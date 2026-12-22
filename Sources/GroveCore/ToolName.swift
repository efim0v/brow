// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Foundation

/// The command-line tool's name as it was run: `brow`, or `grove`, the second name it
/// keeps for scripts written for Grove's tool (a symlink next to it in `brow-cli.zip`,
/// never a second binary).
///
/// Usage and error text say the name that was typed, so a script calling `grove` sees
/// exactly the text it always saw; subcommands, flags, JSON and exit codes are the same
/// under both names.
public enum ToolName {
    public static let primary = "brow"
    public static let legacy = "grove"

    /// `argv[0]`'s last component decides: `grove` is `grove`, anything else is `brow`.
    public static func resolve(argv0: String) -> String {
        (argv0 as NSString).lastPathComponent == legacy ? legacy : primary
    }

    /// The tool's help text, for the name it was run as. Grove's scripts and their readers
    /// know Grove's subcommands: what `brow` has learned since is told under its own name.
    public static func usage(_ name: String) -> String {
        name == primary ? groveUsage(name) + "\n\n" + sessionsUsage(name) : groveUsage(name)
    }

    private static func sessionsUsage(_ name: String) -> String {
        """
        moving a running Claude Code session to another account:
          \(name) move <session> --to <account> [--new-tab] [--continue if-working|always|never] [--dry-run] [--json]
          \(name) move --recover [--json]     Settle moves that were cut off in the middle.
          \(name) queue [<session>] [--set <account>,<account> | --clear] [--json]
          \(name) queue <session> --next --readings <file.json>|- [--json]
          \(name) run -- <command>            Run a session so that it can be moved without typing into its terminal.
        """
    }

    private static func groveUsage(_ name: String) -> String {
        """
        \(name) — git-worktree / Claude Code orchestration

        usage:
          \(name) scan <path> [--json]
          \(name) workspaces <path> [--json]
          \(name) sessions <cwd> [--json]
          \(name) create <path> <name> [--repos a,b] [--branch x] [--from workspace] [--from-branch <repoDir>=<branch>] [--json]
          \(name) graph <repoPath> [--limit N] [--json]
          \(name) doctor [--json]
          \(name) --version

        create flags:
          --from-branch <repoDir>=<branch>   Fork a specific repo from <branch> instead of the default
                                             start point. Repeatable; takes precedence over --from.

        doctor:
          Exits 1 when it can't run git or claude. cmux is optional.
        """
    }
}
