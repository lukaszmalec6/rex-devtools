-- Run a workspace's podman compose dev stack with one Rex tab ".devstack <name>" per workspace
-- (<name> = `name:` in compose.yaml). It opens as the first tab. The tab shows dash.lua: one live card per compose service.
-- With view=panes, the tab has one plain log pane per service instead.
--
-- usage (run inside a Rex terminal; --timeout because up/down can pull or build images):
--   rex --timeout 10m do devstack.lua op=up   dir="$PWD"   start machine + stack, (re)create the tab
--   rex --timeout 10m do devstack.lua op=down dir="$PWD"   podman compose down (keeps volumes), then close the tab
--   rex --timeout 10m do devstack.lua op=rebuild dir="$PWD" [services=api,migrate]
--                                                          build images, recreate containers, re-run one-shot
--                                                          services (migrations), recreate the tab
--   rex do devstack.lua op=dash dir="$PWD"                 (re)open the tab, change no container
--   rex do devstack.lua op=ls dir="$PWD"                   container state + tab/pane per service
--
-- up, rebuild, and dash take view=panes.
-- dir: start folder. It and its parents are searched for .devstack/compose.yaml.
-- All podman commands run with cwd = that .devstack folder.
-- Stateless: the tab is found by its label in the session of the pane this runs in.

local TAB_PREFIX = ".devstack"
local SHELL_FLAVOR = "com.superlogical.terminal.shell"
local DASH_LABEL = "devstack-dash"
local DASH = (debug.getinfo(1, "S").source:gsub("^@", ""):match("^(.*)/[^/]*$") or ".") .. "/dash.lua"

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

-- position of each service in compose.yaml (podman lists services alphabetically, panes follow the file)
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

-- per service: has build:, image:, one-shot (restart: "no"). Parsed from compose.yaml.
local function service_info(dir)
  local info, cur, inside = {}, nil, false
  local f = io.open(dir .. "/compose.yaml", "r")
  if not f then return info end
  for line in f:lines() do
    if line:match("^services:%s*$") then
      inside = true
    elseif line:match("^%S") then
      inside = false
    elseif inside then
      local name = line:match("^  ([%w_.-]+):%s*$")
      if name then
        cur = {}; info[name] = cur
      elseif cur then
        if line:match("^    build:") then cur.build = true end
        local img = line:match("^    image:%s*(%S+)")
        if img then cur.image = img end
        if line:match("^    restart:%s*[\"']?no[\"']?%s*$") then cur.oneshot = true end
      end
    end
  end
  f:close()
  return info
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

-- pane that waits for the container, follows its logs, then leaves a shell
local function pane(service, project, dir)
  local shell = os.getenv("SHELL") or "/bin/sh"
  local ps = {}
  for i, a in ipairs(ps_argv(project, service)) do ps[i] = shq(a) end
  local script = table.concat({
    "printf '\\033]0;%s\\007' " .. shq(service),
    "printf '\\n== %s ==\\n' " .. shq(service),
    "devstack_container() { " .. table.concat(ps, " ") ..
      " 2>/dev/null | grep -v '|True$' | head -n 1 | cut -d'|' -f1 | cut -d, -f1; }",
    -- wait until the container exists and is running or exited
    "until c=$(devstack_container) && [ -n \"$c\" ] && " ..
      "s=$(podman inspect -f '{{.State.Status}}' \"$c\" 2>/dev/null) && " ..
      "{ [ \"$s\" = running ] || [ \"$s\" = exited ]; }; do sleep 1; done",
    "podman logs -f \"$c\"",
    "code=$(podman inspect -f '{{.State.ExitCode}}' \"$c\" 2>/dev/null)",
    "printf '\\n[%s exited with %s]\\n' " .. shq(service) .. " \"${code:-?}\"",
    "exec \"$SHELL\" -l",
  }, "\n")
  return { block = { flavor = SHELL_FLAVOR, label = service, options = {
    command = { shell, "-lic", script }, cwd = dir, exit = { on_completion = false } } } }
end

