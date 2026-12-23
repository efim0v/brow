# Workspaces

Workspaces is the part of Brow for **running parallel Claude Code sessions on a product split across several repositories**. Until Brow 0.4 it was a separate app, [Grove](https://github.com/efim0v/grove); it is now part of Brow, with its history.

It is the **Projects** side of the notch panel: while Workspaces is on, a switch at the top of the panel goes between **Limits** and **Projects**, in the same black under the notch. Hover the notch and pick **Projects** there. **Show Projects** in Brow's menu (the menu bar shows it while Brow's Settings window is in front) and opening Brow again from Finder or Spotlight open the panel on Projects, pinned; with Settings → General → **Show Brow in the notch** off, those two are the way in. Brow has no item in the menu bar. The limits tell you which account has room; Projects is where the work happens and where it moves to another account.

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

Workspaces is off until you use it. While it is off nothing of it runs, with one exception: an account whose status line it captured keeps going through Brow's wrapper, which records each session under `<account>/grove/usage/`, until you turn capture off for that account in Settings → Accounts. To offer that switch, Settings reads Grove's `config.json` when there is one; turning capture off puts your own command back in the account's `settings.json` and records the change in Grove's config. Workspaces touches no other Claude Code file while it is off.

- **Coming from Grove?** Brow finds Grove's `~/Library/Application Support/Grove/config.json` and turns Workspaces on by itself, with your projects, accounts and settings. While `Grove.app` is still running, Workspaces waits and offers **Quit Grove**: two copies of the engine would write the same files. Once Grove has quit you can delete it; take it out of **System Settings → General → Login Items** if you had added it there, and turn on **Launch at login** in Brow's Settings → General instead. Brow's notch then reads every account, Workspaces' included, which Grove never did, and Claude Code's clean-up removes the old transcripts Grove kept putting back: [Coming from Grove](../README.md#coming-from-grove) says what that means and how to keep them.
- **New to it?** Open **Settings → Workspaces** and turn it on. Projects then appears on the notch panel's switch; **Add a folder…** there, or **+** beside its search, adds a project.

<p align="center">
  <img alt="Projects in the notch panel while Grove.app runs: Grove is still running, with Quit Grove" src="screenshots/brow-panel-paused-050.png" width="420" />
</p>

Turning it on changes nothing in your Claude Code accounts by itself. Two things that do are separate choices:

- **Capture the status line**, per account, in Settings → Accounts. It points the account's `statusLine` at Brow's wrapper, which records each session's model, context use and limits and then runs your own status-line command. Turning it off puts your command back. Accounts Grove already captured stay captured.
- **The transcript safety net**, in Settings → Workspaces. It starts off for a new setup; a Grove setup keeps the setting it had.

<p align="center">
  <img alt="Settings → Workspaces: the projects, message previews, where workspaces are made, and the transcript safety net with each account's retention" src="screenshots/brow-settings-workspaces-050.png" width="560" />
</p>

## The problem

Claude Code works best when it can see the whole product in one directory. A monorepo gives it that. But many products are split across repositories — a client, a server, the server's configuration, an admin panel, a landing page, a handful of microservices — and merging them into one repository just for the agent is not always sensible, if only because of who should have access to what.

Run several agents in parallel on a multi-repo project and they start tripping over branches: one checks out a branch in the server repository, and another agent working on a different feature is suddenly looking at the wrong code.

## Workspaces

The answer is the **workspace**: an umbrella directory for one feature or epic that contains a git worktree of each repository you chose, all on the same branch.

```
~/Workspaces/acme-shop/checkout-redesign/      <- start Claude Code here
├── web-client/     worktree on feat/checkout-redesign
├── api-server/     worktree on feat/checkout-redesign
└── server-config/  worktree on feat/checkout-redesign
```

Claude Code is launched in the umbrella directory. It gets what is in effect a private copy of the whole project on that feature's branch, and nothing another session does can change the branch under it. Ten features in flight are ten directories.

