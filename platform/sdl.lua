-- Window, mouse and keyboard with SDL2: Linux and macOS.
-- The same set of functions as platform/win32.

local ffi = require("ffi")

ffi.cdef([[
typedef struct { uint8_t major, minor, patch; } VersionSDL;
typedef union {
  uint32_t type;
  struct { uint32_t type, time, window; uint8_t event, p1, p2, p3; int32_t a, b; } win;
  struct { uint32_t type, time, window; uint8_t state, rep, p2, p3;
    int32_t scancode, sym; uint16_t mod; } key;
  struct { uint32_t type, time, window; char text[32]; } text;
  struct { uint32_t type, time, window, which, state; int32_t x, y; } move;
  struct { uint32_t type, time, window, which; uint8_t button, state, clicks, p1; int32_t x, y; } press;
  struct { uint32_t type, time, window, which; int32_t x, y; uint32_t direction;
    float preciseX, preciseY; } wheel;
  uint8_t padding[128];
} EventSDL;

int SDL_InitSubSystem(uint32_t);
const char* SDL_GetError(void);
void SDL_GetVersion(VersionSDL*);
int SDL_SetHint(const char*, const char*);
uint64_t SDL_GetPerformanceCounter(void);
uint64_t SDL_GetPerformanceFrequency(void);
void* SDL_CreateWindow(const char*, int, int, int, int, uint32_t);
void SDL_ShowWindow(void*);
void SDL_SetWindowTitle(void*, const char*);
void SDL_GetWindowSize(void*, int*, int*);
int SDL_GetRendererOutputSize(void*, int*, int*);
int SDL_WaitEventTimeout(EventSDL*, int);
int SDL_PollEvent(EventSDL*);
int SDL_GetModState(void);
void SDL_StartTextInput(void);
void* SDL_CreateSystemCursor(int);
void SDL_SetCursor(void*);
int SDL_CaptureMouse(int);
char* SDL_GetClipboardText(void);
int SDL_SetClipboardText(const char*);
void SDL_free(void*);
]])

local M = {}

local INSTALL = jit.os == "OSX" and "brew install luajit sdl2 sdl2_ttf sdl2_image curl"
  or [[Debian, Ubuntu:  sudo apt install luajit curl fontconfig libsdl2-2.0-0 libsdl2-ttf-2.0-0 libsdl2-image-2.0-0
  Fedora:          sudo dnf install luajit curl fontconfig SDL2 SDL2_ttf SDL2_image
  Arch:            sudo pacman -S luajit curl fontconfig sdl2 sdl2_ttf sdl2_image]]

