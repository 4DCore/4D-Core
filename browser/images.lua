-- Images: PNG, JPEG, GIF (first frame), BMP and whatever else the system can read:
-- WIC on Windows, SDL2_image on Linux and macOS.

local system = require("browser.system")

if jit.os ~= "Windows" then
  local draw = require("platform.host").draw
  return { decode = function(body)
    if #body == 0 then return nil end
    local path = system.tempFile()
    local f = io.open(path, "wb")
    if not f then return nil end
    f:write(body)
    f:close()
    local image = draw.decode(path)
    system.delete(path)
    return image
  end }
end

local ffi = require("ffi")
local win32 = require("platform.win32")
local d2d = require("platform.d2d")

ffi.cdef([[
long CoInitializeEx(void*, uint32_t);
long CoCreateInstance(const GUID4D*, void*, uint32_t, const GUID4D*, void**);
]])
local ole = ffi.load("ole32")

local M = { library = ole } -- this reference keeps the library loaded
local MAX_SIDE = 8192

local function method(obj, index, ctype)
  return ffi.cast(ctype, ffi.cast("void***", obj)[0][index])
end
local function release(obj) method(obj, 2, "uint32_t(*)(void*)")(obj) end

local function guid(a, b, c, d) return ffi.new("GUID4D", { a, b, c, d }) end
local out, size = ffi.new("void*[1]"), ffi.new("uint32_t[2]")
ole.CoInitializeEx(nil, 2)
local hr = ole.CoCreateInstance(
  guid(0xcacaf262, 0x9370, 0x4615, { 0xa1, 0x3b, 0x9f, 0x55, 0x39, 0xda, 0x4c, 0x0a }), nil, 1,
  guid(0xec5ec8a9, 0xc395, 0x4314, { 0x9c, 0x77, 0x54, 0xd7, 0xa9, 0x35, 0xff, 0x70 }), out)
assert(hr == 0, "cannot start WIC")
local factory = out[0]
local PBGRA = guid(0x6fddc324, 0x4e03, 0x4bfe, { 0xb1, 0x85, 0x3d, 0x77, 0x76, 0x8d, 0xc9, 0x10 })

-- Decodes the content of an image file; nil if the format is unknown.
function M.decode(body)
  if #body == 0 then return nil end
  local path = system.tempFile()
  local f = io.open(path, "wb")
  if not f then return nil end
  f:write(body)
  f:close()

  local owned, result = {}, nil
  local function try(ok)
    if ok ~= 0 then return false end
    owned[#owned + 1] = out[0]
    return true
  end
  repeat
    local name = win32.wide(system.toUtf8(path, 0))
    if not try(method(factory, 3, "long(*)(void*, const wchar_t*, void*, uint32_t, uint32_t, void**)")(
      factory, name, nil, 0x80000000, 1, out)) then break end
    local decoder = owned[#owned]
    if not try(method(decoder, 13, "long(*)(void*, uint32_t, void**)")(decoder, 0, out)) then break end
    local frame = owned[#owned]
    method(frame, 3, "long(*)(void*, uint32_t*, uint32_t*)")(frame, size, size + 1)
    local w, h = size[0], size[1]
    if w == 0 or h == 0 or w > MAX_SIDE or h > MAX_SIDE then break end
    if not try(method(factory, 10, "long(*)(void*, void**)")(factory, out)) then break end
    local converter = owned[#owned]
    if method(converter, 8, "long(*)(void*, void*, const GUID4D*, uint32_t, void*, double, uint32_t)")(
      converter, frame, PBGRA, 0, nil, 0, 0) ~= 0 then break end
    -- 2: decode at once, so that the file is not needed any more
    if method(factory, 18, "long(*)(void*, void*, uint32_t, void**)")(
      factory, converter, 2, out) ~= 0 then break end
    result = d2d.image(out[0], w, h)
  until true
  for i = #owned, 1, -1 do release(owned[i]) end
  system.delete(path)
  return result
end

return M
