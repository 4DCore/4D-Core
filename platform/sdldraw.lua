-- Drawing with SDL2 and fonts with SDL2_ttf: Linux and macOS.
-- The same set of functions as platform/d2d.
--
-- SDL can draw only rectangles and images, so letters and rounded corners are
-- rendered to white textures first and tinted with the right color on output.

local ffi = require("ffi")
local window = require("platform.sdl")

ffi.cdef([[
typedef struct { int x, y, w, h; } RectSDL;
typedef struct { uint8_t r, g, b, a; } ColorSDL;
typedef struct { uint32_t flags; void* format; int w, h, pitch; void* pixels; } SurfaceSDL;

void SDL_SetWindowIcon(void*, SurfaceSDL*);
void* SDL_CreateRenderer(void*, int, uint32_t);
void* SDL_CreateSoftwareRenderer(SurfaceSDL*);
void SDL_DestroyRenderer(void*);
SurfaceSDL* SDL_CreateRGBSurfaceWithFormat(uint32_t, int, int, int, uint32_t);
SurfaceSDL* SDL_CreateRGBSurfaceWithFormatFrom(void*, int, int, int, int, uint32_t);
void SDL_FreeSurface(SurfaceSDL*);
void* SDL_CreateTextureFromSurface(void*, SurfaceSDL*);
void SDL_DestroyTexture(void*);
int SDL_SetTextureColorMod(void*, uint8_t, uint8_t, uint8_t);
int SDL_SetTextureAlphaMod(void*, uint8_t);
int SDL_SetTextureBlendMode(void*, int);
int SDL_SetRenderDrawColor(void*, uint8_t, uint8_t, uint8_t, uint8_t);
int SDL_SetRenderDrawBlendMode(void*, int);
int SDL_RenderClear(void*);
int SDL_RenderFillRect(void*, const RectSDL*);
int SDL_RenderCopy(void*, void*, const RectSDL*, const RectSDL*);
int SDL_RenderSetClipRect(void*, const RectSDL*);
void SDL_RenderPresent(void*);

int TTF_Init(void);
void* TTF_OpenFontIndex(const char*, int, long);
void TTF_CloseFont(void*);
void TTF_SetFontStyle(void*, int);
int TTF_FontAscent(void*);
int TTF_FontDescent(void*);
int TTF_FontHeight(void*);
int TTF_GlyphIsProvided(void*, uint16_t);
int TTF_GlyphIsProvided32(void*, uint32_t);
int TTF_SizeUTF8(void*, const char*, int*, int*);
SurfaceSDL* TTF_RenderUTF8_Blended(void*, const char*, ColorSDL);

SurfaceSDL* IMG_Load(const char*);
]])

local sdl, ttf = window.lib, window.need("SDL2_ttf")
local img = window.library("SDL2_image") -- without it there are just no images
if ttf.TTF_Init() ~= 0 then window.fail("fonts did not start") end

-- This reference is required, or the garbage collector would unload the libraries.
local M = { libraries = { sdl, ttf, img } }

local RGBA, BGRA = 376840196, 372645892 -- byte order in memory
local floor, max, min = math.floor, math.max, math.min
local function round(x) return floor(x + 0.5) end

---------------------------------------------------------------- finding fonts

local MONO, SANS, SERIF = "monospace", "sans-serif", "serif"
-- Windows fonts that the engine and websites refer to by name.
local ALIAS = { ["segoe ui"] = SANS, ["segoe ui symbol"] = SANS, ["system-ui"] = SANS,
  ["-apple-system"] = SANS, blinkmacsystemfont = SANS, consolas = MONO, menlo = MONO,
  monaco = MONO, ["courier new"] = MONO, ["times new roman"] = SERIF, cambria = SERIF }

local function exists(path)
  local f = io.open(path, "rb")
  if f then f:close() end
  return f ~= nil
end

