# Architecture

Brow is one SwiftPM package with no dependencies: the notch with its limits and its pet, the Workspaces engine and its screens, one Settings window, and the `brow` command-line tool. The notch panel is Brow's one window besides Settings: Limits and, while Workspaces is on, Projects. Brow has no menu-bar item. Until 0.4 the Workspaces half was a separate app, Grove, in its own repository; it came into this one with its history, so `git log --follow` and `git blame` reach every Grove commit.

## Modules

```
GroveCore            ← no dependencies
   ├── GroveAppKit   ← Workspaces' screens and engine state
   │      └── BrowKit       ← the notch, the limits, the pet, Settings, hosting Workspaces
   │             └── BrowApp       ← main.swift
   └── brow-cli      ← the `brow` tool (`grove` is a second name)
```

| Target | What it is |
|---|---|
| `GroveCore` | Accounts, Keychain credentials, the usage and profile endpoints, token refresh (the notch's), and git, worktrees, cmux, Claude Code sessions, the shared session store, the transcript safety net, moving a session, running or closed, between accounts and code statistics (Workspaces'). |
| `GroveAppKit` | Workspaces' screens (`RootView` and its routes), their state (`AppState`) and the engine's launch work and cadence (`WorkspacesEngine`). It draws no window of its own and never imports `BrowKit`: what it needs from the app hosting it comes in as values, closures, the host's accounts (`HostAccount`), the `groveHost` and `groveAccent` environment values and the `AccountLimitsProviding` protocol. |
| `BrowKit` | The notch (`NotchPanelController`, its shell `NotchShellView` and sections `NotchSections`, `LimitsSection`, `PanelView`), the limits (`LimitsStore`), the pet (`PetController` and the rest of `Pet/`), the Settings window, and `WorkspacesHost`, Brow's side of Workspaces, with the Projects section (`ProjectsSection`). |
| `BrowApp` | `main.swift`: `--snapshot` and `--cmux-probe`, then the app. |
| `brow-cli` | The command-line tool. |

The module names `GroveCore` and `GroveAppKit` are kept so history and blame stay simple; they are internal names, not the product's.

## How Workspaces is hosted

`WorkspacesHost` decides at launch, through `WorkspacesActivation`, whether anything of the engine runs:

- **off** — no engine runs. The one exception is a status line Workspaces captured: Claude Code keeps running the wrapper, which keeps writing `<account>/grove/usage/`, so Settings lists those accounts from Grove's `config.json`, read without an engine (`reloadDormantAccounts`), and offers to give each status line back. That change, and taking out such an account whose folder is gone, is made on an `AppState` built for it alone (`withoutEngine`): not while Grove.app runs, and under the engine's lock. The notch panel has no Projects section. A Brow-only user has no Grove config to read, and stays here until they turn Workspaces on.
- **on** — when Brow's own setting says so, or, before the user has chosen, when `~/Library/Application Support/Grove/config.json` exists. The host creates the state with `capturesByDefault = false` and the engine (`startEngine()`: adopting signed-in folders and Brow's accounts, the first read of the captures, account names, the sessions and every project, the 90 s cadence of captures, sessions and safety net, the offscreen pre-render), and registers the Projects section with the notch panel.
- **paused** — wanted, but Grove.app (`dev.artemefimov.grove3`, or the older `dev.artemefimov.grove`) is running, or another copy of Brow runs Workspaces: a second install, or the build `Scripts/dev-run.sh` starts. No engine runs; Projects says why and offers **Quit Grove** or **Try Again**. Two engines would race on Grove's `config.json` (an atomic replace, the last writer wins) and run two safety nets. Leaving pause, the host reads the config afresh.

Grove.app starting or quitting while Brow runs is seen through NSWorkspace's `runningApplications`, observed: its launch and quit notifications leave out agent apps (`LSUIElement`), which Grove.app is. The engine's 90 s tick checks again before it runs, **Quit Grove** watches the app it asked to quit, and `AppState.mayWrite` refuses a config write in the moment before Workspaces has paused. An action that edits an account's files before it saves the config — the capture switch, Share sessions — asks first and changes nothing when the save would be refused. With Workspaces off, Grove.app running decides nothing, but Settings still waits for it to quit before it changes Grove's files.

Copies of Brow are told apart by a lock rather than by bundle id, since the development build runs as a bare executable with none: an engine holds an advisory lock (`flock`) on `workspaces.lock` beside Grove's `config.json` while it runs (`WorkspacesEngineLock`), and a copy that finds it taken waits. The kernel lets go of the lock when its process exits. The waiting copy tries again when the running apps change, when its panel opens, and on **Try Again**. Giving a status line back while Workspaces is off takes the same lock for the moment of the write.

