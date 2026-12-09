print(_ENV == _G)
x = 10
print(_ENV.x, _G.x)
local env = {print = print, y = 5}
local f = load("y = y + 1; print(y, x); z = 'set'; return z", "chunk", "t", env)
print(f())
print(env.y, env.z, rawget(_G, "z"), rawget(_G, "y"))
local f2 = load("return function() return w end", "c2", "t", {w = "from env"})
print(f2()())
local function sandbox(code, e) local fn, err = load(code, "sb", "t", e); if not fn then return nil, err end return pcall(fn) end
print(sandbox("return os", {}))
print(sandbox("return math.floor(2.5)", {math = math}))
print(sandbox("return x", nil))
do
  local _ENV = {print = print, tostring = tostring}
  a = 1
  print(a, tostring(_ENV.a))
  local function inner() b = 2; return b end
  print(inner(), _ENV.b)
end
print(a, b)
local function with(_ENV) return v end
print(with({v = "param env"}))
local e2 = setmetatable({}, {__index = _G})
local g = load("n = 42; return print ~= nil, n", "c3", "t", e2)
print(g())
print(e2.n, rawget(_G, "n"))
print(load("return ...", "c4", "t", {})(1, 2, 3))
print(pcall(load("return nothing.x", "c5", "t", {})))