-- Asks fontconfig for a font file. query keeps only safe characters: the font
-- name comes from the page and must not reach the shell.
local function fcMatch(query)
  local p = io.popen("fc-match -f '%{file}\\n%{index}\\n' '" .. query:gsub("[^%w %-:=]", ""):gsub("^%-+", "")
    .. "' 2>/dev/null")
  if not p then return nil end
  local file, index = p:read("*l"), p:read("*l")
  p:close()
  if file and file ~= "" and exists(file) then return file, tonumber(index) or 0 end
end

local LINUX_FALLBACK = { "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf",
  "/usr/share/fonts/TTF/DejaVuSans.ttf", "/usr/share/fonts/dejavu-sans-fonts/DejaVuSans.ttf",
  "/usr/share/fonts/truetype/liberation/LiberationSans-Regular.ttf",
  "/usr/share/fonts/liberation/LiberationSans-Regular.ttf" }
local MAC_DIRS = { "/System/Library/Fonts/Supplemental/", "/Library/Fonts/", "/System/Library/Fonts/" }
local MAC_NAMES = { [SANS] = "Arial", [SERIF] = "Times New Roman" }
local MAC_SYMBOLS = { "/System/Library/Fonts/Supplemental/Arial Unicode.ttf",
  "/Library/Fonts/Arial Unicode.ttf", "/System/Library/Fonts/Apple Symbols.ttf",
  "/System/Library/Fonts/Menlo.ttc" }

-- Returns the file, the index of the font in it and the style to be imitated:
-- 1 is bold, 2 is italic, 3 is both.
local function findFont(family, bold, italic)
  local name = ALIAS[family:lower()] or family
  local fake = (bold and 1 or 0) + (italic and 2 or 0)
  if jit.os == "OSX" then
    if name == MONO then
      local menlo = "/System/Library/Fonts/Menlo.ttc" -- regular, bold, italic, both
      if exists(menlo) then return menlo, fake, 0 end
      name = "Courier New"
    end
    name = (MAC_NAMES[name] or name):gsub("[^%w %-]", "")
    local suffix = (bold and " Bold" or "") .. (italic and " Italic" or "")
    for _, try in ipairs({ name, "Arial" }) do
      for _, dir in ipairs(MAC_DIRS) do
        if exists(dir .. try .. suffix .. ".ttf") then return dir .. try .. suffix .. ".ttf", 0, 0 end
      end
      for _, dir in ipairs(MAC_DIRS) do
        if exists(dir .. try .. ".ttf") then return dir .. try .. ".ttf", 0, fake end
      end
    end
    return "/System/Library/Fonts/Helvetica.ttc", 0, fake
  end
  local file, index = fcMatch(name .. (bold and ":weight=200" or "") .. (italic and ":slant=100" or ""))
  if file then return file, index, 0 end
  for _, path in ipairs(LINUX_FALLBACK) do
    if exists(path) then return path, 0, fake end
  end
  error("No fonts were found. Install fontconfig and, for example, DejaVu Sans.", 0)
end

---------------------------------------------------------------- fonts

local scale = 1     -- pixels in one CSS point
local fonts = {}    -- by fontkey
local opened = {}   -- by file and size
local located = {}  -- by family and style

-- px is the size in pixels. nil if the file does not fit.
local function open(file, index, px, style)
  local key = file .. "|" .. index .. "|" .. px .. "|" .. style
  local font = opened[key]
  if font == nil then
    font = false
    local ptr = ttf.TTF_OpenFontIndex(file, px, index)
    if ptr ~= nil then
      if style > 0 then ttf.TTF_SetFontStyle(ptr, style) end
      -- Bitmap emoji fonts may have just one huge size.
      if ttf.TTF_FontHeight(ptr) > px * 3 + 8 then
        ttf.TTF_CloseFont(ptr)
      else
        font = { ptr = ptr, px = px, has = {}, parts = {}, count = 0,
          asc = ttf.TTF_FontAscent(ptr), desc = -ttf.TTF_FontDescent(ptr) }
      end
    end
    opened[key] = font
  end
  return font or nil
