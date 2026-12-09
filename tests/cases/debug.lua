local function where() local i = debug.getinfo(2, "Sl"); return i.short_src .. ":" .. i.currentline end
print((where():gsub("^.*[/]", ""):gsub("%.lua", "")))
local function f() return debug.getinfo(1, "S") end
local i = f()
print(i.what, i.short_src:match("debug"), i.linedefined, i.source:sub(1, 1))
print(debug.getinfo(print).what, debug.getinfo(print).short_src)
print(debug.getinfo(f, "S").what, debug.getinfo(f).nparams, debug.getinfo(function(a, b, ...) end).isvararg)
print(debug.getinfo(100))
print(type(debug.traceback()), debug.traceback("msg"):match("^msg\nstack traceback:") ~= nil)
print(debug.traceback(12):match("^12\nstack traceback:") ~= nil, debug.traceback({}) ~= nil)
local mt = {__metatable = "locked"}
local t = setmetatable({}, mt)
print(getmetatable(t), debug.getmetatable(t) == mt)
local up1, up2 = 1, 2
local function g() return up1 + up2 end
print(debug.getupvalue(g, 1), debug.getupvalue(g, 2), debug.getupvalue(g, 3))
print(debug.setupvalue(g, 1, 10), g())
print(xpcall(function() error("x") end, debug.traceback) == false)
print(select("#", debug.sethook()), debug.gethook())
