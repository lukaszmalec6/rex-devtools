---
name: devstack
description: "Set up, start, stop, or check the podman-based local dev stack (DB, API, UI) of a workspace, a folder with several repos. Use for 'devstack up/down', 'run the stack', 'start the local stack', 'set up a dev stack for this workspace'. Up/down with the live dashboard needs a Rex terminal (REX_BLOCK set)."
---

# devstack

Repeatable local dev stack. Podman only. Files are `compose.yaml`, `Containerfile*`, `podman compose`. No docker naming.

```
<workspace>/            folder with several repos (e.g. ~/Code/my-product)
├── <repo>/ ...
├── .devstack/          ALL stack files. Not in any repo.
│   ├── compose.yaml
│   ├── Containerfile.dev   (only if needed)
│   └── ui/entrypoint.sh, ui/proxy.conf.json
└── .scratchpad/        non-tech notes. Not part of the stack.
```

## Run (`.devstack/` exists)

```sh
SK=~/.agents/skills/devstack/scripts
rex --timeout 10m do $SK/devstack.lua op=up   dir="$PWD"   # machine start if needed, compose up -d, tab `.devstack <name>` with a live dashboard
rex --timeout 10m do $SK/devstack.lua op=down dir="$PWD"   # compose down (volumes kept), then close tab
rex --timeout 10m do $SK/devstack.lua op=restart dir="$PWD" # new containers for all services (migrations run again, volumes kept)
rex do $SK/devstack.lua op=dash dir="$PWD"                 # open the dashboard tab again, change no container
rex do $SK/devstack.lua op=ls dir="$PWD"                   # state per service
```

- `dir` = any folder inside the workspace. The script searches upward for `.devstack/compose.yaml`.
- `--timeout 10m`: Rex waits 10 s per request by default. `up` and `down` can pull or build images.
- Cards follow the service order in `compose.yaml`. The tab is `.devstack <name>`, with `name:` from `compose.yaml`. `up` replaces only the tab of the same workspace. The tab opens as the first tab of the session.
- Check Rex first: `REX_BLOCK` is set. If not, use the plain way below.
- Plain way (mixed logs): `cd <workspace>/.devstack && podman compose up`.
- After `up`: read `ports:` in `compose.yaml`. Tell the user the URLs (e.g. `http://localhost:<ui-port>`).
- First UI start runs `npm ci`. It takes minutes. Say so.

## Read the dashboard

The dashboard is a Rex block, `rex-devtools.stack.dashboard`, from `blocks/stack.lua`. It has the look and the keys of the `rexagents` skill. It never changes a container. It reads new log lines every second. A zoomed card has a list of all services on its left if the pane is wide enough.

- One card per service: name, image, published port, live log, state.
- `●` running, a turning mark starting, `✔` finished (one-shot), `?` unhealthy, `✗` failed, `·` no container.
- Log lines with an error are red. Log lines with a warning are yellow.
- Top line: `LIVE`, `STARTING`, `PROBLEM` (a service failed or is unhealthy), `STOPPED`, or `PODMAN OFF`.
- Web addresses in the log are links. If a plain click does nothing, use ⌘-click.
- Keys: `1`-`9` zoom, `n` and `p` next and previous, `0` or Esc grid, `q` quit. When zoomed: `j` and `k` scroll, `g` oldest, `G` newest, `l` full log.
- `l` opens the full log of the zoomed service in a Rex pane beside the dashboard, with search and scrollback. It follows one container. After a restart of the stack, open it again.
- `c` pastes the latest error of the zoomed service into a Claude pane of the same Rex session, and moves the focus there. It does not press Enter. Without an error it pastes the last 30 lines. It prefers a Claude pane that works inside the workspace. It types nothing while Claude waits for an answer.
- `q` closes the tab. The containers continue to run.

To read the state yourself, capture the pane. `op=ls` and `op=up` give its ID as `dashboard`. The capture is empty until a Rex app shows the tab once.

```sh
rex capture -b <dashboard> --trim
```

## Command palette (Rex)

Actions in `rex/actions.lua`, category "Devstack":

| Action | Title | Does |
|---|---|---|
| `devstack_up` | Devstack: Start | `op=up`, detached, log `~/.cache/devstack/up.log` |
| `devstack_down` | Devstack: Stop | `op=down`, log `~/.cache/devstack/down.log` |
| `devstack_restart` | Devstack: Restart | `op=restart`, log `~/.cache/devstack/restart.log` |
| `devstack_dash` | Devstack: Open Dashboard | `op=dash`, log `~/.cache/devstack/dash.log` |
| `devstack_status` | Devstack: Status | `op=ls`, read-only list |

