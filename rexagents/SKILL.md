---
name: rexagents
description: Open a live dashboard of this session's native subagents (Agent tool) in a pane beside the chat. Shows what each subagent does, with turns, tokens, cost, and time. Use when the user wants to watch, monitor, or see subagents, or wants to look at a finished session.
---

# rexagents

A read-only dashboard for native Claude Code subagents. It is a Rex block, `rex-devtools.subagents.dashboard`. It follows the transcript files, so it costs no tokens and cannot change a session.

## Open it

In a Rex pane (`REX_BLOCK` is set), run this command:

```sh
rex block new -b "$REX_BLOCK" --ratio 60 --label rexagents --focus=false rex-devtools.subagents.dashboard "{\"session\":\"$CLAUDE_CODE_SESSION_ID\"}"
```

It opens a pane on the right, follows the current session, and prints the ID of the new block. New subagents appear on their own. The main session has no card and does not count in the totals. Open it before you start the subagents, so that the user sees them from the beginning. First check with `rex block ls` that no `rexagents` pane is open in this tab.

Options, as JSON:

- `session`: the ID of a Claude session, or the start of it. Without it, the block shows the newest session that has subagents.
- `close_after`: the card of a subagent disappears this many seconds after it ended, and the pane closes this many seconds after the last one ended. Default: 60. `0` shows all subagents of the session and keeps the pane open. Use `0` when the user wants to look at a finished session or at earlier subagents.

A pane that you open again does not show the subagents that ended before. While a card is zoomed, no card disappears and the pane does not close. The pane also stays open if no subagent worked while it was open. If it closed, open it again before you start more subagents.

To read the state yourself, run `rex capture -b BLOCK --trim`. The capture is empty until a Rex app shows the pane once.

Keys: `1`-`9` zoom one agent, `n` and `p` next and previous, `0` or Esc grid, `q` close. When zoomed: `j` and `k` scroll, `g` oldest, `G` newest.

## Read the screen

- `✔` finished, a turning mark working, `?` no new message for 10 minutes, `✗` failed.
- `$` is the cost at API prices. With a subscription it is not a bill. `$?` means that the price of the model is not in the table at the top of `blocks/agents.lua`.
- A message appears when it is complete, not word by word.
- A long session needs some seconds to load.

## Install

Run `install.sh` of the [rex-devtools](https://github.com/lukaszmalec6/rex-devtools) repo. It needs Rex server 1.1.0-preview.2 or later.
