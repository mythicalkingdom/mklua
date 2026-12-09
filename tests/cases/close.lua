local function res(name)
  return setmetatable({}, {__close = function(_, e) print("close", name, e) end})
end
do
  local a <close> = res("a")
  local b <close> = res("b")
  print("body")
end
local function f()
  local x <close> = res("x")
  return "ret", 1
end
print(f())
print(pcall(function()
  local y <close> = res("y")
  error("boom", 0)
end))
print(pcall(function()
  local z <close> = setmetatable({}, {__close = function() error("in close", 0) end})
  error("orig", 0)
end))
for i = 1, 3 do
  local c <close> = res("loop" .. i)
  if i == 2 then break end
end
local n <close> = nil
local fl <close> = false
print(pcall(function() local bad <close> = {} end))
print(pcall(function() local bad <close> = 42 end))
local k <const> = 5
print(k)
local co = coroutine.wrap(function()
  local r <close> = res("co")
  coroutine.yield(1)
  return 2
end)
print(co(), co())