Creating one takes a name and a click: Brow runs `git worktree add` in each repository, applies your branch template, seeds shared files such as `CLAUDE.md`, and runs post-create hooks. Workspaces can be stacked — forked from another workspace rather than from the base branch — and Brow derives that tree from git itself.

<p align="center">
  <img alt="A project's workspaces as a tree, one open with a worktree of each repository on its branch and its sessions" src="screenshots/brow-panel-project-050.png" width="420" />
  <img alt="New Workspace: the name, the branch from the template, where it forks from, and each repository with its base branch" src="screenshots/brow-panel-new-workspace-050.png" width="420" />
</p>

A project is the directory that holds your repositories. Its own settings — default account, model and effort, branch template, base branches, seed files, hooks, `--dangerously-skip-permissions` — are in the notch panel, under the gear next to the project. The settings that are not any one project's — the projects list, where workspaces are made, the safety net — are in Settings → Workspaces.

<p align="center">
  <img alt="A project's own settings: its path, workspaces folder, branch template, seed files, default account, model and effort, and base branches" src="screenshots/brow-panel-project-settings-050.png" width="420" />
</p>

## What runs

**Projects** shows each session by the end of its conversation: its state — *Needs permission* or *Asks you* in yellow when it waits on you, *Working*, *Your turn*, *Closed* — where it runs and as which account, your newest prompt and Claude's newest line (*Wants to run* and the command, while it waits on a permission). What needs you comes first, then what works, then what waits; a project shows up to three sessions and "N more", and projects with nothing running take one line each. Nothing moves while the list is in view: a state changes in place, and the list is sorted again the next time the panel opens. The yellow number on the Projects switch counts the sessions that need you, whichever side is in front; on Limits, an account's "N live" chip opens Projects narrowed to that account.

Folders where Claude Code runs that are no project yet are suggested at the top, with **Add**, or ✕ for "not now", which is remembered. **Other folders** lists the sessions outside every project by the folder around them, each folder with **Add as project**. A session that needs you in a folder that is no project yet is counted on the switch like any other, so the list says where it is: on the suggested folder's row, else on the Other folders row. The search finds sessions by their prompts, replies, titles and folders, closed ones included.

Each session shows under one project, the one whose folder holds it most closely. A folder that keeps many repositories rather than being one project — right in your home folder, such as `~/Projects`, or with more than twelve repositories in it — is not suggested. Sessions a program started, with `claude -p` or the Agent SDK, are not listed. On a project's screen, loose worktrees that no session, process or cmux workspace uses count on one line, "N with no session", which lists them when you open it or a search finds them.

A click on a session's card opens its page: what it does now and on which account, with **Go** or **Resume**; its last messages, each opening in place, and **Earlier** for a few more; the questions it waits on, a permission in its terminal among them; the tokens it has written and read today, in 7 days and in all, with its subagents' part and the share of each model; and the subagents at work, each with its model, its time and its tokens. **Resume and send** starts a closed session with the answers you gave while it was closed. The first count of a very long session takes a while and says how far it is; everything else is there at once. ↑ and ↓ go through the page, ↩ opens a line, or goes to the session when none is chosen.

How Brow knows: Claude Code keeps a small record for each running session in `<account>/sessions/<pid>.json`, its state included, and Brow asks the kernel whether that process still runs. For a session without a record it looks at the running `claude` processes — their command line, their working folder, and from their environment only `CLAUDE_CONFIG_DIR` — and gives each process one session, its newest in that folder. The previews come from each transcript, read from its end back to your newest prompt and Claude's newest reply; when the file has grown, only its end is read again. Settings → Workspaces → **Show message previews** shows titles instead, for sharing your screen.

The list is there as soon as Brow starts: it opens with what it showed last, every session closed, and what runs now follows in a fraction of a second. If a project's folder is gone, its row says **folder is missing** and offers **Remove**, which takes it off the list and touches nothing on disk.