**One window.** The panel has up to four sections — Limits, Projects, Questions, Agents, ⌘1–⌘4 — each there only while its host has registered it (`NotchSections`). Workspaces' screens are the Projects section: one height — the Limits section's own laid-out height, at least 480 pt while there are sections, at most down to 12 pt above the Dock — and the width of the page in front: 460 pt of black for Limits and the lists, 588 for a project and its forms, up to 748 for the commit graph and the statistics, never wider than the screen has room for (`Route.preferredContentWidth`, `NotchGeometry.panelWidth`). The panel stays centred on the notch and springs from one width to the next; the window is as wide as the wider of the two until the spring ends (`NotchPanelController.applyFrame`), the pointer goes by the outline that is drawn, and the pet and the strip are laid out at the narrow width always. The hosting view keeps one width in the middle of the window (`NotchStage`), so nothing in it moves when the window does. `RootView` runs in the `.notch` host there: no window frame, no sheets (the launch form and the delete confirmation are inline), Brow's cream as the accent. Hovered, the panel opens and closes with the pointer; any click inside pins it (`NotchPanelController.pin`), and only then may the non-activating panel become key, so its fields take the keyboard without activating Brow. SwiftUI's `onHover` does not fire in this panel, so the controller's own mouse monitors say which calendar day and which session card the pointer is over (`CalendarHoverTracker`, `NotchCardHover`), and the sections are told when the panel is closed (`groveIsShowing`), so nothing in them moves while they wait, invisible, in the tree. A pinned panel closes on Esc at a section's root, a click outside, the pin, or a hand-off (Go, Resume, Start session, Show in Finder: `AppState.onHandOff`), and every close latches the hover off until the pointer has left the expanded area once (`NotchHoverLatch`). **Show Projects** in Brow's menu and reopening Brow open it pinned on Projects, with "Show Brow in the notch" off too; while Workspaces is off they open Settings instead. Projects marks itself open to the engine (`AppState.isPanelOpen`) only once it has been in view for a quarter of a second, and opening again within 10 s of a refresh does not refresh again.

**The stage.** A page may ask for nearly the whole screen (`NotchSection.wantsStage`): 24 pt from both sides, or from a Dock at one of them, and 12 pt above a Dock at the bottom (`NotchGeometry.stage`). It is the same outline in the same window. The window takes its new size in the turn the page changes and gives it back once the outline has settled; the outline springs, the switch row and the footer go with its edges, and the page inside is laid out once, at its final size, and uncovered. What the way there costs is the page's own first layout (`NotchStageFramesTests` measures it), so a page of hundreds of views should draw itself and not be made of views. With Reduce Motion the stage's black fades instead (`StageFade`). A panel on the stage is always pinned: the pointer leaving does nothing, a click in another app closes it, and it opens again on the same page. The pointer has to rest on the strip for 0.3 s before a hover covers the screen.

**Going from page to page.** A page another section may lead to has a name, `PanelPlace`: a session, its accounts, a question, a place in the tree, a shared thing. Whoever wants it open says `notch.open(place)` (from a Workspaces screen `AppState.go(to:)`) and knows nothing of the section that shows it. The panel remembers where that was asked for (`NotchTrail`), and Back and Esc return there, in another section too, with the page that was in front of it. Choosing a section in the switch forgets the trail; with none, Back is the section's own. A page that comes by itself after another, as the next question after an answer, takes over its way back (`QuestionsSection.follow(with:)`). The tree is one page wherever it is opened at: the canvas moves there once and says so (`arrived()`), so that Back finds it as the user left it.

A page out of view is not in the tree of views: what has to be there on the way back lives outside its view, in the section or its model. Lists have a place for that already: `FadingScrollView(remembersPlace: true)`, for the one main list of a page, keeps where it was scrolled to (`PageScrolls`) until the page is left by Back or the panel has been closed for a quarter of an hour.

**How a page joins the panel.**

1. In Questions or Agents: a case in `QuestionsPage` or `AgentsPage`, a view in its own file that gets the section and its model, and a line in the section's switch over its pages. In Projects: a `Route`, with its way back and width, and a line in `RootView`.
2. If other sections open it: a case in `PanelPlace`, and its section's `show`.
3. The view fills the size it is given and never asks for more. A list on it that Back returns to is `FadingScrollView(remembersPlace: true)`. It goes places with `section.open(…)` and `section.goBack()`; keys and Esc of its own it takes with `takesKeys`.
4. If it needs the screen: `wantsStage` in its section.
5. A new section: a host that registers a `NotchSection` while there is something to show and sets its `NotchMark` (`QuestionsHost` is the smallest one).
6. Made-up data in `Tests/BrowKitTests/Support`, one file per page, and a case in `PanelPages.Page`: `PanelPagesTests` then measures the page on four screens and renders it.

