print(type(os.time()), type(os.clock()), os.date("%Y", 0) == "1970" or os.date("%Y", 0) == "1969")
print(os.date("!%Y-%m-%d %H:%M:%S", 86400 * 365))
print(os.date("!*t", 0).year, os.date("!*t", 3600).hour)
print(os.difftime(10, 4))
math.randomseed(42)
local a = math.random(1, 100)
math.randomseed(42)
print(a == math.random(1, 100), math.random() < 1, math.random(5) <= 5)
print(math.abs(-3), math.abs(-3.5), math.ceil(2.1), math.floor(-2.1), math.fmod(7, 3), math.fmod(-7, 3))
print(math.min(3, 1.5), math.max(2, 2.5), math.sqrt(16), math.sin(0), math.cos(0), math.exp(0), math.log(1))
print(math.log(8, 2), math.log(100, 10), math.ult(1, -1), math.modf(3.7))
print(math.floor(2^31 + 0.5), math.ceil(-0.5), math.huge // 1)
print(tostring(2^63), math.tointeger(2^53), 2^63 == math.maxinteger + 1.0)
print(string.format("%.14g", 0.1), 7.0, -7.0, 1e15, 123456.789e3)
print(tonumber("10", 2), tonumber("ff", 16), tonumber("8", 8), tonumber(""), tonumber("1 2"), tonumber(nil))
print(tonumber("0x"), tonumber("1e"), tonumber(".5"), tonumber("5."), tonumber("0x.8"), tonumber("inf"), tonumber("nan"))
print(#arg, arg[0] ~= nil)
print(select("#", nil, nil), (select("#")))
print(next({}) == nil, type(next), rawequal("a", "a"))
print(_VERSION, _G._G == _G, _G.print == print)
x = 10
print(_G.x, _G["x"])
_G.y = 20
print(y)
local s = 0
for i = 1, 100 do s = s + i end
print(s)
local n = 0
repeat local done = n >= 3; n = n + 1 until done
print(n)
while true do n = n + 1; if n > 10 then break end end
print(n)
print(#{...}, ... == nil)
print(string.format("%5s|%-5s|", 1, 2))
print(tostring(print):match("^function: ") ~= nil)
