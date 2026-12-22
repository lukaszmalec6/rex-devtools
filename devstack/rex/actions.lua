-- Rex command-palette actions for the devstack skill.
--
-- Defines 5 actions (category "Devstack"): devstack_up, devstack_down, devstack_rebuild, devstack_dash, devstack_status.
-- They call scripts/devstack.lua (op=up|down|rebuild|dash|ls) and pick the workspace for you.
--
-- Loaded by Rex through ~/.config/rex/init.lua:  require("devstack")
-- ~/.config/rex/devstack.lua is a symlink to this file (require only reads files beside init.lua).
-- After you edit this file, run:  rex config reload

-- Folders searched for workspaces (a workspace has .devstack/compose.yaml, depth <= 3).
local ROOTS = { os.getenv("HOME") .. "/Code" }

local HOME = os.getenv("HOME")
local SCRIPT = HOME .. "/.agents/skills/devstack/scripts/devstack.lua"
-- Folder of the rex binary. The server's login shell does not have it in PATH.
local REX_DIR = HOME .. "/Library/Application Support/com.superlogical.rex/RexServer/Versions/Current/Rex Server.app/Contents/MacOS"
local PATH_FIX = "export PATH=" .. "\"" .. REX_DIR .. ":$PATH\"; "
local LOGDIR = HOME .. "/.cache/devstack"

local function shq(s) return "'" .. tostring(s):gsub("'", "'\\''") .. "'" end

local function trim(s) return (s or ""):gsub("^%s+", ""):gsub("%s+$", "") end

-- last lines of a file, for error messages
local function tail(path, n)
  local r = rex.exec({ "tail", "-n", tostring(n or 20), path })
  return r and trim(r.stdout) or "(no log)"
end

-- workspaces: folders under ROOTS that contain .devstack/compose.yaml -------------------------

local function list_workspaces()
  local found, seen = {}, {}
  for _, root in ipairs(ROOTS) do
    -- compose.yaml at depth <= 5 = workspace at depth <= 3 (root/a/b/c/.devstack/compose.yaml)
    local r = rex.exec({ "find", root, "-maxdepth", "5", "-name", "node_modules", "-prune",
      "-o", "-path", "*/.devstack/compose.yaml", "-type", "f", "-print" })
    for line in ((r and r.stdout) or ""):gmatch("[^\n]+") do
      local ws = line:gsub("/%.devstack/compose%.yaml$", "")
      if not seen[ws] then seen[ws] = true; found[#found + 1] = ws end
    end
  end
  table.sort(found)
  return found
end

-- returns workspace path, or nil when the person cancelled the pick
local function choose_workspace(args)
  if args.dir and args.dir ~= "" then return args.dir end
  local list = list_workspaces()
  rex.log("info", "devstack: " .. #list .. " workspace(s) found")
  if #list == 0 then
    error("devstack: no workspace found. Looked for .devstack/compose.yaml under: "
      .. table.concat(ROOTS, ", "), 0)
  end
  if #list == 1 then return list[1] end
  local items = {}
  for _, ws in ipairs(list) do
    items[#items + 1] = { id = ws, title = ws:match("([^/]+)$") or ws, subtitle = ws, icon = "folder" }
  end
  local pick, why = rex.ui.pick { title = "Devstack workspace", placeholder = "Filter workspaces", items = items }
  if pick == nil then
    if why ~= "cancelled" then rex.log("warn", "devstack: pick ended: " .. tostring(why)) end
    return nil
  end
  return pick
end

-- up / down / rebuild / dash: run the CLI detached (an action has 30 s, up can take minutes) ---------------------

local function run_op(ctx, op, args)
  -- optional services= (rebuild only)
  local extra = (op == "rebuild" and args.services and args.services ~= "") and (" services=" .. shq(args.services)) or ""
  local dir = choose_workspace(args)
  if not dir then return end

  rex.exec({ "mkdir", "-p", LOGDIR })
  local log = LOGDIR .. "/" .. op .. ".log"
  -- login shell: PATH has podman and rex. REX_BLOCK tells the script which session to use.
  local cmd = PATH_FIX .. "rex --timeout 10m do " .. shq(SCRIPT) .. " op=" .. op .. " dir=" .. shq(dir) .. extra
    .. " > " .. shq(log) .. " 2>&1"
  rex.log("info", "devstack " .. op .. ": " .. cmd)
  local h, err = rex.exec.start({ "/bin/zsh", "-lc", cmd }, { detach = true, env = { REX_BLOCK = ctx.block_id } })
  if not h then error("devstack " .. op .. ": cannot start: " .. tostring(err), 0) end

  local r = h:wait(25)
  if r == nil then
    rex.log("warn", "devstack " .. op .. ": still running after 25 s, log: " .. log)
    return { started = true, log = log }
  end
  if not r.ok then
    error("devstack " .. op .. " failed:\n" .. tail(log, 20), 0)
  end
  local f = io.open(log, "r")
  local out = f and trim(f:read("*a")) or ""
  if f then f:close() end
  local ok, parsed = pcall(rex.json.decode, out)
  return ok and parsed or { done = true, log = log }
end

-- status: read-only list of services -------------------------------------------------------------

local function status(ctx, args)
  local dir = choose_workspace(args)
  if not dir then return end

  local cmd = PATH_FIX .. "rex do " .. shq(SCRIPT) .. " op=ls dir=" .. shq(dir) .. " --json"
  local r, err = rex.exec({ "/bin/zsh", "-lc", cmd }, { env = { REX_BLOCK = ctx.block_id }, timeout = 20 })
  if not r then error("devstack status: " .. tostring(err), 0) end
  if not r.ok then error("devstack status failed:\n" .. trim(r.stderr .. r.stdout), 0) end
  local data = rex.json.decode(r.stdout)

  local items = {}
  for name, s in pairs(data.services or {}) do
    items[#items + 1] = { id = name, title = name,
      detail = s.container,
      subtitle = data.dashboard and "in the dashboard" or s.pane and "log pane open" or "no tab open",
      icon = name:match("postgres") and "database" or "server" }
  end
  table.sort(items, function(a, b) return a.id < b.id end)
  if #items == 0 then
    items[1] = { id = "none", title = data.note or "no services", icon = "server" }
  end
  rex.ui.pick { title = "Devstack: " .. (data.project or dir), items = items, confirm = "Close" }
  return data
end

-- actions ----------------------------------------------------------------------------------------

local common = {
  category = "Devstack",
  keywords = "podman compose stack",
  args = { dir = "string?", services = "string?" },
}

local function define(name, title, run)
  local a = { name = name, title = title, run = run }
  for k, v in pairs(common) do a[k] = v end
  rex.action(a)
end

define("devstack_up", "Devstack: Start", function(ctx, args) return run_op(ctx, "up", args) end)
define("devstack_down", "Devstack: Stop", function(ctx, args) return run_op(ctx, "down", args) end)
define("devstack_rebuild", "Devstack: Rebuild", function(ctx, args) return run_op(ctx, "rebuild", args) end)
define("devstack_dash", "Devstack: Open Dashboard", function(ctx, args) return run_op(ctx, "dash", args) end)
define("devstack_status", "Devstack: Status", status)
