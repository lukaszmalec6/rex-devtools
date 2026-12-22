-- Rex command-palette actions for any project (category "Dev"):
--   project_open  "Project: Open…"   pick a project, go to its session, or create the session
--   project_close "Project: Close…"  stop the stack of an open project, close its session, and remove what you tick
--
-- Loaded by ~/.config/rex/init.lua:  require("devtools")
-- Your folders and layouts are in ~/.config/devtools/config.lua (see config.example.lua). It is read on every run.
-- After you edit this file, run:  rex config reload

local HOME = os.getenv("HOME")
local CONFIG = HOME .. "/.config/devtools/config.lua"
local DEVSTACK = HOME .. "/.agents/skills/devstack/scripts/devstack.lua"
local LOGDIR = HOME .. "/.cache/devtools"
local SHELL = os.getenv("SHELL") or "/bin/zsh"
local FLAVOR = "com.superlogical.terminal.shell"
-- The login shell of the server may not have rex in PATH.
local REX_PATH = 'export PATH="' .. HOME .. '/Library/Application Support/com.superlogical.rex/RexServer/Versions/Current/Rex Server.app/Contents/MacOS:$PATH"; '

local DEFAULTS = {
  roots = { "~/Code" },  -- folders that hold projects
  folders = {},          -- single folders that are projects too
  depth = 3,             -- how deep to search below a root
  tab = "Claude",        -- the name of the tab that holds the panes
  panes = { { label = "claude", command = "claude" } },
  stack = "up",          -- "up": start the devstack of the project, "dash": only open its dashboard, false: nothing
  projects = {},         -- by folder name: { tab = ..., panes = ..., stack = ... }
}

