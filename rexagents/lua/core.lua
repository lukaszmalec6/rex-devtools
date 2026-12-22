---@diagnostic disable: undefined-global
-- core.lua: the shared part of rexagents. Transcript parser, screen, keys, replay.
-- It runs in "rex do" and in plain Lua 5.1 to 5.4 or LuaJIT. It needs no libraries.
-- It only reads log files. It never writes to a session and never calls an API.

local M = {}
local HOME = os.getenv("HOME") or ""
M.HOME = HOME
M.PROJECTS = (os.getenv("CLAUDE_CONFIG_DIR") or (HOME .. "/.claude")) .. "/projects"
local floor, max, min = math.floor, math.max, math.min

-- USD per million tokens: input, 5-minute cache write, 1-hour cache write, cache read, output.
-- Source: platform.claude.com pricing page, 2026-12-22.
M.PRICES = {
  ["claude-fable-5-2"] = { 8, 10, 16, 0.2, 40 },
  ["claude-mythos-5-2"] = { 8, 10, 16, 0.2, 40 },
  ["claude-fable-5-1"] = { 10, 12.5, 20, 0.25, 50 },
  ["claude-mythos-5-1"] = { 10, 12.5, 20, 0.25, 50 },
  ["claude-fable-5"] = { 10, 12.5, 20, 1, 50 },
  ["claude-mythos-5"] = { 10, 12.5, 20, 1, 50 },
  ["claude-opus-5-6"] = { 4, 5, 8, 0.2, 20 },
  ["claude-opus-5-5"] = { 4, 5, 8, 0.2, 20 },
  ["claude-opus-5"] = { 5, 6.25, 10, 0.5, 25 },
  ["claude-opus-4-8"] = { 5, 6.25, 10, 0.5, 25 },
  ["claude-opus-4-7"] = { 5, 6.25, 10, 0.5, 25 },
  ["claude-opus-4-6"] = { 5, 6.25, 10, 0.5, 25 },
  ["claude-opus-4-5"] = { 5, 6.25, 10, 0.5, 25 },
  ["claude-opus-4-1"] = { 15, 18.75, 30, 1.5, 75 },
  ["claude-opus-4"] = { 15, 18.75, 30, 1.5, 75 },
  ["claude-sonnet-5-6"] = { 2, 2.5, 4, 0.1, 10 },
  ["claude-sonnet-5-5"] = { 2, 2.5, 4, 0.1, 10 },
  ["claude-sonnet-4-6"] = { 3, 3.75, 6, 0.3, 15 },
  ["claude-sonnet-4-5"] = { 3, 3.75, 6, 0.3, 15 },
  ["claude-sonnet-4"] = { 3, 3.75, 6, 0.3, 15 },
  ["claude-haiku-5-5"] = { 0.1, 0.125, 0.2, 0.01, 0.5 },
  ["claude-haiku-4-5"] = { 1, 1.25, 2, 0.1, 5 },
}

---------------------------------------------------------------- system
function M.args()
  if type(rex) == "table" then return rex.args or {} end
  local t = {}
  for _, a in ipairs(arg or {}) do
    local k, v = a:match("^%-*([%w_]+)=(.*)$")
    if k then t[k] = v else t[(a:gsub("^%-+", ""))] = "true" end
  end
  return t
end
function M.quote(s) return "'" .. tostring(s):gsub("'", "'\\''") .. "'" end
function M.sh(cmd)
  if type(rex) == "table" then -- Rex has no io.popen
    local r = rex.exec({ "sh", "-c", cmd }); return r and r.stdout or ""
  end
  local p = io.popen(cmd, "r"); if not p then return "" end
  local s = p:read("*a") or ""; p:close(); return s
