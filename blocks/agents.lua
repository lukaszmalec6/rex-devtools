---@diagnostic disable: undefined-global, deprecated
-- agents.lua: reads the transcripts of Claude Code and shows agents as cards. It never writes to a session and never calls an API.
local ui = require("rexblocks.cards")
local T, N, S, clean = ui.T, ui.N, ui.S, ui.clean
local M = {}
local HOME = os.getenv("HOME")
M.PROJECTS = (os.getenv("CLAUDE_CONFIG_DIR") or HOME .. "/.claude") .. "/projects"

-- USD per million tokens: input, cache read. For every model, output is 5 times the input price, a 5-minute cache write 1.25 times,
-- and a 1-hour cache write 2 times. Source: platform.claude.com pricing page, 2026-12-22.
local PRICES = {}
for models, p in pairs {
  ["fable-5-2 mythos-5-2"] = { 8, 0.2 }, ["fable-5-1 mythos-5-1"] = { 10, 0.25 }, ["fable-5 mythos-5"] = { 10, 1 },
  ["opus-5-6 opus-5-5"] = { 4, 0.2 }, ["opus-5 opus-4-8 opus-4-7 opus-4-6 opus-4-5"] = { 5, 0.5 }, ["opus-4-1 opus-4"] = { 15, 1.5 },
  ["sonnet-5-6 sonnet-5-5"] = { 2, 0.1 }, ["sonnet-4-6 sonnet-4-5 sonnet-4"] = { 3, 0.3 }, ["haiku-5-5"] = { 0.1, 0.01 }, ["haiku-4-5"] = { 1, 0.1 },
} do for m in models:gmatch("%S+") do PRICES[m] = p end end