Each takes optional `dir`. Restart makes new containers for all services and does not build images. After a change to a `Containerfile`, run `podman compose build` in `.devstack/` first. Without `dir`: workspaces = folders under `ROOTS` (top of `actions.lua`, default `~/Code`) with `.devstack/compose.yaml`. Several → pick list.

Setup on a new machine: run `install.sh` of the rex-devtools repo. It links this folder to `~/.agents/skills/devstack` and `~/.claude/skills/devstack`, the actions to `~/.config/rex/devstack.lua`, and the dashboard blocks to `~/.config/rex/rexblocks`. It needs Rex server 1.1.0-preview.2 or later.

CLI test: `rex do devstack_up dir=<workspace>`.

## Set up a new workspace

1. Find the repos in the workspace. Read in each:

| File | Gives |
|---|---|
| `compose*.yaml`, `docker-compose*` | existing services, ports |
| `Dockerfile*` | API image, build secrets |
| `package.json`, `nx.json`, `angular.json` | UI project, serve command |
| `proxy.conf*.json`, `vite.config.*` | proxy target, UI port |
| `.env.example`, `pyproject.toml` | env vars, migration command |
| `~/.npmrc`, `echo $NODE_EXTRA_CA_CERTS` | private registry, CA |

2. Write `<workspace>/.devstack/` from `templates/` (this skill folder). Replace each `<placeholder>`. Delete unused services. Enable an optional block (corporate CA, `~/.npmrc`, Kendo) only if the project needs it and the host path exists. Keep the `127.0.0.1:` prefix on ports.
3. Pin `name: <project>-dev` in `compose.yaml`. Volume names depend on it. Never rename it later.
4. `chmod +x ui/entrypoint.sh`.
5. Ask the user before any step with side effects:
   - migrations on a volume with real data
   - deleting or re-creating a volume
   - publishing a port already in use
6. Build and start: `podman compose build`, then `op=up`. Check with `op=ls`.
7. Tell the user what was written and the URLs.

Templates:

| File | Use |
|---|---|
| `templates/compose.yaml` | postgres + migrate + api + ui |
| `templates/ui/entrypoint.sh` | Angular + Nx start steps (Kendo step off by default) |
| `templates/ui/proxy.conf.json` | `/api` → `api:<port>` |
| `templates/Containerfile.dev.md` | when and how to derive a Containerfile.dev |

## Pitfalls

| Symptom | Fix |
|---|---|
| `SELF_SIGNED_CERT_IN_CHAIN` in npm | Corporate CA. Mount `~/.certs/<ca>.pem` read-only. Set `NODE_EXTRA_CA_CERTS` to the mount path. Host value: `echo $NODE_EXTRA_CA_CERTS`. |
| npm `E401` | Tokens live in `~/.npmrc`. Mount read-only at `/root/.npmrc`. Never copy it into an image. |
| Kendo license banner or watermark | Mount `~/.telerik` read-only at `/root/.telerik`. Enable the `npx kendo-ui-license activate` line in `ui/entrypoint.sh`. |
| Wrong native binaries (macOS host `node_modules`) | Put `node_modules`, `.angular`, `.nx` in named volumes. Run `npm ci` only when `package-lock.json` changes (marker file). |
| No auto-reload | File events do not reach the podman VM. Use `--poll=1000` and `--host=0.0.0.0`. |
| "Waiting for `<task>` in another nx process" | A killed container left records. Run `rm -rf .nx/workspace-data` at start. |
| `depends_on` error "is not a valid container" | podman-compose creates a service after a one-shot (migrate) ends. Drop `depends_on` on that service. |
| Recreate after config change failed midway | `podman compose down`, then `up`. |
| postgres initdb "directory exists but is not empty" | The volume came from another PG major. PG18 mounts at `/var/lib/postgresql`, not `/data`. Match the image major to the volume. Never wipe it. |
| Repo image needs a build secret (e.g. `private_repo_token`) | Write a `Containerfile.dev` without that stage. Turn the feature flag off. See `templates/Containerfile.dev.md`. |
| UI proxy gets connection refused | In a container, `localhost` is the container. Target the service name: `api:8000`. |
| Port already in use | `op=up` fails and prints the podman error with the port. Find the program: `lsof -nP -iTCP:<port> -sTCP:LISTEN`. Ask the user before you stop it. |
| `podman` cannot connect to machine | Machine name is not `default`. Run `podman machine list`. Start the right one. |

## Rules

- Never run `podman compose down -v`.
- Never prune volumes without asking the user.
- Never put dev stack files inside a repo.
- Never copy secrets (`~/.npmrc`, certs, `~/.telerik`) into an image or into `.devstack/`. Mount them.
