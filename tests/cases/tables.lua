local t = {10, 20, 30, nil, 50}
print(#t == 5 or #t == 3, t[1], t[5])
local u = {}
for i = 1, 10 do u[i] = i * i end
print(#u, u[10], u[11])
u[#u] = nil
print(#u)
table.insert(u, 100)
table.insert(u, 1, 0)
print(#u, u[1], u[2], u[#u])
print(table.remove(u), table.remove(u, 1), #u)
print(table.concat(u, " ", 1, 3), table.concat({}, "x"), table.concat({1, 2.5, "z"}, "-"))
local keys = {}
for k in pairs({a = 1, b = 2, c = 3}) do keys[#keys + 1] = k end
table.sort(keys)
print(table.concat(keys, ","))
local arr = {5, 2, 8, 1, 9, 3}
table.sort(arr)
print(table.concat(arr, " "))
table.sort(arr, function(a, b) return a > b end)
print(table.concat(arr, " "))
local words = {"banana", "apple", "Cherry", "date"}
table.sort(words)
print(table.concat(words, " "))
print(table.unpack({1, 2, 3}))
print(table.unpack({1, 2, 3}, 2, 3))
print(select("#", table.unpack({}, 1, 3)))
local m = table.move({1, 2, 3}, 1, 3, 2)
print(table.concat(m, ","))
local nested = {a = {b = {c = "deep"}}}
print(nested.a.b.c, nested["a"]["b"].c)
local mixed = {1, 2, x = "x", [10] = "ten", [-1] = "neg", [1.5] = "frac", [2^53] = "big"}
print(mixed.x, mixed[10], mixed[-1], mixed[1.5], mixed[2^53], mixed[2.0], #mixed)
local c = 0
for i, v in ipairs({1, 2, nil, 4}) do c = c + 1 end
print(c)
local sparse = {}
sparse[1000] = 1
sparse[1] = 1
print(#sparse == 1 or #sparse == 1000)
local cnt = 0
for k, v in pairs({1, 2, 3, a = 1, b = 2}) do cnt = cnt + 1 end
print(cnt)
local d = {}
d[1.0] = "a"; d[2] = "b"
print(d[1], d[2.0], #d)
print(next({}), next({5}))
print(rawlen({1, 2}), rawlen("abc"), #{n = 1})
local r = {}
for i = 1, 5 do r[i] = i end
for i = 1, 5 do r[i] = nil end
print(#r, next(r))
local del = {a = 1, b = 2, c = 3}
for k in pairs(del) do del[k] = nil end
print(next(del))
print(pcall(function() local t = {} t[nil] = 1 end))
print(pcall(function() local t = {} t[0/0] = 1 end))
print(({})[nil], ({})[0/0])
print(pcall(table.insert, {}, 5, 1))
print(pcall(table.insert, {}, 1, 2, 3))
print(pcall(table.concat, {{}}))
print(pcall(next, {}, "nokey"))
print(#"abc" + #{1, 2})
