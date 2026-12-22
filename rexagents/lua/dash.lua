---@diagnostic disable: undefined-global
-- dash.lua: watch the native subagents of a Claude Code session live in one terminal pane.
-- Run with: rex do dash.lua [KEY=VALUE...]   or: lua dash.lua [KEY=VALUE...]
--   session=ID|FILE  the Claude session (default: the newest session that has subagents)
--   replay=N         play a finished session again at N times the speed
--   open=1           open the dashboard in a Rex pane beside this one
--   once=1 cols= rows= at=   print one frame and stop (for tests)
local src = debug.getinfo(1, "S").source:gsub("^@", "")
local dir = src:match("^(.*)/[^/]*$") or "."
local M = dofile(dir .. "/core.lua")
local args = M.args()

if args.open then
  if not args.session and (os.getenv("CLAUDE_CODE_SESSION_ID") or "") ~= "" then args.session = os.getenv("CLAUDE_CODE_SESSION_ID") end
  return M.open_pane(src, "rexagents", args)
end
local file
if args.session then
  file = M.find_session(args.session) or M.fail("no session " .. tostring(args.session) .. " in " .. M.PROJECTS)
else
  file = M.newest_native() or M.fail("no session with native subagents in " .. M.PROJECTS)
end
local groups = { M.native_group(file) }
M.run({ groups = function() return groups end }, args)
