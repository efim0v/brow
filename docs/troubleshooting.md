# Troubleshooting

- [Where Projects opens](#where-projects-opens)
- [A session does not know Brow yet](#a-session-does-not-know-brow-yet)
- [Let Claude use Brow does not work for an account](#let-claude-use-brow-does-not-work-for-an-account)
- [A move was refused](#a-move-was-refused)
- [The brow command is older than the app](#the-brow-command-is-older-than-the-app)
- [Workspaces says Grove is still running](#workspaces-says-grove-is-still-running)
- [Workspaces says it is open in another Brow](#workspaces-says-it-is-open-in-another-brow)
- ["cmux unavailable" although cmux is running](#cmux-unavailable-although-cmux-is-running)
- [Brow's settings were reset](#brows-settings-were-reset)
- [Going back to an older version](#going-back-to-an-older-version)

## Where Projects opens

In the notch panel: hover the notch and pick **Projects**, or press ⌘2 there. If it is not
there, turn Workspaces on in Settings › Workspaces. Opening Brow again from Finder,
Spotlight or `open -a Brow` shows it too, also with Settings › General › **Show Brow in the
notch** off. Brow has no item in the menu bar.

## A session does not know Brow yet

It should know it within a few seconds of **Let Claude use Brow** (Settings › Claude) being
switched on. If it says it has no such tools:

1. Look in Settings › Claude whether the account the session runs on has its tick and no
   error beside it.
2. Type `/reload-plugins` in the session, or close and resume it.
3. After an update of Brow, resume the session: until then it goes on with the version it
   started with.

A session that was open before you switched it on is not woken by an answer until it has
finished a turn. It gets the answer with its next message.

## Let Claude use Brow does not work for an account

*Claude Code … is too old for this*: it needs 2.1.292 or later. Run `claude update`, then
**Try again** in Settings › Claude.

If you switched the plugin off or removed it in Claude Code itself (`/plugin`), Brow leaves
it that way and says so. Switch it on there again. For anything else, Settings shows Claude
Code's own words under the account.

## A move was refused

Brow checks everything before it ends the session, so a session it refuses to move goes on
as before. What it says, and what helps:

| Brow says | What to do |
|---|---|
| *X is signed out* | Press the key beside the account, sign in, and try again. |
| *Claude Code has not been opened as X yet* | Open it once as that account. The copy button beside it in Limits gives you the command. |
| *Open … once as X: Claude Code has to be told there that you trust the folder* | Open the folder as that account and answer the question. Brow never answers it for you. |
| *Open this project once as X: Claude Code asks there whether to use its MCP servers* | The same. |
| *Start Claude Code once as X with --dangerously-skip-permissions* | The session runs without permission questions. That account has to accept Claude Code's warning first. |
| *There is no saved conversation to move* | Say something in the session first. If its transcript was deleted, the conversation is only in the terminal, and closing it loses it. |
| *This session cannot be started again in place* | Brow cannot type into this terminal. Choose **Open in a new tab**. |
| *This session runs on an API key or a cloud provider* | There is no account to move it from. |
| *… is a link that leads nowhere* | Repair it on the account's card in Settings › Accounts. |

A session that runs in the background, in another app or in your home folder, that is open
twice, or that you stopped with Ctrl-Z is not moved either. Brow says which it is.

## The brow command is older than the app

The app and the command are installed separately. If `brow` does not know a command from
these pages, compare `brow --version` with Settings › About, and update it:

```sh
brew update && brew upgrade efim0v/tap/brow-cli
```

Without Homebrew, take `brow-cli.zip` from the [latest
release](https://github.com/efim0v/brow/releases/latest). What your sessions use is not
touched by this: they run the copy the app keeps for them.

## Workspaces says Grove is still running

Two copies of Workspaces would write the same files, so Brow waits while `Grove.app` runs.
Press **Quit Grove** in Projects; Workspaces starts at once. If Grove starts at login, remove
it from System Settings › General › Login Items.

## Workspaces says it is open in another Brow

Workspaces runs in one copy of Brow at a time. A second copy, such as another install or the
build `Scripts/dev-run.sh` starts, waits until the first quits or turns Workspaces off (press
**Try Again** after the latter). The one that runs it holds a lock on
`~/Library/Application Support/Grove/workspaces.lock`. macOS lets go of it when that copy
quits, even if it crashed; the empty file can stay.

## "cmux unavailable" although cmux is running

By default cmux takes commands only from programs started inside it, and Brow is not one of
them. Brow then drives it through AppleScript instead, which macOS asks you to allow once
(System Settings › Privacy & Security › Automation › Brow › cmux).

To let Brow use cmux's own channel, open cmux's Settings › Automation › Socket control mode
and choose **Automation**, then run cmux's command "Restart CLI Listener" or restart cmux. A
socket password set there works too: Brow reads it from `~/.config/cmux/cmux.json`.

If neither helps, this writes a report of every step Brow takes with cmux:

    open -nW /Applications/Brow.app --args --cmux-probe /tmp/cmux-probe.txt
    cat /tmp/cmux-probe.txt

It makes one workspace in cmux and closes it again. Start it with `open`, as here: run from a
terminal inside cmux it would not see the problem.

## Brow's settings were reset

Brow reads `~/Library/Application Support/Brow/config.json` field by field: a value
it cannot read falls back to its default and costs nothing else. When that happens,
the file as it was is kept as `config.json.bak` next to it, before the next settings
change saves over it, so you can copy a hand-edited value back.

## Going back to an older version

Turn **Let Claude use Brow** off in Settings › Claude first, and wait until no account
shows a spinner. A Brow before 0.6 has no such switch. Forgotten, the plugin does no harm:
the older app has no tools for it, so sessions start as if it were not there, and
[Uninstall](../README.md#uninstall) names the command that takes it out.

Your settings, accounts, projects, the pet and the readings stay as they are. An older Brow
passes over what it does not know, and drops a new setting when it writes `config.json`
again: that one is back at its default after the next update. Sessions that run under Brow
go on, and can still be left and closed; moves, queues and questions wait for the next
update.
