local subjects = {"hello world", "", "abc123def", "  x  ", "a,b;c d", "The Quick Brown", "aaa", "f(a(b)c)", "key=val; k2=v2", "x.y.z", "%d", "\0a\0", "héllo"}
local pats = {"%a+", "%d+", "^%s*(.-)%s*$", "(%w+)=(%w+)", "a*", "a-", "a?b", ".", ".-", "[abc]+", "[^abc]+", "[a-c]", "%bf)", "%f[%a]%a+", "(a)(b)?", "()", "(.)%1", "[%d%a]+", "^h", "d$", "%%", "[]]", "[^]]", "[a-]", "x*$", "(%a)(%a)(%a)", "%s+", "%.", "%u%l+"}
for _, s in ipairs(subjects) do
  for _, p in ipairs(pats) do
    local r = {pcall(string.find, s, p)}
    io.write(table.concat((function() local t = {} for i, v in ipairs(r) do t[i] = tostring(v) end return t end)(), ","), " | ")
    r = {pcall(string.match, s, p)}
    io.write(table.concat((function() local t = {} for i = 1, #r do t[i] = tostring(r[i]) end return t end)(), ","), " | ")
    local ok, res, n = pcall(string.gsub, s, p, "<%0>")
    io.write(tostring(res), ",", tostring(n), " | ")
    local c = 0
    local ok2, err = pcall(function() for a, b in s:gmatch(p) do c = c + 1 end end)
    print(c, ok2 or err)
  end
end
print(("abc"):gsub("b", "%1"))
print(pcall(string.gsub, "abc", "(", "x"))
print(pcall(string.gsub, "abc", "%", "x"))
print(pcall(string.gsub, "abc", "[a", "x"))
print(pcall(string.gsub, "abc", "b", "%2"))
print(pcall(string.rep, "x", -1), ("x"):rep(3, ""))
print(("abc"):sub(2, -2), ("abc"):sub(-2), ("abc"):sub(10), ("abc"):sub(0, 0), ("abc"):sub(math.mininteger, math.maxinteger))
print(("x"):byte(10), ("abc"):byte(-10, 10))
print(string.format("%s|%s", 1, 1.0), tostring(1e300 * 1e10), #tostring(0/0))
print(table.concat({1, 2, 3}, ", ", 2, 3), pcall(table.concat, {1}, ",", 1, 2))
print(select(-2, "a", "b", "c"), pcall(select, 0))
print(string.len("\0\0"), ("x"):upper(), ("É"):lower())
print(tostring(12345678901234567890), 0xffffffffffffffff, 0x7fffffffffffffff + 1, 1e308 * 10)
print(8 % 3.5, -8 % 3.5, 2^1023 * 2, math.abs(math.mininteger), -math.mininteger)
print(#"héllo", utf8 and utf8.len("héllo"))
