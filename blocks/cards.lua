---@diagnostic disable: undefined-global, deprecated
-- cards.lua: the screen of both dashboards. A status line, a grid of cards, a zoomed view with a list, and the keys.
local M = {}
local floor, max, min = math.floor, math.max, math.min
local text, style = rex.text, rex.tui.style
-- The colors of Claude Code 2.1.356, for a light and a dark screen. Rex takes the one that fits. The program stores the values without their names,
-- so the choice of the light yellow, the light pink, and both grays is a guess.
local PALETTE = {
  orange = { light = "#d77757", dark = "#d77757" }, -- the brand color: work in progress
  green = { light = "#197a3b", dark = "#4eba65" }, red = { light = "#ab003f", dark = "#ff6b80" }, yellow = { light = "#804c00", dark = "#ffc107" },
  blue = { light = "#5769f7", dark = "#b1b9f9" }, violet = { light = "#8700ff", dark = "#af87ff" }, pink = { light = "#d90080", dark = "#fd5db1" },
  dim = { light = "#5f5f5f", dark = "#a8a8a8" }, line = { light = "#afafaf", dark = "#505050" },
}
local C = setmetatable({ bold = style { bold = true }, plain = style {}, title = style { fg = PALETTE.orange, bold = true } },
  { __index = function(t, k) t[k] = style { fg = PALETTE[k] or k }; return t[k] end })
M.color = C

function M.T(x) return type(x) == "table" and x or {} end
function M.N(x) return type(x) == "number" and x or 0 end
function M.S(x) return type(x) == "string" and x or "" end
function M.dur(s)
  s = floor(max(0, s))
  if s < 60 then return s .. "s" elseif s < 3600 then return ("%dm%02ds"):format(floor(s / 60), s % 60) end
  if s < 86400 then return ("%dh%02dm"):format(floor(s / 3600), floor(s / 60) % 60) end
  return ("%dd%02dh"):format(floor(s / 86400), floor(s / 3600) % 24)
end
-- Removes color codes and control characters. A progress bar rewrites its line: the last state stays.
function M.clean(s)
  s = M.S(s):sub(1, 4000):gsub("\r+$", ""):gsub("^.*\r", ""):gsub("\27%][^\7\27]*\7?", ""):gsub("\27%[[%d;?]*[ -/]*[@-~]", "")
  return (s:gsub("[%z\1-\31\127]+", " "):gsub("%s+$", ""))
