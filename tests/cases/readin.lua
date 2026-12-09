local a = io.read()
local n = io.read("n")
local rest = io.read("l")
print(a, n, rest)
for l in io.lines() do io.write("<", l, ">") end
print()
print(io.read())
