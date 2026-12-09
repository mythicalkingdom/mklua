local V = {}
V.__index = V
V.__add = function(a, b) return setmetatable({x = a.x + b.x}, V) end
V.__eq = function(a, b) return a.x == b.x end
V.__lt = function(a, b) return a.x < b.x end
V.__le = function(a, b) return a.x <= b.x end
V.__tostring = function(a) return "V(" .. a.x .. ")" end
V.__len = function(a) return a.x end
V.__call = function(self, y) return self.x + y end
V.__concat = function(a, b) return tostring(a) .. "|" .. tostring(b) end
V.__unm = function(a) return setmetatable({x = -a.x}, V) end
function V.new(x) return setmetatable({x = x}, V) end
function V:get() return self.x end
local a, b = V.new(1), V.new(2)
print(tostring(a + b), a == b, a < b, a <= b, a > b, #a, a(10), a .. b, a .. "s", tostring(-a), a:get())
print(V.new(1) == V.new(1), rawequal(V.new(1), V.new(1)))
local t = setmetatable({}, {__index = function(t, k) return k .. "!" end, __newindex = function(t, k, v) rawset(t, k, v * 2) end})
print(t.foo, t[1])
t.x = 5
print(t.x, rawget(t, "y"))
local base = {greet = function() return "hi" end}
local derived = setmetatable({}, {__index = base})
local more = setmetatable({}, {__index = derived})
print(more.greet(), more.nothing)
print(getmetatable("x").__index == string, getmetatable({}), getmetatable(setmetatable({}, {__metatable = "locked"})))
print(pcall(setmetatable, setmetatable({}, {__metatable = 1}), {}))
local log = {}
local p = setmetatable({}, {__index = function(_, k) log[#log + 1] = k; return nil end})
local _ = p.a, p.b
print(table.concat(log, ","))
print(pcall(function() return {} + 1 end))
print(pcall(function() return #5 end))
print(pcall(function() local t = nil; t.x = 1 end))
print(pcall(function() undefinedfn() end))
print(pcall(function() local t = {} t.a.b = 1 end))
print(pcall(function() return "a" .. {} end))
print(pcall(function() return ("x"):nomethod() end))
do local ok, e = pcall(error, {code = 1}); print(ok, type(e), e.code) end
print(pcall(error, "msg", 0))
print(pcall(error))
print(select(2, pcall(error, setmetatable({}, {__tostring = function() return "custom" end}))))
print(xpcall(function() error("E") end, function(m) return "handled: " .. m end))
print(pcall(assert, false))
print(pcall(assert, nil, "assert msg"))
print(pcall(assert, 1, 2))
for k, v in pairs(setmetatable({}, {__pairs = function(t) return function(_, k) if not k then return 1, "one" end end, t, nil end})) do print(k, v) end
local ro = setmetatable({}, {__newindex = function() error("read-only", 2) end})
print(pcall(function() ro.x = 1 end))
