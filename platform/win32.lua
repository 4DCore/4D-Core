-- Window, mouse, keyboard and in-memory bitmaps of Windows through FFI.

local ffi = require("ffi")
local bit = require("bit")

-- Windows may call our window procedure from inside these calls, and LuaJIT
-- does not allow entering Lua from a compiled C call.
jit.off(true, true)

ffi.cdef([[
typedef intptr_t (*WndProc4D)(void*, uint32_t, uintptr_t, intptr_t);
typedef struct { uint32_t size, style; WndProc4D proc; int clsExtra, wndExtra;
  void *instance, *icon, *cursor, *brush; const wchar_t *menu, *name; void* iconSm; } WNDCLASSEXW4D;
typedef struct { long x, y; } POINT4D;
typedef struct { long left, top, right, bottom; } RECT4D;
typedef struct { void* hwnd; uint32_t message; uintptr_t wp; intptr_t lp;
  uint32_t time; POINT4D pt; uint32_t priv; } MSG4D;
typedef struct { uint32_t size; long w, h; uint16_t planes, bits; uint32_t compression,
  imageSize; long xppm, yppm; uint32_t used, important; uint32_t colors[1]; } BITMAPINFO4D;

int MultiByteToWideChar(uint32_t, uint32_t, const char*, int, wchar_t*, int);
int QueryPerformanceCounter(int64_t*);
int QueryPerformanceFrequency(int64_t*);
int SetConsoleOutputCP(uint32_t);
void* GetModuleHandleW(const wchar_t*);

uint16_t RegisterClassExW(const WNDCLASSEXW4D*);
void* CreateWindowExW(uint32_t, const wchar_t*, const wchar_t*, uint32_t,
  int, int, int, int, void*, void*, void*, void*);
intptr_t DefWindowProcW(void*, uint32_t, uintptr_t, intptr_t);
int PeekMessageW(MSG4D*, void*, uint32_t, uint32_t, uint32_t);
int TranslateMessage(const MSG4D*);
intptr_t DispatchMessageW(const MSG4D*);
uint32_t MsgWaitForMultipleObjects(uint32_t, void*, int, uint32_t, uint32_t);
int ShowWindow(void*, int);
int SetWindowTextW(void*, const wchar_t*);
int GetClientRect(void*, RECT4D*);
int ValidateRect(void*, const RECT4D*);
void* LoadCursorW(void*, const wchar_t*);
void* LoadImageA(void*, const char*, uint32_t, int, int, uint32_t);
int GetSystemMetrics(int);
void* SetCursor(void*);
void* SetCapture(void*);
int ReleaseCapture(void);
uint32_t GetDpiForWindow(void*);
int16_t GetKeyState(int);
int SetProcessDpiAwarenessContext(void*);
int SetWindowPos(void*, void*, int, int, int, int, uint32_t);

void* CreateCompatibleDC(void*);
void* CreateDIBSection(void*, const BITMAPINFO4D*, uint32_t, void**, void*, uint32_t);
void* SelectObject(void*, void*);
int DeleteObject(void*);
int DeleteDC(void*);
int GdiFlush(void);
]])

local k32 = ffi.load("kernel32")
local u32 = ffi.load("user32")
local gdi = ffi.load("gdi32")

local M = {}