<p align="center">
  <img alt="Projects: suggested folders, then each project's sessions with their state, your newest prompt and Claude's newest line" src="screenshots/brow-panel-projects-050.png" width="420" />
</p>

## Moving a session between accounts

A project does not have to stay on the account it started on: when one account runs out of limit, continue the same session on another. Every account picker shows that account's 5-hour and weekly use as the notch last read it, so the account with room is the one you pick. Workspaces calls each account what the notch does — the name you gave it in Settings → Accounts, else its email — and writes its plan the same way. Where Workspaces has two accounts that the notch shows as one, such as two folders of one organisation, the second keeps its own name, the one Settings → Accounts lists it under, so the two can be told apart.

Whatever the session is doing, it is one way: Claude Code itself copies the conversation into the other account, and the session goes on there with its agents, its tasks, its goal, its scheduled jobs and its queue. The old transcript stays where it was, and the lists show the conversation once. If anything stands in the way, Brow says what, and the session is left as it was.

- **Move to** takes a session that runs to another account, in the same place in its terminal: Brow ends it, has Claude Code copy the conversation, and starts the copy there. When something would stop with it (a command, subagents, a workflow), Brow names it and asks first; it also asks before a move to a full account. ⌘↩ on a session's card presses the button under its accounts, ↩ and Esc answer the question.
- **Accounts for this session…** opens its queue: the accounts it may go on with, in order. The line under a session's messages shows it, and opens it too. When the account it runs on reaches 95 %, Brow tells you, with the name of the next one and a button that moves the session there; when none has room, it tells you at the first reset. When all are full and the queue ends on usage credits, the button says so: that move costs money. Brow never moves a session by itself.
- **Resume** opens a closed session in one click. It takes the session's own account while that has room for the model the session uses; otherwise the next one of its queue, or, without a queue, the account with the most room. The button says so before you click: “Resume on Personal 12%”. An account where Claude Code has a question first, such as whether you trust the folder, comes after those where it has none; you answer it in the terminal that opens.
- **Resume with options…** (⌘↩) opens a form with that account chosen, where you can pick another, the model, the effort and where it opens. By keyboard: ↑ and ↓ go through the accounts, space adds or removes one, ↩ resumes.

**Copy session ID**, **Show transcript in Finder** and, for a closed session, **Delete transcript…** are in the menu (the ••• on its row, or a right-click) too. Delete asks in the row first, and takes the session's agents, tasks and file history with the transcript; for a conversation that has changed accounts, that is all of it, under every account it was on.

The accounts in every menu and picker are the notch's own: the accounts Settings → Accounts shows, in its order, under its names, and none it hides. One that has to sign in again within two days says so in a session's queue and on its card in Limits, with the command to copy; with less than twelve hours left it comes after the others. Under **Usage credits**, the step after the accounts, stands whether the last account has them on and what of them is spent.

<p align="center">
  <img alt="Resume with options: each account with its 5-hour and weekly use, where the session opens, the model and the effort" src="screenshots/brow-panel-resume-050.png" width="420" />
</p>

Each project has a default account, and every launch can pick its own account, model and effort. The model pickers offer Claude Code's aliases (`opus`, `fable`, `sonnet`, `haiku`: always the newest of each, with its version beside it), the versions Claude Code lists, by name, and **Other…** for any id. The list is the one Claude Code last saved in your accounts' folders; Brow's own stands in when there is none. The effort picker offers the levels the chosen model takes and names its default. A default you saved is never changed for you: when its family has a newer model, a line under it says so, with a button.

## Graph and statistics

- **Graph** — the commit graph of a repository with its branches, remotes and tags. From a branch you can create a workspace or open Claude Code in its worktree.
- **Stats** — lines of code across the project: totals, language breakdown, and growth over time stacked by repository. **Repositories** picks the branch each one is counted on. Nothing is downloaded for it: a partial clone (`git clone --filter=…`) shows its lines, and its history once you press **Download**.

