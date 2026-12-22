---@diagnostic disable: undefined-global, deprecated
-- subagents.lua: a block that shows the native subagents of one Claude Code session.
-- Open it: rex block new rex-devtools.subagents.dashboard '{"session":"ID"}'   (without a session: the newest one that has subagents)
local agents = require("rexblocks.agents")

-- Hides the card of a subagent some seconds after it ended, and closes the pane some seconds after the last one ended.
-- Nothing changes if no subagent worked while the pane was open, or while a card is zoomed: the numbers of the cards must not move then.
local function auto_close(self)
  local delay, now, working = self.options.close_after or 60, os.time(), false
  for _, a in ipairs(self.group.agents) do if a.state ~= "done" then
    working = true
    if a.last and now - a.last < 60 then self.worked = true end -- not an old session that still loads
  end end
  if delay <= 0 or not self.worked then return end
  local zoomed = (self.state.zoom or 0) > 0
  if not zoomed then for _, a in ipairs(self.group.agents) do
    a.hidden = a.state == "done" and now - (a.last or now) >= delay -- a subagent that gets a new message comes back
  end end
  if working or zoomed then self.ended, self.note = nil, nil; return end
  self.ended = self.ended or now
  local left = delay - (now - self.ended)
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
    self.group = file and agents.native_group(file)
    if self.group then table.remove(self.group.agents, 1) end -- the main session is not a subagent
  end
  if self.group then auto_close(self) end
  return { self.group }
end)