-- one pane with the dashboard. The login shell puts podman in PATH.
local function dash_pane(project, services, dir)
  local bin = trim(rex.exec({ "sh", "-c", "command -v rex" }).stdout)
  if bin == "" then die("rex is not in PATH") end
  return { block = { flavor = SHELL_FLAVOR, label = DASH_LABEL, options = {
    command = { os.getenv("SHELL") or "/bin/sh", "-lc", 'exec "$@"', "devstack", bin, "do", DASH,
      "project=" .. project, "services=" .. table.concat(services, ","), "dir=" .. dir }, cwd = dir } } }
end

-- grid in row-major order: 2 columns, one row per two panes (last row may hold one pane)
local function grid(cells)
  local rows = {}
  for i = 1, #cells, 2 do
    if cells[i + 1] then
      rows[#rows + 1] = rex.layout.horizontal(0.5, cells[i], cells[i + 1])
    else
      rows[#rows + 1] = cells[i]
    end
  end
  -- stack rows with equal heights: first row gets 1/remaining
  local function stack(i)
    if i == #rows then return rows[i] end
    return rex.layout.vertical(1 / (#rows - i + 1), rows[i], stack(i + 1))
  end
  return stack(1)
end

-- ops --------------------------------------------------------------------------------------------

local function open_tab(dir, machine)
  local services, project = services_and_project(dir)
  if #services == 0 then die("no services in compose.yaml") end

  local old = devstack_windows(dir)
  local label = tab_label(dir)

  local panes = rex.args.view == "panes"
  local cells = {}
  if panes then
    for _, s in ipairs(services) do cells[#cells + 1] = pane(s, project, dir) end
  else
    cells[1] = dash_pane(project, services, dir)
  end
  -- The new tab takes the focus only when it replaces the tab that is in view.
  local view = rex.session.view {} or {}
  local in_view = false
  for _, id in ipairs(old) do if id == view.active_window_id then in_view = true end end
  local w, err = rex.session.new_window { focus = in_view, window_label = label, layout = grid(cells) }
  if not w then die("new_window failed: " .. tostring(err)) end

  -- The devstack tab is always the first tab.
  local first = view.windows and view.windows[1]
  if first then
    local _, failed = rex.session.move_window { window_id = w.window_id, before_window_id = first.window_id }
    if failed then rex.log("warn", "devstack: cannot move the tab to the first place: " .. tostring(failed)) end
  end

  -- Close the old tab last: this script may run in one of its panes.
  close_tabs(old)

  local out = { tab = label, window = w.window_id, dir = dir, project = project, machine_started = machine }
  if panes then
    out.panes = {}
    for i, s in ipairs(services) do out.panes[s] = w.block_ids[i] end
  else
    out.dashboard, out.services = w.block_ids[1], services
  end
  return out
end

-- "port 8000 is used by node (pid 123)" when the error says that an address is in use, or else ""
local function port_hint(text)
  local port = text:match(":(%d+): bind: address already in use") or text:match(":(%d+)[^\n]*already in use") or text:match(":(%d+)[^\n]*already allocated")
  if not port then return "" end
  local r = rex.exec({ "lsof", "-nP", "-sTCP:LISTEN", "-iTCP:" .. port, "-Fpc" })
  local out = r and r.stdout or ""
  local pid, command = out:match("p(%d+)"), out:match("\nc([^\n]+)")
  if not pid then return "Port " .. port .. " is already in use.\n" end
  if command == "gvproxy" then -- podman itself: another container has the port
    local c = rex.exec({ "podman", "ps", "--filter", "publish=" .. port, "--format", "{{.Names}}" })
    command = "the container " .. (c and trim(c.stdout):match("[^\n]+") or "?")
  end
  return "Port " .. port .. " is used by " .. command .. " (pid " .. pid .. ").\n"
end

local function up(dir)
  local machine = ensure_machine()
  local r = sh(dir, "podman compose up -d 2>&1")
  if not r.ok then
    local why = port_hint(r.stdout .. r.stderr)
    pcall(open_tab, dir, machine) -- the dashboard shows which service has the problem
    die(why .. "podman compose up -d failed:\n" .. trim(r.stdout) .. trim(r.stderr))
  end
  return open_tab(dir, machine)
end

-- rebuild: build images, recreate containers (one-shot ones like migrate run again), new tab.
-- services= (comma list) picks the services to recreate. If another service builds the image that a
-- picked service uses, that image is built too, but the other service does not run again.
-- Default: services with build: plus the services that use the same image. Volumes and other services (postgres, ui) stay untouched.
local function rebuild(dir, wanted)
  local machine = ensure_machine()
  local services, project = services_and_project(dir)
  local info = service_info(dir)

  local build, recreate = {}, {}
  if not next(info) then die("no services found in compose.yaml (service names need a 2-space indent)") end
  if wanted and wanted ~= "" then
    local want = {}
    for name in wanted:gmatch("[^,%s]+") do
      if not info[name] then die("unknown service: " .. name) end
      want[name] = true
    end
    local images = {} -- images that picked services use but do not build themselves
    for _, s in ipairs(services) do
      if want[s] then
        recreate[#recreate + 1] = s
        if info[s].image and not info[s].build then images[info[s].image] = true end
      end
    end
    for _, s in ipairs(services) do
      local i = info[s]
      if i and i.build and (want[s] or (i.image and images[i.image])) then build[#build + 1] = s end
    end
  else
    local images = {}
    for _, s in ipairs(services) do
      if info[s] and info[s].build then
        build[#build + 1] = s
        if info[s].image then images[info[s].image] = true end
      end
    end
    for _, s in ipairs(services) do
      local i = info[s]
      if i and (i.build or (i.image and images[i.image])) then recreate[#recreate + 1] = s end
    end
  end
  if #recreate == 0 then die("nothing to rebuild: no service with build: in compose.yaml") end

  if #build > 0 then
    local b = sh(dir, "podman compose build " .. table.concat(build, " ") .. " 2>&1")
    if not b.ok then die("podman compose build failed:\n" .. trim(b.stdout) .. trim(b.stderr)) end
  end

  -- file order: migrate before api. Wait for a one-shot service to end before the next one.
  for _, s in ipairs(recreate) do
    local r = sh(dir, "podman compose up -d --force-recreate --no-deps " .. s .. " 2>&1")
    if not r.ok then die("recreate " .. s .. " failed:\n" .. trim(r.stdout) .. trim(r.stderr)) end
    if info[s].oneshot then
      local c = container_name(project, s)
      if not c then die("no container found for " .. s .. " after recreate") end
      local w = rex.exec({ "podman", "wait", c })
      local code = trim(w.stdout)
      if not w.ok or code ~= "0" then
        local l = rex.exec({ "podman", "logs", "--tail", "20", c })
        die(s .. " exited with " .. code .. ":\n" .. trim(l.stdout) .. trim(l.stderr))
      end
    end
  end

  local out = open_tab(dir, machine)
  out.built, out.recreated = build, recreate
  return out
end

local function down(dir)
  -- Compose first: if it fails, the log panes stay. The tab may also hold the pane this runs in.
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
    out.services[s] = { container = container_state(container_name(project, s)),
      pane = panes[s] or false }
  end
  return out
end

-- main -------------------------------------------------------------------------------------------

if not rex.block_id then die("not inside a Rex terminal (no block): run it from your own pane") end
local function dash(dir)
  if not rex.exec({ "podman", "info" }).ok then die("podman machine not running: use op=up") end
  return open_tab(dir)
end

local ops = { up = up, down = down, ls = ls, rebuild = rebuild, dash = dash }
local fn = ops[rex.args.op or ""]
if not fn then die("op= must be up, down, rebuild, dash or ls") end
local dir = find_devstack(rex.args.dir and tostring(rex.args.dir) or os.getenv("PWD"))
if rex.args.op == "rebuild" then return rebuild(dir, rex.args.services and tostring(rex.args.services)) end
return fn(dir)
