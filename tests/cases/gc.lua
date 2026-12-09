-- values held only by native code or half-evaluated expressions while the collector runs
local function mk(i) return {i, tostring(i) .. "x", {i * 2}} end
local t = {}
for i = 1, 200 do t[i] = mk(i) end
table.sort(t, function(a, b) local junk = mk(a[1]); return a[1] > b[1] end)
print(t[1][1], t[200][1], t[1][2], t[1][3][1])
print((("abc"):gsub("%w", function(c) local j = mk(1); return c:upper() .. #j end)))
local s = {}
for i = 1, 300 do s[#s + 1] = mk(i)[2] .. mk(i)[2] end
print(#table.concat(s), s[300])
print(mk(1)[2] .. mk(2)[2] .. mk(3)[2], #{mk(1), mk(2), mk(3), mk(4)})
local function f(...) local a = {...}; return mk(a[1]), mk(a[2]) end
local x, y = f(5, 6)
print(x[2], y[2], select("#", f(1, 2)))
for k, v in pairs({mk(1), mk(2)}) do local j = mk(k); io.write(v[2], j[2], " ") end print()
for w in ("a b c"):gmatch("%a") do local j = mk(1); io.write(w, j[2], " ") end print()
local obj = setmetatable({}, {__index = function(_, k) return mk(k) end, __add = function(a, b) return mk(7) end})
print(obj[3][2], (obj + obj)[2], (obj + 1)[1])
print(select(2, pcall(function() local j = mk(1); error(mk(9)) end))[2])
local co = coroutine.wrap(function(a) local keep = mk(a); while true do local g = coroutine.yield(keep[2]); keep = mk(g) end end)
print(co(1), co(2), co(3))
local fs = {}
for i = 1, 50 do local c = i; fs[i] = function() c = c + 1; return c .. mk(c)[2] end end
print(fs[1](), fs[1](), fs[50](), collectgarbage("count") > 0)
local big = 0
for i = 1, 20000 do local g = {string.rep("x", 100), i}; big = big + #g[1] end
print(big)