end
local function cut(s, w) return text.width(s) <= w and s or w > 0 and text.truncate(s, w - 1) .. "…" or "" end
function M.add(card, color, line, rows)
  local l = card.log; l[#l + 1] = { color, line, rows or 1 }
  if #l > 2000 then card.log = { unpack(l, 501) } end
end

-- Prints a log line with its web addresses as links. A cut or wrapped address still opens in full.
local URL = "https?://[^%s\"'<>|…]+"
local function print_line(f, y, shown, color, full)
  local x, i = 1, 1
  while true do
    local a, b = shown:find(URL, i); if not a then break end
    local part = shown:sub(a, b):gsub("[.,;:!?)%]}]+$", ""); local target = part
    for u in full:gmatch(URL) do if u:sub(1, #part) == part then target = u:gsub("[.,;:!?)%]}]+$", ""); break end end
    x = f:print(x, y, C[color](shown:sub(i, a - 1)), style { fg = color ~= "dim" and PALETTE[color] or nil, underline = true, link = target }(part))
    i = a + #part
  end
  f:print(x, y, C[color](shown:sub(i)))
end

-- A card is { name, color, mark, right, foot, log = { { color, text, rows }, ... } }. Without a mark it shows a turning one.
local SPIN = { "⠋", "⠙", "⠹", "⠸", "⠼", "⠴", "⠦", "⠧", "⠇", "⠏" }
local function mark(c) return c.mark or SPIN[floor(rex.time.monotonic()) % 10 + 1] end
local function draw_card(f, c, i, scroll)
  local w, h, edge = f.width, f.height, C[c.color]
  local head = cut(i .. " " .. mark(c) .. " " .. c.name, w - 6)
  local right = cut(c.right, max(0, w - text.width(head) - 9))
  f:print(1, 1, edge("┌─ " .. head .. " "), C.line(("─"):rep(w)))
  f:print_right(1, C.dim(right ~= "" and " " .. right .. " " or ""), C.line("─"), edge("┐"))
  for y = 2, h - 1 do f:print(1, y, edge("│")); f:print(w, y, edge("│")) end
  f:print(1, h, edge("└" .. ("─"):rep(w - 2) .. "┘"))
  if w < 8 or h < 4 then return 0 end
  local _, inner = f:cut_left(2); inner = inner:cut_right(2); _, inner = inner:cut_top(1); inner = inner:cut_bottom(1)
  local rows, body, skip = inner.height - 1, {}, scroll or 0
  for k = #c.log, 1, -1 do
    if #body >= rows + skip then break end
    local e = c.log[k]
    local limit = scroll and 1000 or e[3]
    local ls = limit > 1 and text.wrap(e[2], inner.width) or { e[2] }
    for j = min(#ls, limit), 1, -1 do body[#body + 1] = { cut(ls[j], inner.width), e } end
  end
  skip = max(0, min(skip, #body - rows))
  local shown = min(rows, #body - skip)
  for n = 1, shown do local b = body[skip + n]; print_line(inner, shown - n + 1, b[1], b[2][1], b[2][2]) end
  inner:print(1, rows + 1, C.dim(cut(c.foot .. (skip > 0 and " · " .. skip .. " lines below" or ""), inner.width)))
  return skip
end

-- The number of columns of each section, and the height of a card. Few rows first, more columns when the cards get low.
local function plan(sections, W, H)
  local h, extra
  for _, wide in ipairs { false, true } do
    local rows, area = 0, H
    for _, s in ipairs(sections) do
      s.cols = max(1, min(floor(W / 44), wide and #s.cards or math.ceil(math.sqrt(#s.cards))))
      rows = rows + math.ceil(#s.cards / s.cols); if s.title then area = area - 1 end
    end
    h = rows > 0 and floor(area / rows) or 0; extra = h >= 4 and area - h * rows or 0
    if h >= 7 then break end
  end
  return max(4, h), extra
end
local function draw_grid(f, sections)
  local h, extra = plan(sections, f.width, f.height)
  local i, drawn = 0, 0
  for _, s in ipairs(sections) do
    local bar
    if s.title and f.height > 0 then bar, f = f:cut_top(1); bar:print(1, 1, C.bold(" " .. s.title)) end
    for k = 1, #s.cards, s.cols do
      local n, hh, row = min(s.cols, #s.cards - k + 1), h + (extra > 0 and 1 or 0), nil
      extra = extra - 1
      if f.height >= hh then
        row, f = f:cut_top(hh); local W = row.width
        for c = 1, n do
          local cell; cell, row = row:cut_left(floor(W * c / n) - floor(W * (c - 1) / n))
          draw_card(cell, s.cards[k + c - 1], i + c); drawn = drawn + 1
        end
      end
      i = i + n
    end
  end
  return i - drawn
end

-- Declares a dashboard. b.view(self) returns { status = { ... }, sections = { { title, cards } } }.
-- b.keys are extra keys of the zoomed card: { l = { label = "full log", run = function(self, number) } }.
function M.block(b)
  local keys, page = {}, 10
  local function zoom(to) return function(self)
    local n, z = self.count or 0, self.state.zoom or 0
    self.state.zoom, self.scroll, self.note = n > 0 and to(z, n) or 0, 0, nil; self:redraw()
  end end
  local function scroll(by) return function(self) self.scroll = max(0, (self.scroll or 0) + by); self:redraw() end end
  for d = 0, 9 do keys[tostring(d)] = zoom(function(_, n) return d <= n and d or 0 end) end
  keys.esc, keys.q = keys["0"], function(self) self:close() end
  keys.n = zoom(function(z, n) return z % n + 1 end); keys.p = zoom(function(z, n) return z > 1 and z - 1 or n end)
  keys.k, keys.j, keys.page_up, keys.page_down, keys.g, keys.G = scroll(1), scroll(-1), scroll(page), scroll(-page), scroll(1e6), scroll(-1e6)
  keys.right, keys.left, keys.up, keys.down = keys.n, keys.p, keys.k, keys.j
  local more = {}
  for k, v in pairs(b.keys or {}) do
    more[#more + 1] = { key = k, label = v.label }
    keys[k] = function(self)
      local z = self.state.zoom or 0
      if z == 0 then self.note = "Zoom into a card first (1-9), then press " .. k else self.note = v.run(self, z) end
      self:redraw()
    end
  end
  return rex.block_type {
    name = b.name, title = b.title, description = b.description, options = b.options, keys = keys,
    create = b.create, -- its timer draws once a second. More often makes the pane flicker
    draw = function(self, f)
      local v, cards, bar, foot = b.view(self), {}, nil, nil
      for _, s in ipairs(v.sections) do for _, c in ipairs(s.cards) do cards[#cards + 1] = c end end
      self.count = #cards
      bar, f = f:cut_top(1); bar:print(1, 1, C.title(" " .. v.status[1]), C.bold("  │  " .. table.concat(v.status, "  │  ", 2)))
      f, foot = f:cut_bottom(1)
      local z, hidden = self.state.zoom or 0, 0
      if z > 0 and cards[z] then
        if f.width >= 100 and #cards > 1 then
          local items, side = {}, nil
          for i, c in ipairs(cards) do items[i] = C[c.color](cut(i .. " " .. mark(c) .. " " .. c.name, 22)) end
          side, f = f:cut_left(26); side:list { items = items, selected = z }
        end
        self.scroll = draw_card(f, cards[z], z, self.scroll or 0)
      else hidden = draw_grid(f, v.sections) end
      if self.note then foot:print(1, 1, C.yellow(" " .. self.note)); return end
      local hints = { { key = "1-9", label = "zoom" }, { key = "n/p", label = "next, previous" } }
      if z > 0 then
        hints = { { key = "n/p", label = "next, previous" }, { key = "0", label = "grid" }, { key = "j/k g/G", label = "scroll" }, unpack(more) }
      end
      hints[#hints + 1] = { key = "q", label = "close" }
      if hidden > 0 then foot:print_right(1, C.yellow(hidden .. " more, make the pane larger ")) end
      foot:hints(hints)
    end,
  }
end
return M
