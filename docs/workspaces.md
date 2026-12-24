# Workspaces

Workspaces is the part of Brow for **running parallel Claude Code sessions on a product split across several repositories**. Until Brow 0.4 it was a separate app, [Grove](https://github.com/efim0v/grove).

You find it as **Projects** in the notch panel (⌘2). Opening Brow again from Finder or Spotlight shows it too, also with Settings → General → **Show Brow in the notch** off.

- [Turning it on](#turning-it-on)
- [The problem](#the-problem)
- [Workspaces](#workspaces-1)
- [What runs](#what-runs)
- [Moving a session between accounts](#moving-a-session-between-accounts)
- [Graph and statistics](#graph-and-statistics)
- [The command-line tool](#the-command-line-tool)
- [Why not Claude Code's built-in worktrees?](#why-not-claude-codes-built-in-worktrees)
- [How accounts share sessions](#how-accounts-share-sessions)
- [cmux or Terminal.app](#cmux-or-terminalapp)

## Turning it on

Open **Settings → Workspaces**, turn it on, and add a project there with **Add project…** or with **+** in Projects.

If you used Grove, Brow finds its settings and turns Workspaces on by itself. While `Grove.app` runs, it waits and offers **Quit Grove**, because two copies would write the same files. [Coming from Grove](../README.md#coming-from-grove) says what else changes.

<p align="center">
  <img alt="Projects in the notch panel while Grove.app runs: Grove is still running, with Quit Grove" src="screenshots/brow-panel-paused-060.png" width="420" />
</p>

Turning it on changes nothing in your Claude Code accounts. Two things that do are choices of their own:

- **Capture the status line**, per account, in Settings → Accounts. It points the account's `statusLine` at Brow's wrapper, which records each session's model, context use and limits under `<account>/grove/usage/` and then runs your own command. Turning it off puts your command back. Claude Code runs the wrapper even while Workspaces is off, so the switch is there then too.
- **The transcript safety net**, in Settings → Workspaces. It is off for a new setup; a Grove setup keeps the setting it had.

<p align="center">
  <img alt="Settings → Workspaces: the projects, message previews, where workspaces are made, and the transcript safety net with each account's retention" src="screenshots/brow-settings-workspaces-060.png" width="560" />
</p>

## The problem

Claude Code works best when it sees the whole product in one folder. But many products are split across repositories: a client, a server, its configuration, an admin panel.

Run several sessions on such a product and they trip over branches: one checks out a branch in the server repository, and another, at work on a different feature, is suddenly looking at the wrong code.

## Workspaces

A **workspace** is a folder for one feature. It holds a git worktree of each repository you chose, all on the same branch.

```
~/Workspaces/acme-shop/checkout-redesign/      <- start Claude Code here
├── web-client/     worktree on feat/checkout-redesign
├── api-server/     worktree on feat/checkout-redesign
└── server-config/  worktree on feat/checkout-redesign
```

Claude Code starts in that folder. It has its own copy of the whole product on the feature's branch, and no other session can change the branch under it.

Creating one takes a name and a click: Brow runs `git worktree add` in each repository, applies your branch template, puts shared files such as `CLAUDE.md` in place, and runs your post-create hooks. A workspace can also be forked from another one; Brow reads that tree from git itself.

<p align="center">
  <img alt="A project's workspaces as a tree, one open with a worktree of each repository on its branch and its sessions" src="screenshots/brow-panel-project-060.png" width="420" />
  <img alt="New Workspace: the name, the branch from the template, where it forks from, and each repository with its base branch" src="screenshots/brow-panel-new-workspace-060.png" width="420" />
</p>

A project is the folder that holds your repositories. Its own settings are under the gear beside its tabs: default account, model and effort, branch template, base branches, seed files, hooks, and **Skip permission prompts** (`--dangerously-skip-permissions`). What is common to all projects is in Settings → Workspaces.

<p align="center">
  <img alt="A project's own settings: its path, workspaces folder, branch template, seed files, default account, model and effort, and base branches" src="screenshots/brow-panel-project-settings-060.png" width="420" />
</p>

## What runs

**Projects** shows each session with its state (*Needs permission*, *Asks you*, *Working*, *Your turn*, *Closed*), where it runs and as which account, your newest prompt and Claude's newest line. What needs you comes first, then what works, then what waits. Nothing moves while you look: the list is sorted again when the panel next opens. The yellow number on **Projects** counts the sessions that need you. On Limits, an account's "N live" opens the list for that account alone.

- **Folders that are no project yet** but have Claude Code running in them are suggested at the top, with **Add**, or ✕ for "not now". **Other folders** lists the sessions outside every project.
- **The search** finds sessions by their prompts, replies, titles and folders, closed ones included.
- **Not listed**: sessions a program started with `claude -p` or the Agent SDK. **Not suggested**: a folder that only collects repositories, such as `~/Projects`.
- **A project whose folder is gone** says so and offers **Remove**, which touches nothing on disk.

Click a session to open its page: **Go** or **Resume**; its last messages, and **Earlier** for a few more; the questions it waits on; the tokens it used today, in 7 days and in all, by model and by subagents; and the subagents at work. **Resume and send** starts a closed session with the answers you gave while it was closed. The first count of a very long session takes a while and says how far it is.

How Brow knows: Claude Code keeps a small record of each running session in `<account>/sessions/`, and Brow asks macOS whether that process still runs. Without a record it looks at the running `claude` processes: their command line, their folder, and from their environment only `CLAUDE_CONFIG_DIR`. The previews come from the end of each transcript. Settings → Workspaces → **Show message previews** shows titles instead, for sharing your screen.

<p align="center">
  <img alt="Projects: suggested folders, then each project's sessions with their state, your newest prompt and Claude's newest line" src="screenshots/brow-panel-projects-060.png" width="420" />
</p>

## Moving a session between accounts

When one account runs out of limit, the same session can go on under another, with one click. Claude Code itself copies the conversation into the other account, and the session continues there with its subagents, tasks, goal and scheduled jobs. The original stays where it was, and the lists show the conversation once. If anything stands in the way, Brow says what, and the session is left as it was.

- **Move to** takes a running session to another account, in the same place in its terminal. When something would stop with it, such as a command or subagents, Brow names it and asks first; it also asks before a move to a full account.
- **Accounts for this session…** is its queue: the accounts it may go on with, in your order. When the one it runs on reaches 95 % of a limit, Brow tells you, with a button that moves it to the next. When all are full, it tells you at the first reset. The queue can end on **Usage credits**; the button then says that this costs money, and Brow never turns credits on.
- **Resume** opens a closed session: on its own account while that has room for the model it uses, otherwise on the next one of its queue, or on the account with the most room. The button says which before you click: “Resume on Personal 12%”.
- **Resume with options…** (⌘↩) lets you pick the account, the model, the effort and where it opens. By keyboard: ↑ and ↓ go through the accounts, space adds or removes one, ↩ resumes.

No session moves without your click.

**Copy session ID**, **Show transcript in Finder** and, for a closed session, **Delete transcript…** are in the same menu (••• on its row, or a right-click). Delete asks first, and takes the session's agents, tasks and file history along, under every account the conversation was on.

The accounts in every menu are the ones Settings → Accounts shows, in its order and under its names, each with its limits. One that has to sign in again within two days says so in a session's queue and on its card in Limits, with the command to copy; with less than twelve hours left it comes after the others. Under **Usage credits** stands whether the last account has them on and what of them is spent; if Brow does not know, it says “if they are on”.

<p align="center">
  <img alt="Resume with options: each account with its 5-hour and weekly use, where the session opens, the model and the effort" src="screenshots/brow-panel-resume-060.png" width="420" />
</p>

Each project has a default account, model and effort, and every launch can pick its own. The model pickers offer Claude Code's aliases (`opus`, `fable`, `sonnet`, `haiku`: always the newest of each), the versions Claude Code lists, and **Other…** for any id. A default you saved is never changed for you: when there is a newer model, a line under it says so, with a button.

## Graph and statistics

- **Graph**: the commits of a repository with its branches, remotes and tags. From a branch you can create a workspace or open Claude Code in its worktree.
- **Stats**: lines of code across the project, by language and over time, stacked by repository. **Repositories** picks the branch each one is counted on. Nothing is downloaded for it: a partial clone (`git clone --filter=…`) shows its lines, and its history once you press **Download**.

<p align="center">
  <img alt="Graph: a repository's commits with its branches, remotes and tags" src="screenshots/brow-panel-graph-060.png" width="420" />
  <img alt="Stats: the project's lines of code, files and line kinds, and its lines over time" src="screenshots/brow-panel-stats-060.png" width="420" />
</p>

## The command-line tool

`brew install efim0v/tap/brow-cli`, or `brow-cli.zip` from a release. `brow help` lists everything, and most commands take `--json`.

- **Projects**: `scan`, `workspaces`, `sessions`, `create`, `graph`, `doctor`. They use the defaults (`~/Workspaces/{project}`, `feat/{name}`) and not the app's settings.
- **One session**: `brow session <id>` counts the tokens it used today, in seven days and in all, and shows how full its context is and which subagents are at work.
- **Questions**: `brow ask` leaves one from a script, `brow questions` lists them, and `brow questions answer` answers one, only in a terminal of your own.
- **Shared things**: `brow bus with <thing> … -- <command>` waits for its turn and then runs the command ([more](bus.md)).
- **Claude Code**: `brow plugin` does for single accounts what **Let Claude use Brow** does for all ([more](mcp.md)).

`grove` is a second name for the same tool, so scripts written for Grove keep working.

### Moving a session: `brow move` and `brow queue`

`brow move <session> --to <account>` does what **Move to** does. `<session>` is its id, the beginning of one, or its pid; `<account>` is a name or a folder. Everything that could stand in the way is checked while the session still runs; `--dry-run` stops there. If the copy does not open, the session is started again under the account it was under.

- **Claude Code asks once per account whether you trust a folder.** Brow does not answer for you: it says which folder to open once, and as whom.
- **A session that was working is told to go on**, and which subagents, workflows and commands were stopped. It also gets the messages you had sent and it had not read yet. One that was waiting for you is told nothing. `--continue always` and `--continue never` decide it yourself.
- **What the copy keeps.** The conversation, its subagents, tasks, goal and scheduled jobs, long tool results, folders added with `/add-dir`, and the points `/rewind` goes back to. If Claude Code leaves something out, the move says what.
- **A new Claude Code is tried first.** Claude Code updates itself, and may copy less than it did. Before the first move with a new version Brow copies a small made-up conversation in a folder of its own, without your login and without tokens. When something is missing it says so wherever you move a session: *Claude Code 2.1.360 is new. Brow's test copy lost: the goal.* You can move it all the same. `brow doctor` tries the copy again.
- **What only you can bring back.** The process ends, and with it a command of your own started with `!`. What is typed in the input box and not sent goes along where Brow can read it off the terminal, and else ends too: a pasted image, a long paste, a box higher than the window. `brow move` says so before it ends the session, and so does `--dry-run`. A slash command you had sent ahead does not run in the copy; the move ends with a line that names it.
- **Where it starts again.** In cmux, Terminal and iTerm2, in the same place. Anywhere else, and where the session was not started from a shell, `--new-tab` opens it in a new tab. A session started with `brow run -- claude …` stays in its place in any terminal.
- **A closed session** opens with the same command, in the terminal you type it in: `brow move <session>`. Without `--to` it takes the account the **Resume** button would, but does not know which ones you have hidden in Brow.
- **Cut off in the middle** (the Mac restarts, the tool is killed), a move is settled when the panel opens, by the next move, or by `brow move --recover`: it ends as moved or as returned.
- **Left alone** are sessions on an API key or a cloud provider, in the background, or stopped with Ctrl-Z.
- **What belongs to the account stays with it**: its own settings, plugins, MCP servers and claude.ai connectors. The copy has those of the new account, and its first answer reads the whole conversation again, which counts on that account's limits.
- **What was said before the last `/compact`** is only in the old transcript, which stays in its account.
- **A question does not hold the session up for the night.** A session with a queue goes on by its own judgement when a question Claude asks in the terminal is not answered within ten minutes (`askUserQuestionTimeout`, for that session alone). A value of your own in its `--settings` stays.

`brow queue <session> --set <account>,<account>` keeps the accounts a conversation may go on under, in order. The queue goes along with every move. End it with `credits` to let the session go on on the last account's usage credits. `brow queue` lists the queues. `brow queue <session> --next` says which account is next, by the limits Brow read last or by those in `--readings <file>`: the first one further down the queue that is signed in and under 95 % of every limit that counts for the session, then from the top.

```json
[{"account": "work", "signedIn": true,
  "windows": [{"kind": "week", "used": 41, "resetsAt": "2026-10-20T09:00:00Z"},
              {"kind": "five-hour", "used": 12, "resetsAt": "2026-10-15T14:00:00Z"},
              {"kind": "model", "model": "opus", "used": 60, "resetsAt": "2026-10-20T09:00:00Z"}]}]
```

Nothing moves by itself: these commands do what they are told, when they are told. And they take it from you alone: in the shell of a Claude Code session `brow move` and `--set` do nothing, so no agent ends a session, or lets one spend usage credits, by itself.

## Why not Claude Code's built-in worktrees?

Claude Code has worktrees of its own. `claude --worktree <name>` starts a session in a new worktree of the repository you run it in (by default under `.claude/worktrees/<name>/`, on a branch named `worktree-<name>`) and cleans the worktree up when you exit, asking first if there is work in it. Subagents and sessions in the desktop app can get worktrees too ([Claude Code docs](https://code.claude.com/docs/en/worktrees)). If your product lives in one repository, that may be all you need.

Workspaces are for a product split across repositories:

- **One branch across all of them.** A workspace holds a worktree of each repository you pick, all on the same branch, under one directory. Claude Code starts there and sees the whole product.
- **Your branch names and start points.** Branches follow your template, `feat/{name}` by default. Each repository can start from its own base branch, and a workspace can fork from another workspace's branches.
- **Set up on creation.** Shared files you choose, such as `CLAUDE.md`, are linked or copied into each new workspace, and each repository can run its own post-create hook.

## How accounts share sessions

Claude Code keeps each account in its own directory: `~/.claude` for the default account and `~/.claude-accounts/<name>` for the others.

```mermaid
flowchart LR
    subgraph acc_default["~/.claude  (default account, and the shared store)"]
        P["projects/&lt;workspace&gt;/&lt;session&gt;.jsonl<br/>transcripts"]
        F["file-history/  tasks/  session-env/"]
        M["grove/transcripts/&lt;account&gt;/…<br/>transcript safety net"]
    end

    subgraph acc_work["~/.claude-accounts/work"]
        WP["projects/&lt;workspace&gt;"]
        WF["file-history  tasks  session-env"]
        WK["credentials · settings · plugins<br/>stay per account"]
    end

    subgraph acc_team["~/.claude-accounts/team"]
        TP["projects/&lt;workspace&gt;"]
        TX["projects/&lt;other&gt;/&lt;session&gt;.jsonl"]
    end

    WP -. symlink .-> P
    WF -. symlink .-> F
    TP -. symlink .-> P
    P == hard link ==> M
    TX == hard link ==> M
    TX -- "Move or resume: a copy" --> WP
```

**The shared store (symbolic links).** The default account's own `~/.claude` is the store. When you link an account with **Share sessions** in Settings → Accounts, its `file-history`, `tasks` and `session-env` become symbolic links into `~/.claude`. Folders both sides have are joined; where both have a file of one name that differs, this account's is kept under its `grove-backup`, and Brow says so. Moving or resuming a session does not need it, and Brow links nothing by itself. Accounts linked by an earlier version stay linked, `projects/<workspace>` included; if such a link leads nowhere, Settings → Accounts says so and repairs it on a click. Credentials, settings and plugins are never shared.

**The transcript safety net (hard links).** When it is on, Brow keeps a hard link to every transcript under `~/.claude/grove/transcripts/`. A transcript that vanished is listed in Settings → Workspaces, and **Restore** puts it back; nothing comes back by itself.

It keeps nothing past Claude Code's own retention, [`cleanupPeriodDays`](https://code.claude.com/docs/en/settings-reference#cleanupperioddays): the shortest that your organization's managed settings, the account's settings and the project settings of every folder its sessions ran in set, and for a workspace shared between accounts the shortest of all of theirs. A transcript is offered back only while it is more than a day younger than that, and not at all if a settings file cannot be read. The one period Brow cannot see is one passed to `claude` with `--settings`. Settings → Workspaces lists each account's period.

The engine's other files, and the contracts between its parts, are in [`architecture.md`](architecture.md).

## cmux or Terminal.app

Workspaces is built around [cmux](https://cmux.dev): it opens each session in a cmux workspace of its own and takes you to a running one in one click. **Resume** and the other buttons that start a session open it there.

For Terminal, set **Open in** to **Terminal** in the form of **New session** or **Resume with options…**. Brow can bring a session in Terminal to the front, and moves a running one in its place in cmux, Terminal and iTerm2. It does not start new sessions in other terminals, but a workspace is an ordinary folder, so you can start Claude Code in it from any terminal yourself.

The first time Brow drives cmux through AppleScript, macOS asks once for permission to control cmux. If cmux reports as unavailable while it is running, see [troubleshooting](troubleshooting.md).

Sessions Brow starts use **Settings → General → Path to claude**, and open sign-ins in the account's own browser profile through Brow's browser router.