-- Looks for a library under all the names different systems give it.
function M.library(name)
  local tries = {}
  if jit.os == "OSX" then
    for _, dir in ipairs({ "/opt/homebrew/lib/", "/usr/local/lib/", "/opt/local/lib/", "" }) do
      tries[#tries + 1] = dir .. "lib" .. name .. "-2.0.0.dylib"
      tries[#tries + 1] = dir .. "lib" .. name .. ".dylib"
    end
  else
    tries = { "lib" .. name .. "-2.0.so.0", "lib" .. name .. "-2.0.so", "lib" .. name .. ".so" }
  end
  for _, path in ipairs(tries) do
    local ok, lib = pcall(ffi.load, path)
    if ok then return lib end
  end
  return nil
end

function M.need(name)
  local lib = M.library(name)
  if not lib then
    error("Library " .. name .. " was not found. Install it:\n  " .. INSTALL, 0)
  end
  return lib
end

local sdl = M.need("SDL2")
M.lib = sdl

function M.fail(what)
  error(what .. ": " .. ffi.string(sdl.SDL_GetError()), 0)
end

function M.utf8Console() end -- terminals here are UTF-8 already

-- Milliseconds.
local freq = tonumber(sdl.SDL_GetPerformanceFrequency())
function M.clock() return tonumber(sdl.SDL_GetPerformanceCounter()) * 1000 / freq end

function M.paste()
  local p = sdl.SDL_GetClipboardText()
  if p == nil then return "" end
  local s = ffi.string(p)
  sdl.SDL_free(p)
  return s
end
function M.copy(text) sdl.SDL_SetClipboardText(text) end

local KEYS = { [0x40000050] = "left", [0x4000004F] = "right", [0x40000052] = "up",
  [0x40000051] = "down", [0x4000004B] = "pageup", [0x4000004E] = "pagedown",
  [0x4000004A] = "home", [0x4000004D] = "end", [0x4000003E] = "f5", [0x40000058] = "enter",
  [13] = "enter", [8] = "backspace", [0x7F] = "delete", [27] = "escape", [9] = "tab" }

local SHIFT, CTRL, ALT, CMD = 0x0003, 0x00C0, 0x0300, 0x0C00
local function has(mods, mask) return require("bit").band(mods, mask) ~= 0 end
-- On a Mac, Cmd plays the role of Ctrl; Ctrl works too.
local function command(mods)
  return has(mods, CTRL) or (jit.os == "OSX" and has(mods, CMD))
end

-- Events and window fields are the same as in platform/win32.
function M.window(title, width, height, events)
  if sdl.SDL_InitSubSystem(0x20) ~= 0 then M.fail("SDL did not start") end
  sdl.SDL_SetHint("SDL_RENDER_SCALE_QUALITY", "1")
  local hidden, resizable, highDpi, centered = 0x8, 0x20, 0x2000, 0x2FFF0000
  local handle = sdl.SDL_CreateWindow(title, centered, centered, width, height,
    hidden + resizable + highDpi)
  if handle == nil then M.fail("cannot create the window") end
  sdl.SDL_StartTextInput()

  local version = ffi.new("VersionSDL")
  sdl.SDL_GetVersion(version)
  local precise = version.major > 2 or version.minor > 0 or version.patch >= 18

  local win = { alive = true, scale = 1, hand = false, handle = handle }
  local arrow, hand, shown = sdl.SDL_CreateSystemCursor(0), sdl.SDL_CreateSystemCursor(11), false
  local pw, ph, ww, wh = ffi.new("int[1]"), ffi.new("int[1]"), ffi.new("int[1]"), ffi.new("int[1]")

  local function call(name, ...)
    local ok, err = xpcall(events[name], debug.traceback, ...)
    if not ok then win.error, win.alive = err, false end
  end

  -- Size of the content in physical pixels. Also updates scale.
  function win:pixels()
    sdl.SDL_GetWindowSize(handle, ww, wh)
    if self.renderer then
      sdl.SDL_GetRendererOutputSize(self.renderer, pw, ph)
      if ww[0] > 0 then self.scale = pw[0] / ww[0] end
      return pw[0], ph[0]
    end
    return ww[0], wh[0]
  end
  function win:title(text) sdl.SDL_SetWindowTitle(handle, text) end
  function win:show() sdl.SDL_ShowWindow(handle) end
  function win:pressed(vk)
    local mods = sdl.SDL_GetModState()
    if vk == 0x10 then return has(mods, SHIFT) end
    if vk == 0x11 then return command(mods) end
    return vk == 0x12 and has(mods, ALT)
  end

  local function onKey(e)
    local sym, mods = e.key.sym, e.key.mod
    local name = KEYS[sym]
    if name and has(mods, ALT) and (name == "left" or name == "right") then
      name = "alt-" .. name
    elseif not name and command(mods) then
      -- With a non-Latin keyboard layout sym is not a-z, so use the key position.
      local scancode = e.key.scancode
      if sym >= 97 and sym <= 122 then name = string.char(sym)
      elseif scancode >= 4 and scancode <= 29 then name = string.char(93 + scancode) end
    end
    if name then call("key", name) end
  end

  -- SDL reports the mouse in CSS points already, not in pixels.
  local function dispatch(e)
    local t = e.type
    if t == 0x100 then win.alive = false                              -- SDL_QUIT
    elseif t == 0x200 then                                            -- SDL_WINDOWEVENT
      local kind = e.win.event
      if kind == 14 then win.alive = false
      elseif kind == 3 or kind == 6 or kind == 9 then call("resize") end
    elseif t == 0x300 then onKey(e)
    elseif t == 0x303 then
      if events.char then
        for c in ffi.string(e.text.text):gmatch("[\1-\127\194-\244][\128-\191]*") do
          if win.alive then call("char", c) end
        end
      end
    elseif t == 0x400 then call("move", e.move.x, e.move.y)
    elseif t == 0x401 and e.press.button == 1 then
      sdl.SDL_CaptureMouse(1)
      call("down", e.press.x, e.press.y)
    elseif t == 0x402 and e.press.button == 1 then
      sdl.SDL_CaptureMouse(0)
      call("up", e.press.x, e.press.y)
    elseif t == 0x403 then
      local d = precise and e.wheel.preciseY or e.wheel.y
      if d ~= 0 then call("wheel", d) end
    elseif t == 0x2001 then                                           -- SDL_RENDER_DEVICE_RESET
      win.lost = true
      call("paint")
    end
  end

  -- Waits for events for at most ms and handles everything that came.
  local event = ffi.new("EventSDL")
  function win:wait(ms)
    if sdl.SDL_WaitEventTimeout(event, math.max(1, math.floor(ms))) ~= 0 then
      repeat dispatch(event) until not self.alive or sdl.SDL_PollEvent(event) == 0
    end
    if self.hand ~= shown then
      shown = self.hand
      sdl.SDL_SetCursor(shown and hand or arrow)
    end
  end
  return win
end

return M
