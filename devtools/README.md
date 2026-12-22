# devtools

Two Rex command palette actions for any project. They are in the category "Dev".

| Action | Title | Does |
|---|---|---|
| `project_open` | Project: Open… | Lists your projects. Goes to the session of the project, or creates it. |
| `project_close` | Project: Close… | Stops the stack of an open project, closes its session, and removes what you tick. |

## Project: Open…

```
pick a project ──► a session with its name is open? ──yes──► go to it
                                │
                                no
                                ▼
                   new session: tab "Claude" with one Claude pane
                                + the devstack tab, if the project has a stack
```

- A project is a folder with a git repo or a compose file, below one of the `roots` (default `~/Code`).
- A workspace is a project too. It is a folder that has a `.devstack/`, or 2 or more different repos directly in it. Its session starts in the workspace folder. Its repos stay in the list.
- A root is never a workspace. To list it, add it to `folders`.
- Open projects are first. The others follow by last activity.
- The stack is the `.devstack/` in the project, or the one in a parent folder whose `compose.yaml` uses the project.
- The stack starts in the background. Its log is `~/.cache/devtools/stack.log`.
- The action finds a session by its name. It does not find a session that you named differently.

## Project: Close…

```
pick an open project ──► one list ──► stop the stack ──► close the session ──► remove the ticked items
                         [x] Stop the stack and close the session
                         [ ] node_modules          Folder
                         [ ] an image of the stack
                         [ ] a volume of the stack VOLUME
```

- A project is open if it has a session, or if its stack runs. The project of the current session is first.
- Only the first line is ticked at the start. ⌘-Return confirms.
- The list has only items of this project:
  - known install and build folders, such as `node_modules`, if git ignores them and tracks no file in them. For a workspace, these are the folders of all its repos
  - images of its compose file that no container of another stack uses
  - volumes of its compose file
- If you tick a volume, a second question names the volumes before the action deletes them.
- The stack stays if another project with an open session uses it.
- The close ends all programs in the session. The first line says so if Claude is working.
- If the stack does not stop, the session stays and nothing is removed.
- The log is `~/.cache/devtools/close.log`.

## Settings

Copy `config.example.lua` to `~/.config/devtools/config.lua`. The actions read it on every run. It sets the root folders, the tab name and the panes of a new session, and exceptions for single projects.

## Without a person

```sh
rex do project_open list=true            # the projects
rex do project_open name=<label>         # create the session (only the app can show it)
rex do project_close list=true           # the open projects
rex do project_close name=<label> list=true          # what a close does, and the items with their ids
rex do project_close name=<label>                    # close, remove nothing
rex do project_close name=<label> remove=<id>,<id>   # close and remove. Volumes also need volumes=true
```

## Install

Run `install.sh` in the main folder of the repo. The stack start needs the devstack skill, which the script installs too.
