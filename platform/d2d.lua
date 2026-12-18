-- Drawing on the GPU with Direct2D, fonts with DirectWrite.
-- The text measurer for layout is here too: measure and metrics.

local ffi = require("ffi")
local win32 = require("platform.win32")

ffi.cdef([[
typedef struct { uint32_t a; uint16_t b, c; uint8_t d[8]; } GUID4D;
typedef struct { float l, t, r, b; } RECTF4D;
typedef struct { float l, t, r, b, rx, ry; } RRECTF4D;
typedef struct { float r, g, b, a; } COLORF4D;
typedef struct { uint32_t type, format, alpha; float dpiX, dpiY; uint32_t usage, level; } RTPROPS4D;
typedef struct { void* hwnd; uint32_t w, h, present; } HWNDPROPS4D;
typedef struct { uint32_t w, h; } SIZEU4D;
typedef struct { float left, top, width, widthAll, height, layoutW, layoutH;
  uint32_t bidi, lines; } TEXTMETRICS4D;
typedef struct { uint32_t len, trailing, newline; float height, baseline; int trimmed; } LINEMETRICS4D;
typedef struct { float m11, m12, m21, m22, dx, dy; } MATRIX4D;
long D2D1CreateFactory(uint32_t, const GUID4D*, const void*, void**);
long DWriteCreateFactory(uint32_t, const GUID4D*, void**);
]])

local d2d1, dwrite = ffi.load("d2d1"), ffi.load("dwrite")

-- A COM method: its index in the function table and its type.
local function method(index, signature)
  local ctype = ffi.typeof(signature)
  return function(obj)
    return ffi.cast(ctype, ffi.cast("void***", obj)[0][index])
  end
end

local Release = method(2, "uint32_t(*)(void*)")
-- ID2D1Factory
local CreateHwndTarget = method(14, "long(*)(void*, const RTPROPS4D*, const HWNDPROPS4D*, void**)")
local CreateDCTarget = method(16, "long(*)(void*, const RTPROPS4D*, void**)")
-- ID2D1RenderTarget
local CreateBrush = method(8, "long(*)(void*, const COLORF4D*, const void*, void**)")
local DrawRect = method(16, "void(*)(void*, const RECTF4D*, void*, float, void*)")
local FillRect = method(17, "void(*)(void*, const RECTF4D*, void*)")
local DrawRound = method(18, "void(*)(void*, const RRECTF4D*, void*, float, void*)")
local FillRound = method(19, "void(*)(void*, const RRECTF4D*, void*)")
local DrawText = method(27, [[void(*)(void*, const wchar_t*, uint32_t, void*,
  const RECTF4D*, void*, uint32_t, uint32_t)]])
local Clear = method(47, "void(*)(void*, const COLORF4D*)")
local BeginDraw = method(48, "void(*)(void*)")
local EndDraw = method(49, "long(*)(void*, void*, void*)")
local CreateFromWic = method(5, "long(*)(void*, void*, const void*, void**)")
local DrawBitmap = method(26, "void(*)(void*, void*, const RECTF4D*, float, uint32_t, const void*)")
local SetTransform = method(30, "void(*)(void*, const MATRIX4D*)")
local PushClip = method(45, "void(*)(void*, const RECTF4D*, uint32_t)")
local PopClip = method(46, "void(*)(void*)")
local SetDpi = method(51, "void(*)(void*, float, float)")
local BindDC = method(57, "long(*)(void*, void*, const RECT4D*)")  -- ID2D1DCRenderTarget
local Resize = method(58, "long(*)(void*, const SIZEU4D*)")        -- ID2D1HwndRenderTarget
local SetColor = method(8, "void(*)(void*, const COLORF4D*)")      -- ID2D1SolidColorBrush
-- IDWriteFactory, IDWriteTextFormat, IDWriteTextLayout
local CreateFormat = method(15, [[long(*)(void*, const wchar_t*, void*, uint32_t, uint32_t,
  uint32_t, float, const wchar_t*, void**)]])
local CreateLayout = method(18, [[long(*)(void*, const wchar_t*, uint32_t, void*,
  float, float, void**)]])
local SetWrapping = method(5, "long(*)(void*, uint32_t)")
local SetLineSpacing = method(10, "long(*)(void*, uint32_t, float, float)")
local GetLineMetrics = method(59, "long(*)(void*, LINEMETRICS4D*, uint32_t, uint32_t*)")
local GetMetrics = method(60, "long(*)(void*, TEXTMETRICS4D*)")

local function check(hr, what)
  if hr ~= 0 then error(("%s: error 0x%08X"):format(what, hr % 2 ^ 32), 2) end
end

