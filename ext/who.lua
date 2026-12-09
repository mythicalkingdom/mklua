-- Who is on line, from a Lua script:  mk -x ext/who.lua   (mkbbs.lua is next to it)
local bbs = require "mkbbs"
local n = bbs.query("node.list")
print("Nodes in use: " .. n)
for i = 1, n do
  print(bbs.field(i, "node"), bbs.field(i, "user"), "(" .. bbs.field(i, "activity") .. ")")
end