**What runs.** A session's state is one mapping (`SessionState`) of Claude Code's record in `<account>/sessions/<pid>.json` (`SessionRegistry`), live while `kill(pid, 0)` succeeds and the process started when the record says; there is no `ps` or `lsof` anywhere. A process without a record (an older Claude Code) comes from Brow's look at the kernel's process table (`ProcessTable.claudeCodeFolders`, handed to the engine as `AppState.runningClaude`; tests and renders hand it none) and is given one session: the one its command line names, else the newest unclaimed transcript in its folder. The index (`refreshSessionIndex`) reads each project's newest twelve sessions and any older one that runs; a preview is the session's name and turn from the last 64 KB of its transcript (`TranscriptTail`), cached by inode, size and modification time, and the user's newest prompt with Claude's newest reply, which can lie tens of megabytes further back (`TranscriptMessages`: a backward search, remembered per file, so later reads take only the bytes added since). Rows show at once with what is known and are read again when `settlePreviews` has finished the searches. While the list is in view, `SessionWatch` follows each account's `sessions/` folder and each live session's process exit (dispatch sources), looks at the live transcripts every 1.5 s and at the processes every 5 s for folders to suggest; the list keeps its order while it is in view (`ProjectsOrder`), from the first index on.

**What a scan asks git.** A project's repositories are found by walking its folder; one with nothing in `.git/worktrees` costs no git at all. For the rest it is a fixed number of calls per repository, however many worktrees there are: the list of worktrees, the refs that decide the base, and one `for-each-ref` with `%(ahead-behind:<base>)` for every branch shown (git 2.41; an older one is asked branch by branch). Worktrees nested inside a workspace are listed by path and branch, and their numbers read when their fold opens: the distances at once, the changed files sixteen worktrees at a time, and again for a worktree that was committed to while the fold is open. The list shows then; `git status`, one per checkout of a workspace, comes after, and until it has an answer the row says nothing about changed files rather than "clean". `ScanQueue` runs one scan of a project at a time — another request joins it, or, when something is known to have changed since it began, one more follows — and the projects at the same time, the one in front first. `GitRunner` is how every git of Brow's starts: the real binary behind `/usr/bin/git`, `GIT_OPTIONAL_LOCKS=0`, and at most eight at once for the whole process (`ProcessLimiter.git`). A cancelled call ends its child and throws, so half a scan is never shown. While the panel is open `RepoWatch` follows each repository's `.git` through FSEvents (`FolderWatch`), from the place in the system's journal where it stopped listening; the panel's 15 s look then reads only the sessions and the changed files of the project in front, and a full pass every five minutes is the safety net. A project whose folder is not there is not scanned: the list says so, and offers to remove it.

**The first frame.** `workspaces-cache.json` keeps the last list and the last scans, without anything that ran: its types have no field for it. `AppState` reads it as it is made, so the panel has rows before the first index is in, all of them closed until it is. The rows are for looking: an action reads what it acts on again (`readLiveNow`, the folder, the transcript, the parent's branch, the project's folder, cmux's workspaces), so a row from the last launch can never start a second `claude` on a session that runs.

**Accounts.** The pickers list Brow's accounts (`AppState.hostAccounts`, from `LimitsStore.rows`: Brow's order, names, hidden flags and calendar colours), joined to Grove's `AccountConfig` by folder. Grove's account name stays the key sessions, captures, project defaults and launches carry; an account Brow shows that Grove's config lacks is adopted under its email, and one only Grove's config knows stays in it for its old sessions but is offered nowhere. Launches start with Brow's environment (`AppState.launchEnvironment`: `env -u CLAUDE_CONFIG_DIR` for `~/.claude`, `CLAUDE_CONFIG_DIR=…` for the others, and the browser router).

## Files on disk

Nothing moved in 0.4.0. Brow keeps its own folder; Workspaces keeps Grove's.

