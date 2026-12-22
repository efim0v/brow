# Brow's tools for Claude Code sessions

`brow mcp` is a small server that gives a Claude Code session tools of its own. Claude Code starts one with each session and ends it with the session. It opens no network connection, never reads the Keychain, and starts nothing: it reads the files Brow and Claude Code keep on this Mac.

| Tool | What it does |
|---|---|
| `limits` | The limits of the account this session runs as: percent used, reset time, and how old the reading is. With an account queue, the next account too. |
| `wait` | Waits for a reset or for a time and then wakes the session. No tokens are spent meanwhile. |

You can ask for them in your own words: "check the limits before you start the agents", "when the weekly limit has reset, go on", "go on at 07:00".

The numbers are the ones Brow last read. When Brow is closed, `limits` says so and gives the reading's age. For a limit that has reset since the reading it says "unknown" and not 0.

## Add it to an account

```sh
brow mcp install ~/.claude                    # the default account
brow mcp install ~/.claude-accounts/account-2
brow mcp status ~/.claude ~/.claude-accounts/*
brow mcp remove ~/.claude
```

This runs Claude Code's own `claude mcp add --scope user` as that account; Brow does not write to the account's files itself. `status` says `installed`, `missing`, or `other version` when the account starts another copy of `brow`, which `install` puts right. If that fails, the earlier entry is put back. A server of yours that is also called `brow` is left alone. When the account's `.claude.json` cannot be read, nothing is changed and `status` says `unknown`. Sessions that are open already may have to be restarted to see the tools.

Waiting wakes an idle session in Claude Code 2.1.304 or later. In an older version, in a subagent and in `claude -p` the call stays open until the wait is over.

`wait` for a reset takes the full limit; when both are full, the one that resets later; when none is, the next to reset. It ends at once when the full limit has reset since the last reading, and early when the limit is reset early or the folder is signed in to another account. It goes on after `claude --resume` of the same session. It does not go along when the session goes on as a copy (`--fork-session`), and that is what Brow's move to another account makes: Claude Code follows no task there, so the copy has to call `limits` or `wait` again.

## What a session can see

A tool finds out which session is calling from the process that started the server and Claude Code's record of it (`<account>/sessions/<pid>.json`), never from what the model says. Another account is only ever shown as the next one in the session's own queue, by the name you gave it in Settings or as "Account 2", never by its email.

## Switching a group of tools off

`~/Library/Application Support/Brow/mcp.json` holds the groups you have switched: `limits`, `questions`, `messages`, `moving`. All are on until you say otherwise, except `moving`, with which a session may move itself to another account.

```json
{"groups": {"limits": false}}
```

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
- `.wait(payload:)` answers later. The server asks the tool's `follow` about the payload, which has to say everything about the wait, in 80 characters: a resumed session has a new server that remembers nothing.
- `caller().session` is nil when the process could not be proven to be that session. A tool that acts for the session has to refuse then.
- Every session pays for the list and the instructions before it has done anything. `McpServerTests` keeps both small.
