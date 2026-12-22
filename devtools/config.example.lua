-- Settings of the devtools palette actions. Copy to ~/.config/devtools/config.lua.
-- Every setting is optional. The values here are the defaults, except where a comment says "example".
return {
  roots = { "~/Code" },        -- folders that hold projects (a git repo, a compose file, or a workspace with several repos makes a project)
  folders = {},                -- example: { "~/notes" }. Single folders that are projects too
  depth = 3,                   -- how deep to search below a root
  tab = "Claude",              -- the name of the tab that holds the panes
  -- The panes of a new session. The first is on the left. The others are stacked on the right.
  -- example with a shell: { { label = "claude", command = "claude" }, { label = "shell" } }
  panes = {
    { label = "claude", command = "claude" },
  },
  stack = "up",                -- "up": start the devstack of the project. "dash": only open its dashboard. false: nothing
  projects = {
    -- example, by folder name:
    -- ["my-app"] = { tab = "Work", stack = "dash", panes = { { label = "claude", command = "claude" }, { label = "tests", command = "npm test", cwd = "web" } } },
  },
}
