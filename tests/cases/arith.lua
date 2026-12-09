print(1 + 2, 1 + 2.0, 7 // 2, -7 // 2, 7 // -2, 7.0 // 2, 7 % 3, -7 % 3, 7 % -3, -7.5 % 2)
print(10 / 2, 2 ^ 2, 2 ^ 0.5 == math.sqrt(2), 1 // 0.0, -1 // 0.0, 0/0 ~= 0/0)
print(math.maxinteger + 1 == math.mininteger, math.mininteger // -1, 5 // 0.0)
print(3 & 5, 3 | 5, 3 ~ 5, ~5, 1 << 4, 256 >> 4, -1 >> 60, 1 << 64, 1 << -1)
print("10" + 5, "3" * "4", 10 .. 20, "0x10" + 0, 1e2, 5 // 1 | 0)
print(1 == 1.0, math.type(1), math.type(1.0), math.type("1"), 2^53 == 2^53 + 1)
print(100000000000000, 1e14, 123456789012345678)
print(0.1 + 0.2, 1/3, 100 / 3, 1e300 * 1e10, -1e300 * 1e10)
print(8 // 3 * 3 + 8 % 3, 2^-1, -2^2, not nil == true)
print(pcall(function() return 1 // 0 end))
print(pcall(function() return 1 % 0 end))
print(pcall(function() return 1 < "2" end))
print(pcall(function() return {} < {} end))
print(pcall(function() return 1.5 | 0 end))
print(math.tointeger(3.0), math.tointeger(3.5), math.tointeger("8"), 3 | 0.0)
for i = 3, 1, -1 do io.write(i, " ") end
for i = 1.0, 2 do io.write(i, " ") end
for i = 1, 0 do io.write("never") end
print()
