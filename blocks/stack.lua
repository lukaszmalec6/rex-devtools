---@diagnostic disable: undefined-global, deprecated
-- stack.lua: a block that shows the services of one podman compose project. It never changes a container.
-- devstack.lua opens it. By hand: rex block new rex-devtools.stack.dashboard '{"project":"NAME","services":"api,ui","dir":"FOLDER"}'
local ui = require("rexblocks.cards")
local T, N, S, add = ui.T, ui.N, ui.S, ui.add
local floor, max, min = math.floor, math.max, math.min
local TERMINAL = "com.superlogical.terminal"

local function run(self, ...) return rex.exec({ ... }, { env = { PATH = self.path }, timeout = 20 }) end
local function json(r) local ok, v = pcall(rex.json.decode, r and r.ok and r.stdout or ""); return ok and type(v) == "table" and v or nil end

---------------------------------------------------------------- logs
local function log_color(s)
  local l = s:lower()
  for _, w in ipairs { "error", "fatal", "panic", "traceback" } do if l:find("%f[%a]" .. w .. "%f[%A]") then return "red" end end
  if l:find("exception%f[%A]") or l:find('http/[%d.]+" 5%d%d') then return "red" end
  return (l:find("%f[%a]warn%f[%A]") or l:find("%f[%a]warning%f[%A]")) and "yellow" or "plain"