end
function M.lines(cmd) local t = {}; for l in M.sh(cmd):gmatch("[^\n]+") do t[#t + 1] = l end; return t end
function M.slurp(path) local f = io.open(path, "rb"); if not f then return nil end; local s = f:read("*a"); f:close(); return s end
function M.fail(msg) io.stderr:write("rexagents: " .. msg .. "\n"); os.exit(1) end

---------------------------------------------------------------- JSON
local function utf8char(c)
  local ch = string.char
  if c < 0x80 then return ch(c) end
  if c < 0x800 then return ch(0xC0 + floor(c / 64), 0x80 + c % 64) end
  if c < 0x10000 then return ch(0xE0 + floor(c / 4096), 0x80 + floor(c / 64) % 64, 0x80 + c % 64) end
  return ch(0xF0 + floor(c / 262144), 0x80 + floor(c / 4096) % 64, 0x80 + floor(c / 64) % 64, 0x80 + c % 64)
end
local ESC = { b = "\b", f = "\f", n = "\n", r = "\r", t = "\t", ['"'] = '"', ["\\"] = "\\", ["/"] = "/" }
local value
local function str(s, i) -- i is the position after the opening quote
  local out, n = {}, 0
  while true do
    local j = s:find('["\\]', i); if not j then error("open string") end
    n = n + 1; out[n] = s:sub(i, j - 1)
    if s:byte(j) == 34 then return table.concat(out), j + 1 end
    local e = s:sub(j + 1, j + 1)
    if e == "u" then
      local c = tonumber(s:sub(j + 2, j + 5), 16) or 0xFFFD; i = j + 6
      if c >= 0xD800 and c < 0xDC00 and s:sub(i, i + 1) == "\\u" then
        local d = tonumber(s:sub(i + 2, i + 5), 16)
        if d and d >= 0xDC00 and d < 0xE000 then c = 0x10000 + (c - 0xD800) * 1024 + (d - 0xDC00); i = i + 6 end
      end
      n = n + 1; out[n] = utf8char(c)
    else n = n + 1; out[n] = ESC[e] or e; i = j + 2 end
  end
end
function value(s, i)
  i = s:find("%S", i); if not i then error("no value") end
  local c = s:sub(i, i)
  if c == '"' then return str(s, i + 1) end
  if c == "{" or c == "[" then
    local t, n, close = {}, 0, c == "{" and "}" or "]"
    i = s:find("%S", i + 1)
    if s:sub(i, i) == close then return t, i + 1 end
    while true do
      local k
      if c == "{" then i = s:find('"', i, true); k, i = str(s, i + 1); i = s:find(":", i, true) + 1 else n = n + 1; k = n end
      t[k], i = value(s, i)
      i = s:find("%S", i)
      local d = s:sub(i, i); i = i + 1
      if d == close then return t, i end
      if d ~= "," then error("bad JSON") end
    end
  end
  if s:sub(i, i + 3) == "true" then return true, i + 4 end
  if s:sub(i, i + 4) == "false" then return false, i + 5 end
  if s:sub(i, i + 3) == "null" then return nil, i + 4 end
  local a, b = s:find("^-?%d+%.?%d*[eE]?[+-]?%d*", i)
  if not a then error("bad JSON") end
  return tonumber(s:sub(a, b)), b + 1
end
function M.decode(s)
  local ok, v
  if type(rex) == "table" and rex.json then ok, v = pcall(rex.json.decode, s) else ok, v = pcall(value, s, 1) end
  return ok and v or nil
end
function M.json_file(p) local s = M.slurp(p); return s and M.decode(s) or nil end
local function T(x) return type(x) == "table" and x or {} end
local function N(x) return type(x) == "number" and x or 0 end
local function S(x) return type(x) == "string" and x or "" end
M.T, M.N, M.S = T, N, S

---------------------------------------------------------------- text
local CHAR = "[%z\1-\127\194-\244][\128-\191]*"
local function cwidth(c)
  local a, b, d, e = c:byte(1, 4)
  if a < 0x80 then return 1 end
  local p
  if a < 0xE0 then p = (a - 0xC0) * 64 + ((b or 128) - 128)
  elseif a < 0xF0 then p = (a - 0xE0) * 4096 + ((b or 128) - 128) * 64 + ((d or 128) - 128)
  else p = (a - 0xF0) * 262144 + ((b or 128) - 128) * 4096 + ((d or 128) - 128) * 64 + ((e or 128) - 128) end
  if p == 0x200D or (p >= 0xFE00 and p <= 0xFE0F) or (p >= 0x300 and p <= 0x36F) then return 0 end
  if (p >= 0x1100 and p <= 0x115F) or (p >= 0x2E80 and p <= 0xA4CF) or (p >= 0xAC00 and p <= 0xD7A3) or (p >= 0xF900 and p <= 0xFAFF)
    or (p >= 0xFE30 and p <= 0xFE6F) or (p >= 0xFF00 and p <= 0xFF60) or (p >= 0x1F300 and p <= 0x1FAFF) then return 2 end
  return 1
end
local function width(s)
  if not s:find("[\128-\255]") then return #s end
  local n = 0; for c in s:gmatch(CHAR) do n = n + cwidth(c) end; return n
end
local function cut(s, w)
  if w <= 0 then return "" end
  if width(s) <= w then return s end
  local out, n = {}, 0
  for c in s:gmatch(CHAR) do local k = cwidth(c); if n + k > w - 1 then break end; out[#out + 1] = c; n = n + k end
  return table.concat(out) .. "…"
end
local function pad(s, w) s = cut(s, w); return s .. (" "):rep(max(0, w - width(s))) end
-- Removes escape sequences and control characters, so a log cannot control your terminal.
local function clean(s)
  s = tostring(s or ""):sub(1, 4000)
  s = s:gsub("\27%[[%d;?]*[ -/]*[@-~]", ""):gsub("[%z\1-\31\127]+", " "):gsub("\194[\128-\159]", " "):gsub("  +", " ")
  return (s:gsub("^ ", ""):gsub(" $", ""))
end
local function wrap(s, w, limit)
  local out, line = {}, ""
  for word in s:gmatch("%S+") do
    if line ~= "" and width(line) + width(word) + 1 > w then
      if #out == limit - 1 then out[#out + 1] = cut(line .. " …", w); if width(line) + 2 > w then out[#out] = cut(line .. "……", w) end; return out end
      out[#out + 1] = cut(line, w); line = word
    else line = line == "" and word or line .. " " .. word end
  end
  if line ~= "" then out[#out + 1] = cut(line, w) end
  return out
end
M.clean = clean
local CODE = { dim = 2, bold = 1, red = 31, green = 32, yellow = 33, blue = 34, magenta = 35, cyan = 36 }
local function col(c, s) return "\27[" .. (CODE[c] or 0) .. "m" .. s .. "\27[0m" end
local function kfmt(n) if n >= 1e6 then return ("%.1fM"):format(n / 1e6) elseif n >= 1e3 then return ("%dK"):format(floor(n / 1e3 + 0.5)) end return ("%d"):format(floor(n)) end
local function dur(s)
  s = floor(max(0, s))
  if s < 60 then return s .. "s" elseif s < 3600 then return ("%dm%02ds"):format(floor(s / 60), s % 60) end
  return ("%dh%02dm"):format(floor(s / 3600), floor(s / 60) % 60)
end
local function iso(s) -- "2026-12-22T10:07:15.433Z" to epoch seconds
  local y, mo, d, h, mi, se = S(s):match("^(%d+)-(%d+)-(%d+)T(%d+):(%d+):([%d.]+)")
  if not y then return nil end
  y, mo, d = tonumber(y), tonumber(mo), tonumber(d)
  if mo <= 2 then y = y - 1; mo = mo + 12 end
  local days = 365 * y + floor(y / 4) - floor(y / 100) + floor(y / 400) + floor((153 * (mo - 3) + 2) / 5) + d - 719469
  return days * 86400 + tonumber(h) * 3600 + tonumber(mi) * 60 + tonumber(se)
end

---------------------------------------------------------------- agents
local function short(p, cwd)
  p = S(p)
  if cwd and cwd ~= "" and p:sub(1, #cwd + 1) == cwd .. "/" then return p:sub(#cwd + 2) end
  if HOME ~= "" and p:sub(1, #HOME) == HOME then return "~" .. p:sub(#HOME + 1) end
  return p
end
local function tool_line(name, i, cwd)
  i = T(i); local k = S(name):lower(); local f = short(i.file_path or i.path, cwd)
  if k == "poll" then return nil end
  if k == "repl" then return "cyan", "▸ " .. clean(i.description or S(i.code):match("[^\n]+") or "script") end
  if k == "bash" then
    local c = S(i.command):gsub("^%s*cd%s+'[^']*'%s*&&%s*", ""):gsub('^%s*cd%s+"[^"]*"%s*&&%s*', ""):gsub("^%s*cd%s+%S+%s*&&%s*", "")
    return "blue", "$ " .. clean(c:match("[^\n]+"))
  end
  if k == "write" then local _, n = S(i.content):gsub("\n", ""); return "green", "+ write " .. clean(f) .. " (" .. (n + 1) .. " lines)" end
  if k == "edit" then return "green", "~ edit " .. clean(f) end
  if k == "read" then return "dim", "  read " .. clean(f) end
  if k == "grep" or k == "glob" then return "dim", "  " .. k .. " " .. clean(i.pattern) end
  if k == "agent" or k == "task" then return "magenta", "→ start agent: " .. clean(i.description) end
  if k == "sendmessage" then return "magenta", "→ message to agent: " .. clean(i.summary or i.message) end
  local server, tool = S(name):match("^mcp__(.-)__(.+)$")
  local detail = i.url or i.query or i.description or i.uid or i.skill
  return "cyan", "• " .. (server and server .. " " .. tool or S(name)) .. (type(detail) == "string" and " " .. clean(detail) or "")
end
M.tool_line = tool_line

local Agent = {}; Agent.__index = Agent
M.Agent = Agent
function M.new_agent(a)
  local d = { name = "?", model = "", effort = "", cwd = "", log = {}, msgs = {}, seen = {}, tools = 0, errors = 0,
    turns = 0, out = 0, ctx = 0, cost = 0, known = true, state = "waiting", offset = 0, rest = "" }
  for k, v in pairs(a) do d[k] = v end
  return setmetatable(d, Agent)
end
function Agent:add(color, text, lines)
  local l = self.log; l[#l + 1] = { color, text, lines or 1 }
  if #l > 400 then local keep = {}; for i = 201, #l do keep[#keep + 1] = l[i] end; self.log = keep end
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
  local m = T(r.message); local blocks = T(m.content)
  -- Slash commands, context summaries, and notes from Claude Code itself do not start work.
  local own = r.type == "user" and (r.isMeta == true or r.isCompactSummary == true or S(m.content):find("^%s*<command%-")
    or S(m.content):find("^%s*<local%-command") or S(m.content):find("^%s*<bash%-") or S(m.content):find("^This session is being continued from"))
  local t = iso(r.timestamp); if t and not own then self.first = self.first or t; self.last = max(self.last or 0, t) end
  if self.cwd == "" then self.cwd = S(r.cwd) end
  if r.type == "user" then
    if type(m.content) == "string" and not own then self.state = "working" end
    for _, b in ipairs(blocks) do
      if b.type == "text" and not own then self.state = S(b.text):find("^%[Request interrupted") and "done" or "working" end
      if b.type == "tool_result" and b.is_error == true then
        self.errors = self.errors + 1; local x = b.content
        if type(x) == "table" then x = S(T(x[1]).text) end
        self:add("red", "✗ " .. clean(S(x):sub(1, 400)))
      end
    end
    return
  end
  local real = m.model ~= "<synthetic>" -- tool calls inside a Code Mode script have the model <synthetic>
  if real and m.id and type(m.usage) == "table" then
    local u, p = m.usage, M.PRICES[m.model] or M.PRICES[(S(m.model):gsub("%-%d%d%d%d%d%d%d%d$", ""))]
    local w, h, cr = N(u.cache_creation_input_tokens), N(T(u.cache_creation).ephemeral_1h_input_tokens), N(u.cache_read_input_tokens)
    self.model = S(m.model):gsub("^claude%-", "")
    self:usage(m.id, N(u.output_tokens), N(u.input_tokens) + w + cr,
      p and (N(u.input_tokens) * p[1] + (w - h) * p[2] + h * p[3] + cr * p[4] + N(u.output_tokens) * p[5]) / 1e6 or nil)
  end
  for _, b in ipairs(blocks) do
    if real and b.type == "text" and S(b.text):find("%S") then self:add("bold", clean(b.text), 3) end
    if b.type == "thinking" then local x = clean(b.thinking); self:add("dim", "∴ thinking" .. (x ~= "" and ": " .. x or "")) end
    if b.type == "tool_use" and b.id and not self.seen[b.id] then
      self.seen[b.id] = true
      local c, l = tool_line(b.name, b.input, self.cwd)
      if c then self.tools = self.tools + 1; self:add(c, l) end
    end
  end
  if real then self.state = m.stop_reason == "end_turn" and "done" or "working" end
end
-- Returns the complete new records since the last call.
function Agent:read()
  local f = io.open(self.file, "rb"); if not f then return {} end
  local size = f:seek("end")
  if size <= self.offset then f:close(); return {} end
  f:seek("set", self.offset)
  local data = f:read(size - self.offset) or ""; f:close()
  self.offset = self.offset + #data; data = self.rest .. data
  local out, i = {}, 1
  while true do
    local j = data:find("\n", i, true); if not j then break end
    local line = data:sub(i, j - 1); i = j + 1
    if self:wants(line) then local r = M.decode(line); if type(r) == "table" then out[#out + 1] = r end end
  end
  self.rest = data:sub(i)
  return out
end
function Agent:refresh() for _, r in ipairs(self:read()) do self:feed(r) end end

---------------------------------------------------------------- native subagents (used by both dashboards)
function M.newest_native()
  local f = M.lines("ls -t " .. M.quote(M.PROJECTS) .. "/*/*/subagents/*.jsonl 2>/dev/null | head -n 1")[1]
  return f and f:gsub("/subagents/[^/]*$", ".jsonl") or nil
end
function M.find_session(id)
  id = tostring(id)
  if id:find("/", 1, true) then return id end
  if not id:match("^[%w%-]+$") then return nil end
  return M.lines("ls -t " .. M.quote(M.PROJECTS) .. "/*/" .. id .. "*.jsonl 2>/dev/null | head -n 1")[1]
end
-- A group is one orchestrator and its agents. discover() adds agents that start later.
function M.native_group(file)
  local dir = file:gsub("%.jsonl$", "") .. "/subagents"
  local g = { key = file, title = "native · session " .. (file:match("([^/]*)%.jsonl$") or "?"):sub(1, 8), agents = {}, known = {} }
  g.agents[1] = M.new_agent({ name = "orchestrator", file = file })
  function g:discover()
    for _, f in ipairs(M.lines("ls -tr " .. M.quote(dir) .. "/*.jsonl 2>/dev/null")) do
      if not self.known[f] then
        local m = M.json_file((f:gsub("%.jsonl$", ".meta.json")))
        if m then
          self.known[f] = true
          self.agents[#self.agents + 1] = M.new_agent({ name = clean(m.description or m.agentType or "agent"), model = S(m.model), effort = S(m.effort), file = f })
        end
      end
    end
  end
  return g
end

---------------------------------------------------------------- screen
local SPIN = { "⠋", "⠙", "⠹", "⠸", "⠼", "⠴", "⠦", "⠧", "⠇", "⠏" }
local QUIET = 600 -- seconds without a new message
local view = { zoom = 0, tick = 0 }
local function card(a, i, w, h, now)
  local inner, state = w - 4, a.state
  if state == "working" and not view.replay and a.last and now - a.last > QUIET then state = "quiet" end
  local busy = state == "working"
  local color = ({ working = "yellow", done = "green", failed = "red", quiet = "magenta" })[state] or "dim"
  local mark = busy and SPIN[view.tick % 10 + 1] or ({ done = "✔", failed = "✗", quiet = "?" })[state] or "·"
  local head = cut(i .. " " .. mark .. " " .. a.name, max(8, inner - 2))
  local right = a.model .. ((a.model ~= "" and a.effort ~= "") and " · " or "") .. a.effort
  right = cut(right, max(0, w - width(head) - 8))
  local fill = w - width(head) - width(right) - 7
  local out = { col(color, "┌─ ") .. col(color, head) .. " " .. col("dim", ("─"):rep(max(0, fill)) .. (right ~= "" and " " .. right .. " " or "──")) .. col(color, "┐") }
  local rows, body = h - 3, {}
  for k = #a.log, 1, -1 do
    if #body >= rows then break end
    local e = a.log[k]; local limit = view.zoom > 0 and 8 or e[3]
    local ls = limit > 1 and wrap(e[2], inner, limit) or { cut(e[2], inner) }
    for j = #ls, 1, -1 do if #body < rows then body[#body + 1] = col(e[1], pad(ls[j], inner)) end end
  end
  local side = col(color, "│")
  for k = #body, 1, -1 do out[#out + 1] = side .. " " .. body[k] .. " " .. side end
  for _ = #body + 1, rows do out[#out + 1] = side .. (" "):rep(w - 2) .. side end
  local foot = { a.known and (a.approx and "~$" or "$") .. ("%.2f"):format(a.cost) or "$?" }
  if a.first then foot[#foot + 1] = dur((busy and now or a.last or now) - a.first) end
  if state == "quiet" then foot[#foot + 1] = "quiet for " .. dur(now - a.last) end
  for _, x in ipairs({ a.turns .. " turns", kfmt(a.out) .. " out", "ctx " .. kfmt(a.ctx), a.tools .. " tools" }) do foot[#foot + 1] = x end
  if a.errors > 0 then foot[#foot + 1] = a.errors .. " err" end
  out[#out + 1] = side .. " " .. col("dim", pad(table.concat(foot, " · "), inner)) .. " " .. side
  out[#out + 1] = col(color, "└" .. ("─"):rep(w - 2) .. "┘")
  return out
end

function M.frame(groups, W, H, now)
  local all, run, cost, tokens, first, last = {}, 0, 0, 0, nil, 0
  for _, g in ipairs(groups) do for _, a in ipairs(g.agents) do
    all[#all + 1] = a; a.index = #all
    if a.state == "working" and (view.replay or not a.last or now - a.last <= QUIET) then run = run + 1 end
    cost = cost + a.cost; tokens = tokens + a.out
    if a.first then first = min(first or a.first, a.first) end
    last = max(last, a.last or 0)
  end end
  local parts = { #groups == 1 and groups[1].title or #groups .. " groups", run .. " of " .. #all .. " working" }
  if first then parts[#parts + 1] = dur(((run > 0 or view.replay) and now or last) - first) end
  parts[#parts + 1] = "$" .. ("%.2f"):format(cost); parts[#parts + 1] = kfmt(tokens) .. " output tokens"
  local mode = view.replay and "REPLAY " .. view.speed .. "x" .. (view.paused and " paused" or view.ended and " end" or "") or run > 0 and "LIVE" or #all > 0 and "FINISHED" or "WAITING"
  table.insert(parts, 1, mode)
  local lines = { col("bold", pad(" " .. table.concat(parts, "  │  "), W)) }

  if view.zoom > #all then view.zoom = 0 end
  local sections = {}
  if view.zoom > 0 then sections[1] = { agents = { all[view.zoom] } }
  else for _, g in ipairs(groups) do sections[#sections + 1] = { title = #groups > 1 and g.title or nil, agents = g.agents } end end
  local most, area, rows, h = max(1, floor(W / 44)), H - 2, 0, 0
  local function plan(wide)
    rows, area = 0, H - 2
    for _, s in ipairs(sections) do
      s.cols = max(1, min(most, wide and #s.agents or math.ceil(math.sqrt(#s.agents))))
      rows = rows + math.ceil(#s.agents / s.cols); if s.title then area = area - 1 end
    end
    h = rows > 0 and floor(area / rows) or 0
  end
  plan(false); if h < 7 then plan(true) end
  local extra = h >= 4 and area - h * rows or 0
  h = max(4, h)
  local drawn = 0
  for _, s in ipairs(sections) do
    if s.title and #lines < H - 1 then lines[#lines + 1] = col("bold", pad(" " .. s.title, W)) end
    for r = 0, math.ceil(#s.agents / s.cols) - 1 do
      local hh = h + (extra > 0 and 1 or 0); if extra > 0 then extra = extra - 1 end
      if #lines + hh > H - 1 then break end
      local row = {}; for c = 1, s.cols do row[#row + 1] = s.agents[r * s.cols + c] end
      local cards = {}
      for c, a in ipairs(row) do cards[c] = card(a, a.index, floor(W * c / #row) - floor(W * (c - 1) / #row), hh, now); drawn = drawn + 1 end
      for y = 1, hh do local x = {}; for c = 1, #cards do x[c] = cards[c][y] end; lines[#lines + 1] = table.concat(x) end
    end
  end
  if #all == 0 then lines[#lines + 1] = pad("", W); lines[#lines + 1] = pad("  Waiting for the first agent.", W) end
  while #lines < H - 1 do lines[#lines + 1] = (" "):rep(W) end
  local hidden = view.zoom == 0 and #all - drawn or 0
  lines[#lines + 1] = col("dim", pad(" 1-9 zoom  n/p next, previous  0 grid  q quit" .. (view.replay and "  space pause  +/- speed" or "") .. (hidden > 0 and "   " .. hidden .. " more, make the pane larger" or ""), W))
  return lines
end

---------------------------------------------------------------- main loop
-- source.groups() returns the groups to show. It is called every 2 seconds.
function M.run(source, args)
  local groups, now = source.groups(), nil
  local function discover() groups = source.groups(); for _, g in ipairs(groups) do if g.discover then g:discover() end end; if source.after then source.after(groups) end end
  discover()
  local queue, head, clock, stop, mark = {}, 1, 0, 0, os.time()
  if args.replay then
    view.replay = true; view.speed = max(1, tonumber(args.replay) or 20)
    for _, g in ipairs(groups) do for _, a in ipairs(g.agents) do
      if a.no_replay then M.fail("replay needs time stamps, and " .. a.name .. " (dsh) has none") end
      local t = 0
      for _, r in ipairs(a:read()) do t = iso(r.timestamp) or t; if t > 0 then queue[#queue + 1] = { t, #queue, a, r } end end
    end end
    if #queue == 0 then M.fail("nothing to replay") end
    table.sort(queue, function(x, y) if x[1] ~= y[1] then return x[1] < y[1] end return x[2] < y[2] end)
    clock = queue[1][1] + (tonumber(args.at) or 0); stop = queue[#queue][1]
  end
  local function update()
    if view.replay then
      local t = os.time()
      if not view.paused then clock = min(stop, clock + (t - mark) * view.speed) end
      mark = t; view.ended = clock >= stop; now = clock
      while queue[head] and queue[head][1] <= clock do queue[head][3]:feed(queue[head][4]); queue[head] = false; head = head + 1 end
    else
      if view.tick % 10 == 9 then discover() end
      now = os.time()
      for _, g in ipairs(groups) do for _, a in ipairs(g.agents) do a:refresh() end end
    end
  end
  if args.once then update(); print(table.concat(M.frame(groups, tonumber(args.cols) or 120, tonumber(args.rows) or 40, now), "\n")); return end

  local saved = M.sh("stty -g < /dev/tty 2>/dev/null"):match("%S+")
  if not saved then M.fail("start this in a terminal, or use once=1") end
  -- A read returns after 0.2 seconds without a key. That is also the timer of the loop.
  M.sh("stty -icanon -echo -isig min 0 time 2 < /dev/tty")
  io.write("\27[?1049h\27[?25l\27[2J")
  local W, H = 0, 0
  local ok, err = pcall(function()
    while true do
      if view.tick % 5 == 0 then
        local r, c = M.sh("stty size < /dev/tty"):match("(%d+) (%d+)"); r, c = tonumber(r) or 24, tonumber(c) or 80
        if r ~= H or c ~= W then W, H = c, r; io.write("\27[2J") end
      end
      update()
      io.write("\27[?2026h\27[H", table.concat(M.frame(groups, W, H, now), "\r\n"), "\27[?2026l"); io.flush()
      view.tick = view.tick + 1
      local k = io.read(1)
      if k == "q" or k == "\3" then return end
      local n = 0; for _, g in ipairs(groups) do n = n + #g.agents end
      if k == "n" and n > 0 then view.zoom = view.zoom % n + 1 elseif k == "p" and n > 0 then view.zoom = view.zoom > 1 and view.zoom - 1 or n
      elseif k == "0" or k == "\27" then view.zoom = 0 elseif k and k:match("[1-9]") then view.zoom = tonumber(k) end
      if view.replay then
        if k == " " then view.paused = not view.paused elseif k == "+" or k == "=" then view.speed = min(640, view.speed * 2) elseif k == "-" then view.speed = max(1, floor(view.speed / 2)) end
      end
    end
  end)
  io.write("\27[?25h\27[?1049l"); io.flush()
  M.sh("stty " .. saved .. " < /dev/tty")
  if not ok then io.stderr:write(tostring(err) .. "\n"); os.exit(1) end
end

-- Opens a dashboard in a pane on the right of the current Rex pane. Does nothing if one is already open there.
function M.open_pane(script, label, args)
  local block = os.getenv("REX_BLOCK")
  local bin = M.lines("command -v rex 2>/dev/null")[1]
  if not bin or not block then M.fail("this is not a Rex pane. Run the dashboard in a second terminal: lua " .. script) end
  local view_ = M.decode(M.sh(M.quote(bin) .. " window ls --json 2>/dev/null"))
  for _, w in ipairs(T(T(view_).windows)) do
    local mine, open = false, nil
    for _, l in ipairs(T(w.layers)) do for _, b in ipairs(T(l.blocks)) do
      if b.block_id == block then mine = true end; if b.label == label then open = b.block_id end
    end end
    if mine and open then print("already open: " .. open); return end
  end
  local cmd = { M.quote(bin), "split -b", M.quote(block), "--split=right --ratio", tostring(floor(tonumber(args.ratio) or 60)), "--label", M.quote(label), "--focus=false --shell=none --json --", M.quote(bin), "do", M.quote(script) }
  for k, v in pairs(args) do if k ~= "open" and k ~= "ratio" then cmd[#cmd + 1] = M.quote(k .. "=" .. tostring(v)) end end
  local r = M.decode(M.sh(table.concat(cmd, " ") .. " 2>&1"))
  for _, id in ipairs(T(T(r).block_ids)) do if id ~= block then print("opened: " .. id); return end end
  M.fail("rex split did not open a pane")
end

function M.script_dir(level)
  local src = debug.getinfo(level or 2, "S").source:gsub("^@", "")
  return src:match("^(.*)/[^/]*$") or "."
end
return M
