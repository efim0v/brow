# Troubleshooting

## Where Projects opens

Brow has no item in the menu bar. Workspaces is the Projects side of the notch
panel: hover the notch and pick **Projects** on the switch at the top of the panel. The
switch is there while Workspaces is on; with it off the panel is the limits alone, and
Settings › Workspaces turns it on. **Show Projects** in Brow's menu (the menu bar shows it
while Brow's Settings window is in front) and opening Brow again from Finder, Spotlight or
`open -a Brow` open the panel on Projects, pinned — with Settings › General › **Show Brow
in the notch** off too. While Workspaces is off, **Show Projects** opens Settings ›
Workspaces and opening Brow again opens Settings.

## Workspaces says Grove is still running

Workspaces stays paused while `Grove.app` (`dev.artemefimov.grove3`, or the older
`dev.artemefimov.grove`) runs: the two would write the same `config.json` and run the
transcript safety net twice. Press **Quit Grove** in Projects, or quit it from its own panel; Brow
starts Workspaces as soon as Grove has quit. If Grove starts at login, remove it from
System Settings › General › Login Items.

## Workspaces says it is open in another Brow

Workspaces runs in one copy of Brow at a time: two would write the same `config.json`
too. A second copy — another install of `Brow.app`, or the build `Scripts/dev-run.sh`
starts — waits while the first runs Workspaces, and starts it when that copy quits or
turns Workspaces off (press **Try Again** after the latter). The copy that runs it holds
a lock on `~/Library/Application Support/Grove/workspaces.lock`, which macOS lets go of
when that copy quits, even if it crashed; the empty file can stay.

## "cmux unavailable" although cmux is running

cmux's control socket only accepts clients whose process ancestry traces into
the cmux app (`automation.socketControlMode`, default `"cmuxOnly"`). Commands
work from any cmux-hosted terminal, but Brow launched from Finder/Dock/`open`
descends from launchd, so the server rejects every call ("ERROR: Access denied
— only processes started inside cmux can connect"; the cmux CLI surfaces this
only as "Failed to write to socket (Broken pipe)"). One-time fix in cmux:
Settings > Automation > Socket control mode -> "Automation" (allows external
clients from your user account; equivalently set
`"automation": {"socketControlMode": "automation"}` in `~/.config/cmux/cmux.json`
and `cmux reload-config`). cmux applies the mode when its CLI listener starts,
so afterwards run cmux's "Restart CLI Listener" palette command or restart
cmux once. Alternatively set a socket password in the same settings pane —
Brow reads `automation.socketPassword` from `~/.config/cmux/cmux.json` and
forwards it as `CMUX_SOCKET_PASSWORD` automatically.

Since the AppleScript fallback (`CmuxAppleScript`), a socket denial is also
self-healing: Brow switches to driving cmux through its AppleScript
dictionary (one-time macOS consent dialog: System Settings > Privacy &
Security > Automation > Brow > cmux) and silently returns to the socket once
it accepts Brow again. Workspaces created via the fallback keep cmux's
cwd-derived tab title (the dictionary has no rename). `Scripts/build-brow.sh`
signs with `BROW_SIGN_IDENTITY` when you set one, so the automation grant
survives rebuilds.

## cmux diagnostic probe

`Brow.app` ships a hidden diagnostic flag that runs the exact production cmux
call path (ping, ensure-running, list, create + close a probe workspace —
exercising BOTH the socket backend and the AppleScript fallback) WITHOUT the
error-swallowing the UI does, and writes a step-by-step report (environment,
executable resolution, per-step stdout/stderr/error, raw-socket denial check,
active backend):

    open -nW /Applications/Brow.app --args --cmux-probe /tmp/cmux-probe.txt
    cat /tmp/cmux-probe.txt

Launching through `open` (LaunchServices) is the point: it reproduces the real
GUI context (no TTY, launchd ancestry). `-n` forces a new instance when Brow
is already running; the probe exits without starting the notch or Workspaces.
Running the binary directly
(`/Applications/Brow.app/Contents/MacOS/Brow --cmux-probe /tmp/p.txt`) probes the
terminal context instead — comparing the two reports isolates
context-dependent failures like the socket access mode above. A build of your
own is at `dist/Brow.app` after `Scripts/build-brow.sh`.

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
