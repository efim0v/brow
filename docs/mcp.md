# How Claude uses Brow

With **Settings › Claude › Let Claude use Brow** your Claude Code sessions know by themselves how to look at your limits, ask you a question, show their progress and take turns with what they share. Nothing has to be explained to them, in no project and in no `CLAUDE.md`.

Brow does this with one plugin for Claude Code, `brow`. It brings a small tool server (`brow mcp`), a skill, and a few hooks. Claude Code starts the server with each session and ends it with the session. It opens no network connection, never reads the Keychain, and starts nothing: it reads and writes the files Brow and Claude Code keep on this Mac.

| Tool | What it does |
|---|---|
| `limits` | The limits of the account this session runs as: percent used, reset time, and how old the reading is. With an account queue, the next account too. |
| `wait` | Waits for a reset or for a time and then wakes the session. No tokens are spent meanwhile. |
| `ask` | Leaves questions for you in Brow: a choice, a check by hand, or an approval. The session goes on with other work. |
| `answers` | Your answers to them, each one once. Also takes questions back that no longer matter. |
| `progress` | Shows in Brow how far the parts of its work are. |
| `around` | Your other sessions and what they do, who has which shared thing, and the messages for this one. |
| `send` | Writes to one other session: something it should know, a question, or an answer. |
| `reserve` | Gets a turn with something only one session can use at a time, or a place in line for it. |
| `release` | Gives it back. |

You can ask for them in your own words: "check the limits before you start the agents", "when the weekly limit has reset, go on", "go on at 07:00".

The numbers are the ones Brow last read. When Brow is closed, `limits` says so and gives the reading's age. For a limit that has reset since the reading it says "unknown" and not 0.

## On, off, and in which accounts

The switch adds the plugin to every account Brow shows, and to accounts you add later. A tick per account leaves one out. Brow runs Claude Code's own commands for it, `claude plugin install` and `claude plugin marketplace remove`, as that account and one account at a time; it does not write to an account's files itself. Needs Claude Code 2.1.292 or later.

- What you switch off or take out in Claude Code (`/plugin`) stays that way. Brow says so in Settings and does not put it back.
- An account that cannot be changed is named there with Claude Code's own words. The others are done all the same.
- Sessions that are open get the plugin within a few seconds, without a restart. Answers and messages wake them only after they have finished a turn with it.
- An account it could not be taken out of is named in Settings, with a button to try again, and Brow tries again at its next launch.
- Switched off, the plugin is taken out, and a session that is still open is refused if it calls a tool, until it is restarted or `/reload-plugins` is typed. Two empty entries stay in the account's `settings.json`, and a copy of the plugin's few files in its `plugins/cache`: Claude Code leaves them there.

From a terminal:

```sh
brow plugin install ~/.claude ~/.claude-accounts/account-2
brow plugin status ~/.claude ~/.claude-accounts/*
brow plugin remove ~/.claude
```

This sets the tick of the account too, as long as **Let Claude use Brow** is on. While it is off, a plugin put in by hand gives its sessions no tools.

### What an account knows

Only a folder: `~/Library/Application Support/Brow/claude-plugin`, a link into Brow.app. The plugin's hooks and its server run `…/Brow/bin/brow`, a link to Brow's own copy of the tool: an app that was just updated runs nothing until you have opened it and allowed it, and sessions must not wait for that. Brow sets both links right at every launch, so an update or a move of the app needs no change in any account: new sessions read the new texts. A session that is open during an update goes on with the version it has. `/reload-plugins` gives it the new hooks and the new skill; the tool server and its instructions stay the old ones until the session is restarted (or the server is, with `/mcp reconnect plugin:brow:brow`). If you delete Brow.app, the link to the plugin leads nowhere, and sessions start as if there were none.

A session that starts while Brow.app is being replaced waits up to five seconds for the program. That matters because Claude Code remembers a server that failed at a start: for about 15 minutes new sessions of that account do not try it again and have the skill without the tools.

### What a session is told

1. The server's instructions: when to use which tool, in a few sentences, at the start of every session. Only about what is switched on, and that it was you who set Brow up. A session that nobody can wake once its turn is over, in an editor, in the desktop app or under `claude -p`, is told where to look instead (`AfterTurn`); the answers of `ask`, `send` and `reserve` say it again, also to a session in a terminal by which no waiter sits.
2. The skill `brow:brow`: how to do it well, with an example of each. Claude reads it when it needs it.
3. The state right now, at the start and after the conversation was compacted (`brow hook state`): answers of yours that wait, a question that was not answered in time, and limits from 90 % on, those of a single model only in a session on that model. As a rule there is nothing to say, and nothing is said. It takes a few hundredths of a second, never more than one, and whatever goes wrong the session starts without it.

What a session has reserved, waits for or has not read is part of the state, for after compacting it does not know.

Agents a session starts get no instructions. They are told the state if there is something in it, and that questions to you are asked by the main conversation.

