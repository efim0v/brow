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
        guard name == primary else { return "\(name) — git-worktree / Claude Code orchestration\n\n" + projectsUsage(name) }
        return ["\(name) — your Claude Code accounts, sessions and projects, from the command line", projectsUsage(name),
                sessionUsage(name), sessionsUsage(name), questionsUsage(name), busUsage(name), mcpUsage(name)].joined(separator: "\n\n")
    }

    /// What the help text says about `command`; nil for one that has more to say itself.
    public static func usage(_ name: String, of command: String) -> String? {
        switch command {
        case "scan", "workspaces", "sessions", "create", "graph", "doctor": projectsUsage(name)
        case "session": sessionUsage(name)
        case "move", "queue", "run": sessionsUsage(name)
        case "plugin", "mcp", "hook": mcpUsage(name)
        default: nil
        }
    }

    private static func sessionUsage(_ name: String) -> String {
        """
        one Claude Code session:
          \(name) session <id> [--json]                   Its tokens (today, 7 days, all), models, context and subagents.
        """
    }

    private static func sessionsUsage(_ name: String) -> String {
        """
        moving a Claude Code session to another account, running or closed:
          \(name) move <session> --to <account> [--new-tab] [--continue if-working|always|never] [--dry-run] [--json]
          \(name) move <closed session>       Open it here, on its own account or the one that has room.
          \(name) move --recover [--json]     Settle moves that were cut off in the middle.
          \(name) queue [<session>] [--set <account>,<account> | --clear] [--json]
          \(name) queue <session> --next --readings <file.json>|- [--json]
          \(name) run -- <command>            Run a session so that it can be moved without typing into its terminal.
        """
    }

    private static func mcpUsage(_ name: String) -> String {
        """
        Claude Code (Settings › Claude does this for all accounts):
          \(name) plugin install <account folder>...    Let the sessions of these accounts use Brow.
          \(name) plugin remove <account folder>...
          \(name) plugin status <account folder>... [--json]
          \(name) mcp | \(name) hook state|approve        The plugin's own: its tools, and what its hooks run.
        """
    }

    private static func questionsUsage(_ name: String) -> String {
        """
        questions that sessions leave for you:
          \(name) questions [--json]                    All that are open. More: \(name) questions --help
          \(name) ask "<question>" --why <text>         Leave one, from a script. More: \(name) ask --help
        """
    }

    private static func busUsage(_ name: String) -> String {
        """
        taking turns with what sessions share (a test server, a phone):
          \(name) bus [--json]                          What is shared, who has it, and who waits.
          \(name) bus with <thing> --minutes <n> --for <text> [--about <text>] -- <command>
                                                  Wait for the turn, run the command, give it back.
                                                  More: \(name) bus --help
        """
    }

    /// All that Grove's tool knew: its scripts still call it by its name, and find its text.
    private static func projectsUsage(_ name: String) -> String {
        """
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