end
-- Reads the new log lines of all services at the same time. A block cannot keep "podman logs -f" open, because a command ends with its callback.
local function read_logs(self)
  local job = {}
  for _, s in ipairs(self.services) do
    if s.id and (s.id ~= s.read_id or s.up or s.was_up) then
      if s.read_id and s.id ~= s.read_id then s.last = nil; add(s, "magenta", "── new container ──") end
      job[s] = rex.exec.start({ "podman", "logs", "-t", s.last and "--since=" .. s.last or "--tail=300", s.id }, { env = { PATH = self.path }, timeout = 20 })
      s.read_id, s.was_up = s.id, s.up
    end
  end
  for s, h in pairs(job) do
    local r = h:wait(20)
    local new = {}
    for line in (S(r and r.stdout) .. "\n" .. S(r and r.stderr)):gmatch("[^\n]+") do
      if line:find("^%d%d%d%d%-%d%d%-%d%dT%S+ ") and (not s.last or line:match("^%S+") > s.last) then new[#new + 1] = line end
    end
    table.sort(new) -- puts the lines of stdout and stderr in the order of their time
    for _, line in ipairs(new) do
      local time, words = line:match("^(%S+) (.*)$"); words = ui.clean(words); s.last = time
      if words ~= "" then add(s, log_color(words), words) end
    end
  end
end

---------------------------------------------------------------- state
-- running, starting, unhealthy, done, failed, created (never started), or waiting (no container)
local function state_of(c)
  local st, status = S(c.State):lower(), S(c.Status):lower()
  if st == "running" then return status:find("unhealthy", 1, true) and "unhealthy" or status:find("starting", 1, true) and "starting" or "running" end
  if st == "exited" or st == "stopped" then return N(c.ExitCode) == 0 and "done" or "failed" end
  return st == "created" and "created" or "starting"
end
local function read_containers(self)
  local list = json(run(self, "podman", "ps", "-a", "--filter", "label=com.docker.compose.project=" .. self.options.project, "--format", "json"))
  self.podman = list and "on" or "off"
  local found = {}
  for _, c in ipairs(list or {}) do
    local l = T(c.Labels); local s = self.by_name[S(l["com.docker.compose.service"])]
    if s and S(l["com.docker.compose.oneoff"]) ~= "True" then
      found[s] = true
      if s.id == S(c.Id) and s.started > 0 and N(c.StartedAt) > s.started then add(s, "magenta", "── restarted ──") end
      s.state, s.code, s.restarts, s.id = state_of(c), N(c.ExitCode), N(c.Restarts), S(c.Id)
      s.image, s.started, s.finished = S(c.Image):match("([^/]+)$") or "", N(c.StartedAt), N(c.ExitedAt)
      local ports, seen = {}, {}
      for _, p in ipairs(T(c.Ports)) do for i = 0, max(1, N(p.range)) - 1 do
        local port = floor(N(p.host_port) + i)
        if N(p.host_port) > 0 and not seen[port] then
          seen[port] = true
          ports[#ports + 1] = ":" .. port
        end
      end end
      if ports[1] then s.ports = ports end -- a stopped container has no list: the last one stays
    end
  end
  for _, s in ipairs(self.services) do
    if not found[s] then s.state, s.id, s.cpu, s.mem = "waiting", nil, nil, 0 end
    s.up = s.state == "running" or s.state == "starting" or s.state == "unhealthy"
  end
end

local UNIT = { B = 1, KB = 1e3, MB = 1e6, GB = 1e9, KIB = 1024, MIB = 1024 ^ 2, GIB = 1024 ^ 3 }
local TIME = { h = 3600, m = 60, s = 1, ms = 1e-3, us = 1e-6 }
local function read_stats(self)
  local argv = { "podman", "stats", "--no-stream", "--format", "json" }
  for _, s in ipairs(self.services) do if s.up then argv[#argv + 1] = s.id end end
  if #argv == 5 then return end
  local now = rex.time.now()
  for _, x in ipairs(json(run(self, unpack(argv))) or {}) do for _, s in ipairs(self.services) do
    if s.id and S(x.id) ~= "" and s.id:sub(1, #x.id) == x.id then
      local n, u = S(x.mem_usage):match("^%s*([%d.]+)%s*(%a+)"); s.mem = n and tonumber(n) * (UNIT[u:upper()] or 1) or 0
      -- cpu_percent is the average since the start. The load now is the growth of cpu_time since the last sample.
      local used, last = 0, s.sample
      for v, t in S(x.cpu_time):gmatch("([%d.]+)(%a+)") do used = used + tonumber(v) * (TIME[t] or 0) end
      s.sample = { now, used, s.id }
      s.cpu = last and last[3] == s.id and used >= last[2] and (used - last[2]) / (now - last[1]) * 100 or nil
    end
  end end
end

---------------------------------------------------------------- screen
local COLOR = { running = "green", starting = "yellow", done = "green", failed = "red", unhealthy = "magenta" }
local MARK = { running = "●", done = "✔", failed = "✗", unhealthy = "?" }
local WORD = { waiting = "no container", done = "finished", created = "not started" }
local function mem(n) return n >= 1e9 and ("%.1fGB"):format(n / 1e9) or ("%dMB"):format(floor(n / 1e6 + 0.5)) end
local function card(s, now)
  local right, foot = { s.image ~= "" and s.image or nil }, { s.state == "failed" and "exit " .. floor(s.code) or WORD[s.state] or s.state }
  for _, port in ipairs(s.ports) do right[#right + 1] = port end
  if s.up then
    foot[#foot + 1] = "up " .. ui.dur(now - s.started)
    foot[#foot + 1] = "cpu " .. (s.cpu and ("%.1f%%"):format(s.cpu) or "…"); foot[#foot + 1] = mem(s.mem)
  elseif s.finished > 0 and (s.state == "done" or s.state == "failed") then foot[#foot + 1] = ui.dur(now - s.finished) .. " ago" end
  if s.restarts > 0 then foot[#foot + 1] = floor(s.restarts) .. " restarts" end
  local mark = MARK[s.state] or "·"; if s.state == "starting" then mark = nil end
  return { name = s.name, color = COLOR[s.state] or "dim", mark = mark, right = table.concat(right, " · "), foot = table.concat(foot, " · "), log = s.log }
end
local function view(self)
  local now, count, cpu, memory, first, cards = os.time(), {}, 0, 0, nil, {}
  for i, s in ipairs(self.services) do
    count[s.state] = (count[s.state] or 0) + 1
    cpu, memory = cpu + (s.cpu or 0), memory + s.mem
    if s.up then first = min(first or s.started, s.started) end
    cards[i] = card(s, now)
  end
  local function c(k) return count[k] or 0 end
  local up = c("running") + c("starting") + c("unhealthy")
  local mode = self.podman == "off" and "PODMAN OFF" or not self.podman and "READING" or c("failed") + c("unhealthy") > 0 and "PROBLEM"
    or c("starting") + c("created") > 0 and "STARTING" or up > 0 and "LIVE" or "STOPPED"
  local status = { mode, self.options.project, up .. " of " .. #cards .. " up" }
  if c("done") > 0 then status[#status + 1] = c("done") .. " finished" end
  if c("failed") > 0 then status[#status + 1] = c("failed") .. " failed" end
  if first then status[#status + 1] = ui.dur(now - first); status[#status + 1] = ("cpu %.1f%%"):format(cpu); status[#status + 1] = mem(memory) end
  return { status = status, sections = { { cards = cards } } }
end

---------------------------------------------------------------- keys of a zoomed service. They return a message for the bottom line.
local function open_log(self, i)
  local s = self.services[i]
  if not s.id then return s.name .. " has no container" end
  local _, err = rex.session.new_split { anchor_id = self.id, direction = "horizontal", side = "after", focus = true, layout = { block = {
    flavor = TERMINAL .. ".shell", label = "log: " .. s.name,
    options = { command = { "podman", "logs", "-f", s.id }, env = { PATH = self.path }, exit = { on_completion = false } } } } }
  return err and "Rex did not open the pane: " .. tostring(err) or nil
end

ui.block {
  name = "rex-devtools.stack.dashboard", title = "Devstack", description = "The services of one podman compose project, live.",
  options = { project = "string", services = "string", dir = "string?" },
  view = view, keys = { l = { label = "full log", run = open_log } },
  create = function(self)
    self.services, self.by_name = {}, {}
    for name in self.options.services:gmatch("[^,%s]+") do
      local s = { name = name, state = "waiting", image = "", ports = {}, log = {}, restarts = 0, mem = 0, started = 0, finished = 0 }
      self.services[#self.services + 1] = s; self.by_name[name] = s
    end
    self:set_title(self.options.project)
    local n = 0
    self:every(1, function()
      self.path = self.path or rex.exec.login_path()
      if n % 2 == 0 then read_containers(self) end
      if n % 4 == 0 then read_stats(self) end
      read_logs(self); n = n + 1; self:redraw()
    end)
  end,
}