| Data | Place | Written by |
|---|---|---|
| Brow's settings and Workspaces' on/off (and 0.4's menu-bar item and panel material, kept but no longer read) | `~/Library/Application Support/Brow/config.json` (`.bak` beside it when a value could not be read) | Brow |
| Two weeks of each account's limits, one line per change (organisation ids, no emails or names) | `…/Brow/limits-history.jsonl` | Brow |
| Limits cache, token-refresh bookkeeping | `…/Brow/limits.json`, `…/Brow/token-attempts.json` | Brow |
| The pet's hunger, the readings it has seen, the days it was fed | `…/Brow/pet.json` | Brow |
| The last list of projects and sessions, for the next launch's first frame; versioned, mode 600, no line of a conversation in it while message previews are off | `…/Brow/workspaces-cache.json` | Workspaces |
| Per-account browser profiles | `…/Brow/browser-profiles/<accountKey>/` | the browser router |
| Account queues, by the session each conversation goes on as | `…/Brow/sessions/queues.json` (600) | `brow queue` |
| Moves between accounts: one journal each, kept a week, and a lock per conversation | `…/Brow/sessions/moves/` (600) | `SessionMover` |
| What running `brow run`s say and are told | `…/Brow/sessions/runs/` (600, gone with the session) | `SessionSupervisor`, `SessionMover` |
| Copies of the `brow` tool that sessions run under | `…/Brow/sessions/bin/brow-<hash>` | `SupervisorTool` |
| Request pacing | `…/Grove/oauth-usage-ledger.json` | Brow (under Grove's folder for historical reasons) |
| Projects, accounts, safety-net settings | `…/Grove/config.json` (+ `.bak`) | Workspaces; Grove 0.2.2 can still read and write it |
| One engine at a time | `…/Grove/workspaces.lock` (empty; locked while an engine runs) | Workspaces |
| Status-line wrappers | `…/Grove/bin/grove-statusline-<dir>.sh` | Workspaces. Never moved: every captured account's `settings.json` names its script by absolute path |
| Code statistics: the numbers the Stats tab opens with, and the branches picked there | `…/Grove/stats/<project>.json` | Workspaces |
| What was read of each repository for them: line counts by content and changed lines by commit, under their names in git, with no paths and no text. Safe to delete: it is counted again | `…/Grove/stats/repositories/<hash of the path>.lines` | Workspaces |
| Status-line captures | `<account>/grove/usage/<session>.json` | the wrapper |
| Transcript safety net | `~/.claude/grove/transcripts/<accountKey>/<cwd>/<id>.jsonl` | Workspaces, within Claude Code's retention; put back only on Restore |
| Shared-store links and backups | `<account>/{file-history,tasks,session-env}`, `projects/<cwd>`; `<account>/grove-backup/` | Workspaces |

## Contracts

These hold the halves together; change one side and the other breaks silently, so change them together.

1. **`accountKey`** — the first 8 hex of `sha256(<expanded config dir, no trailing slash>)`. One number, three users: Claude Code's Keychain item name (`Claude Code-credentials-<key>`), the safety net's folders, and the browser profile folders. It is implemented twice: `GroveCore/Model/Paths.swift` and, in shell, `Resources/brow-browser.sh`. `BrowserRouterContractTests` runs the script's `--print-key` and pins it to the Swift one.
2. **Account folders** — `~/.claude` plus `~/.claude-accounts/*`. Brow's one-click sign-in creates `account-N`; Workspaces adopts any signed-in folder it finds. Workspaces' accounts outside those two places join the notch's scan at run time. A Brow account and a Workspaces account are the same account when they share a config folder (`WorkspacesAccountJoin`).
3. **The browser router** — `Brow.app/Contents/Resources/brow-browser`. Brow's sign-ins and every session Workspaces launches pass it as `BROWSER=`, so `claude auth login` opens the account's own browser profile.
4. **Status-line captures** — written by the wrapper Workspaces installs (`StatuslineInstaller`) for accounts whose capture is on, read by both halves through `UsageReader`. They are what makes the notch's numbers fresh between requests.
5. **Claude Code's own files** — `settings.json`'s `statusLine` (only for accounts with capture on), and `.claude.json`'s onboarding stamp and theme. All of them go through `HotJSONFile`: Claude Code's own lock, a compare-before-swap, no write when nothing changes, and no write at all over a file that does not parse.

## One conversation, one writer

A session goes to another account as a copy that Claude Code makes itself (`claude -p --resume … --fork-session` under the target account), running or closed: `SessionMover`, and `SessionResume` for a closed one, which has no process to end. The copy's folders, tasks and memory notes are copied beside it and nothing of the target's is replaced. Transcripts are never hardlinked across accounts, but for the moment of the copy: Claude Code keeps scheduled jobs and the goal only for a session of its own account, so the original is lent a second name there and loses it at once.

Whether a session runs is read from Claude Code's own records at the click, under every account, also for a plain **Resume**: two processes must never write one conversation.

## Moving a running session to another account

`SessionMover` (GroveCore) does it in one order, and the order is the point: everything that can refuse is asked while the session still runs; the old process ends before the copy is made, so that the copy has its last word; and the copy starts only then, so that one conversation never runs twice.

1. **Plan** (`plan`). The session's record, its process (pid and start time), its flags (`ClaudeLaunchFlags`, read back from the process), its place (`TerminalPlace`), the target's readiness (`AccountReadiness`: read from the account's files, never written there), `claude auth status`, and a rehearsal of the copy that keeps nothing.
2. **End.** SIGTERM to that process, and the wait is for the process: its record goes first.
3. **Copy.** `claude -p --resume <transcript> --fork-session --session-id <new> "/rename <title>"` under the target account: no model turn. The transcript has a second name in that account's own folder while it is copied (a hard link): from anywhere else Claude Code leaves the session's scheduled jobs and its goal behind. Then everything beside the transcript (subagents, workflows, long tool results), the task list and the notes of the project's memory are copied, which Claude Code does not do; what the account has already is never replaced. The original stays where it is.
4. **Start**, in the same place, with the flags as the conversation has them now: a resumed conversation brings its model by itself, not its effort or its permission mode.
5. **Verify.** The new session's record with a *status* in it. The record alone proves nothing: Claude Code writes one before it has looked for the conversation, and takes it back when there is none.

Whatever fails after step 2 starts the original again. Each step is in a journal (`MoveJournal`) before it is taken; `recover()` settles what a crash left, and belongs at the start of the app. The journal holds ids, folders and processes, and no text of the conversation.

**`brow run`** (`SessionSupervisor`) stands between the shell and a session, in the same process group and on the same terminal, so keys, the window's size and signals reach the session as they would without it; it only waits. Mover and supervisor talk through three small files per run (`SupervisorRuns`): no socket and no signal, so either can be of another version, or gone. Under a *hold* the supervisor waits for the next command instead of ending with its child; a hold whose mover has died starts the original by itself. Sessions run under a copy of the tool named after its contents (`SupervisorTool`), which an update of the app never touches; the app ships the tool in `Contents/Helpers`.

Without a supervisor, one line is typed into the shell the session has left, found by its terminal device, and only while `TerminalPlace.isAtPrompt`: the shell has the terminal and its line editor is reading. A shell gets the terminal back a moment before that, and what is typed in between is shown twice. Never through cmux's `surface.resume.set`, which would bind the surface to the old conversation, and never with a change of focus.

**One conversation, several ids.** Only a move Brow has made joins two ids: it is written into `harness.db` (`HarnessStore.recordMove`) before the copy starts, and taken back (`cancelMove`) when the copy does not. From then on the old id's questions, its account queue and its place in the lists are the new one's. `Conversations`, read from there, says which session a conversation goes on as (`current(of:)`), which one it began as (`root(of:)`), which ones a list leaves out (`isSuperseded`) and counts a conversation once (`grouped`). A branch the user has made (`/branch`, `--fork-session`) has the same `derived-from` record in its transcript as a copy of Brow's and is a conversation of its own: it starts without a queue, and hides nothing.

**The queue** (`AccountQueue.next`) is a pure function of the queue, the readings, the session's model families and the time. The panel asks it what to say (`QueueAdvice`); nothing moves a session on its answer. Its last step can be the usage credits of the last account (`endsOnCredits`): there the session stays at 95 % and goes on on credits, until they are spent too. Brow reads whether they are switched on, where the limits say so, and never switches them.

**In the panel** (`GroveAppKit/Queue`). `SessionQueues`, one for the app state, holds the queues and the moves under way; the strip on a card, the editor (`Route.queue`), the launch form and the notices all read it. It knows the disk and the engine only as `QueueStoring` and `SessionMoving`. A move belongs to a *card*, not to a session: `ProjectSessionRow.card` keeps the row's identity when the session's id and account change under it, and the copy is left out of the list until the move is done. Brow never moves a session by itself. `QueueWatch.sessionIsFull` is the one place that says what happens when a session's account reaches 95 %, and it sends a notification.

**What a session waits for** ends with its process, and nothing of it starts again by itself: subagents, workflows, background commands, monitors, a `/loop`, the `wait` tool. `OpenWork` finds them in what the session leaves on disk. A session that waits for one counts as working though its turn is over, and `ContinuePrompt` names each one to it, with the ids it needs to take them up again.

## Logs

One subsystem, `dev.artemefimov.brow`. The notch logs under `limits`, `tokens`, `panel` and `notify`, its pet under `pet`; Workspaces under `workspaces` and `perf`; the services both use under `keychain`, `TokenKeeper`, `ClaudeService` and `ProcessRunner`.

```sh
log stream --level info --predicate 'subsystem == "dev.artemefimov.brow"'
```