local out = ffi.new("void*[1]")
check(d2d1.D2D1CreateFactory(0, ffi.new("GUID4D", { 0x06152247, 0x6f50, 0x465a,
  { 0x92, 0x45, 0x11, 0x8b, 0xfd, 0x3b, 0x60, 0x07 } }), nil, out), "Direct2D")
local factory = out[0]
check(dwrite.DWriteCreateFactory(0, ffi.new("GUID4D", { 0xb859ee5a, 0xd838, 0x4b5b,
  { 0xa2, 0xe8, 0x1a, 0xdc, 0x7d, 0x93, 0xdb, 0x48 } }), out), "DirectWrite")
local writer = out[0]

-- This reference is required: without it the garbage collector would unload the
-- libraries together with the code of the objects created by them.
local M = { libraries = { d2d1, dwrite } }

---------------------------------------------------------------- fonts

local locale = win32.wide("en-us")
local fonts = {}

local function textLayout(font, str)
  local w, n = win32.wide(str)
  check(CreateLayout(writer)(writer, w, n, font.format, 1e6, 1e6, out), "CreateTextLayout")
  return out[0]
end

local function fontOf(s)
  local font = fonts[s.fontkey]
  if font then return font end
  local family = win32.wide(s.family)
  check(CreateFormat(writer)(writer, family, nil, s.weight, s.italic and 2 or 0, 5,
    s.fs, locale, out), "font " .. s.family)
  font = { format = out[0], widths = {}, count = 0 }
  SetWrapping(font.format)(font.format, 1)
  local lay = textLayout(font, "Hg")
  local line, count = ffi.new("LINEMETRICS4D[1]"), ffi.new("uint32_t[1]")
  check(GetLineMetrics(lay)(lay, line, 1, count), "GetLineMetrics")
  Release(lay)(lay)
  font.asc, font.desc = line[0].baseline, line[0].height - line[0].baseline
  -- Fix the line height so that an emoji from another font cannot move the baseline.
  SetLineSpacing(font.format)(font.format, 1, line[0].height, line[0].baseline)
  fonts[s.fontkey] = font
  return font
end

local tm = ffi.new("TEXTMETRICS4D")
function M.measure(str, s)
  local font = fontOf(s)
  local w = font.widths[str]
  if w then return w end
  local lay = textLayout(font, str)
  GetMetrics(lay)(lay, tm)
  Release(lay)(lay)
  w = tm.widthAll
  if font.count >= 20000 then font.widths, font.count = {}, 0 end
  font.widths[str], font.count = w, font.count + 1
  return w
end

function M.metrics(s)
  local font = fontOf(s)
  return font.asc, font.desc
end

---------------------------------------------------------------- drawing

local STROKE, TEXT, IMAGE, CLIP, UNCLIP = 2, 3, 4, 5, 6 -- as in modules/paint
local rectf, rrectf, colorf = ffi.new("RECTF4D"), ffi.new("RRECTF4D"), ffi.new("COLORF4D")

local function setColor(c)
  local a = c % 256
  local rgb = (c - a) / 256
  colorf.b = rgb % 256 / 255
  colorf.g = math.floor(rgb / 256) % 256 / 255
  colorf.r = math.floor(rgb / 65536) / 255
  colorf.a = a / 255
end

local function owned(ptr)
  return ffi.gc(ptr, function(p) Release(p)(p) end)
end

-- An image from an IWICBitmapSource already decoded to 32bppPBGRA.
-- Takes over the reference and releases it together with the table.
function M.image(source, w, h)
  return { source = owned(source), w = w, h = h }
end

-- Copies of images in video memory; they belong to one drawing surface.
local uploaded = setmetatable({}, { __mode = "k" })
local uploadedTo

local function bitmapFor(rt, image)
  if uploadedTo ~= rt then
    uploaded, uploadedTo = setmetatable({}, { __mode = "k" }), rt
  end
  local b = uploaded[image]
  if b == nil then
    b = CreateFromWic(rt)(rt, image.source, nil, out) == 0 and owned(out[0]) or false
    uploaded[image] = b
  end
  return b
end

local matrix = ffi.new("MATRIX4D", { 1, 0, 0, 1, 0, 0 })