---------------------------------------------------------------- helpers
local function T(x) return type(x) == "table" and x or {} end
local function N(x) return type(x) == "number" and x or 0 end
local function S(x) return type(x) == "string" and x or "" end
local function shq(s) return "'" .. tostring(s):gsub("'", "'\\''") .. "'" end
local function trim(s) return (S(s):gsub("^%s+", ""):gsub("%s+$", "")) end
local function expand(p) return (p:gsub("^~", HOME):gsub("/+$", "")) end
local function tilde(p) return p:sub(1, #HOME) == HOME and "~" .. p:sub(#HOME + 1) or p end
local function base(p) return p:match("([^/]+)$") or p end
local function plain(s) return (s:gsub("%p", "%%%0")) end
local function slurp(p) local f = io.open(p, "r"); if not f then return nil end; local s = f:read("*a"); f:close(); return s end
local function exists(p) local f = io.open(p, "r"); if f then f:close() end; return f ~= nil end
-- A login shell, so that podman and other tools are in PATH.
local function shell(cmd) return { "/bin/zsh", "-lc", cmd } end
local function sh(cmd) local r = rex.exec(shell(cmd)); return r and r.stdout or "", r and r.ok end
local function ago(t)
  local d = os.time() - t
  if d < 3600 then return "now" elseif d < 86400 then return math.floor(d / 3600) .. "h ago" end
  return math.floor(d / 86400) .. "d ago"
end

local function config()
  local c = {}
  for k, v in pairs(DEFAULTS) do c[k] = v end
  if exists(CONFIG) then
    local ok, mine = pcall(dofile, CONFIG)
    if not ok or type(mine) ~= "table" then error("devtools: " .. CONFIG .. " must return a table: " .. tostring(mine), 0) end
    for k, v in pairs(mine) do
      if DEFAULTS[k] == nil then error("devtools: unknown setting in " .. CONFIG .. ": " .. tostring(k), 0) end
      c[k] = v
    end
  end
  return c
end

---------------------------------------------------------------- projects
-- The branch, read from the .git folder, or from the .git file of a worktree.
local function branch_of(path)
  local dir = path .. "/.git"
  local link = S(slurp(dir)):match("^gitdir: ([^\n]+)")
  if link then dir = link:sub(1, 1) == "/" and link or path .. "/" .. link end
  local head = S(slurp(dir .. "/HEAD"))
  return head:match("^ref: refs/heads/([^\n]+)") or head:match("^(%x%x%x%x%x%x%x)"), dir
end

-- A project is a folder with a git repo or a compose file, a workspace, or a folder from the config.
-- A workspace is a folder that has a .devstack, or 2 or more different repos directly in it.
local function list_projects(c)
  local found = {}
  local function add(path, git) found[path] = { path = path, own = true, git = git or (found[path] and found[path].git) } end
  local function add_workspace(path) found[path] = found[path] or { path = path }; found[path].workspace = true end
  local roots = {}
  for _, r in ipairs(c.roots) do roots[#roots + 1] = shq(expand(r)) end
  if #roots > 0 then
    local out = sh("find " .. table.concat(roots, " ") .. " -mindepth 2 -maxdepth " .. math.floor(c.depth + 1)
      .. " \\( -name node_modules -prune \\) -o \\( -name .git -print -prune \\) -o \\( -name .devstack -type d -print -prune \\) -o \\( -name 'compose.y*ml' -o -name 'docker-compose.y*ml' \\) -type f -print 2>/dev/null")
    for line in out:gmatch("[^\n]+") do
      local dir, name = line:match("^(.*)/([^/]+)$")
      local below = dir
      for _, r in ipairs(c.roots) do local e = expand(r); if dir:sub(1, #e + 1) == e .. "/" then below = dir:sub(#e + 1) end end
      if not below:find("/.", 1, true) then -- not in hidden folders
        if name ~= ".devstack" then add(dir, name == ".git") elseif exists(line .. "/compose.yaml") then add_workspace(dir) end
      end
    end
  end
  for _, f in ipairs(c.folders) do add(expand(f), exists(expand(f) .. "/.git/HEAD")) end

  local is_root, repos, different = {}, {}, {}
  for _, r in ipairs(c.roots) do is_root[expand(r)] = true end
  for path, p in pairs(found) do
    if p.git then
      local _, dir = branch_of(path)
      if not dir:find("/modules/", 1, true) then repos[#repos + 1] = path end -- a submodule is a part of its repo
      local up, repo = path:match("^(.*)/[^/]+$"), dir:gsub("/worktrees/[^/]+$", "") -- worktrees of one repo count once
      different[up] = different[up] or { n = 0 }
      if not different[up][repo] then different[up][repo] = true; different[up].n = different[up].n + 1 end
    end
  end
  for up, d in pairs(different) do if d.n > 1 and not is_root[up] then add_workspace(up) end end
  table.sort(repos)

  local list, count, stat = {}, {}, {}
  for path, p in pairs(found) do
    local inside = false -- a compose file or a workspace inside another project is a part of that project
    if not p.git then
      local up = path:match("^(.*)/[^/]+$")
      while up and up ~= "" do if found[up] and found[up].own then inside = true; break end; up = up:match("^(.*)/[^/]+$") end
      for _, f in ipairs(c.folders) do if expand(f) == path then inside = false end end
    end
    if not inside then
      list[#list + 1] = p; count[base(path)] = (count[base(path)] or 0) + 1
      local dir; p.branch, dir = branch_of(path)
      p.files = p.branch and { dir .. "/logs/HEAD", dir .. "/index" } or { path }
      if p.workspace and not p.git then -- its last activity is the last activity of its repos
        p.repos = {}
        for _, r in ipairs(repos) do
          if r:sub(1, #path + 1) == path .. "/" then
            local _, d = branch_of(r)
            p.repos[#p.repos + 1] = r; p.files[#p.files + 1] = d .. "/logs/HEAD"; p.files[#p.files + 1] = d .. "/index"
          end
        end
      end
      for _, f in ipairs(p.files) do stat[#stat + 1] = shq(f) end
    end
  end
  local time = {}
  if #stat > 0 then for t, f in sh("stat -f '%m %N' " .. table.concat(stat, " ") .. " 2>/dev/null"):gmatch("(%d+) ([^\n]+)") do time[f] = tonumber(t) end end
  local sessions = {}
  for _, s in ipairs(T(T(rex.call("session.list", {})).sessions)) do sessions[s.label] = s.session_id end
  for _, p in ipairs(list) do
    p.name = base(p.path)
    p.label = count[p.name] > 1 and base(p.path:match("^(.*)/")) .. "/" .. p.name or p.name
    p.session = sessions[p.label]
    p.time = 0; for _, f in ipairs(p.files) do p.time = math.max(p.time, time[f] or 0) end
  end
  table.sort(list, function(a, b)
    if (a.session ~= nil) ~= (b.session ~= nil) then return a.session ~= nil end
    if a.time ~= b.time then return a.time > b.time end
    return a.path < b.path
  end)
  return list
end

-- The .devstack folder of a project: its own, or one in a parent folder whose compose.yaml uses this project.
local function find_stack(path)
  if exists(path .. "/.devstack/compose.yaml") then return path end
  local up, rel = path:match("^(.*)/[^/]+$"), base(path)
  while up and #up > #HOME do
    local text = slurp(up .. "/.devstack/compose.yaml")
    if text then return (text:gsub("\n%s*#[^\n]*", "") .. "\n"):find("%.%./" .. plain(rel) .. "[/:\"'%s]") and up or nil end
    up, rel = up:match("^(.*)/[^/]+$"), base(up) .. "/" .. rel
  end
end

local function pane(spec, cwd)
  local o = { cwd = spec.cwd and (spec.cwd:sub(1, 1):find("[/~]") and expand(spec.cwd) or cwd .. "/" .. spec.cwd) or cwd }
  -- When the command ends, the pane stays open with a shell.
  if spec.command then o.command = { SHELL, "-lic", spec.command .. '\nexec "$SHELL" -l' } end
  return { block = { flavor = FLAVOR, label = spec.label or "shell", options = o } }
end
-- The first pane is on the left. The others are stacked on the right.
local function layout(specs, cwd)
  local function stack(i)
    if i == #specs then return pane(specs[i], cwd) end
    return rex.layout.vertical(1 / (#specs - i + 1), pane(specs[i], cwd), stack(i + 1))
  end
  if #specs == 1 then return pane(specs[1], cwd) end
  return rex.layout.horizontal(0.5, pane(specs[1], cwd), stack(2))
end

local function go_to(ctx, session)
  -- Only the app can change the session on the screen. From the CLI there is no app to ask.
  if ctx.origin == "palette" or ctx.origin == "key" then rex.client.queue("session.select", { session_id = session }) end
end

-- What the list shows after the path: the branch, or the number of repos in a workspace.
local function kind_of(p)
  if p.repos then return "workspace, " .. #p.repos .. (#p.repos == 1 and " repo" or " repos") end
  return p.branch
end

local function project_open(ctx, args)
  local c = config()
  local list = list_projects(c)
  if args.list then
    local out = {}
    for i, p in ipairs(list) do out[i] = { label = p.label, path = p.path, branch = p.branch, repos = p.repos and #p.repos, open = p.session ~= nil, stack = find_stack(p.path) } end
    return out
  end
  if #list == 0 then error("devtools: no projects in " .. table.concat(c.roots, ", ") .. ". Set roots in " .. CONFIG, 0) end
  local id = args.name
  if not id then
    local items = {}
    for i, p in ipairs(list) do
      local sub = { tilde(p.path) }; sub[2] = kind_of(p); if p.time > 0 then sub[#sub + 1] = ago(p.time) end
      items[i] = { id = p.path, title = p.label, subtitle = table.concat(sub, " · "), icon = p.branch and "branch" or "folder", detail = p.session and "open" or nil }
    end
    id = rex.ui.pick { title = "Open project", placeholder = "Filter projects", items = items }
    if not id then return end
  end
  local p
  for _, x in ipairs(list) do if x.path == id or x.label == id then p = x; break end end
  if not p then error("devtools: no project named " .. id, 0) end
  if p.session then go_to(ctx, p.session); return { session = p.session, created = false } end

  local own = T(c.projects[p.label] or c.projects[p.name])
  local specs = own.panes or c.panes
  if #specs == 0 then error("devtools: panes is empty in " .. CONFIG, 0) end
  local made, err = rex.call("session.create", { label = p.label, initial_windows = { { window_label = own.tab or c.tab, layout = layout(specs, p.path) } } })
  if not made then error("devtools: cannot create the session: " .. tostring(err), 0) end

  local mode = own.stack; if mode == nil then mode = c.stack end
  local ws = mode and find_stack(p.path)
  if ws and exists(DEVSTACK) then
    rex.exec { "mkdir", "-p", LOGDIR }
    local log = LOGDIR .. "/stack.log"
    rex.exec.start(shell(REX_PATH .. "rex --timeout 10m do " .. shq(DEVSTACK) .. " op=" .. shq(mode) .. " dir=" .. shq(ws) .. " > " .. shq(log) .. " 2>&1"),
      { detach = true, env = { REX_BLOCK = made.initial_windows[1].block_ids[1], REX_SESSION = false } })
  end
  go_to(ctx, made.session_id)
  return { session = made.session_id, created = true, stack = ws or nil }
end

---------------------------------------------------------------- close a project
-- Folders that a tool fills again. The list shows one only if git ignores it and tracks no file in it.
local REFILLED = { "node_modules", ".venv", "venv", ".angular", ".nx", ".next", ".nuxt", ".svelte-kit", ".turbo", ".parcel-cache", ".gradle",
  ".pytest_cache", ".mypy_cache", ".ruff_cache", ".tox", "dist", "build", "target" }
local UNIT = { B = 1, KB = 1e3, MB = 1e6, GB = 1e9, TB = 1e12 }
local function bytes(s) local n, u = S(s):match("^([%d.]+)%s*(%a+)$"); return n and tonumber(n) * (UNIT[u:upper()] or 1) or 0 end
local function size(n) if n >= 1e9 then return ("%.1f GB"):format(n / 1e9) elseif n >= 1e6 then return ("%d MB"):format(math.floor(n / 1e6 + 0.5)) end return ("%d KB"):format(math.ceil(n / 1e3)) end
local function label_of(x, key) return S(T(x.Labels)["com.docker.compose.project" .. key]) end

-- The compose folders of a project: its devstack, and a compose file in the project folder.
local function compose_dirs(p)
  local dirs, ws = {}, find_stack(p.path)
  if ws then dirs[1] = { dir = ws .. "/.devstack", ws = ws } end
  for _, f in ipairs { "compose.yaml", "compose.yml", "docker-compose.yaml", "docker-compose.yml" } do
    if exists(p.path .. "/" .. f) then dirs[#dirs + 1] = { dir = p.path }; break end
  end
  return dirs
end

-- Open projects: they have a session, or containers of their stack run.
local function list_open(c, here)
  local r = rex.exec(shell("podman ps -a --format json"))
  local containers = r and r.ok and T(rex.json.decode(r.stdout)) or nil -- nil: podman is not running
  local open = {}
  for _, p in ipairs(list_projects(c)) do
    p.dirs = compose_dirs(p)
    for _, d in ipairs(p.dirs) do
      for _, x in ipairs(containers or {}) do
        if label_of(x, ".working_dir") == d.dir then d.used = true; if x.State == "running" then d.running, p.running = true, true end end
      end
    end
    if p.session or p.running then open[#open + 1] = p end
  end
  for i, p in ipairs(open) do if here and p.session == here then table.insert(open, 1, table.remove(open, i)); break end end
  -- A stack stays when another project with a session uses it too.
  for _, p in ipairs(open) do for _, d in ipairs(p.dirs) do for _, o in ipairs(open) do
    if o ~= p and o.session then for _, e in ipairs(o.dirs) do if e.dir == d.dir then d.kept_for = o.label end end end
  end end end
  return open, containers
end

-- What each session shows: a pane of every tab, and the program that is busy now.
-- An action can read only its own session, so a short script runs in each session.
local LOOK = [[
local out = { tabs = {} }
for _, w in ipairs((rex.session.view {} or {}).windows or {}) do
  local first = ((w.layers or {})[1] or {}).blocks
  out.tabs[#out.tabs + 1] = { label = w.label, block = w.focused_block_id or first and first[1] and first[1].block_id }
end
for _, b in ipairs((rex.session.list_blocks {} or {}).blocks or {}) do
  local st = rex.block.call("com.superlogical.terminal", "program_status", { block_id = b.block_id })
  for _, r in ipairs(st and st.records or {}) do if r.state == "working" then out.busy = r.owner and r.owner.name or "a program" end end
end
return out]]
local function look()
  local job, seen = {}, {}
  for _, s in ipairs(T(T(rex.call("session.list", {})).sessions)) do
    job[s.session_id] = rex.exec.start(shell(REX_PATH .. "rex do -e " .. shq(LOOK) .. " -s " .. shq(s.session_id) .. " --json"), { timeout = 8 })
  end
  for id, h in pairs(job) do local r = h:wait(9); seen[id] = r and r.ok and T(rex.json.decode(r.stdout)) or {} end
  return seen
end
-- One pane of each session that shows the dashboard tab of this workspace, and any other pane.
local function dashboard_panes(ws, sessions)
  local text = "\n" .. S(slurp(ws .. "/.devstack/compose.yaml"))
  local name = text:match("\nname:%s*[\"']?([^%s\"'#]+)") or base(ws)
  local tabs, any = {}, nil
  for _, s in pairs(sessions) do
    for _, w in ipairs(T(s.tabs)) do
      any = any or w.block
      if w.label == ".devstack " .. name and w.block then tabs[#tabs + 1] = w.block; break end
    end
  end
  return tabs, any
end

-- Everything that belongs only to this project. Slow commands run at the same time.
local function leftovers(p, containers)
  local items, job = {}, {}
  local function start(key, cmd) job[key] = rex.exec.start(shell(cmd), { timeout = 10 }) end
  local names = {}
  for i, n in ipairs(REFILLED) do names[i] = "-name " .. shq(n) end
  local repos = p.repos or p.branch and { p.path } or {}
  for i, repo in ipairs(repos) do
    start("folders" .. i, "cd " .. shq(repo) .. " && find . -mindepth 1 -maxdepth 4 -name .git -prune -o -type d \\( " .. table.concat(names, " -o ") .. " \\) -prune -print 2>/dev/null"
      .. " | git -c core.quotePath=false check-ignore --stdin | while IFS= read -r d; do [ -z \"$(git ls-files -- \"$d\" | head -n 1)\" ] && du -sk \"$d\"; done; true")
  end
  if containers then
    start("df", "podman system df -v")
    for i, d in ipairs(p.dirs) do if not d.kept_for then start("config" .. i, "cd " .. shq(d.dir) .. " && podman compose config --format json 2>/dev/null") end end
  end
  local got = {}
  for k, h in pairs(job) do local r = h:wait(12); got[k] = r and r.ok and r.stdout or nil end

  for i, repo in ipairs(repos) do for kb, d in S(got["folders" .. i]):gmatch("(%d+)%s+%./([^\n]+)") do
    d = (repo .. "/" .. d):sub(#p.path + 2)
    items[#items + 1] = { id = "folder:" .. d, title = d, subtitle = "Folder · git ignores it · an install or a build fills it again", icon = "folder", bytes = tonumber(kb) * 1024, cmd = "rm -rf " .. shq(p.path .. "/" .. d) }
  end end
  local volume_size, in_volumes = {}, false
  for line in S(got.df):gmatch("[^\n]+") do
    if line:find("^VOLUME NAME") then in_volumes = true
    elseif in_volumes then local name, s = line:match("^(%S+)%s+%d+%s+(%S+)%s*$"); if name then volume_size[name] = bytes(s) end end
  end
  local seen = {}
  for i in ipairs(p.dirs) do
    local conf = got["config" .. i] and T(rex.json.decode(got["config" .. i])) or {}
    local project, wanted = S(conf.name), {}
    for service, s in pairs(T(conf.services)) do
      local image = S(s.image) ~= "" and s.image or project .. "-" .. service
      wanted[#wanted + 1] = "podman image inspect --format '{{.Id}} {{.Size}} " .. (s.build and "built" or "pulled") .. " {{index .RepoTags 0}}' " .. shq(image) .. " 2>/dev/null"
    end
    local out = #wanted > 0 and sh(table.concat(wanted, "; ") .. "; true") or ""
    for id, n, kind, name in out:gmatch("(%x+) (%d+) (%a+) (%S+)") do
      local shared = seen[id]; seen[id] = true
      for _, x in ipairs(containers or {}) do if S(x.ImageID) == id and label_of(x, "") ~= project then shared = true end end
      if not shared then
        items[#items + 1] = { id = "image:" .. name, title = name:gsub("^docker%.io/library/", ""), icon = "package", bytes = tonumber(n),
          subtitle = "Image · " .. (kind == "built" and "the next start builds it again" or "the next start downloads it again"), cmd = "podman rmi " .. shq(name) }
      end
    end
    for _, v in pairs(T(conf.volumes)) do
      local name = S(v.name)
      if volume_size[name] and not v.external and not seen[name] then
        seen[name] = true
        items[#items + 1] = { id = "volume:" .. name, title = name, subtitle = "VOLUME · its data is lost for good", icon = "database", bytes = volume_size[name], volume = true, cmd = "podman volume rm " .. shq(name) }
      end
    end
  end
  local function rank(x) return x.volume and 1 or 0 end -- volumes are last
  table.sort(items, function(a, b) if rank(a) ~= rank(b) then return rank(a) < rank(b) end; if a.bytes ~= b.bytes then return a.bytes > b.bytes end; return a.id < b.id end)
  return items
end

local function project_close(ctx, args)
  local open, containers = list_open(config(), ctx.session_id)
  if args.list and not args.name then -- only print the open projects, like project_open
    local out = {}
    for i, p in ipairs(open) do out[i] = { label = p.label, path = p.path, session = p.session ~= nil, stack = p.running or false } end
    return out
  end
  local by_person = not args.name
  local id = args.name
  if by_person then
    local rows = {}
    for i, p in ipairs(open) do
      local what = {}; if p.session then what[1] = "session" end; if p.running then what[#what + 1] = "stack" end
      rows[i] = { id = p.path, title = p.label, subtitle = tilde(p.path) .. (kind_of(p) and " · " .. kind_of(p) or ""), icon = p.branch and "branch" or "folder", detail = table.concat(what, " + ") }
    end
    id = rex.ui.pick { title = #rows > 0 and "Close project" or "No project is open", placeholder = "Filter projects", items = rows }
    if not id then return end
  end
  local p
  for _, x in ipairs(open) do if x.path == id or x.label == id then p = x; break end end
  if not p then error("devtools: no open project named " .. id, 0) end

  -- What the close itself does
  local sessions = look()
  local down, kept, stops = {}, nil, false
  for _, d in ipairs(p.dirs) do
    local tabs, any = {}, nil
    if d.ws then tabs, any = dashboard_panes(d.ws, sessions) end
    if d.kept_for then kept = d.kept_for
    elseif d.ws and (d.used or tabs[1]) and containers and exists(DEVSTACK) then
      stops = true
      if not tabs[1] then tabs[1] = any end
      for _, b in ipairs(tabs) do down[#down + 1] = "REX_BLOCK=" .. shq(b) .. " rex --timeout 10m do " .. shq(DEVSTACK) .. " op=down dir=" .. shq(d.ws) end
    elseif d.used then stops = true; down[#down + 1] = "(cd " .. shq(d.dir) .. " && podman compose down)" end
  end
  local title = stops and (p.session and "Stop the stack and close the session" or "Stop the stack") or p.session and "Close the session" or "Nothing to stop"
  local notes = {}
  if p.session then local b = T(sessions[p.session]).busy; notes[1] = "Ends the programs in it" .. (b and ". " .. b .. " is working now" or "") end
  if kept then notes[#notes + 1] = "the stack stays, " .. kept .. " uses it" end
  local items = leftovers(p, containers)
  if #items > 0 then notes[#notes + 1] = "needed for the lines below" end
  if args.list then
    local out = {}
    for i, x in ipairs(items) do out[i] = { id = x.id, size = size(x.bytes), volume = x.volume or false } end
    return { project = p.label, close = title, notes = table.concat(notes, " · "), items = out }
  end

  local chosen = {}
  if by_person then
    local rows = { { id = "close", title = title, subtitle = table.concat(notes, " · "), icon = "terminal", selected = true } }
    for _, x in ipairs(items) do rows[#rows + 1] = { id = x.id, title = x.title, subtitle = x.subtitle, icon = x.icon, detail = size(x.bytes) } end
    chosen = rex.ui.pick { title = "Close " .. p.label .. ": tick what to remove too", placeholder = "Filter", multiple = true, confirm = "Close", items = rows }
    if not chosen or #chosen == 0 then return end
    local close = false
    for i = #chosen, 1, -1 do if chosen[i] == "close" then close = true; table.remove(chosen, i) end end
    if not close then error("devtools: nothing changed. Keep the first line ticked to close " .. p.label, 0) end
  else for x in S(args.remove):gmatch("[^,]+") do chosen[#chosen + 1] = trim(x) end end
  local by_id, picked, volumes = {}, {}, {}
  for _, x in ipairs(items) do by_id[x.id] = x end
  for _, x in ipairs(chosen) do
    local it = by_id[x] or error("devtools: not in the list: " .. x, 0)
    if it.volume then volumes[#volumes + 1] = it else picked[#picked + 1] = it end
  end
  if #volumes > 0 then
    local answer = args.volumes and "yes" or nil
    if by_person then
      local names = {}; for i, v in ipairs(volumes) do names[i] = v.title end
      answer = rex.ui.pick { title = "Delete the data in " .. #volumes .. " volume(s)?", items = {
        { id = "no", title = "Keep the volumes", subtitle = "Close the project and remove only the other items", icon = "database" },
        { id = "yes", title = "Delete the volumes", subtitle = table.concat(names, ", "), icon = "database" } } }
      if not answer then return end
    elseif not answer then error("devtools: volumes need volumes=true. Nothing changed", 0) end
    if answer == "yes" then for _, v in ipairs(volumes) do picked[#picked + 1] = v end end
  end

  -- Detached: the work continues when the session of this action closes. No podman command uses force.
  rex.exec { "mkdir", "-p", LOGDIR }
  local log = shq(LOGDIR .. "/close.log")
  local cmd = { REX_PATH .. ": > " .. log }
  -- If the stack does not stop, the session stays and nothing is removed.
  for _, d in ipairs(down) do cmd[#cmd + 1] = "if ! " .. d .. " >> " .. log .. " 2>&1; then echo stopfailed 0; exit 0; fi" end
  if p.session then cmd[#cmd + 1] = "if ! rex kill " .. shq(p.session) .. " >> " .. log .. " 2>&1; then echo stopfailed 0; exit 0; fi" end
  for i, x in ipairs(picked) do cmd[#cmd + 1] = "if " .. x.cmd .. " >> " .. log .. " 2>&1; then echo ok " .. i .. "; else echo failed " .. i .. "; fi" end
  cmd[#cmd + 1] = "echo closed 0"
  local h, err = rex.exec.start(shell(table.concat(cmd, "\n")), { detach = true })
  if not h then error("devtools: cannot start: " .. tostring(err), 0) end
  local r = h:wait(18)
  local shown = "Details: " .. tilde(LOGDIR) .. "/close.log"
  if not r then
    if by_person then rex.ui.pick { title = "Still closing " .. p.label .. ". " .. shown, items = {}, confirm = "Close" } end
    return { project = p.label, running = true, log = LOGDIR .. "/close.log" }
  end
  if not S(r.stdout):find("closed 0") then error("devtools: " .. p.label .. " did not close, and nothing was removed. " .. shown, 0) end
  local rows, freed, failed, out = {}, 0, 0, {}
  for word, i in r.stdout:gmatch("(%a+) (%d+)") do
    local x = picked[tonumber(i)]
    if x then
      if word == "ok" then freed = freed + x.bytes else failed = failed + 1 end
      rows[#rows + 1] = { id = x.id, title = (word == "ok" and "✔ " or "✗ ") .. x.title, subtitle = word ~= "ok" and "Not removed. " .. shown or nil, detail = size(x.bytes) }
      out[#out + 1] = { id = x.id, removed = word == "ok" }
    end
  end
  if by_person and #rows > 0 then rex.ui.pick { title = "Closed " .. p.label .. ", removed about " .. size(freed) .. (failed > 0 and ", " .. failed .. " failed" or ""), items = rows, confirm = "Close" } end
  return { project = p.label, closed = true, removed = out, freed = size(freed) }
end

---------------------------------------------------------------- actions
rex.action { name = "project_open", title = "Project: Open…", category = "Dev", keywords = "repo workspace session switch launcher claude",
  args = { name = "string?", list = "boolean?" }, run = project_open }
rex.action { name = "project_close", title = "Project: Close…", category = "Dev", keywords = "repo workspace session stop stack down clean up remove images volumes node_modules",
  args = { name = "string?", remove = "string?", volumes = "boolean?", list = "boolean?" }, run = project_close }