<p align="center">
  <img alt="Graph: a repository's commits with its branches, remotes and tags" src="screenshots/brow-panel-graph-050.png" width="420" />
  <img alt="Stats: the project's lines of code, files and line kinds, and its lines over time" src="screenshots/brow-panel-stats-050.png" width="420" />
</p>

## The command-line tool

`brow` is the command-line side of Workspaces: `scan`, `workspaces`, `sessions`, `session`, `create`, `graph` and `doctor`, each with `--json`. `brow session <id>` counts what one session has used: tokens today, in seven days and in all, by model and by subagents, how full its context is, and the subagents at work. `brow --version` prints Brow's version, and `brow doctor` exits with status 1 when it can't run git or `claude`.

It ships as `brow-cli.zip` in each release (and `brew install efim0v/tap/brow-cli`), with `grove` as a second name for the same tool, so scripts written for Grove's tool keep working: same subcommands, flags, JSON and exit codes. Run as `grove`, its usage text says `grove`.

With **Settings › Claude › Let Claude use Brow**, sessions can look at their limits, ask you questions and show their progress in Brow: see [How Claude uses Brow](mcp.md).

The tool does not read the app's settings: `create` and `workspaces` use the defaults (`~/Workspaces/{project}`, `feat/{name}`) for the path you give, and `sessions` lists the sessions of every account Brow knows in the folder you give.

### Moving a session: `brow move` and `brow queue`

`brow move <session> --to <account>` takes a session that is running and goes on with it under another account, in the same place in the terminal. `<session>` is its id, the beginning of one, or its pid; `<account>` is a name, a folder, or a folder's last part. First it checks everything that could stand in the way, while the session still runs: that the other account is signed in and has nothing left to ask about the folder, that the files the session was started with (`--mcp-config`, `--settings`, `--plugin-dir` and the like) are still there, and that Claude Code can copy the conversation (`--dry-run` stops there). Then it ends the session, has Claude Code copy the conversation (`--fork-session`), and starts the copy with the flags the session had. That takes two to four seconds, and up to eight on a Mac that has its hands full. If the copy does not open, the session is started again under the account it was under.

- **Claude Code asks once per account whether you trust a folder.** Brow does not answer for you: it says which folder to open once, and as whom. A closed session opens in a new terminal, so there you answer the question itself, and Brow waits for it.
- **A session that was working is told to go on**, and what was stopped: subagents, workflows and background commands by name. That includes one whose turn is over and that waits for one of these, for a `/loop`, or for a limit with Brow's `wait` tool. It gets the messages you had sent and it had not read yet, too. One that was waiting for you is told nothing. `--continue always` and `--continue never` decide it yourself.
- **What only you can bring back.** The process ends, and with it a command of your own started with `!`. What is typed in the input box and not sent goes along where Brow can read it off the terminal, and else ends too: a pasted image, a long paste, a box higher than the window. `brow move` says so before it ends the session, and so does `--dry-run`. Claude is told of the command and does not run it again. A slash command you had sent ahead does not run in the copy; the move ends with a line that names it.
- **What the copy keeps.** The conversation, its scheduled jobs and its goal, the points `/rewind` goes back to, long tool results and subagents. Should Claude Code leave the jobs, the goal or the points out, the move says which.
- **Where it starts again.** In cmux, Terminal and iTerm2, Brow types one line into the shell the session has left, once that shell is at its prompt. Anywhere else, and where the session was not started from a shell, it cannot; `--new-tab` opens it in a new tab instead. A session started with `brow run -- claude …` needs no typing in any terminal: `brow run` stays between the shell and the session and starts the next one itself.
- **A closed session** opens with the same command, in the terminal you type it in: `brow move <session>`. Without `--to` it takes the account the **Resume** button would, its own included. Nothing is ended, it is never opened twice, and it waits for you unless you add `--continue always`. `--new-tab` opens it in a new tab instead. If it does not open, it is closed as before, and the copy and the tasks that came with it are removed again.
- **Cut off in the middle** (the Mac restarts, the tool is killed), a move is settled by the next `brow move`, or by `brow move --recover`: it ends as moved or as returned. Under `brow run` the session comes back by itself.
- A session on an API key or a cloud provider, one in the background or partly there, and one stopped with Ctrl-Z are left alone.
- **The old session's transcript stays** in the account it was in, and is no longer listed: the conversation goes on as the new one. What was said before the last `/compact` is only in the old one.
- **With a queue, a question does not hold it up for the night.** A session that Brow starts for a conversation with an account queue goes on by its own judgement when a question of Claude's is not answered within ten minutes (`askUserQuestionTimeout`, for that session alone). A value of your own in its `--settings` stays.

