-- The BBS for a Lua script (mk -x, or an extension): names over host.call.
-- Copy this file next to the script (require reads it from the folder of the program):  local bbs = require "mkbbs"
--
-- A command keeps its answer and says how many lines it has (records of a table, or lines of a text); the functions below read it.
-- A call the script may not make, or that fails, is a Lua error with the text of the BBS (catch it with pcall).
--
--   bbs.query(cmd)        run a command, returns the number of records (lines)
--   bbs.field(n, name)    a field of record n (from 1) of the last answer
--   bbs.line(n)           line n (0 = the names of the fields of a table, separated by TAB)
--   bbs.meta(name)        a value of the whole answer, for example "next"
--   bbs.value(cmd)        the first record of a command, or its one value
--   bbs.records(cmd)      the answer as an array of tables { name = value, ... }
--   bbs.text(cmd)         the answer of a text command (msg.text) as an array of lines
--   bbs.each(cmd)         for i, rec in bbs.each("node.list") do ... end
--   bbs.argc(), bbs.arg(n)  the host's own list of arguments (arg 0 is the script); a Lua script has them in `arg` and `...` as well
--   bbs.log(text)         a line in the BBS log (needs log:write)
--   bbs.quote(s)          a word for a command: "Mark May" in quotes is one word
local bbs = {}

local function call(cmd)
  local answer, err = host.call(cmd)
  if answer == nil then error(err, 3) end
  return answer
end

function bbs.query(cmd) return tonumber(call(cmd)) or 0 end
function bbs.field(n, name) return call("field " .. n .. " " .. name) end
function bbs.line(n) return call("line " .. n) end
function bbs.meta(name) return call("meta " .. name) end
function bbs.value(cmd) return call("=" .. cmd) end
function bbs.argc() return tonumber(call("argc")) or 0 end
function bbs.arg(n) return call("arg " .. n) end
function bbs.log(text) bbs.query("log.write " .. text) end

function bbs.quote(s) return '"' .. tostring(s):gsub('"', "'") .. '"' end

local function split_tab(s)
  local t, from = {}, 1
  while true do
    local i = s:find("\t", from, true)
    if not i then t[#t + 1] = s:sub(from); return t end
    t[#t + 1] = s:sub(from, i - 1)
    from = i + 1
  end
end

function bbs.records(cmd)
  local n = bbs.query(cmd)
  local names = split_tab(bbs.line(0))
  local out = {}
  for i = 1, n do
    local values, rec = split_tab(bbs.line(i)), {}
    for k, name in ipairs(names) do rec[name] = values[k] or "" end
    out[i] = rec
  end
  return out
end

function bbs.text(cmd)
  local n = bbs.query(cmd)
  local out = {}
  for i = 1, n do out[i] = bbs.line(i) end
  return out
end

function bbs.each(cmd)
  local recs, i = bbs.records(cmd), 0
  return function()
    i = i + 1
    if recs[i] then return i, recs[i] end
  end
end

return bbs
