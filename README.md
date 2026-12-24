English · [Русский](README.ru.md) · [简体中文](README.zh-CN.md)

Website: [efimov.page/brow](https://efimov.page/brow/) · [What is new in 0.6](https://efimov.page/brow/0.6/)

# Brow — your Claude Code sessions and their usage limits, in the MacBook notch

[![CI](https://github.com/efim0v/brow/actions/workflows/ci.yml/badge.svg)](https://github.com/efim0v/brow/actions/workflows/ci.yml)
[![Latest release](https://img.shields.io/github/v/release/efim0v/brow)](https://github.com/efim0v/brow/releases/latest)
[![License: GPL-3.0](https://img.shields.io/github/license/efim0v/brow)](LICENSE)
[![Platform: macOS 26+ · Apple silicon](https://img.shields.io/badge/platform-macOS%2026%2B%20%C2%B7%20Apple%20silicon-lightgrey)](#requirements)

A free macOS app for people who run several [Claude Code](https://claude.com/claude-code) sessions at once, on one account or on many.

- **Every question in one tree.** Your sessions leave their questions in the notch and go on working. You answer there.
- **Sessions that talk to each other**, on different accounts too, and take turns with what they share.
- **One click to another account.** A session moves with its conversation, subagents, goal and tasks.
- **Limits your sessions know.** They look at what is left before a big job, and can wait for a reset.
- **Limits you see.** Every account's 5-hour and weekly limit, and when each one resets.
- **Glim**, a small creature that eats what you use.

**[Download Brow for macOS](https://github.com/efim0v/brow/releases/latest/download/Brow.zip)** or `brew install --cask efim0v/tap/brow` · macOS 26 or later, Apple silicon · [install notes](#install)

## What it does

### Every question in one tree

Ten sessions, ten terminals, and one of them waits for you. With Brow, Claude leaves its question in the notch, says what it would do, and gets on with the rest. You see all questions in one place: as a list, the sessions that stand still first, or as a tree of your projects over nearly the whole screen, with the session at work on each branch.

<p align="center"><picture>
  <source media="(prefers-reduced-motion: reduce)" srcset="docs/media/brow-question-v1.png">
  <source type="image/webp" srcset="docs/media/brow-question-v1.webp">
  <img src="docs/media/brow-question-v1.png" width="840" alt="A session leaves a question and Glim waves beside the notch; the question tree opens over the screen, the question is answered beside it with the answer Claude suggests, and its session works on">
</picture></p>

Answer there, and the answer finds its session, also on another account. If the session is closed, the answer waits. Permission prompts stay in the terminal; Brow shows you which one.

<p align="center">
  <img alt="The question tree over nearly the whole screen: three projects with their branches, the open questions, the work in progress and the session on each branch; one question is open beside the tree, with its answers and the one Claude suggests" src="docs/screenshots/brow-panel-tree-060.png" width="840" />
</p>

### Sessions that talk to each other, across accounts

Claude Code sessions of one account can already write to each other. Those of two accounts don't see each other, even on the same Mac. Through Brow they do: they ask each other things and take turns with what they share, such as a test server. The Agents section shows who has it, until when, and who is next.

A message from another session is never your permission. Brow keeps the agreement between sessions, it does not lock the server.

<p align="center">
  <img alt="Agents in the notch panel: a test server in use with the time left and the session that is next, and the messages between sessions of two accounts" src="docs/screenshots/brow-panel-agents-060.png" width="420" />
</p>

### Move a session to another account

**Move to** in a session's menu, under **Projects**, takes it to another of your accounts, in the same place in cmux, Terminal or iTerm2. The conversation goes along with its subagents, goal, tasks and scheduled jobs, and Claude is told to take up again what was stopped. The original stays where it was.

A session can have its own list of accounts, in your order. When one is nearly full, Brow tells you, and one click takes the session to the next. Nothing moves until you click. A closed session opens the same way: **Resume** picks the account with room and names it first.

Brow is for accounts that are all yours. It raises no limit, and [Anthropic's terms](https://www.anthropic.com/legal/consumer-terms) apply to each of them.

<p align="center">
  <img alt="The accounts for one session, in order, each with how much is used and when it resets" src="docs/screenshots/brow-panel-accounts-060.png" width="420" />
  <img alt="A session's card in the middle of a move to another account, with each step" src="docs/screenshots/brow-panel-moving-060.png" width="420" />
</p>

### Sessions that know their limits

Tell Claude "go evenly, don't run into the weekly limit". It looks at how much is left, starts fewer agents when it is little, and can wait for a reset without using a token.

One switch lets your sessions do all this: **Settings → Claude → Let Claude use Brow**. It is off until you turn it on, and after that nothing has to be explained to them. [How it works](docs/mcp.md).

### Which account still has room

Every account's 5-hour and weekly limits open out of the notch, with the time until each resets. Copy an account's launch command and Claude Code starts as that account.

<p align="center"><picture>
  <source media="(prefers-reduced-motion: reduce)" srcset="docs/media/brow-hero-v4.png">
  <source type="image/webp" srcset="docs/media/brow-hero-v4.webp">
  <img src="docs/media/brow-hero-v4.png" width="840" alt="Glim takes a bite as the 5-hour number goes up; hovering the notch opens the limits of every account and Glim hops into the panel; the launch command of the account with room is copied and Claude Code starts as that account">
</picture></p>

The calendar has every account's weekly resets and likely renewals. Point at a day to see what frees up.

<p align="center"><picture>
  <source media="(prefers-reduced-motion: reduce)" srcset="docs/media/brow-calendar-v4.png">
  <source type="image/webp" srcset="docs/media/brow-calendar-v4.webp">
  <img src="docs/media/brow-calendar-v4.png" width="840" alt="The reset calendar: pointing at a day shows which account's weekly limit resets or which subscription renews">
</picture></p>

### Sign in again in one click

Brow says two days ahead when an account's sign-in ends. The key next to the account starts `claude auth login` and opens the browser profile that belongs to that account alone; the others stay signed in.

<p align="center"><picture>
  <source media="(prefers-reduced-motion: reduce)" srcset="docs/media/brow-signin-v4.png">
  <source type="image/webp" srcset="docs/media/brow-signin-v4.webp">
  <img src="docs/media/brow-signin-v4.png" width="840" alt="An expired sign-in: one click on the key opens that account's own browser profile, already signed in, and Claude Code logs in again">
</picture></p>

### One branch across every repository

For a product in several repositories, Workspaces (Settings → Workspaces turns it on) gives each feature its own folder: a git worktree of each repository, all on one branch. Claude Code starts there and sees the whole product, and no session can change another's branch.

**Projects** in the panel lists every session with your last question and Claude's last answer, what needs you first. Click one for its last messages, its tokens and its subagents. Each project also has its commit graph and its lines of code over time. [More on Workspaces](docs/workspaces.md).

<p align="center">
  <img alt="Projects in the notch panel: each project's sessions with their state, your newest prompt and Claude's newest line, the ones that need you first" src="docs/screenshots/brow-panel-projects-060.png" width="420" />
  <img alt="A project in the notch panel: its workspaces as a tree, one open with a worktree of each repository on the same branch and the Claude Code sessions in it" src="docs/screenshots/brow-panel-project-060.png" width="420" />
</p>

### Glim, a pet that eats your limits

Glim lives beside the 5-hour number and takes a bite each time it goes up. A used-up limit is a nap until the reset. Rub it too long and it gets angry; when a limit renews, it celebrates. Settings → General → **Show the pet** sends it away.

<p align="center"><picture>
  <source media="(prefers-reduced-motion: reduce)" srcset="docs/media/brow-glim-v3.png">
  <source type="image/webp" srcset="docs/media/brow-glim-v3.webp">
  <img src="docs/media/brow-glim-v3.png" width="840" alt="Glim beside the notch eats twice as the 5-hour number goes up, falls asleep when the 5-hour limit reaches 100 %, wakes at the reset, hides behind the camera when the weekly limit reaches 100 % and comes back out at the weekly reset">
</picture></p>

### And also

- **Limit warnings**, if you want them: a notification at 80 % and 95 % of a limit.
- **Add an account in one click.** Brow makes the folder and opens Anthropic's own sign-in.
- **Copy my week**: a picture of your limits for a chat or a post. Names only if you say so, emails never.
- **The [`brow` command](docs/workspaces.md#the-command-line-tool)** for scripts: sessions, moves, questions, turns with a shared server.

The pictures show made-up data. More on the notch is in [`docs/brow.md`](docs/brow.md).

## What Brow does on your machine

Worth knowing before you run it. The notch:

- **Brow reads Claude Code's sign-in token from the macOS Keychain** and uses it only to call Anthropic's usage and profile endpoints. Those endpoints are not a documented public API and may change. No token is written to disk or logged, and nothing is sent anywhere else. If macOS withholds an account's token, that account shows a key; pressing it asks macOS for access.
- **Brow looks at your running Claude Code processes** when an account's token is due for a refresh or has been rejected, to give a session at work the first go at renewing it. It reads the command line of `claude`, node, bun and deno processes to tell which ones are Claude Code, takes nothing from their environment but `CLAUDE_CONFIG_DIR`, and checks when each account last saved a prompt (`history.jsonl`). The [FAQ](#does-brow-refresh-a-token-claude-code-is-using) says why.
- **The fallback token refresh is on by default.** If the normal refresh stops working Brow runs a tiny `claude -p` request, which spends a little limit and starts that account's 5-hour window. Turn it off in Settings → Accounts; the [FAQ](#does-brow-use-up-my-limits) says exactly when it runs.
- **Each account's browser profile is a separate directory** under `~/Library/Application Support/Brow/browser-profiles/`. Brow sets the profile's name and allows third-party cookies in it so that sign-in works.
- **Signing in opens Terminal** with `claude auth login`; macOS asks once for permission to control Terminal.
- **Brow marks Claude Code's first-run setup as done** in account folders other than `~/.claude` before it starts Claude Code in one: it sets `hasCompletedOnboarding` in that folder's `.claude.json` (and copies your theme if the folder has none), so the session doesn't open the onboarding wizard.
- **With the pet on, Brow asks macOS to tell it when each account's `history.jsonl` is written**, so the pet can perk up when you start Claude Code. It never reads the file. The pet's own state (its hunger, the last readings it has seen, the days it was fed) is in `~/Library/Application Support/Brow/pet.json`.
- **It keeps two weeks of limit readings**, to say how fast a limit is being used: percentages and times in `~/Library/Application Support/Brow/limits-history.jsonl`, under the organization's id, without a name or a mail address.
- **Notifications** name a session, an account and numbers, not what a question or a conversation says. One shows words: a message between two sessions that waits for your click.
- **If you turn on Let Claude use Brow** (Settings → Claude), Brow adds one plugin to your accounts, except those you take the tick from, by running Claude Code's own `claude plugin install`. The plugin starts Brow's tool with each session: one process that offers its tools and, in a terminal, two that sleep until something comes for the session. A call of one of Brow's tools starts it once more for a moment, to note how the session asks for permission. All of them end with the session, open no network connection and never read the Keychain. Brow's own tools run without a permission question; your `deny` and `ask` rules still count. None of them can answer a question in your place, run a command, or move a session. Turning it off takes the plugin out again. [Details](docs/mcp.md).
- **What sessions ask you and what they write to each other stays on this Mac**, in `~/Library/Application Support/Brow/harness.db`, readable by your user only and left out of Time Machine's backups. In it are the questions with your answers and what you have begun to type, what sessions say of their progress, their messages to each other, who had which shared thing and what for, and which session goes on as which after a move. Messages are deleted after 7 days, or at once with **Delete now** in Settings → Claude; everything else that is over goes after 30 days, or 90 when an answer was never read or a piece of work never finished, and the ids of moved sessions after 400. A question that is open stays until it is answered or taken back, or until you press **Clear all** on its session under **From closed sessions**. To delete everything, quit Brow and delete the files that start with `harness.db`. An answer goes to the session that asked, and so into its conversation.
- **A message from one session to another is never your permission.** It is handed over as what a session wrote. Between a session that asks for permission and one that skips it, it waits for your click, unless you switch that off.
- **If you connect a folder of work trees** (Settings → Claude → **Work trees**, or `brow questions connect <folder>`), Brow reads the files in its `sources/` and writes your answers into `checklist/answers/answers.json` beside the folder, where its own page puts them too. It writes nothing else there.

Workspaces, only once you turn it on (or Brow finds Grove's settings):

- **It edits an account's `settings.json` only if you turn on Capture the status line** for that account in Settings → Accounts (accounts Grove already captured stay captured). It points `statusLine.command` at Brow's wrapper, which records each session's model, context use and limits, then passes the same input on to the command you had, so your own status line keeps working. Turning it off puts your command back. Claude Code keeps running the wrapper while Workspaces is off, so the switch stays in Settings → Accounts until you do.
- **Sharing an account moves its session files into `~/.claude`.** Anything that would be overwritten is backed up under `<account>/grove-backup/` first.
- **The transcript safety net is off unless you turn it on** (a Grove setup keeps its setting). When it is on, Brow keeps a hard link to every transcript under `~/.claude/grove/transcripts/`. A transcript that vanishes is listed in Settings → Workspaces and comes back only when you press **Restore**. Nothing is kept longer than Claude Code keeps it: [`cleanupPeriodDays`](https://code.claude.com/docs/en/settings-reference#cleanupperioddays), the shortest that your organization's managed settings, the account's settings or the project settings of any folder its sessions ran in set — for a workspace shared between accounts, the shortest of all of theirs — and nothing within a day of that is offered back. The one period Brow cannot see is one passed to `claude` with `--settings`.
- **It runs git in your repositories.** To list your workspaces it only reads: which worktrees there are, how far their branches are from the base, how many files changed. It does so when Brow starts, when git's own files change while the panel is open (macOS tells Brow about each project repository's `.git` folder), and every five minutes while the panel stays open. For the numbers of the **Stats** tab it reads their history too, and keeps line counts, without any text, in `~/Library/Application Support/Grove/stats/`. It writes when you create a workspace: `git worktree add` and a branch per repository, and the post-create hooks you configured. It never deletes a worktree or a branch on its own.
- **It drives cmux, Terminal and iTerm2** for your sessions: through AppleScript, which macOS asks you to allow once for each, and cmux also through its socket, with the password from `~/.config/cmux/cmux.json` when it asks for one.
- **`--dangerously-skip-permissions` only when you ask**, with **Skip permission prompts** per project or per launch. A session that moves keeps what it had.
- **It reads which folders Claude Code runs in, and how each session's conversation ends.** When Brow starts, when the panel opens, every few seconds while the Projects list is in view and every minute and a half while it is not, Brow reads the session records Claude Code keeps in each account's `sessions/` folder and looks at the running `claude` processes: their command line, their working folder, and from their environment only `CLAUDE_CONFIG_DIR`. That gives each session its state, and the folders Claude runs in that are no project yet are offered as suggestions. For the previews it reads a session's transcript from its end, back to your newest prompt and Claude's newest reply; as the file grows, only its end again. Settings → Workspaces → **Show message previews** turns them off. None of it is sent anywhere.
- **It tries each new version of Claude Code once**, when you have more than one account: `claude` copies a small made-up conversation in a folder of Brow's own, to see that nothing is lost when a session moves. That takes no login, no model and no network, and the folder is deleted at once.
- **It keeps the last list on disk**, so the projects and sessions are there the moment Brow starts: `~/Library/Application Support/Brow/workspaces-cache.json`, readable by your user only. It holds the sessions' names and folders, the lines their previews show, and the worktrees with their branches; with **Show message previews** off, no line of a conversation is in it. It never says what is running, and nothing is done on its word: Go, Resume and the rest look again when you click.
- **A session's page reads its whole transcript**, and those of its agents, when you open it, to count what the session has used. The last messages it shows are not kept. The counts are, in `~/Library/Application Support/Brow/usage/`: numbers and ids, no text, gone after 60 days.
- **Moving a session to another account ends it and starts a copy of it there**, in the same terminal. Nothing is moved unless you say so: with **Move to…** or **Resume** in the panel, with the button of a notification, or with `brow move`, which does nothing when an agent runs it. The same goes for the queue of accounts a session has, and Brow never switches usage credits on. It signals no other process, reads the session's command line and, from its environment, the switches of Claude Code it was started with (never a key or a token), and types one line into the terminal the session was in. What you have typed there and not sent it reads off the terminal's text and types into the new session, unsent. Claude Code makes the copy itself, without a request to a model; meanwhile the conversation has a second name in the other account's folder. Brow adds what lies beside the conversation and its list of tasks, and replaces nothing there; the notes of the project's memory stay where they are, and the session goes on using them there. The old conversation stays in its account. It writes nothing into an account's settings: a folder the other account does not trust yet is one you open there yourself. What it keeps is in `~/Library/Application Support/Brow/sessions/`, readable by you alone: the queues you set, a week of journals of what was moved (ids and folders, no text), the copy of the `brow` tool sessions run under and, while such a session is open, how to start it again, with what you had typed.

[Uninstall](#uninstall) shows how to reverse all of it.

This is an independent tool, not affiliated with or endorsed by Anthropic.

## Requirements

- macOS 26 or later; the prebuilt app is Apple silicon only. The notch layout is for MacBooks with a notch; on other displays Brow shows a pill.
- Xcode with Swift 6.4 or later, to build (Swift 6.2 cannot compile BrowKit).
- [Claude Code](https://claude.com/claude-code); 2.1.292 or later for **Let Claude use Brow**.
- For a browser profile per account: Chrome, Chromium, Brave or Edge. Without one of them links open in your default browser.
- For Workspaces: git, and a terminal for the sessions — [cmux](https://cmux.dev), recommended, or Terminal.app ([the difference](docs/workspaces.md#cmux-or-terminalapp)). The transcript safety net needs an account signed in at the default `~/.claude`.

## Install

```sh
brew install --cask efim0v/tap/brow     # the app
brew install efim0v/tap/brow-cli        # the brow command-line tool, if you want it
```

Or download **[Brow.zip](https://github.com/efim0v/brow/releases/latest/download/Brow.zip)** from the [latest release](https://github.com/efim0v/brow/releases/latest), unzip it and move `Brow.app` to `/Applications`. The release also has `brow-cli.zip`, the command-line tool (with `grove` as a second name for it), and `SHA256SUMS.txt`: with the downloads in one folder, run `shasum -a 256 -c --ignore-missing SHA256SUMS.txt`.

The build is signed ad hoc and is not notarized by Apple, so macOS blocks the first launch whichever way you installed it. Open **System Settings → Privacy & Security**, find the message about Brow and press **Open Anyway** — or clear the quarantine flag yourself:

```sh
xattr -dr com.apple.quarantine /Applications/Brow.app
```

To update, quit Brow, run `brew update && brew upgrade --cask brow` (or put the new `Brow.app` in place of the old one) and open it; the command-line tool is updated by `brew upgrade brow-cli`. After an update macOS asks for the same permission again. A Brow that ran meanwhile stays the old version until you quit it.

The `brow` tool from `brow-cli.zip` carries the same flag when you download it in a browser: `xattr -d com.apple.quarantine brow`.

If macOS withholds an account's Keychain item from Brow, that account shows an orange key and Settings → Accounts lists its token as *Keychain access needed*: press the key, or **Grant Keychain access** there, and choose **Always Allow**. Because the build is signed ad hoc, the key can come back after you update to a newer build.

Brow has no Dock icon: it lives in the notch, and its settings and Quit open from the ⚙ at the bottom of the panel. Turn on **Launch at login** in Settings → General to start it when you log in. Two things are off until you turn them on: **Workspaces**, with your projects and sessions (Settings → Workspaces), and **Let Claude use Brow**, for questions, messages and limits (Settings → Claude).

## Coming from Grove

Grove became part of Brow in 0.4. Quit `Grove.app` first: while it runs, Workspaces waits and offers **Quit Grove**.

- **Your setup comes along.** Brow finds Grove's projects, accounts and settings and turns Workspaces on. Nothing on disk moves.
- **What was Grove's panel is Projects** in the notch panel. Its settings are in **Settings → Workspaces** and **Settings → Accounts**.
- **Brow reads every account's sign-in and limits**, which Grove never did, and keeps the tokens fresh: see [What Brow does on your machine](#what-brow-does-on-your-machine).
- **The command-line tool is `brow`**, with `grove` as a second name, so your scripts keep working. With Homebrew, run `brew uninstall grove-cli` before you install `brow-cli`.
- **The transcript safety net puts nothing back by itself any more**, and keeps nothing longer than Claude Code does. The old transcripts Grove kept restoring go at Claude Code's next clean-up: to keep them, raise `cleanupPeriodDays` in each account's `settings.json` before you switch.

## FAQ

### Does Brow use up my limits?

Almost never. Reading the limits is a request to Anthropic's usage endpoint, not to a model, and `claude doctor`, which keeps an idle account's token fresh, calls no model either.

Only when `claude doctor` did not renew a token does Brow run one tiny `claude -p` request on Haiku. That spends a sliver of the limit and starts the account's 5-hour window. It happens at most once in 30 minutes per account and stops after three attempts that did not help. Settings → Accounts → **Allow `claude -p` fallback** turns it off.

With **Let Claude use Brow** on, a session that is woken by an answer or a message takes a turn, and that counts like any other.

### Does Brow refresh a token Claude Code is using?

Only when the session will not. A session renews its own token when it sends a request in the token's last five minutes, so one at work gets there first. An idle one renews nothing: when two minutes are left, Brow runs `claude doctor` in that account itself. Claude Code takes a lock around each renewal, so the two do not collide. [The details](docs/brow.md).

### Where does Brow read my token, and does anything leave my Mac?

From the Keychain item Claude Code keeps for each account: `Claude Code-credentials` for `~/.claude`, `Claude Code-credentials-<hash>` for any other account folder. Brow reads it with macOS's `security` tool and falls back to the Keychain API; with older Claude Code installs it reads `.credentials.json` in the account folder instead. It uses the access token only and leaves renewing it to Claude Code.

Brow's own network requests go to two Anthropic endpoints and nowhere else: `api.anthropic.com/api/oauth/usage` for the numbers and, about once a day per account, `api.anthropic.com/api/oauth/profile` for the renewal estimate in the calendar. Brow has no analytics and no update check. Workspaces makes no network requests of its own; the `claude` and `git` commands it runs make their usual connections, and the per-account browser profiles open claude.ai.

### What about displays without a notch?

There Brow is a small pill at the top centre of the main display. On a MacBook, Settings → General → **Readouts** puts the two numbers beside the notch or below it, and with **Show readouts next to the notch** off they wait until you hover. With **Show Brow in the notch** off it draws nothing at all; limit warnings still arrive.

<p align="center">
  <img alt="The two numbers in a strip below the notch" src="docs/screenshots/brow-notch-collapsed-below-060.png" width="640" />
</p>

### Does the pet cost battery?

It draws only while the screen is on and you are at the Mac: 30 frames a second at rest, 60 to 120 for a second or two while it eats or moves, and nothing when the screen is locked or asleep, when you have been away for ten minutes, or when the pet is off. It follows Reduce Motion.

### How do I open Projects?

Hover the notch and pick **Projects** at the top of the panel, or press ⌘2 there; it is there while Workspaces is on. Opening Brow again from Finder or Spotlight opens it too, also with **Show Brow in the notch** off. Brow has no item in the menu bar.

### Why not Claude Code's built-in worktrees?

`claude --worktree` gives one session a worktree of the repository you run it in, which may be all you need for a single repository. Workspaces are for a product split across repositories: one branch across all of them under one folder, your own branch names and start points, files and hooks set up on creation. [The longer answer](docs/workspaces.md#why-not-claude-codes-built-in-worktrees).

## Uninstall

1. **If you used Workspaces, give each account its status line back first** — the wrappers live in Brow's Grove folder, which step 4 deletes. In Settings → Accounts, turn off **Capture the status line** on every account that shows it; the switch is there whether Workspaces is on or off, and if Grove is still running, quit it first. Then check that no `settings.json` still points at the wrapper:

   ```sh
   find ~/.claude ~/.claude-accounts -maxdepth 2 -name settings.json -exec grep -l grove-statusline {} +
   ```

   For each file it lists, open the script that file's `statusLine.command` names: its `GROVE_ORIG` line holds the command you had before. Put that command back, or delete the `statusLine` key if `GROVE_ORIG` is empty.
2. If you turned on **Let Claude use Brow**, turn it off in Settings → Claude and wait until no account shows a spinner. Claude Code leaves two empty entries in each account's `settings.json` and a copy of the plugin's few files in its `plugins/cache/brow-app`, which you can delete. If you turned on **Launch at login**, turn it off in Settings → General. Then quit Brow with **Quit Brow** in the ⚙ menu at the bottom of the notch panel, or with ⌘Q while its Settings window is in front.
3. Delete the app: `brew uninstall --cask efim0v/tap/brow` and `brew uninstall efim0v/tap/brow-cli`, or move `Brow.app` and the `brow` tool to the Trash.
4. Close any browser window Brow opened for an account, then delete Brow's files: its settings, cached readings, the last list of projects, the questions, answers and messages of your sessions, their account queues, the pet's state and per-account browser profiles (cookies and saved passwords included), Workspaces' folder (its config, the wrapper scripts, code statistics and the request-pacing file), and what macOS stored for Brow. Close your sessions first: an open one goes on without these files, but may make some of them again.

   ```sh
   rm -rf ~/Library/Application\ Support/Brow
   rm -rf ~/Library/Application\ Support/Grove
   rm -rf ~/Library/Caches/dev.artemefimov.brow ~/Library/HTTPStorages/dev.artemefimov.brow
   defaults delete dev.artemefimov.brow
   ```

   If you used Grove, `defaults delete dev.artemefimov.grove3` removes its preferences too.

5. If you used Workspaces, delete what it kept in your account folders: `~/.claude/grove/` (the transcript safety net and the default account's status-line captures; the transcripts in each account's `projects/` stay) and `grove/` in every other account folder. Look through any `grove-backup/` folder — what sharing set aside — before you delete it. A shared account's `file-history`, `tasks` and `session-env`, and `projects/<workspace>` for each shared workspace, are symbolic links into `~/.claude` and keep working; [`docs/workspaces.md`](docs/workspaces.md#how-accounts-share-sessions) explains them.
6. If you added Brow's `export BROWSER=…` line to `~/.zshrc`, remove it.

If you deleted the app first and Brow is still listed in System Settings → General → Login Items & Extensions, remove it there. A plugin that is still in your accounts does nothing without the app; this takes it out:

```sh
claude plugin marketplace remove brow-app
for account in ~/.claude-accounts/*/; do CLAUDE_CONFIG_DIR="${account%/}" claude plugin marketplace remove brow-app; done
```

Account folders under `~/.claude-accounts` belong to Claude Code and keep working without Brow. Workspaces are ordinary git worktrees and branches in your repositories, so they stay: remove one with `git worktree remove` on each of its worktrees, then delete its folder.

## Build

```sh
git clone https://github.com/efim0v/brow.git
cd brow

Scripts/test-in-empty-home.sh   # the whole suite, with the home folder pointed at an empty one
Scripts/build-brow.sh           # -> dist/Brow.app and dist/brow
cp -R dist/Brow.app /Applications/
```

The app is signed ad hoc by default. macOS then forgets the Keychain and Automation permissions on every rebuild; to keep them, set `BROW_SIGN_IDENTITY` to your own `Apple Development: Name (TEAMID)` identity before building.

## Layout

| Path | What it is |
|---|---|
| `Sources/GroveCore` | Accounts, credentials, usage and token refresh; git, worktrees, cmux, Claude Code sessions, moving them between accounts, their questions and messages, the transcript safety net, code statistics |
| `Sources/GroveAppKit` | Workspaces' screens and their state |
| `Sources/BrowKit` | The notch, the limits, questions and agents, the pet, Settings |
| `Sources/BrowApp` | Entry point |
| `Sources/brow-cli` | The `brow` command-line tool |
| `Resources` | The app icon, the per-account browser router, the Info.plist template |
| `Tests` | About 3,000 tests |
| `docs` | [The notch in detail](docs/brow.md), [Workspaces](docs/workspaces.md), [how Claude uses Brow](docs/mcp.md), [turns and messages](docs/bus.md), [architecture](docs/architecture.md), [troubleshooting](docs/troubleshooting.md) |

There are no third-party dependencies. The module names `GroveCore` and `GroveAppKit` come from Grove, whose history this repository includes.

## Development

- `Scripts/test-in-empty-home.sh` and `Scripts/test-in-empty-home.sh -c release` should both stay green; `Scripts/check-warnings.sh` should find no new warnings.
- `swift run BrowApp --snapshot /tmp/brow-snap` renders the Workspaces screens to PNG without starting the app; see [`docs/snapshot-testing.md`](docs/snapshot-testing.md).
- The screenshots in this README and in `docs` are regenerated with
  `DEMO_SCREENSHOTS_DIR="$PWD/docs/screenshots" Scripts/test-in-empty-home.sh --filter DemoScreenshotTests`.
- The notch outline's tuning constants are in `Sources/BrowKit/Panel/NotchGeometry.swift`; they are meant to be tuned by eye against the physical bezel.

## Credits

- [boring.notch](https://github.com/TheBoredTeam/boring.notch) (GPL-3.0): the notch outline's constants, and the idea of drawing in a SkyLight space of its own so the panel stays put through Spaces changes.
- [NotchNook](https://lo.cafe/notchnook): the same way of keeping a notch panel still across Spaces.
- [cmux](https://cmux.dev): the terminal Workspaces opens sessions in.
- [Grove](https://github.com/efim0v/grove): Brow's companion app until 0.4, whose Workspaces engine is now part of Brow.

## License

[GNU GPL v3](LICENSE). Brow and Grove 0.2.0 and earlier were released under the MIT License.
