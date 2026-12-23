# The notch: behaviour in detail

How the notch half of Brow works: the limits, and the panel they open into.
Workspaces, which is the panel's Projects side, is in
[`workspaces.md`](workspaces.md); how the two fit together, in
[`architecture.md`](architecture.md).

<p align="center">
  <img alt="Collapsed: the 5-hour readout with Glim beside it on the left of the notch, the weekly readout on the right" src="screenshots/brow-notch-collapsed-050.png" width="640" />
</p>
<p align="center">
  <img alt="The open panel with Workspaces off: Glim's row, the Overall line, three accounts with their limits and resets, the reset calendar, and the footer with share, pin, refresh and settings" src="screenshots/brow-panel-050.png" width="560" />
</p>

- Accounts are discovered from `~/.claude` and `~/.claude-accounts/*`; dirs that
  belong to the same organisation are shown once.
- If macOS asks for access to Claude Code's Keychain item, choose "Always Allow".
  An account whose item is withheld shows a key: press it to grant access.
- Tokens are kept fresh by running `claude doctor` in the account (no model
  call) in the token's last 4½ minutes: Claude Code renews a token only in its
  last five, so an earlier `doctor` would change nothing. If that ever stops
  working, the `claude -p` fallback (Settings → Accounts, **on by default**)
  spends a little limit and starts the account's 5-hour window. It is never used
  after a 401/403 for a token that had not yet expired, after a `doctor` that
  timed out — neither is evidence the token itself can be fixed — or when `claude
  doctor` says the login is dead, and it is dropped for good after three
  ineffective rounds. A token past its expiry is not sent, so nothing refused it:
  it gets `doctor` and then `-p` like a token that is due. A `doctor` or `-p`
  that runs past its time limit gets nine seconds after SIGTERM before it is
  killed: on its way out Claude Code cleans up, runs its SessionEnd hooks and
  only then waits up to two seconds for a refresh in flight to be saved, within
  a deadline of its own of 8½ seconds. Nothing is run while the Mac is in a dark
  wake (between going to sleep and waking up, with the display asleep).
