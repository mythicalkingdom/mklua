local vals = {0, 1, -1, 0.5, -0.5, 1/3, 2/3, 100, 1e10, 1e15, 1e16, 123456789.123, 1e-5, 1.5e-10, 255, 2^31, 2^53, 2^63, -2^63, 1e100, 12345.6789, 0.1, 99.995, 5e-324, 1.7976931348623157e308, 3.14159265358979}
local fmts = {"%d","%5d","%-5d|","%05d","%+d","%x","%X","%#x","%o","%c","%e","%.3e","%E","%f","%.0f","%.1f","%10.2f","%-10.2f|","%+.2f","%g","%.3g","%G","%.10g","%#g","%s","%10s","%.3s","%q","%i","%u","% d","%.0e","%#.0f","%a"}
for _, v in ipairs(vals) do
  io.write(tostring(v), " [", math.type(v), "]")
  for _, f in ipairs(fmts) do
    local ok, r = pcall(string.format, f, v)
    io.write(" ", ok and r or "ERR")
  end
  print()
end
for _, v in ipairs(vals) do print(v, -v, v // 1, v % 7, v / 3, v ^ 2, math.floor(v) == v, tostring(v) .. "", #tostring(v)) end
print(string.format("%q", 1/3), string.format("%q", 10), string.format("%q", "a\0b\r\n\"\\"), string.format("%q", math.mininteger))
print(tonumber("0x1p4"), tonumber("1e+5"), tonumber("  0x10  "), tonumber("1_0"), tonumber("١"), tonumber("0b1"), tonumber("-0x10"), tonumber("- 1"))
print(math.maxinteger // -1, math.mininteger % -1, 5 // -2, -5 // 2, 5.5 // -2, -5.5 % 2, 5 % -2.5, 3 % math.huge, -3 % math.huge, 3 % -math.huge)
print(7 >> 1, -7 >> 1, 7 << 63, 1 << 63, 2^63 | 0 == nil)