-- UTF-8 -> UTF-16; returns the buffer and the length without the final zero.
function M.wide(s)
  local n = #s == 0 and 0 or k32.MultiByteToWideChar(65001, 0, s, #s, nil, 0)
  local buf = ffi.new("wchar_t[?]", n + 1)
  if n > 0 then k32.MultiByteToWideChar(65001, 0, s, #s, buf, n) end
  buf[n] = 0
  return buf, n
end

local freq = ffi.new("int64_t[1]")
k32.QueryPerformanceFrequency(freq)
local tick = ffi.new("int64_t[1]")
-- Milliseconds.
function M.clock()
  k32.QueryPerformanceCounter(tick)
  return tonumber(tick[0]) * 1000 / tonumber(freq[0])
end

function M.utf8Console() k32.SetConsoleOutputCP(65001) end

local utf8char = require("modules.html").utf8char

local KEYS = { [0x25] = "left", [0x27] = "right", [0x26] = "up", [0x28] = "down",
  [0x21] = "pageup", [0x22] = "pagedown", [0x24] = "home", [0x23] = "end",
  [0x0D] = "enter", [0x74] = "f5", [0x08] = "backspace", [0x2E] = "delete",
  [0x1B] = "escape", [0x09] = "tab" }

-- events: resize(), paint(), move(x, y), down(x, y), up(x, y), wheel(d), key(name)
-- and, if text input is needed, char(a UTF-8 character). Letters pressed with
-- Ctrl arrive in key: "c". Coordinates are CSS points. Returns the window.
function M.window(title, width, height, events)
  u32.SetProcessDpiAwarenessContext(ffi.cast("void*", -4))
  local win = { alive = true, scale = 1, hand = false }
  local arrow = u32.LoadCursorW(nil, ffi.cast("const wchar_t*", 32512))
  local hand = u32.LoadCursorW(nil, ffi.cast("const wchar_t*", 32649))

  local function call(name, ...)
    local ok, err = xpcall(events[name], debug.traceback, ...)
    if not ok then -- an error must not escape from a Windows callback
      win.error, win.alive = err, false
    end
  end
  local function low32(v) return tonumber(bit.band(ffi.cast("uint64_t", v), 0xFFFFFFFFULL)) end
  local function signed16(v) return v >= 32768 and v - 65536 or v end
  local function point(lp)
    local v = low32(lp)
    return signed16(v % 65536) / win.scale, signed16(math.floor(v / 65536)) / win.scale
  end

  local function proc(hwnd, msg, wp, lp)
    if win.hwnd and win.alive then
      if msg == 0x0005 then call("resize") return 0 end               -- WM_SIZE
      if msg == 0x000F then u32.ValidateRect(hwnd, nil) call("paint") return 0 end
      if msg == 0x0014 then return 1 end                              -- WM_ERASEBKGND
      if msg == 0x0200 then call("move", point(lp)) return 0 end
      if msg == 0x0201 then u32.SetCapture(hwnd) call("down", point(lp)) return 0 end
      if msg == 0x0202 then u32.ReleaseCapture() call("up", point(lp)) return 0 end
      if msg == 0x020A then call("wheel", signed16(math.floor(low32(wp) / 65536)) / 120) return 0 end
      if msg == 0x0100 then                                           -- WM_KEYDOWN
        local vk = low32(wp)
        local name = KEYS[vk]
        if not name and vk >= 65 and vk <= 90 and win:pressed(0x11) then
          name = string.char(vk + 32)
        end
        if name then call("key", name) return 0 end
      end
      if msg == 0x0104 and (wp == 0x25 or wp == 0x27) then            -- Alt + arrow
        call("key", wp == 0x25 and "alt-left" or "alt-right")
        return 0
      end
      if msg == 0x0102 and events.char then                           -- WM_CHAR
        local c = low32(wp) % 65536
        if c >= 0xD800 and c < 0xDC00 then win.surrogate = c return 0 end
        if c >= 0xDC00 and c < 0xE000 then
          if not win.surrogate then return 0 end
          c = 0x10000 + (win.surrogate - 0xD800) * 1024 + c - 0xDC00
        end
        win.surrogate = nil
        if c >= 32 and c ~= 127 then call("char", utf8char(c)) end
        return 0
      end
      if msg == 0x0020 and low32(lp) % 65536 == 1 then                -- WM_SETCURSOR
        u32.SetCursor(win.hand and hand or arrow)
        return 1
      end
      if msg == 0x02E0 then                                           -- WM_DPICHANGED
        win.scale = low32(wp) % 65536 / 96
        local r = ffi.cast("RECT4D*", lp)
        u32.SetWindowPos(hwnd, nil, r.left, r.top, r.right - r.left, r.bottom - r.top, 0x14)
        call("resize")
        return 0
      end
    end
    if msg == 0x0002 then win.alive = false return 0 end              -- WM_DESTROY
    return u32.DefWindowProcW(hwnd, msg, wp, lp)
  end
  win.proc = ffi.cast("WndProc4D", proc)

  local class, caption = M.wide("Core4D"), M.wide(title)
  local wc = ffi.new("WNDCLASSEXW4D")
  wc.size, wc.proc, wc.name = ffi.sizeof(wc), win.proc, class
  wc.instance, wc.cursor = k32.GetModuleHandleW(nil), arrow
  -- Without the logo file Windows shows the default icon.
  local logo = debug.getinfo(1, "S").source:gsub("^@", ""):gsub("[^/\\]*$", "") .. "../logo/logo.ico"
  local function icon(side) return u32.LoadImageA(nil, logo, 1, side, side, 0x10) end
  wc.icon, wc.iconSm = icon(u32.GetSystemMetrics(11)), icon(u32.GetSystemMetrics(49))
  assert(u32.RegisterClassExW(wc) ~= 0, "cannot create the window class")
  local DEFAULT = -2147483648
  local hwnd = u32.CreateWindowExW(0, class, caption, 0x00CF0000,
    DEFAULT, DEFAULT, width, height, nil, nil, wc.instance, nil)
  assert(hwnd ~= nil, "cannot create the window")
  win.scale = u32.GetDpiForWindow(hwnd) / 96
  u32.SetWindowPos(hwnd, nil, 0, 0, width * win.scale, height * win.scale, 0x16)
  win.hwnd = hwnd

  -- Size of the content in physical pixels.
  function win:pixels()
    local r = ffi.new("RECT4D")
    u32.GetClientRect(self.hwnd, r)
    return tonumber(r.right), tonumber(r.bottom)
  end
  function win:title(text)
    local w = M.wide(text)
    u32.SetWindowTextW(self.hwnd, w)
  end
  -- Whether a key is down right now: 0x10 Shift, 0x11 Ctrl.
  function win:pressed(vk) return u32.GetKeyState(vk) < 0 end
  function win:show() u32.ShowWindow(self.hwnd, 5) end

  -- Waits for events for at most ms and handles everything that came.
  local msg = ffi.new("MSG4D")
  function win:wait(ms)
    u32.MsgWaitForMultipleObjects(0, nil, 0, ms, 0x1CFF)
    while self.alive and u32.PeekMessageW(msg, nil, 0, 0, 1) ~= 0 do
      u32.TranslateMessage(msg)
      u32.DispatchMessageW(msg)
    end
  end
  return win
end

-- Memory that can be drawn into without a window: { dc, bits, w, h, free() }
function M.bitmap(w, h)
  local info = ffi.new("BITMAPINFO4D")
  info.size, info.w, info.h, info.planes, info.bits = 40, w, -h, 1, 32
  local dc = gdi.CreateCompatibleDC(nil)
  local bits = ffi.new("void*[1]")
  local bmp = gdi.CreateDIBSection(dc, info, 0, bits, nil, 0)
  assert(bmp ~= nil, "cannot create the bitmap")
  local old = gdi.SelectObject(dc, bmp)
  return {
    dc = dc, w = w, h = h, bits = ffi.cast("uint8_t*", bits[0]),
    flush = function() gdi.GdiFlush() end,
    free = function()
      gdi.SelectObject(dc, old)
      gdi.DeleteObject(bmp)
      gdi.DeleteDC(dc)
    end,
  }
end

return M
