local function counter()
  local n = 0
  return function() n = n + 1; return n end, function() return n end
end
local inc, get = counter()
inc(); inc()
print(get())
local fns = {}
for i = 1, 3 do fns[i] = function() return i end end
print(fns[1](), fns[2](), fns[3]())
local k = 1
local ws = {}
while k <= 3 do local j = k; ws[k] = function() j = j + 10; return j end; k = k + 1 end
print(ws[1](), ws[1](), ws[2]())
local function va(...)
  local a, b = ...
  return select("#", ...), a, b, ...
end
print(va())
print(va(1))
print(va(1, 2, 3))
print((va(1, 2, 3)))
local t = {va(1, 2)}
print(#t)
local function tail(n) if n == 0 then return "done" end return tail(n - 1) end
print(tail(100))
local function rec(n) return n == 0 and 0 or n + rec(n - 1) end
print(rec(100))
print(select(-1, 1, 2, 3), select(2, "a", "b", "c"))
print(table.pack(1, nil, 3).n, table.unpack({1, 2, 3}, 2))
print((pcall(function() local function f() return f() + 1 end return f() end)))
local a <const> = 5
print(a)
do local x = 1; do local x = x + 1; print(x) end print(x) end
local f = function(...) return ... end
print(f(1, 2), f(3))
print(type(print), type(nil), type({}), type("x"), type(2), type(print) == "function")
print(load("return 1 + 1")(), load("syntax error here"))
print(load("local a, b = ... return a * b")(6, 7))
local env = 0
for i = 1, 10 do if i % 2 == 0 then goto continue end env = env + i ::continue:: end
print(env)
