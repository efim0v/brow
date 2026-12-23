# The notch: behaviour in detail

What the panel under the notch shows, where its numbers come from, and what the pet does.
Projects, sessions and moves are in [`workspaces.md`](workspaces.md); what sessions do with
Brow is in [`mcp.md`](mcp.md) and [`bus.md`](bus.md).

- [The panel](#the-panel)
- [Questions](#questions)
- [Agents](#agents)
- [Limits](#limits)
- [Accounts and sign-in](#accounts-and-sign-in)
- [How tokens stay fresh](#how-tokens-stay-fresh)
- [Notifications](#notifications)
- [Glim](#glim)

<p align="center">
  <img alt="Collapsed: the 5-hour readout with Glim beside it on the left of the notch, the weekly readout on the right" src="screenshots/brow-notch-collapsed-060.png" width="640" />
</p>

## The panel

- It has up to four sections, each with its own key: **Limits** (⌘1), **Projects** (⌘2),
  **Questions** (⌘3) and **Agents** (⌘4). Projects is there while Workspaces is on,
  Questions once Claude may ask you something or a question is open, Agents as soon as
  there is an account.
- Hovered, it opens and closes with the pointer, on the section it was last closed on if
  that was less than 15 minutes ago. Any click inside pins it: it then takes the keyboard
  without making Brow the active app, and closes on Esc, a click outside, the pin, or when a
  session it opened takes over. After any close it stays shut until the pointer has left it
  once.
- It is as wide as the page in front needs, never wider than the screen has room for, and
  stays centred on the notch. The tree of questions takes nearly the whole screen. Every
  other page has one height, and what is longer scrolls.
- The footer says what the section's numbers are and how fresh, and has the pin, ⟳, and ⚙
  with Settings and **Quit Brow**.
- **Settings → General → Readouts** chooses where the two numbers sit on a built-in display:
  beside the notch, or below it in one row. An external display always shows a pill. With
  **Show Brow in the notch** off nothing is drawn at the top of the screen; opening Brow
  again from Finder or Spotlight still opens the panel, or Settings while Workspaces is off.

## Questions

Turned on with **Settings → Claude → Let Claude use Brow**.

- **To answer** lists the open questions by session, those that stand still first. The
  number keys pick an answer, ↩ sends it, and the next question comes. For ten seconds
  **Undo** takes it back. Later, **Change** beside the tree gives another answer, which
  Claude gets as a correction.
- **Tree** shows the same questions with the work your sessions report, by project and
  branch. Drag it, zoom it, fold a branch, search, and answer beside it.
- An answer goes to the session that asked, on whichever account that is now. If the session
  is closed, it waits until you resume it.
- For a small matter Claude can say what it will do by when if you don't answer. Those are
  listed under **Decided without you**, with **Change**. Claude is told that nobody answered,
  not that you agreed.
- Claude Code's own permission questions stay in the terminal. Brow says in which.
- If your agents publish a tree of their work in a folder, **Connect a folder…** in
  Settings → Claude → **Work trees** shows it here too, as does
  `brow questions connect <folder>`.

## Agents

What your sessions share and what they write to each other, on all accounts. You can free a
thing, give it to another session, or keep it for yourself. A message between a session that
asks for permission and one that skips it waits here for **Deliver**.
[`bus.md`](bus.md) has the rules.

## Limits

<p align="center">
  <img alt="Limits: Glim's row, the Overall line, the accounts with their limits and resets, the reset calendar, and the footer with share, pin, refresh and settings" src="screenshots/brow-panel-060.png" width="560" />
</p>

- Brow asks Anthropic every 30 seconds, open or shut, and also on wake, when the network
  returns, and on hover when the numbers are older than that. The usage endpoint allows about
  one request per 100 seconds, so Brow paces itself: the footer always says how old the
  numbers are, and ⟳ queues itself when it has to (`Updated 2 min ago · retrying in 47 s`).
- With **Capture the status line** on (Settings → Accounts) an open session's status line
  gives a reading too. It counts by the time of the answer its limits came with, so an old
  one never replaces a newer one.
- The two readouts weigh accounts by the size of their plan, for the 5-hour and the weekly
  limit separately.
- **An account without a 5-hour limit** has no bar for one and is left out of that average.
  When none of your accounts has it, the readout beside the pet is the weekly one, with a
  small *week* under it.
- `limits-history.jsonl`, beside Brow's settings, keeps two weeks of numbers under the
  organization's id, with no email or name. It never leaves the Mac.
- The share button copies "my week" as a picture (1200 × 630, or 1080 × 1080 per Settings →
  General → Usage image), with up to four accounts. They are numbered unless **Show account
  names** is on, and then only names set in Settings are used, never an email, a folder or a
  plan.

## Accounts and sign-in

- Accounts are found in `~/.claude` and `~/.claude-accounts/*`. Folders of one organization
  are shown once.
- Each account has three buttons: copy the command that runs Claude Code as that account
  (`CLAUDE_CONFIG_DIR='…' claude`), sign in again, and open its browser profile.
- **Sign in…** in Settings → Accounts adds an account: Brow creates `~/.claude-accounts/account-N` and
  opens Terminal with `claude auth login`. The sign-in itself is Anthropic's.
- In the last two days of a sign-in the account says until when (*Sign in again by
  Thursday*), with the command for a new one to copy. Claude Code keeps that day beside the
  token, and Brow reads the two together.
- An account whose Keychain item macOS withholds shows a key. Press it and choose **Always
  Allow**.

## How tokens stay fresh

A token lives for some hours, and Claude Code renews it only in its last five minutes.

- **A session at work goes first.** It renews the token with its next request. While more
  than two minutes are left Brow waits, and Settings says *in use by Claude Code, waiting for
  it to refresh*.
- **Then Brow runs `claude doctor`** in the account, which calls no model. An idle session
  renews nothing, and Claude Code takes a lock around every refresh, so the two do not
  collide. A session busy at that very moment may see one rejected request, and recovers by
  itself.
- **If that did not help**, the `claude -p` fallback (Settings → Accounts, on by default)
  sends one tiny request, which spends a little limit and starts the account's 5-hour window.
  It is not used when Anthropic has rejected the token, when `doctor` timed out, or when the
  login is dead, and it is given up after three rounds without effect.
- An expired token is never sent: the panel says *Token expired 12 min ago*. The sign-in
  button turns orange only when a new sign-in is needed.
- Nothing is run while the Mac wakes for a moment with its display asleep.

To know whether a session has the account, Brow looks at the running `claude` processes,
when a refresh is due or a token was rejected: their command line, from their environment
only `CLAUDE_CONFIG_DIR`, and when `history.jsonl` was last written. It opens no file for
this. What it reads while Workspaces is on is in
[Workspaces](workspaces.md#what-runs).

## Notifications

Settings → General → Notifications.

- **Limits**, off by default: one when an account passes 80 % and one at 95 % (you can change
  the levels) of its 5-hour, its weekly or a model's weekly limit, once per reset. Only fresh
  numbers count. The account is named as in Settings, or "Account 2", never by its email or
  folder.
- **Sessions**, on by default: one when a session has stood still for two minutes on a
  question to you, and one when a message between two sessions waits for you, with
  **Deliver** and **Don't deliver** ([bus.md](bus.md)). Both come only while the panel is
  closed, and macOS asks for permission when the first one is due.
- When a session with a queue of accounts reaches 95 %, a notice names the next account and
  has the button that moves it there
  ([Workspaces](workspaces.md#moving-a-session-between-accounts)).

## Glim

**Show the pet** (Settings → General) is on by default. The pet lives in the black beside the
5-hour number, never covers a number, makes no sound, and nothing is ever lost.

**Food.** It eats what the accounts you show use: one point of the 5-hour readout is one point
of food. An account without a 5-hour limit feeds it by its weekly one, at five times the
points. A reset, a new account or a first reading is no food.

**Hunger** runs from −50 to 100. It grows by 20 an hour while you are at the Mac, slower when
the week is ahead of an even pace, and falls by 6 for each point eaten. Up to −30 it is
Stuffed, to 0 Full, to 35 Content, to 65 Peckish, to 90 Hungry, above that Famished.

**Sleep.** When the 5-hour number reaches 100 % it sleeps until the reset. At 100 % of the
week it hibernates behind the camera until the weekly one.

**Feelings.**

- Rubbed back and forth with the pointer it is ticklish, then annoyed, then furious. When you
  stop it sulks for a moment, and forgives you. In the closed strip the panel opens over it
  only once the pointer has rested, or at a click.
- When a limit renews it celebrates in the colour the account has in the panel, longest for
  the weekly one, and the panel names the account for two hours. Limits that were hardly used
  renew without a show, and 5-hour shows are at least half an hour apart.
- It cries when Brow has been closed for 24 hours or more, until you notice it or a few
  seconds pass. The time the Mac sleeps with Brow running does not count, nor does an update
  or a restart.
- It tells you when a session waits for you, when a task of five minutes or more is done, and
  when an account is used up; at most one of them in ten minutes. The first two need
  Workspaces.
- It keeps count of the days it was fed, looks up when you send a prompt, and enjoys a feast.

It draws 30 frames a second at rest, fewer asleep, 60 to 120 for a meal or a leap, and none
when nobody can see it or you have been away for ten minutes. Reduce Motion is respected. Its
state is `~/Library/Application Support/Brow/pet.json`. With **Show Brow in the notch** off it
is off as well, and comes back as it was.

For a measurement, `open Brow.app --args -petPerfLog YES` logs its frames and processor time
once a minute to the `pet` category, and `-petForceState idle|asleep|hibernating` pins its
state.
