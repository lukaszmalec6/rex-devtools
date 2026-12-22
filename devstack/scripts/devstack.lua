-- Run a workspace's podman compose dev stack with one Rex tab ".devstack <name>" per workspace
-- (<name> = `name:` in compose.yaml). It opens as the first tab. The tab shows the block of blocks/stack.lua: one live card per compose service.
--
-- usage (run inside a Rex terminal; --timeout because up/down can pull or build images):
--   rex --timeout 10m do devstack.lua op=up   dir="$PWD"   start machine + stack, (re)create the tab
--   rex --timeout 10m do devstack.lua op=down dir="$PWD"   podman compose down (keeps volumes), then close the tab
--   rex --timeout 10m do devstack.lua op=restart dir="$PWD"
--                                                          recreate all containers, (re)create the tab
--   rex do devstack.lua op=dash dir="$PWD"                 (re)open the tab, change no container
--   rex do devstack.lua op=ls dir="$PWD"                   container state per service
--
-- dir: start folder. It and its parents are searched for .devstack/compose.yaml.
-- All podman commands run with cwd = that .devstack folder.
-- Stateless: the tab is found by its label in the session of the pane this runs in.

local TAB_PREFIX = ".devstack"
local DASH_FLAVOR = "rex-devtools.stack.dashboard"
local DASH_LABEL = "devstack-dash"

local function die(msg) error("devstack.lua: " .. msg, 0) end

local function shq(s) return "'" .. tostring(s):gsub("'", "'\\''") .. "'" end

local function trim(s) return (s or ""):gsub("^%s+", ""):gsub("%s+$", "") end

-- run a shell command line in folder `cwd`; returns the rex.exec result
local function sh(cwd, cmd)
  return rex.exec({ "sh", "-c", "cd " .. shq(cwd) .. " && " .. cmd })
end

-- find .devstack folder: search dir and its parents --------------------------------------------

local function find_devstack(start)
  if not start or start == "" then die("dir= is required") end
  local r = rex.exec({ "sh", "-c", "cd " .. shq(start) .. " && pwd -P" })
  if not r or not r.ok then die("no such folder: " .. start) end
  local d = trim(r.stdout)
  while true do
    local f = d .. "/.devstack/compose.yaml"
    if rex.exec({ "test", "-f", f }).ok then return d .. "/.devstack" end
    if d == "/" or d == "" then break end
    d = d:match("^(.*)/[^/]*$")
    if d == "" then d = "/" end
  end
  die("no .devstack/compose.yaml in " .. start .. " or its parents")
end

-- podman -----------------------------------------------------------------------------------------

local function ensure_machine()
  if rex.exec({ "podman", "info" }).ok then return nil end
  local r = rex.exec({ "podman", "machine", "list", "--format", "json" })
  if not r.ok then die("podman machine list failed: " .. trim(r.stderr)) end
  local list = rex.json.decode(r.stdout) or {}
  local name
  for _, m in ipairs(list) do
    if m.Default then name = m.Name end
  end
  if not name then die("no default podman machine") end
  name = name:gsub("%*$", "")
  local s = rex.exec({ "podman", "machine", "start", name })
  if not s.ok then die("podman machine start " .. name .. " failed: " .. trim(s.stderr)) end
  if not rex.exec({ "podman", "info" }).ok then die("podman still not reachable after machine start") end
  return name
end

-- position of each service in compose.yaml (podman lists services alphabetically, cards follow the file)
local function file_order(dir)
  local order, n, inside = {}, 0, false
  local f = io.open(dir .. "/compose.yaml", "r")
  if not f then return order end
  for line in f:lines() do
    if line:match("^services:%s*$") then
      inside = true
    elseif line:match("^%S") then
      inside = false
    elseif inside then
      local name = line:match("^  ([%w_.-]+):%s*$")
      if name then n = n + 1; order[name] = n end
    end
  end
  f:close()
  return order
end