`brow queue <session> --set <account>,<account>` keeps the accounts a conversation may go on under, in order. The queue belongs to the conversation, so it goes along with every move; a branch you make of a session starts without one. End the list with `credits` to let the session go on on the last account's usage credits; Brow never switches them on. `brow queue` lists the queues. `brow queue <session> --next` says which account is next, by the limits Brow read last or by those in `--readings <file>`: the first one further down the queue that is signed in and under 95 % of every limit that counts for the session, then from the top.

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
- **Sessions across accounts.** A session goes on under another account in one click, running or closed.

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

**The shared store (symbolic links).** There is no separate neutral directory: the default account's own `~/.claude` is the shared store. When you link an account with **Share sessions** in Settings → Accounts, its `file-history`, `tasks` and `session-env` directories become symbolic links into `~/.claude`. Folders both sides have are joined; where both have a file of one name that differs, this account's is kept under its `grove-backup`, and Brow says so. Resuming a session on another account does not need it, and Brow links nothing by itself. Accounts linked by an earlier version stay linked, `projects/<workspace>` included; if such a link leads nowhere, Settings → Accounts says so and repairs it on a click. Credentials, settings and plugins are never shared.

**The transcript safety net (hard links).** When it is on, Brow keeps a hard link to every transcript under `~/.claude/grove/transcripts/`, so a transcript deleted by accident can be put back. Nothing comes back by itself: Settings → Workspaces lists each transcript that vanished, newest first, with where the session ran, and **Restore** puts it back.

It keeps nothing past Claude Code's own retention, [`cleanupPeriodDays`](https://code.claude.com/docs/en/settings-reference#cleanupperioddays). Brow reads it from your organization's managed settings and server-managed settings, from the account's `settings.json`, and from the project settings (`.claude/settings.json` and `.claude/settings.local.json`, up to the repository root) of every folder the account's sessions ran in, because a session's clean-up deletes old transcripts in all of the account's projects; it takes the shortest. A workspace shared between accounts is held to the shortest period of every account that shares it. A transcript is offered back only while it is more than a day younger than that, and if a settings file cannot be read, nothing is offered at all. The one period Brow cannot read is one passed to `claude` with `--settings`, which is why it never restores on its own. Settings → Workspaces lists each account's period. **Delete transcript…** in a session's menu deletes a transcript for good.

The engine's other files, and the contracts between its parts, are in [`architecture.md`](architecture.md).

## cmux or Terminal.app

Workspaces is built around [cmux](https://cmux.dev): it opens each session in a cmux workspace of its own and takes you to a running session in one click. Terminal.app works too, through the launch form, which opens for **New session** on a workspace and for **Resume with options…** in a closed session's menu (⌘↩). Set **Open in** to **Terminal** there; the form starts on cmux each time, and it also picks the account, model and effort. Every other button that starts or resumes a session (**Resume** and the rest) opens it in cmux. Brow can bring a session running in Terminal.app to the front when you click it on the Projects screen, but it can't launch into or switch to other terminals. A workspace is an ordinary directory, though, so you can start Claude Code in it from any terminal yourself.

The first time Brow drives cmux through AppleScript, macOS asks once for permission to control cmux. If cmux reports as unavailable while it is running, see [troubleshooting](troubleshooting.md).

Sessions Brow starts use **Settings → General → Path to claude**, and open sign-ins in the account's own browser profile through Brow's browser router.
