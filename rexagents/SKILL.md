---
name: rexagents
description: Open a live dashboard of this session's native subagents (Agent tool) in a pane beside the chat. Shows what each subagent does, with turns, tokens, cost, and time. Use when the user wants to watch, monitor, or see subagents, or wants to replay a finished session.
---

# rexagents

A read-only terminal dashboard for native Claude Code subagents. It follows the transcript files, so it costs no tokens and cannot change a session.

## Open it

In a Rex pane (`REX_BLOCK` is set), run this command:

```sh
rex do ~/.claude/skills/rexagents/lua/dash.lua open=1
```

It opens a pane on the right and follows the current session. If a dashboard is already open in this tab, it does nothing. New subagents appear on their own. Open it before you start the subagents, so that the user sees them from the beginning.

Without Rex, do not start the dashboard in your own shell, because it needs a terminal. Give the user this command for a second terminal:

```sh
lua ~/.claude/skills/rexagents/lua/dash.lua
```

If `lua` is missing, ask the user to install it (`brew install lua` or `apt install lua5.4`).

## Options

| Option | Meaning |
| --- | --- |
| `session=ID` | Follow this session. The start of the ID is enough. Default with `open=1`: the current session. Default without it: the newest session that has subagents. |
| `replay=N` | Play the session again at N times the speed. Use it with `session=`. |
| `open=1` | Open the dashboard in a Rex pane. `ratio=60` sets its width in percent. |
| `once=1 cols=120 rows=40` | Print one frame and stop. Use this to read the state yourself. |

Keys: `1`-`9` zoom one agent, `n` and `p` next and previous, `0` or Esc grid, `q` quit. In a replay: space pause, `+` and `-` speed.

## Read the screen

- `✔` finished, a turning mark working, `?` no new message for 10 minutes, `✗` failed.
- `$` is the cost at API prices. With a subscription it is not a bill. `$?` means that the price of the model is not in the table at the top of `lua/core.lua`.
- A message appears when it is complete, not word by word.

## Install on another machine

This folder needs no other files. Its only dependency is Rex or Lua 5.1 or later.

```sh
git clone https://github.com/lukaszmalec6/rex-devtools.git ~/rex-devtools
mkdir -p ~/.claude/skills
ln -s ~/rex-devtools/rexagents ~/.claude/skills/rexagents
```
