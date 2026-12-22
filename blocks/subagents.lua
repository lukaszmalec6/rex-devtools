---@diagnostic disable: undefined-global, deprecated
-- subagents.lua: a block that shows the native subagents of one Claude Code session.
-- Open it: rex block new rex-devtools.subagents.dashboard '{"session":"ID"}'   (without a session: the newest one that has subagents)
local agents = require("rexblocks.agents")

local HISTORY = 60 -- minutes. The pane does not read older files. A subagent that waits for a long command stays inside this time.
local function delay(self) return self.options.close_after or 60 end

-- Hides the card of a subagent that ended some seconds ago, also if it ended before the pane opened. Closes the pane some seconds after
-- the last one ended, if one worked while the pane was open. While a card is zoomed nothing changes: the numbers of the cards must not move.
local function clean_up(self)
  if not self.group or delay(self) <= 0 then return end
  local now, working, zoomed = os.time(), false, (self.state.zoom or 0) > 0
  for _, a in ipairs(self.group.agents) do
    if a.state ~= "done" then
      working = true
      if a.loaded and a.last and now - a.last < 60 then self.worked = true end -- not an old one that still loads
    end
    -- A subagent that gets a new message comes back.
    if not zoomed then a.hidden = not a.loaded or a.state == "done" and now - (a.last or 0) >= delay(self) end
  end
  if not self.worked then return end
  if working or zoomed then self.ended, self.note = nil, nil; return end
  self.ended = self.ended or now
  local left = delay(self) - (now - self.ended)
  if left <= 0 then self:close() else self.note = "All agents are done. This pane closes in " .. math.ceil(left) .. "s. Zoom a card (1-9) to keep it open" end
end

agents.block({
  name = "rex-devtools.subagents.dashboard", title = "Subagents", description = "The native subagents of one Claude Code session, live.",
  options = { session = "string?", close_after = "number?" },
}, function(self)
  if not self.group then
    local id = self.options.session
    local file = agents.find_session(id)
    self.problem = not file and (id and "NO SESSION " .. id or "NO SESSION WITH SUBAGENTS") or nil
    self.group = file and agents.native_group(file, delay(self) > 0 and HISTORY or nil)
    if self.group then table.remove(self.group.agents, 1) end -- the main session is not a subagent
  end
  return { self.group }
end, clean_up)
