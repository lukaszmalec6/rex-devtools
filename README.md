# rex-devtools

Tools for local development in [Rex](https://www.superlogical.com/rex), a terminal multiplexer. They open and close your projects, and they show the containers of a project in a live dashboard. A second dashboard shows the subagents of a Claude Code session.

```
 LIVE  │  demo-dev  │  3 of 3 up  │  5m12s  │  cpu 2.1%
┌─ 1 ● db ─────────────────────┐┌─ 2 ● api ────────────────────┐
│ ready to accept connections  ││ GET /health 200              │
│ running · up 5m · 21MB       ││ running · up 5m · 80MB       │
└──────────────────────────────┘└──────────────────────────────┘
```

| Part | What it is |
|---|---|
| [`devstack`](devstack/SKILL.md) | A dashboard and start, stop, and restart actions for a Podman compose stack. It is also a skill for coding agents. |
| [`devtools`](devtools/README.md) | **Project: Open…** and **Project: Close…** in the command palette. |
| [`rexagents`](rexagents/SKILL.md) | A live dashboard of the native subagents of a Claude Code session. It is a skill: type `/rexagents` in Claude Code. |
| [`blocks`](blocks) | The two dashboards as Rex blocks, written in Lua with `rex.block_type` and `rex.tui`. |

## Requirements

- macOS
- Rex server 1.1.0-preview.2 or later. The dashboards use its Lua block API, which is experimental: a later version may change it.
- Podman with a compose provider (tested with Podman 6.2.1 and docker-compose 5.8.0)
- Claude Code, for the Claude pane

## Install

```sh
git clone https://github.com/lukaszmalec6/rex-devtools.git
cd rex-devtools
./install.sh
```

The script makes links from your home folder into this folder, and adds two `require` lines and two `rex.plugin` lines to `~/.config/rex/init.lua`. If an older `devstack` or `rexagents` folder is in the way, the script stops. `./install.sh --replace` moves the old folder to a backup folder first.

To update, run `git pull`, then `./install.sh`.

## Use

1. Open the command palette of Rex.
2. Type `project` to open or close a project, or `devstack` to control a stack.

The actions search for projects in `~/Code`. To change this for **Project: Open…** and **Project: Close…**, copy `devtools/config.example.lua` to `~/.config/devtools/config.lua`. For the Devstack actions, change `ROOTS` in `devstack/rex/actions.lua`.

A stack lives in a `.devstack` folder beside your repos, not inside one. [`devstack/SKILL.md`](devstack/SKILL.md) tells you how to make one. The files in `devstack/templates` are an example for PostgreSQL, a Python API, and an Angular UI with Nx. Replace the parts that your project does not have.

## License

[MIT](LICENSE)
