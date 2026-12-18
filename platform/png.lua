-- Writes PNG without compression: simple and without libraries.

local ffi = require("ffi")
local bit = require("bit")
local band, bxor, rshift = bit.band, bit.bxor, bit.rshift

local crcTable = ffi.new("int32_t[256]")
for i = 0, 255 do
  local c = i
  for _ = 1, 8 do
    c = band(c, 1) == 1 and bxor(rshift(c, 1), 0xEDB88320) or rshift(c, 1)
  end
  crcTable[i] = c
end

local function crc32(str)
  local p, c = ffi.cast("const uint8_t*", str), -1
  for i = 0, #str - 1 do
    c = bxor(crcTable[band(bxor(c, p[i]), 255)], rshift(c, 8))
  end
  return bit.bnot(c)
end

local function be32(n)
  return string.char(band(rshift(n, 24), 255), band(rshift(n, 16), 255),
    band(rshift(n, 8), 255), band(n, 255))
end

-- src: BGRA pixels, w * h * 4 bytes
local function save(path, w, h, src)
  local stride = w * 3 + 1
  local total = stride * h
  local raw = ffi.new("uint8_t[?]", total)
  for y = 0, h - 1 do
    local o, s = y * stride, y * w * 4
    for x = 0, w - 1 do
      raw[o + x * 3 + 1] = src[s + x * 4 + 2]
      raw[o + x * 3 + 2] = src[s + x * 4 + 1]
      raw[o + x * 3 + 3] = src[s + x * 4]
    end
  end

  local parts = { "\120\1" } -- zlib header, then "stored" blocks
  for at = 0, total - 1, 65535 do
    local n = math.min(65535, total - at)
    local lo, hi = n % 256, math.floor(n / 256)
    parts[#parts + 1] = string.char(at + n >= total and 1 or 0, lo, hi, 255 - lo, 255 - hi)
    parts[#parts + 1] = ffi.string(raw + at, n)
  end
  local a, b = 1, 0
  for i = 0, total - 1 do
    a = (a + raw[i]) % 65521
    b = (b + a) % 65521
  end
  parts[#parts + 1] = be32(b * 65536 + a)

  local f = assert(io.open(path, "wb"))
  local function chunk(kind, data)
    f:write(be32(#data), kind, data, be32(crc32(kind .. data)))
  end
  f:write("\137PNG\r\n\26\n")
  chunk("IHDR", be32(w) .. be32(h) .. "\8\2\0\0\0")
  chunk("IDAT", table.concat(parts))
  chunk("IEND", "")
  f:close()
end

return { save = save }