Brow's own tools run without a permission question: a hook of the plugin asks `brow hook approve`, which says yes to the tools of this server and to nothing else, and not to a server of a project that only has the same name (a Claude Code that does not tell where a server comes from goes by the name). Moving to another account is not among them. Your own `deny` and `ask` rules win, and in plan mode Claude Code still refuses what changes something.

`claude --bare` and `--safe-mode` load no plugin. With `--strict-mcp-config` a session has the skill and no tools.

## Waiting

Waiting wakes an idle session in Claude Code 2.1.304 or later. In an older version and in a subagent the call stays open until the wait is over.

`claude -p`, and a program that uses Claude Code, ends with its turn, and nobody can wake it. There `wait` refuses anything longer than ten minutes, so that a nightly script does its work near a limit and does not stand still until the reset. For the same reason `ask` tells such a run that the answer will not reach it: it goes on with its own recommendation where that can be taken back, and names the question in its report.

`wait` for a reset takes the full limit; when both are full, the one that resets later; when none is, the one over 90 %, and else the next to reset. It ends at once when the full limit has reset since the last reading, and early when the limit is reset early or the folder is signed in to another account. It goes on after `claude --resume` of the same session. It does not go along when the session goes on as a copy (`--fork-session`), and that is what Brow's move to another account makes: Claude Code follows no task there, so the copy has to call `limits` or `wait` again.

## Questions

`ask` puts a question on a list in Brow, with what it depends on, the options and the agent's recommendation. No tool can give an answer: only you do, in Brow or with `brow questions answer` in a terminal of your own. An answer can be undone for ten seconds before it leaves, and corrected later.

An agent may say what it will do when nobody answers by a time (`without_answer`). It has to state that you can take it back afterwards (`can_be_undone`), and it is refused when what it would then do needs your yes: publishing, sending, paying or deleting. The rule (`NeedsAYes`) reads what would be done and the question's title, in English, German and Russian. What the explanation only speaks of refuses nothing: "Nothing is deployed before you look" may stand there. An action that says no more than "go on" is judged by the whole question. While you have begun to answer, the clock stands still. What was decided without you is listed for a week.

Your answer wakes a session that is idle: see [Waking](bus.md#waking-a-session). An answer that does not reach the session, because the call was cancelled or the session ended, waits again. A session gets only the answers to its own questions; when Brow moves it to another account, the questions go along.

The topic of a question or of a piece of work can be a path, from the project down: `["acme-shop", "Upload"]`.

## Taking turns, and writing to each other

`reserve`, `release`, `around` and `send` are described in [bus.md](bus.md), with what wakes a session, which messages wait for you, and how long their texts are kept.

## What a session can see

A tool finds out which session is calling from the process that started the server and Claude Code's record of it (`<account>/sessions/<pid>.json`), never from what the model says. `around` shows the sessions of all accounts you let in: the name, the folder's name, whether it works, and what it said with `progress`. Not its conversation, and not its account. Another account is only ever shown as the next one in the session's own queue, by the name you gave it in Settings or as "Account 2", never by its email.

## Switching a group of tools off

**What Claude may do** in Settings has a switch for each group. `~/Library/Application Support/Brow/mcp.json` holds what you have switched: `limits`, `questions`, `messages`. All are on until you say otherwise.

```json
{"on": true, "groups": {"limits": false}}
```

If that file is damaged, everything counts as switched off, so that nothing you had switched off comes back. Delete it to begin anew.

A group switched off is refused at the next call, in open sessions too. A group switched on is seen by new sessions and by those that reconnect (`/mcp`): an open session keeps the list it got at its start.

## Adding a tool

A tool is one file in `Sources/GroveCore/Mcp` with a static `McpTool` in it, and its name in `McpTools.all`:

```swift
extension McpTool {
    static let hello = McpTool(
        name: "hello", group: .messages, title: "Hello", summary: "Says hello.", readOnly: true,
        call: { arguments, context in
            guard let session = context.caller()?.session else { return .problem(McpText.unknownCaller) }
            return .answer(["hello": session.name ?? "you"])
        })
}
```

- `.answer` is what the model gets: keep it short. `.problem` is one sentence that says what to do.
- `.delivery(_, lost:)` is an answer that is handed out once. `lost` runs when it did not arrive.
- `.wait(payload:)` answers later. The server asks the tool's `follow` about the payload, which has to say everything about the wait, in 80 characters: a resumed session has a new server that remembers nothing.
- `caller().session` is nil when the process could not be proven to be that session. A tool that acts for the session has to refuse then.
- A session knows it as `mcp__plugin_brow_brow__hello`. It runs without a permission question (`McpTool.isApproved`).
- When to use it goes into its group's instructions (`McpGroup.instructions`), how to use it well into the skill. Descriptions can be left out by Claude Code when a session has many tools, instructions are not.
- Every session pays for the list and the instructions before it has done anything. `McpServerTests` keeps both small.

Try a change without touching an account: `claude --plugin-dir <a copy of Resources/claude-plugin>`, with `BROW_STATE_DIR` naming a folder of made-up state.