end

local function fontOf(s)
  local font = fonts[s.fontkey]
  if font then return font end
  local bold = s.weight >= 600
  local place = s.family .. (bold and "|b" or "|") .. (s.italic and "|i" or "|")
  local f = located[place]
  if not f then
    f = { findFont(s.family, bold, s.italic) }
    located[place] = f
  end
  font = open(f[1], f[2], max(1, round(s.fs * scale)), f[3])
  if not font then window.fail("font " .. f[1]) end
  fonts[s.fontkey] = font
  return font
end

local has32 = pcall(function() return ttf.TTF_GlyphIsProvided32 end)
local function provides(font, code)
  local known = font.has[code]
  if known == nil then
    if has32 then known = ttf.TTF_GlyphIsProvided32(font.ptr, code) ~= 0
    else known = code < 0x10000 and ttf.TTF_GlyphIsProvided(font.ptr, code) ~= 0 end
    font.has[code] = known
  end
  return known
end

-- The font that has the character; the original font if none does.
local substitutes = {}
local function fontFor(font, code)
  if code < 128 or provides(font, code) then return font end
  local files = substitutes[code]
  if not files then
    files = {}
    if jit.os == "OSX" then
      for _, path in ipairs(MAC_SYMBOLS) do
        if exists(path) then files[#files + 1] = { path, 0 } end
      end
    else
      local file, index = fcMatch(("sans-serif:charset=%x"):format(code))
      if file then files[1] = { file, index } end
    end
    substitutes[code] = files
  end
  for _, f in ipairs(files) do
    local other = open(f[1], f[2], font.px, 0)
    if other and provides(other, code) then return other end
  end
  return font
end

local function codeOf(c)
  local a, b, d, e = c:byte(1, 4)
  if a < 128 then return a end
  if a < 224 then return (a - 192) * 64 + (b or 128) - 128 end
  if a < 240 then return (a - 224) * 4096 + ((b or 128) - 128) * 64 + (d or 128) - 128 end
  return (a - 240) * 262144 + ((b or 128) - 128) * 4096 + ((d or 128) - 128) * 64 + (e or 128) - 128
end

local LONGEST = 200 -- characters in one texture: GPUs limit the width
local cw, ch = ffi.new("int[1]"), ffi.new("int[1]")

-- Splits a string into parts { font, str, w }, each in a single font.
local function partsOf(font, str)
  local parts = font.parts[str]
  if parts then return parts end
  parts = { w = 0 }
  local run, n, current = {}, 0, nil
  local function flush()
    if n == 0 then return end
    local text = table.concat(run)
    ttf.TTF_SizeUTF8(current.ptr, text, cw, ch)
    parts[#parts + 1] = { font = current, str = text, w = cw[0] }
    parts.w = parts.w + cw[0]
    run, n = {}, 0
  end
  local clean = str:gsub("[%z\1-\31\127]", " ")
  for c in clean:gmatch("[\1-\127\194-\244][\128-\191]*") do
    local f = fontFor(font, codeOf(c))
    if f ~= current or n >= LONGEST then
      flush()
      current = f
    end
    n = n + 1
    run[n] = c
  end
  flush()
  if font.count >= 20000 then font.parts, font.count = {}, 0 end
  font.parts[str], font.count = parts, font.count + 1
  return parts
end

function M.measure(str, s) return partsOf(fontOf(s), str).w / scale end

function M.metrics(s)
  local font = fontOf(s)
  return font.asc / scale, font.desc / scale
end

---------------------------------------------------------------- images

-- Reads an image file; nil if the format is unknown.
function M.decode(path)
  if not img then return nil end
  local surface = img.IMG_Load(path)
  if surface == nil then return nil end
  surface = ffi.gc(surface, sdl.SDL_FreeSurface)
  if surface.w > 8192 or surface.h > 8192 then return nil end
  return { surface = surface, w = surface.w, h = surface.h }
end

---------------------------------------------------------------- drawing

local RECT, STROKE, TEXT, IMAGE, CLIP, UNCLIP = 1, 2, 3, 4, 5, 6 -- as in modules/paint

-- A drawing surface with its own textures.
local function surfaceOf(renderer)
  return { renderer = renderer, text = {}, count = 0, frame = 0, corners = {},
    images = setmetatable({}, { __mode = "k" }) }
end

local dst, src = ffi.new("RectSDL"), ffi.new("RectSDL")
local white = ffi.new("ColorSDL", { 255, 255, 255, 255 })

local function unpackColor(c)
  local a = c % 256
  local rgb = (c - a) / 256
  return floor(rgb / 65536), floor(rgb / 256) % 256, rgb % 256, a
end

local function clampPixel(v) return max(-16384, min(32767, round(v))) end

local function fill(R, x0, y0, x1, y1)
  if x1 <= x0 or y1 <= y0 then return end
  dst.x, dst.y, dst.w, dst.h = x0, y0, x1 - x0, y1 - y0
  sdl.SDL_RenderFillRect(R.renderer, dst)
end

-- A disc (stroke = 0) or a ring of radius r with a smooth edge.
local function corner(R, r, stroke)
  local key = r .. ":" .. stroke
  local tex = R.corners[key]
  if tex then return tex end
  local size = r * 2
  local px = ffi.new("uint8_t[?]", size * size * 4, 255)
  local inner = r - stroke
  for y = 0, size - 1 do
    for x = 0, size - 1 do
      local dx, dy = x + 0.5 - r, y + 0.5 - r
      local d = math.sqrt(dx * dx + dy * dy)
      local a = max(0, min(1, r - d + 0.5))
      if stroke > 0 then a = a * (1 - max(0, min(1, inner - d + 0.5))) end
      px[(y * size + x) * 4 + 3] = a * 255
    end
  end
  local surface = sdl.SDL_CreateRGBSurfaceWithFormatFrom(px, size, size, 32, size * 4, RGBA)
  if surface == nil then return nil end
  tex = sdl.SDL_CreateTextureFromSurface(R.renderer, surface)
  sdl.SDL_FreeSurface(surface)
  if tex == nil then return nil end
  sdl.SDL_SetTextureBlendMode(tex, 1)
  R.corners[key] = tex
  return tex
end

local function corners(R, x0, y0, x1, y1, r, stroke, cr, cg, cb, ca)
  local tex = corner(R, r, stroke)
  if not tex then return end
  sdl.SDL_SetTextureColorMod(tex, cr, cg, cb)
  sdl.SDL_SetTextureAlphaMod(tex, ca)
  src.w, src.h, dst.w, dst.h = r, r, r, r
  for i = 0, 3 do
    local right, low = i % 2 == 1, i >= 2
    src.x, src.y = right and r or 0, low and r or 0
    dst.x, dst.y = right and x1 - r or x0, low and y1 - r or y0
    sdl.SDL_RenderCopy(R.renderer, tex, src, dst)
  end
end

local function drawText(R, k, list, i, x, y, w, cr, cg, cb, ca)
  local s = list.style[i]
  local font = fontOf(s)
  local px, baseline = round(x * k), round(y * k) + font.asc * k / scale
  for _, part in ipairs(partsOf(font, list.str[i])) do
    local cache = R.text[part.font]
    if not cache then cache = {} R.text[part.font] = cache end
    local t = cache[part.str]
    if not t and part.w > 0 then
      local surface = ttf.TTF_RenderUTF8_Blended(part.font.ptr, part.str, white)
      if surface ~= nil then
        local tex = sdl.SDL_CreateTextureFromSurface(R.renderer, surface)
        if tex ~= nil then
          t = { tex = tex, w = surface.w, h = surface.h }
          cache[part.str] = t
          R.count = R.count + 1
        end
        sdl.SDL_FreeSurface(surface)
      end
    end
    if t then
      t.used = R.frame
      sdl.SDL_SetTextureColorMod(t.tex, cr, cg, cb)
      sdl.SDL_SetTextureAlphaMod(t.tex, ca)
      dst.x, dst.y = clampPixel(px), clampPixel(baseline - part.font.asc * k / scale)
      dst.w, dst.h = round(t.w * k / scale), round(t.h * k / scale)
      sdl.SDL_RenderCopy(R.renderer, t.tex, nil, dst)
    end
    px = px + part.w * k / scale
  end
  if s.underline then
    local top = round(y * k + font.asc * k / scale + s.fs * 0.1 * k)
    fill(R, clampPixel(x * k), clampPixel(top), clampPixel((x + w) * k),
      clampPixel(top + max(1, round(s.fs * k / 16))))
  end
end

local function imageTexture(R, image)
  local tex = R.images[image]
  if tex == nil then
    local ptr = sdl.SDL_CreateTextureFromSurface(R.renderer, image.surface)
    tex = ptr ~= nil and ffi.gc(ptr, sdl.SDL_DestroyTexture) or false
    R.images[image] = tex
  end
  return tex
end

-- k: screen pixels in one CSS point.
local function drawList(R, k, list)
  local ox, oy, clips = list.ox or 0, list.oy or 0, {}
  for i = 0, list.n - 1 do
    local kind = list.kind[i]
    local x, y, w, h = list.x[i] + ox, list.y[i] + oy, list.w[i], list.h[i]
    local x0, y0 = clampPixel(x * k), clampPixel(y * k)
    local x1, y1 = clampPixel((x + w) * k), clampPixel((y + h) * k)
    local cr, cg, cb, ca = unpackColor(list.color[i])

    if kind == RECT or kind == STROKE then
      if w > 0 then x1 = max(x1, x0 + 1) end -- thin lines must not disappear
      if h > 0 then y1 = max(y1, y0 + 1) end
      local r = floor(min(list.radius[i] * k, (x1 - x0) / 2, (y1 - y0) / 2))
      sdl.SDL_SetRenderDrawColor(R.renderer, cr, cg, cb, ca)
      if kind == RECT then
        if r > 0 then
          fill(R, x0 + r, y0, x1 - r, y1)
          fill(R, x0, y0 + r, x0 + r, y1 - r)
          fill(R, x1 - r, y0 + r, x1, y1 - r)
          corners(R, x0, y0, x1, y1, r, 0, cr, cg, cb, ca)
        else
          fill(R, x0, y0, x1, y1)
        end
      else
        local t = max(1, round(list.stroke[i] * k))
        local side = max(r, t)
        fill(R, x0 + r, y0, x1 - r, y0 + t)
        fill(R, x0 + r, y1 - t, x1 - r, y1)
        fill(R, x0, y0 + side, x0 + t, y1 - side)
        fill(R, x1 - t, y0 + side, x1, y1 - side)
        if r > 0 then corners(R, x0, y0, x1, y1, r, t, cr, cg, cb, ca) end
      end
    elseif kind == TEXT then
      sdl.SDL_SetRenderDrawColor(R.renderer, cr, cg, cb, ca)
      drawText(R, k, list, i, x, y, w, cr, cg, cb, ca)
    elseif kind == IMAGE then
      local tex = imageTexture(R, list.str[i])
      if tex then
        dst.x, dst.y, dst.w, dst.h = x0, y0, x1 - x0, y1 - y0
        sdl.SDL_RenderCopy(R.renderer, tex, nil, dst)
      end
    elseif kind == CLIP then
      local up = clips[#clips]
      if up then x0, y0, x1, y1 = max(x0, up[1]), max(y0, up[2]), min(x1, up[3]), min(y1, up[4]) end
      clips[#clips + 1] = { x0, y0, x1, y1 }
      -- SDL treats an empty rectangle as "no clipping", so move it off the screen.
      if x1 <= x0 or y1 <= y0 then x0, y0, x1, y1 = -2, -2, -1, -1 end
      dst.x, dst.y, dst.w, dst.h = x0, y0, x1 - x0, y1 - y0
      sdl.SDL_RenderSetClipRect(R.renderer, dst)
    elseif kind == UNCLIP then
      clips[#clips] = nil
      local up = clips[#clips]
      if up then dst.x, dst.y, dst.w, dst.h = up[1], up[2], max(1, up[3] - up[1]), max(1, up[4] - up[2]) end
      sdl.SDL_RenderSetClipRect(R.renderer, up and dst or nil)
    end
  end
  sdl.SDL_RenderSetClipRect(R.renderer, nil)
end

-- Deletes text that was not in the last frame.
local function forget(R)
  for font, cache in pairs(R.text) do
    for str, t in pairs(cache) do
      if t.used ~= R.frame then
        sdl.SDL_DestroyTexture(t.tex)
        cache[str] = nil
        R.count = R.count - 1
      end
    end
    if next(cache) == nil then R.text[font] = nil end
  end
end

local function present(R, k, canvas, lists)
  R.frame = R.frame + 1
  local r, g, b = unpackColor(canvas)
  sdl.SDL_SetRenderDrawBlendMode(R.renderer, 1)
  sdl.SDL_SetRenderDrawColor(R.renderer, r, g, b, 255)
  sdl.SDL_RenderClear(R.renderer)
  for _, list in ipairs(lists) do drawList(R, k, list) end
  sdl.SDL_RenderPresent(R.renderer)
  if R.count > 3000 then forget(R) end
end

-- A renderer for a window.
function M.forWindow(win)
  local renderer = sdl.SDL_CreateRenderer(win.handle, -1, 2 + 4) -- GPU and vsync
  if renderer == nil then renderer = sdl.SDL_CreateRenderer(win.handle, -1, 0) end
  if renderer == nil then window.fail("drawing did not start") end
  win.renderer = renderer
  local here = debug.getinfo(1, "S").source:gsub("^@", ""):gsub("[^/]*$", "")
  local icon = img and img.IMG_Load(here .. "../logo/logo.png")
  if icon and icon ~= nil then
    sdl.SDL_SetWindowIcon(win.handle, icon)
    sdl.SDL_FreeSurface(icon)
  end
  win:pixels()
  -- The letter size is chosen once, for the screen where the window was opened.
  scale, fonts = win.scale, {}
  local R = surfaceOf(renderer)
  return {
    draw = function(canvas, lists)
      if win.lost then
        R, win.lost = surfaceOf(renderer), false
      end
      present(R, win.scale, canvas, lists)
      return true
    end,
  }
end

-- Draws into memory and saves a PNG. No screen is needed for that.
function M.shot(path, w, h, canvas, lists)
  local surface = sdl.SDL_CreateRGBSurfaceWithFormat(0, w, h, 32, BGRA)
  if surface == nil then window.fail("cannot create the image") end
  local renderer = sdl.SDL_CreateSoftwareRenderer(surface)
  if renderer == nil then window.fail("cannot create the image") end
  local R = surfaceOf(renderer)
  present(R, 1, canvas, lists)
  require("platform.png").save(path, w, h, ffi.cast("uint8_t*", surface.pixels))
  -- Image textures are deleted before the surface they belong to.
  for _, tex in pairs(R.images) do
    if tex then sdl.SDL_DestroyTexture(ffi.gc(tex, nil)) end
  end
  sdl.SDL_DestroyRenderer(renderer)
  sdl.SDL_FreeSurface(surface)
end

return M
