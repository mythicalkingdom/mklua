-- bounds that used to crash or run away (see CLAUDE.md "Safety")
local function try(f, ...) local ok, e = pcall(f, ...) return ok, (tostring(e):gsub("^[^:]*:%d+: ", "")) end

-- the parser is bounded like real Lua's 200 levels
print(load(("("):rep(100000)))
print(load("return " .. ("{"):rep(50000) .. ("}"):rep(50000)))
print(load("x = " .. ("- "):rep(100000) .. "1"))
print(load(("do "):rep(1000) .. ("end "):rep(1000)))
print(load("return " .. ("("):rep(50) .. "1" .. (")"):rep(50))() )

-- table.move: the checks of real Lua
print(try(table.move, {}, 1, math.maxinteger, 2))
print(try(table.move, {1, 2, 3}, math.mininteger, math.maxinteger, 1))
print(table.concat(table.move({1, 2, 3}, 1, 3, 2), ","))
print(table.concat(table.move({1, 2, 3}, 2, 3, 1), ","))

-- os.time / os.date: out-of-range values are errors
print(try(os.time, {year = 1e12, month = 1, day = 1}))
print(try(os.time, {year = 0, month = 1, day = 1}))
print(try(os.date, "%Y", 1e18))
print(try(os.date, "%Y", -1e18))
print(os.date("!%Y-%m-%d", 86400))

-- a pattern with no match and no deep recursion still answers
print(("abc"):find("b"), ("aaa"):gsub("a", "b"))

-- a long chain of operators is bounded too (it is evaluated and freed recursively)
print(load("return " .. ("1+"):rep(100000) .. "1"))
print(load("return " .. ("1+"):rep(4000) .. "1")())
