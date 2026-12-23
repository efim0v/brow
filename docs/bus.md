# Taking turns with what sessions share

Two sessions that deploy to the same test server at the same time break each other's run. With `brow bus with` a command waits until the server is free, runs, and gives it back:

```sh
brow bus with staging --minutes 40 --for "full e2e" \
     --about "the test server, one deploy at a time" -- ./run.sh
```

- `staging` is a name you make up, of `a-z`, `0-9` and `-`. It is the same thing for every session on this Mac, on every account.
- `--about` says what it is and how it is shared. It is needed the first time only, and everyone who gets the thing later is told it. A name nobody has used is refused without it, so a misspelled one does not become a second server.
- `--minutes` (1 to 360) and `--for` tell the others how long it takes and what it is. A command that runs longer is not cut off: `brow bus` shows that it is late.

The command has the same terminal, input and output as without Brow, gets the signals sent to `brow`, and its exit code is the exit code. The thing is free when the command has ended, however it ended. If only `brow` is killed, it stays in use until the command is over too.

The command does **not** run, and the exit code is 75, when its turn has not come in 60 minutes, when a name or a length is refused, or when Brow's store cannot be reached. Time in which the Mac sleeps does not count.

## Who has what

```
$ brow bus
● staging — media-upload, full e2e, until 19:34
    the test server, one deploy at a time
    1. offline-sync, deploy, 10 min
● test-phone — free
    the test phone, one app at a time
```

`brow bus --json` prints the same for scripts. A session is called by the name you gave it with `/rename`, otherwise by its folder. A command outside a session is "a terminal".

## What the user can do

The **Agents** section of the panel shows the same, and there the user can free a thing, give it to another session, or keep it. Whatever was started there goes on: Brow stops no command. Whose turn has come and has not begun loses nothing by it: it stands first in line again, and with **Skip it** right behind the next one.

## What it is not

It is an agreement between those who use it, not a lock on the server. Someone who deploys without asking is not stopped, and a lock the server has of its own is still needed for people on other Macs.

Do not add a permission rule that allows `brow bus with` in general: it runs any command it is given.

## Who decides

The rules are `Sources/GroveCore/Harness/BusRules.swift`, pure functions on a `BusBoard`. `Bus` reads the board from `harness.db`, brings it up to date, applies one change and writes what is different, in one transaction that holds the write lock from its first read. The thing is the key of the table `hold`, so two holders cannot be written down. Times that decide are counted by the clock that stands while the Mac sleeps (`AwakeTime`); the wall clock is only shown.