-- list.ox, list.oy move the whole list.
local function drawList(rt, brush, list)
  matrix.dx, matrix.dy = list.ox or 0, list.oy or 0
  SetTransform(rt)(rt, matrix)
  local fillRect, drawRect = FillRect(rt), DrawRect(rt)
  local fillRound, drawRound, drawText = FillRound(rt), DrawRound(rt), DrawText(rt)
  local paintBrush, last = SetColor(brush), nil
  for i = 0, list.n - 1 do
    local kind, x, y, w, h = list.kind[i], list.x[i], list.y[i], list.w[i], list.h[i]
    local color = list.color[i]
    if color ~= last then
      setColor(color)
      paintBrush(brush, colorf)
      last = color
    end
    if kind == TEXT then
      local s = list.style[i]
      local font = fontOf(s)
      local wide, n = win32.wide(list.str[i])
      rectf.l, rectf.t, rectf.r, rectf.b = x, y, x + w + 1000, y + h + 10
      drawText(rt, wide, n, font.format, rectf, brush, 4, 0) -- 4: color emoji
      if s.underline then
        local uy = y + font.asc + s.fs * 0.1
        rectf.l, rectf.t, rectf.r, rectf.b = x, uy, x + w, uy + math.max(1, s.fs / 16)
        fillRect(rt, rectf, brush)
      end
    elseif kind == IMAGE then
      local bitmap = bitmapFor(rt, list.str[i])
      rectf.l, rectf.t, rectf.r, rectf.b = x, y, x + w, y + h
      if bitmap then DrawBitmap(rt)(rt, bitmap, rectf, 1, 1, nil) end
    elseif kind == CLIP then
      rectf.l, rectf.t, rectf.r, rectf.b = x, y, x + w, y + h
      PushClip(rt)(rt, rectf, 1)
    elseif kind == UNCLIP then
      PopClip(rt)(rt)
    else
      local stroke, radius = list.stroke[i], list.radius[i]
      local half = kind == STROKE and stroke / 2 or 0 -- borders are drawn inwards
      local l, t, r, b = x + half, y + half, x + w - half, y + h - half
      if radius > 0 then
        local rr = math.max(0, math.min(radius, w / 2, h / 2) - half)
        rrectf.l, rrectf.t, rrectf.r, rrectf.b, rrectf.rx, rrectf.ry = l, t, r, b, rr, rr
        if kind == STROKE then drawRound(rt, rrectf, brush, stroke, nil)
        else fillRound(rt, rrectf, brush) end
      else
        rectf.l, rectf.t, rectf.r, rectf.b = l, t, r, b
        if kind == STROKE then drawRect(rt, rectf, brush, stroke, nil)
        else fillRect(rt, rectf, brush) end
      end
    end
  end
end

-- Draws the lists in order; returns the EndDraw code (0 means success).
local function present(rt, brush, canvas, lists)
  BeginDraw(rt)(rt)
  setColor(canvas)
  Clear(rt)(rt, colorf)
  for _, list in ipairs(lists) do drawList(rt, brush, list) end
  return EndDraw(rt)(rt, nil, nil)
end

local function newBrush(rt)
  setColor(255)
  check(CreateBrush(rt)(rt, colorf, nil, out), "brush")
  return out[0]
end

-- A renderer for a window. draw returns false if the frame has to be repeated.
function M.forWindow(win)
  local rt, brush, pw, ph
  local function draw(canvas, lists)
    local w, h = win:pixels()
    if w == 0 or h == 0 then return true end
    if not rt then
      local props = ffi.new("RTPROPS4D")
      props.dpiX, props.dpiY = 96 * win.scale, 96 * win.scale
      local hp = ffi.new("HWNDPROPS4D", { win.hwnd, w, h, 0 })
      check(CreateHwndTarget(factory)(factory, props, hp, out), "Direct2D window")
      rt = out[0]
      brush = newBrush(rt)
    elseif w ~= pw or h ~= ph then
      Resize(rt)(rt, ffi.new("SIZEU4D", { w, h }))
      SetDpi(rt)(rt, 96 * win.scale, 96 * win.scale)
    end
    pw, ph = w, h
    if present(rt, brush, canvas, lists) == 0 then return true end
    -- The GPU may have been restarted: create everything again.
    uploaded, uploadedTo = {}, nil
    Release(brush)(brush)
    Release(rt)(rt)
    rt, brush = nil, nil
    return false
  end
  return { draw = draw }
end

-- Draws into memory and saves a PNG.
function M.shot(path, w, h, canvas, lists)
  local bmp = win32.bitmap(w, h)
  local props = ffi.new("RTPROPS4D")
  props.format, props.alpha, props.dpiX, props.dpiY = 87, 3, 96, 96 -- BGRA without transparency
  check(CreateDCTarget(factory)(factory, props, out), "Direct2D image")
  local rt = out[0]
  check(BindDC(rt)(rt, bmp.dc, ffi.new("RECT4D", { 0, 0, w, h })), "BindDC")
  local brush = newBrush(rt)
  check(present(rt, brush, canvas, lists), "drawing")
  bmp.flush()
  require("platform.png").save(path, w, h, bmp.bits)
  Release(brush)(brush)
  Release(rt)(rt)
  bmp.free()
end

return M
