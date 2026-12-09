-- weak values
local wv = setmetatable({}, {__mode = "v"})
wv[1] = {}; wv[2] = "kept string"; wv.a = {}; wv.b = 42
local keep = {}; wv.c = keep
collectgarbage()
print(wv[1], wv[2], wv.a, wv.b, wv.c == keep)
-- weak keys
local wk = setmetatable({}, {__mode = "k"})
wk[{}] = 1; wk[keep] = 2; wk["s"] = 3
collectgarbage()
local n = 0 for k, v in pairs(wk) do n = n + 1 end
print(n, wk[keep], wk.s)
-- a cache pattern
local cache = setmetatable({}, {__mode = "kv"})
local function get(i) local v = cache[i]; if not v then v = {i}; cache[i] = v end return v end
local a = get(1); get(2); get(3)
collectgarbage()
print(cache[1] == a, cache[2], cache[3])
-- __gc
local log = {}
do
  local x = setmetatable({name = "x"}, {__gc = function(o) log[#log + 1] = "gc " .. o.name end})
  x = nil
end
collectgarbage()
print(#log, log[1])
collectgarbage()
print(#log)
-- resurrection: the finalizer sees its fields
local mt = {__gc = function(o) log[#log + 1] = o.payload.v end}
do local y = setmetatable({payload = {v = "payload"}}, mt) end
collectgarbage()
print(log[2])
-- __gc added after setmetatable is ignored
local late = {}
local obj = setmetatable({}, late)
late.__gc = function() log[#log + 1] = "late" end
obj = nil
collectgarbage()
print(#log)
-- errors in finalizers are ignored
do local z = setmetatable({}, {__gc = function() error("ignored") end}) end
collectgarbage()
print("after bad finalizer")
-- finalizers run at exit, newest first
local k1 = setmetatable({}, {__gc = function() print("exit 1") end})
local k2 = setmetatable({}, {__gc = function() print("exit 2") end})
local survivor = setmetatable({}, {__gc = function() print("exit survivor") end})
print("end of script")