local function services_and_project(dir)
  local r = sh(dir, "podman compose config --services 2>/dev/null")
  if not r.ok then die("podman compose config --services failed: " .. trim(r.stderr)) end
  local services = {}
  for line in r.stdout:gmatch("[^\n]+") do
    if line:match("%S") then services[#services + 1] = trim(line) end
  end
  local order = file_order(dir)
  table.sort(services, function(a, b) return (order[a] or 999) < (order[b] or 999) end)
  local c = sh(dir, "podman compose config 2>/dev/null")
  if not c.ok then die("podman compose config failed: " .. trim(c.stderr)) end
  local project = c.stdout:match("^name:%s*([^\n]-)%s*\n") or c.stdout:match("\nname:%s*([^\n]-)%s*\n")
  if not project or project == "" then die("no name: in podman compose config") end
  return services, (project:gsub("^[\"']", ""):gsub("[\"']$", ""))
end

-- Containers are found by their compose labels, not by name: docker-compose names them
-- <project>-<service>-1, podman-compose names them <project>_<service>_1. Both set these labels.
local PS_FORMAT = '{{.Names}}|{{.Label "com.docker.compose.oneoff"}}'

local function ps_argv(project, service)
  return { "podman", "ps", "-a",
    "--filter", "label=com.docker.compose.project=" .. project,
    "--filter", "label=com.docker.compose.service=" .. service,
    "--format", PS_FORMAT }
end

-- container name of a service, or nil. Skips `compose run` containers (oneoff=True).
local function container_name(project, service)
  local r = rex.exec(ps_argv(project, service))
  if not r or not r.ok then return nil end
  for line in r.stdout:gmatch("[^\n]+") do
    local name, oneoff = line:match("^([^|,]+)[^|]*|(.*)$")
    if name and trim(oneoff) ~= "True" then return name end
  end
  return nil
end

-- container state: running | exited (N) | created | missing | other status
local function container_state(name)
  if not name then return "missing" end
  local r = rex.exec({ "podman", "inspect", "-f", "{{.State.Status}} {{.State.ExitCode}}", name })
  if not r.ok then return "missing" end
  local status, code = trim(r.stdout):match("^(%S+)%s+(%S+)$")
  if status == "exited" then return "exited (" .. code .. ")" end
  return status or "missing"
end

-- rex tabs ---------------------------------------------------------------------------------------

-- tab label of a workspace: ".devstack <name>". Read from the file, so it works without podman.
-- Without a `name:` line, <name> is the workspace folder.
local function tab_label(dir)
  local name
  local f = io.open(dir .. "/compose.yaml", "r")
  if f then
    for line in f:lines() do
      name = line:match("^name:%s*[\"']?([^%s\"'#]+)")
      if name then break end
    end
    f:close()
  end
  return TAB_PREFIX .. " " .. (name or dir:match("([^/]+)/%.devstack$") or "stack")
end

-- windows with this workspace's tab label in this session
local function devstack_windows(dir)
  local label = tab_label(dir)
  local v, err = rex.session.view {}
  if not v then die("session.view failed: " .. tostring(err)) end
  local found = {}
  for _, w in ipairs(v.windows or {}) do
    if w.label == label then found[#found + 1] = w.window_id end
  end
  return found
end

local function close_tabs(ids)
  local closed = {}
  for _, id in ipairs(ids) do
    local _, err = rex.session.close_window { window_id = id }
    if err then die("close_window failed: " .. tostring(err)) end
    closed[#closed + 1] = id
  end
  return closed
end

-- ops --------------------------------------------------------------------------------------------

local function open_tab(dir, machine)
  local services, project = services_and_project(dir)
  if #services == 0 then die("no services in compose.yaml") end

  local old = devstack_windows(dir)
  local label = tab_label(dir)

  -- The new tab takes the focus only when it replaces the tab that is in view.
  local view = rex.session.view {} or {}
  local in_view = false
  for _, id in ipairs(old) do if id == view.active_window_id then in_view = true end end
  local w, err = rex.session.new_window { focus = in_view, window_label = label, layout = { block = {
    flavor = DASH_FLAVOR, label = DASH_LABEL, options = { project = project, services = table.concat(services, ","), dir = dir } } } }
  if not w then die("new_window failed: " .. tostring(err)) end

  -- The devstack tab is always the first tab.
  local first = view.windows and view.windows[1]
  if first then
    local _, failed = rex.session.move_window { window_id = w.window_id, before_window_id = first.window_id }
    if failed then rex.log("warn", "devstack: cannot move the tab to the first place: " .. tostring(failed)) end
  end

  -- Close the old tab last: this script may run in one of its panes.
  close_tabs(old)

  return { tab = label, window = w.window_id, dir = dir, project = project, machine_started = machine, dashboard = w.block_ids[1], services = services }
end

local function up(dir, options)
  local machine = ensure_machine()
  local r = sh(dir, "podman compose up -d" .. (options or "") .. " 2>&1")
  if not r.ok then
    pcall(open_tab, dir, machine) -- the dashboard shows which service has the problem
    die("podman compose up -d failed:\n" .. trim(r.stdout) .. trim(r.stderr))
  end
  return open_tab(dir, machine)
end

-- New containers for all services, also for the one-shot ones like migrate. Volumes stay. It does not build images.
local function restart(dir) return up(dir, " --force-recreate") end

local function down(dir)
  -- Compose first: if it fails, the dashboard stays. The tab may also hold the pane this runs in.
  local r = sh(dir, "podman compose down 2>&1")
  if not r.ok then die("podman compose down failed (tab kept):\n" .. trim(r.stdout) .. trim(r.stderr)) end
  local closed = close_tabs(devstack_windows(dir))
  return { tab = tab_label(dir), dir = dir, closed_windows = closed, compose_down = true }
end

local function ls(dir)
  local out = { tab = tab_label(dir), dir = dir }
  if not rex.exec({ "podman", "info" }).ok then
    out.machine = "stopped"
    out.note = "podman machine not running: containers unknown"
    return out
  end
  local services, project = services_and_project(dir)
  out.project = project

  -- panes of this workspace's tab, by label
  local wins = {}
  for _, id in ipairs(devstack_windows(dir)) do wins[id] = true end
  out.tab_present = next(wins) ~= nil
  local panes = {}
  local lb = rex.session.list_blocks {}
  for _, b in ipairs(lb and lb.blocks or {}) do
    if b.window_id and wins[b.window_id] then panes[b.label] = b.block_id end
  end

  out.dashboard = panes[DASH_LABEL] or false
  out.services = {}
  for _, s in ipairs(services) do
    out.services[s] = { container = container_state(container_name(project, s)) }
  end
  return out
end

-- main -------------------------------------------------------------------------------------------

if not rex.block_id then die("not inside a Rex terminal (no block): run it from your own pane") end
local function dash(dir)
  if not rex.exec({ "podman", "info" }).ok then die("podman machine not running: use op=up") end
  return open_tab(dir)
end

local ops = { up = up, down = down, ls = ls, restart = restart, dash = dash }
local fn = ops[rex.args.op or ""]
if not fn then die("op= must be up, down, restart, dash or ls") end
local dir = find_devstack(rex.args.dir and tostring(rex.args.dir) or os.getenv("PWD"))
return fn(dir)