function M.quote(s) return "'" .. tostring(s):gsub("'", "'\\''") .. "'" end
function M.sh(cmd) local r = rex.exec { "sh", "-c", cmd }; return S(r and r.stdout) end
function M.lines(cmd) local t = {}; for l in M.sh(cmd):gmatch("[^\n]+") do t[#t + 1] = l end; return t end
function M.decode(s) local ok, v = pcall(rex.json.decode, s); return ok and v or nil end
function M.json_file(p) local f = io.open(p, "rb"); if not f then return nil end; local s = f:read("*a"); f:close(); return M.decode(s) end

function M.tool_line(name, i, cwd)
  i = T(i); local k, f = S(name):lower(), S(i.file_path or i.path)
  if S(cwd) ~= "" and f:sub(1, #cwd + 1) == cwd .. "/" then f = f:sub(#cwd + 2) elseif f:sub(1, #HOME) == HOME then f = "~" .. f:sub(#HOME + 1) end
  f = clean(f)
  if k == "poll" then return nil end
  if k == "repl" then return "dim", "▸ " .. clean(i.description or S(i.code):match("[^\n]+") or "script") end
  if k == "bash" then return "dim", "$ " .. clean((S(i.command):gsub("^%s*cd%s+[^&]-%s*&&%s*", "")):match("[^\n]+")) end
  if k == "write" then return "dim", "+ write " .. f .. " (" .. select(2, S(i.content):gsub("\n", "")) + 1 .. " lines)" end
  if k == "edit" then return "dim", "~ edit " .. f end
  if k == "read" then return "dim", "  read " .. f end
  if k == "grep" or k == "glob" then return "dim", "  " .. k .. " " .. clean(i.pattern) end
  if k == "agent" or k == "task" then return "dim", "→ start agent: " .. clean(i.description) end
  if k == "sendmessage" then return "dim", "→ message to agent: " .. clean(i.summary or i.message) end
  return "dim", "• " .. S(name):gsub("^mcp__(.-)__", "%1 ") .. " " .. clean(i.url or i.query or i.description or i.uid or i.skill)
end

---------------------------------------------------------------- one agent
local Agent = {}; Agent.__index = Agent
function M.new_agent(a)
  local d = { name = "?", model = "", effort = "", cwd = "", log = {}, msgs = {}, seen = {}, tools = 0, errors = 0,
    turns = 0, out = 0, ctx = 0, cost = 0, known = true, state = "waiting", offset = 0, rest = "" }
  for k, v in pairs(a) do d[k] = v end
  return setmetatable(d, Agent)
end
-- Sets the usage of one model response. Claude Code writes the same response several times, so the last one counts.
function Agent:usage(id, out, ctx, cost)
  local o = self.msgs[id]
  if o then self.out = self.out - o[1]; self.cost = self.cost - o[2] else self.turns = self.turns + 1 end
  self.msgs[id] = { out, cost or 0 }; self.out = self.out + out; self.cost = self.cost + (cost or 0); self.ctx = ctx
  if not cost then self.known = false end
end
function Agent:wants(line) return line:find('"type":"assistant"', 1, true) or line:find('"type":"user"', 1, true) end
function Agent:feed(r)
  if r.type ~= "assistant" and r.type ~= "user" then return end
  local m = T(r.message); local blocks, content = T(m.content), S(m.content)
  -- Slash commands, context summaries, and notes from Claude Code itself do not start work.
  local own = r.type == "user" and (r.isMeta == true or r.isCompactSummary == true or content:find("^%s*<command%-")
    or content:find("^%s*<local%-command") or content:find("^%s*<bash%-") or content:find("^This session is being continued from"))
  local t = S(r.timestamp) ~= "" and rex.time.parse(r.timestamp)
  if t and not own then self.first = self.first or t; self.last = math.max(self.last or 0, t) end
  if self.cwd == "" then self.cwd = S(r.cwd) end
  if r.type == "user" then
    if content ~= "" and not own then self.state = "working" end
    -- A tool that ends the turn, such as SubagentHandback, is the last record: no response with end_turn follows it.
    if r.toolEndsTurn == true then self.state = "done" end
    for _, b in ipairs(blocks) do
      if b.type == "text" and not own then self.state = S(b.text):find("^%[Request interrupted") and "done" or "working" end
      if b.type == "tool_result" and b.is_error == true then
        self.errors = self.errors + 1; local x = b.content
        ui.add(self, "red", "✗ " .. clean(S(type(x) == "table" and T(x[1]).text or x):sub(1, 400)))
      end
    end
    return
  end
  local real = m.model ~= "<synthetic>" -- tool calls inside a Code Mode script have the model <synthetic>
  if real and m.id and type(m.usage) == "table" then
    local u = m.usage
    self.model = S(m.model):gsub("^claude%-", "")
    local p = PRICES[self.model] or PRICES[(self.model:gsub("%-%d%d%d%d%d%d%d%d$", ""))]
    local input, w, h, cr, out = N(u.input_tokens), N(u.cache_creation_input_tokens), N(T(u.cache_creation).ephemeral_1h_input_tokens), N(u.cache_read_input_tokens), N(u.output_tokens)
    self:usage(m.id, out, input + w + cr, p and (p[1] * (input + (w - h) * 1.25 + h * 2 + out * 5) + p[2] * cr) / 1e6 or nil)
  end
  for _, b in ipairs(blocks) do
    if real and b.type == "text" and S(b.text):find("%S") then ui.add(self, "bold", clean(b.text), 3) end
    if b.type == "thinking" then local x = clean(b.thinking); ui.add(self, "dim", "∴ thinking" .. (x ~= "" and ": " .. x or "")) end
    if b.type == "tool_use" and b.id and not self.seen[b.id] then
      self.seen[b.id] = true
      local c, l = M.tool_line(b.name, b.input, self.cwd)
      if c then self.tools = self.tools + 1; ui.add(self, c, l) end
    end
  end
  if real then self.state = m.stop_reason == "end_turn" and "done" or "working" end
end
-- Reads the complete new lines since the last call. Rex stops a callback that computes for 1 second, so it reads until the time stop.
-- The next call reads the rest.
function Agent:refresh(stop)
  local f = io.open(self.file, "rb"); if not f then return end
  f:seek("set", self.offset)
  while rex.time.monotonic() < stop do
    local data = f:read(65536); if not data then self.loaded = true; break end
    self.offset = self.offset + #data; data = self.rest .. data
    local last = data:find("\n[^\n]*$") or 0
    self.rest = data:sub(last + 1)
    for line in data:sub(1, last):gmatch("[^\n]+") do if self:wants(line) then self:feed(T(M.decode(line))) end end
  end
  f:close()
end

---------------------------------------------------------------- one session: the orchestrator and its native subagents
function M.find_session(id)
  if id and not id:match("^[%w%-]+$") then return nil end
  if id then return M.lines("ls -t " .. M.quote(M.PROJECTS) .. "/*/" .. id .. "*.jsonl 2>/dev/null | head -n 1")[1] end
  local f = M.lines("ls -t " .. M.quote(M.PROJECTS) .. "/*/*/subagents/*.jsonl 2>/dev/null | head -n 1")[1]
  return f and f:gsub("/subagents/[^/]*$", ".jsonl") or nil
end
-- Claude Code keeps the files of all subagents of a session. With minutes, the group skips the files without a change in that time.
-- A skipped subagent appears when it writes again.
function M.native_group(file, minutes)
  local list = "find " .. M.quote((file:gsub("%.jsonl$", ""))) .. "/subagents -maxdepth 1 -name '*.jsonl'" .. (minutes and " -mmin -" .. minutes or "") .. " -exec ls -tr {} + 2>/dev/null"
  local g = { key = file, title = "native · session " .. file:match("([^/]*)%.jsonl$"):sub(1, 8), known = {}, agents = { M.new_agent { name = "orchestrator", file = file } } }
  function g:discover() -- adds the agents that started since the last call
    for _, f in ipairs(M.lines(list)) do
      local m = not self.known[f] and M.json_file((f:gsub("%.jsonl$", ".meta.json")))
      if m then
        self.known[f] = true
        self.agents[#self.agents + 1] = M.new_agent { name = clean(m.description or m.agentType or "agent"), model = S(m.model), effort = S(m.effort), file = f }
      end
    end
  end
  return g
end
---------------------------------------------------------------- screen
local QUIET = 600 -- seconds without a new message

local function kfmt(n) return n >= 1e6 and ("%.1fM"):format(n / 1e6) or n >= 1e3 and ("%dK"):format(math.floor(n / 1e3 + 0.5)) or ("%d"):format(n) end
local MARK = { done = "✔", failed = "✗", quiet = "?", waiting = "·" }
local function card(a, now)
  local state = a.state == "working" and a.last and now - a.last > QUIET and "quiet" or a.state
  local foot = { a.known and ("$%.2f"):format(a.cost) or "$?" }
  if a.first then foot[2] = ui.dur((state == "working" and now or a.last or now) - a.first) end
  if state == "quiet" then foot[#foot + 1] = "quiet for " .. ui.dur(now - a.last) end
  for _, x in ipairs { a.turns .. " turns", kfmt(a.out) .. " out", "ctx " .. kfmt(a.ctx), a.tools .. " tools", a.errors > 0 and a.errors .. " err" or nil } do foot[#foot + 1] = x end
  return { name = a.name, failed = state == "failed", mark = MARK[state], log = a.log, foot = table.concat(foot, " · "),
    right = a.model .. (a.model ~= "" and a.effort ~= "" and " · " or "") .. a.effort }, state == "working"
end
function M.view(self)
  local now, sections, all, run, hidden, cost, tokens, first, last = os.time(), {}, 0, 0, 0, 0, 0, nil, 0
  for i, g in ipairs(self.groups) do
    local cards = {}
    for _, a in ipairs(g.agents) do -- a hidden agent has no card, but it counts in the totals
      local c, busy = card(a, now)
      if a.hidden then hidden = hidden + 1 else cards[#cards + 1] = c end
      all, run, cost, tokens = all + 1, run + (busy and 1 or 0), cost + a.cost, tokens + a.out
      if a.first then first = math.min(first or a.first, a.first) end
      last = math.max(last, a.last or 0)
    end
    sections[i] = { title = #self.groups > 1 and g.title or nil, cards = cards }
  end
  local status = { self.problem or run > 0 and "LIVE" or all > 0 and "FINISHED" or "WAITING", #sections == 1 and self.groups[1].title or #sections .. " groups", run .. " of " .. all .. " working" .. (hidden > 0 and ", " .. hidden .. " hidden" or "") }
  if first then status[#status + 1] = ui.dur((run > 0 and now or last) - first) end
  status[#status + 1] = ("$%.2f"):format(cost); status[#status + 1] = kfmt(tokens) .. " output tokens"
  return { alert = self.problem ~= nil, status = status, sections = sections }
end
-- find(self) returns the groups to show. It runs every second. after(self) is optional and runs before each draw, when the agents are up to date.
function M.block(b, find, after)
  b.view = M.view
  function b.create(self)
    self.groups = {}
    self:every(1, function()
      local groups = find(self)
      for _, g in ipairs(groups) do g:discover() end
      local stop = rex.time.monotonic() + 0.5
      for _, g in ipairs(groups) do for _, a in ipairs(g.agents) do a:refresh(stop) end end
      if after then after(self) end
      self.groups = groups; self:redraw()
    end)
  end
  ui.block(b)
end
return M