- A Claude Code session open in an account gets the first go at renewing its
  token: a session at work renews it with its next request in the token's last
  five minutes. While the token has more than two minutes left, Brow waits, and
  the account's token line in Settings reads *in use by Claude Code, waiting for
  it to refresh*. After that, after Anthropic rejects the token, and when you
  press ⟳, Brow runs `claude doctor` whoever holds the account. An idle session
  renews nothing, and Claude Code takes a lock around every refresh and re-reads
  the token under it, so a refresh by Brow no longer races the session's. That
  race was the reason 0.3.1 left such accounts alone however long the session had
  sat idle, which in the end meant their tokens were not refreshed at all. A
  session busy at that moment may see one rejected request, which Claude Code
  recovers from by itself. Brow logs each time it waits for a session or runs
  `doctor` past one. "Open" means a running `claude` process whose
  `CLAUDE_CONFIG_DIR` is that account's folder (not set means `~/.claude`), or a
  prompt typed in that account in the last 15 minutes (going by when its
  `history.jsonl` was last written). The `grep`, `find` and `rg` Claude Code
  runs from its own binary are not sessions. Brow checks only when a refresh is
  due or Anthropic has rejected the token. It reads the process list: the
  command line of each `claude`, node, bun or deno process, to tell which ones
  are Claude Code, and from a Claude Code process's environment only
  `CLAUDE_CONFIG_DIR`. A session still counts after an update has deleted the
  binary it was started from. It also reads the modification time of
  `history.jsonl`. It reads no file's contents and nothing from the Keychain for
  this, and starts no process.
  With Workspaces on, Projects also reads each Claude Code process's working
  folder (where the session runs, and the folders it suggests as projects) and
  each session's transcript from its end, back to your newest prompt and
  Claude's newest reply, for its preview.
  [Workspaces](workspaces.md#what-runs) has the details.
- A token past its expiry is not sent to Anthropic: the panel says *Token expired
  12 min ago*, and adds *— Claude Code hasn't refreshed it* while a session holds
  the account. A token Anthropic rejected reads *Anthropic rejected the token*.
  The account's sign-in button turns orange only when the login is dead: `claude
  doctor` or `claude -p` said so (*Please run /login*, or, from `claude -p`,
  *Failed to authenticate*), three attempts in a row did not renew the token, or
  the account has no token.
- The usage endpoint is rate-limited server-side (measured: a small token bucket
  refilled at roughly one request per 100 s, `retry-after: 0`, and 429s that do
  not extend the window). Brow paces itself to it: background polls that arrive
  before the window re-opens are served from the last reading, the ⟳ button
  spends a small burst budget and otherwise queues itself for the moment a
  request will go through (`Updated 2 min ago · retrying in 47 s`). Claude Code's
  own usage numbers come from response headers, which is why it never "hits" this.
- In the panel, every account carries three buttons: copy the command that runs
  Claude Code as that account (`CLAUDE_CONFIG_DIR='…' claude`), sign in again, and
  open that account's browser profile. The launch command also sits in each
  account's Settings card. In the last two days of a sign-in the account says until
  when (*Sign in again by Thursday*), with the command for a new one to copy. Claude
  Code keeps that day beside the token, and Brow reads the two together.
- The open panel is one window for everything: while Workspaces is on, a switch at
  its top goes between **Limits** and **Projects** (⌘1, ⌘2). It is as wide as the page
  in front needs — narrow for Limits and the lists, wider for a project and its forms,
  widest for the commit graph and the statistics, never wider than the screen has room
  for — and stays centred on the notch. Its height is one for every page: as tall
  as the limits laid out — the pet's row, the Overall line, every account and the
  month — at least 480 pt with Projects, and never taller than the screen above
  the Dock: past that the accounts and the month scroll under the Overall line,
  which stays. The month always takes six weeks, and the day beside it shows three
  accounts at most, then "+N more on this day", so nothing hovered can make it
  taller. The bottom corners are Apple's continuous corners, 24 pt on the panel
  and 14 pt on the strip.
- Hovered, the panel opens and closes with the pointer, on the section it was last
  closed on if that was less than 15 minutes ago. Any click inside pins it: it then
  takes the keyboard without making Brow the active app, ignores the pointer
  leaving, and closes on Esc, a click outside, the pin, or when a session it opened
  takes over. After any close it stays shut until the pointer has left it once.
- The footer is the same on every section: what the section's numbers are and how
  fresh, the pin, ⟳, and ⚙ with Settings and **Quit Brow**.
- The share button in the footer on Limits copies "my week": a picture (1200 × 630,
  or 1080 × 1080 per Settings → General → Usage image) of the visible accounts'
  limits and when they reset: up to four accounts, with any more counted. A
  reading more than 3 min old is grey, as in the panel, and carries its age.
  Accounts are numbered as in limit warnings unless **Show account names** is
  on, and even then only names set in Settings are used, never an email, a
  folder or a plan.
- Add an account from Settings with one click (**Sign in…**): Brow creates
  `~/.claude-accounts/account-N` itself and opens Terminal with `claude auth login`;
  sign-in happens in Anthropic's own flow.
- Limits are checked every **30 s** by one timer that keeps running whether the
  panel is open or shut, plus on wake, on the network returning, and on hover when
  the data on screen is more than 30 s old. The footer always leads with the age
  (`Updated 3 h ago`), so a number you can see is a number you can date.
- A session's status line gives a reading too, where **Capture the status line** is on
  (Settings → Accounts; an account added later than the others is offered it there).
  Claude Code runs that line for many reasons besides an answer, so a capture has the
  time of the response its limits came with, not the time it was drawn, and an older
  window never replaces a newer one.
- **An account without a 5-hour limit** has no 5-hour bar and is left out of the
  readout's average. Brow takes an account for one only when Anthropic's usage
  endpoint names its weekly limit and no 5-hour one; a status line that merely
  leaves the number out proves nothing. When no account you show has a 5-hour limit,
  the readout beside the pet is the weekly one, with a small *week* under it.
- Every weekly limit of a model is kept with that model's name. The readouts weigh
  accounts by the size of their plan, with a separate size for the 5-hour and the
  weekly limit, because plans differ in both.
- `limits-history.jsonl`, beside Brow's settings, keeps two weeks of each account's
  numbers: a line when a value or a reset time changes, with the organisation's id
  and no email or name. It never leaves the Mac.
- **Settings → General → Notifications** (off by default) posts a macOS
  notification when an account passes a level (80 % and 95 % by default) of its
  5-hour, weekly or model weekly limit: once per level, account and reset period.
  Only fresh readings count (never a persisted or stale one, never a window that
  has already reset), and levels already passed when Brow starts are not
  announced. A notification names the account by the name set in Settings, or
  else as "Account 2" by its place in the panel; never by its email or folder.
  Notifications are local (`UserNotifications`); macOS is asked for permission
  when the toggle is turned on.
- Two more notices there are on by default, and about sessions: one when a session
  has stood still for two minutes on a question to you, and one when a message
  between two sessions waits for your word ([bus.md](bus.md)). Both come only
  while the panel is closed, and macOS is asked when the first one is due.
- **Settings → General → Readouts** chooses where the two readouts sit on a built-in
  display: `Beside the notch` (default — one wing each side, the notch itself left
  clear) or `Below the notch` (one centred row in a 22 pt strip under it). It takes
  effect as you click; an external display always shows the pill.
- **Settings → Claude → Let Claude use Brow** (off by default) lets sessions
  look at their limits, leave questions for you and take turns with what they
  share, without a word about it in a prompt. [How it works](mcp.md).
- **The pet** (Settings → General → **Show the pet**, on by default) lives in the
  black beside the 5-hour readout, or in the strip below the notch (scale 0.80) or
  in the pill (0.82), and never covers a number. It eats what the visible accounts
  use: food is the growth of each account's 5-hour window within one reset period,
  weighted as the readout weights the accounts, so one point of the left readout is
  one point of food. An account without a 5-hour limit feeds it by its weekly one, at
  five times the points, since a week's limit moves about a fifth as fast. Never both:
  the weekly window of any other account, the model weekly ones, a reset, an account
  appearing or shown again, its first reading and any decrease are not food. Its
  hunger runs from −50 to 100 (a new pet starts at 30): +20 an hour while you are at
  the Mac, it is awake and a reading is under 10 min old, slower when the week is
  ahead of an even pace and stopped 30 points ahead; −6 for each point it eats.
  Stuffed at −35 or below, Full to 0, Content to 35, Peckish to 65, Hungry to 90,
  Famished from 90, with 5 points of hysteresis on the way back (Stuffed until above
  −30, Famished until below 85). At an effective 5-hour aggregate of 99.5 % (the
  readout's `100%`) it falls asleep, with a small smile, until the window resets; at 99.5 % weekly it
  hibernates in the den behind the camera until the weekly reset. A prompt written
  to an account's `history.jsonl` (watched, never read) makes it eager for 90 s.
  Moments: its intro, fed-day streaks (a day with 10 points eaten; two rest days
  allowed) at 3, 7, 14, 30, 60 and 100 days, a good week (an account's weekly limit
  closing at 70 % or more), a feast (a meal of 8 points or more) and a
  welcome back. Its feelings: rubbed with the pointer (strokes back and forth over
  it, not a pointer passing or resting) it is ticklish, then annoyed, then furious,
  and sulks for a moment when the hand stops; after that all is forgiven. So that it
  can be rubbed in the closed strip, a hover on the pet opens the panel only once the
  pointer has rested for 0.3 s, has moved about there for 0.6 s without a stroke, or
  moves on along the strip; a click opens it at once. A limit that renews (weekly, a
  model's weekly, 5-hour) gets a show in the colour the account has in the panel,
  longest for the weekly one, and the panel names the account for two hours; limits
  renewing together get one show, one renewed while the Mac slept gets it after
  waking, once, within a day, and in the last hour of a week that was half used or
  more it looks forward to it. A limit hardly used (under 5 % of a week, 20 % of
  5 hours) renews without one, 5-hour shows are at least 30 min apart, and one that
  renewed while the pet was off is not made up for. After the Mac's clock was set, a
  limit counts as renewed only once a reading agrees. After Brow itself has been
  closed for 24 hours or more it cries until you notice it (the pointer near, a click,
  the panel) or a few seconds pass: a night with the Mac off is an ordinary day, a day
  without Brow is not. The time the Mac sleeps with Brow running does not count, nor
  does an update, a restart or a changed clock. Smaller ones tell what Brow knows
  anyway: a session waits for you (not while the panel is open), a task of 5 min or
  more finished, an account's limit is used up. At most one of them comes in 10 min,
  and what sessions keep asking for only every 30 min after its second time, until
  nothing has asked for half an hour. The first two need Workspaces on: while the pet
  can be seen, the dates of the sessions' records are looked at with the check of who
  is at the Mac that runs every 5 s anyway, off the main thread, and only the records
  written since are read.
  Nothing random reacts to you, nothing is lost, and there is no notification or
  sound. In the panel its row shows the state, the last meal and
  a hunger meter with no number; a click on the pet boops it. It draws at 30 frames
  a second at rest, 15 asleep, 10 hibernating, 60 for a feeling, 60 to 120 for a meal, a hop or a
  renewal's leaps, and
  nothing when nobody can see it or you have been away for 10 min. Its state is
  `~/Library/Application Support/Brow/pet.json`. With **Show Brow in the notch** off
  there is nowhere to see the pet, so it is off as well: no frames, no timers, no
  file watchers, and the same pet when Brow is back in the notch.
  `open Brow.app --args -petPerfLog YES`
  logs its frames and CPU once a minute to the `pet` category, and
  `-petForceState idle|asleep|hibernating` pins its state for a measurement.
- The strip is drawn as the notch outline (`NotchShape`), not a rectangle. Its
  tuning knobs are constants in `Sources/BrowKit/Panel/NotchGeometry.swift` —
  `flare` (concave top corners, 6), `collapsedBottomRadius` (14),
  `expandedBottomRadius` (18), `wingWidth` (96), `belowStripHeight` (22). They are
  meant to be tuned by eye against the physical bezel; no screenshot can show it.
