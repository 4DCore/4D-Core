-- What the browser needs from Windows besides the window (see also
-- system_posix.lua): processes, files, clipboard, encodings.

local ffi = require("ffi")
local win32 = require("platform.win32")

ffi.cdef([[
typedef struct { uint32_t cb; wchar_t *r1, *desktop, *title; uint32_t x, y, w, h, cw, ch,
  fill, flags; uint16_t show, cb2; uint8_t* r2; void *in, *out, *err; } STARTUP4D;
typedef struct { void *process, *thread; uint32_t pid, tid; } PROCINFO4D;
int CreateProcessW(const wchar_t*, wchar_t*, void*, void*, int, uint32_t, void*,
  const wchar_t*, STARTUP4D*, PROCINFO4D*);
uint32_t WaitForSingleObject(void*, uint32_t);
int GetExitCodeProcess(void*, uint32_t*);
int TerminateProcess(void*, uint32_t);
int CloseHandle(void*);
uint32_t GetCurrentProcessId(void);
int CreateDirectoryA(const char*, void*);
int RemoveDirectoryA(const char*);
void Sleep(uint32_t);
int WideCharToMultiByte(uint32_t, uint32_t, const wchar_t*, int, char*, int, void*, void*);
void* GlobalAlloc(uint32_t, size_t);
void* GlobalLock(void*);
int GlobalUnlock(void*);
size_t wcslen(const wchar_t*);
wchar_t* GetCommandLineW(void);
int GetUserDefaultLocaleName(wchar_t*, int);
wchar_t** CommandLineToArgvW(const wchar_t*, int*);
int OpenClipboard(void*);
int CloseClipboard(void);
int EmptyClipboard(void);
void* GetClipboardData(uint32_t);
void* SetClipboardData(uint32_t, void*);
]])

local k32, u32 = ffi.load("kernel32"), ffi.load("user32")
local M = { CURL = (os.getenv("SystemRoot") or "C:\\Windows") .. "\\System32\\curl.exe",
  SYSTEM = "Windows NT 10.0; Win64; x64" }

---------------------------------------------------------------- encodings

local function fromWide(buf, n, page)
  if n == 0 then return "" end
  local size = k32.WideCharToMultiByte(page, 0, buf, n, nil, 0, nil, nil)
  local out = ffi.new("char[?]", math.max(1, size))
  k32.WideCharToMultiByte(page, 0, buf, n, out, size, nil, nil)
  return ffi.string(out, size)
end

-- Text from a Windows code page to UTF-8; nil if the code page is unknown.
function M.toUtf8(s, page)
  if s == "" or page == 65001 then return s end
  local n = k32.MultiByteToWideChar(page, 0, s, #s, nil, 0)
  if n == 0 then return nil end
  local buf = ffi.new("wchar_t[?]", n)
  k32.MultiByteToWideChar(page, 0, s, #s, buf, n)
  return fromWide(buf, n, 65001)
end

-- Lua and C functions understand paths only in the system encoding.
function M.ansi(s)
  local buf, n = win32.wide(s)
  return fromWide(buf, n, 0)
end

-- The last n command line arguments in UTF-8. The usual arg loses characters
-- that are missing from the system encoding.
function M.args(n)
  local count, out = ffi.new("int[1]"), {}
  local list = ffi.load("shell32").CommandLineToArgvW(k32.GetCommandLineW(), count)
  for i = count[0] - n, count[0] - 1 do
    out[#out + 1] = fromWide(list[i], tonumber(ffi.C.wcslen(list[i])), 65001)
  end
  return out
end

local locale = ffi.new("wchar_t[85]")
M.LANGUAGE = fromWide(locale, math.max(0, k32.GetUserDefaultLocaleName(locale, 85) - 1), 65001)

function M.currentDir()
  local p = io.popen("cd")
  local dir = p:read("*l")
  p:close()
  return dir
end

---------------------------------------------------------------- files

function M.read(path)
  local f, err = io.open(path, "rb")
  if not f then return nil, err end
  local s = f:read("*a")
  f:close()
  return s
end

local temp, made, counter = nil, {}, 0
-- Name of a new temporary file (in the system encoding).
function M.tempFile()
  if not temp then
    temp = (os.getenv("TEMP") or ".") .. "\\4d-browser-" .. k32.GetCurrentProcessId()
    k32.CreateDirectoryA(temp, nil)
  end
  counter = counter + 1
  local path = temp .. "\\" .. counter
  made[path] = true
  return path
end
function M.delete(path)
  os.remove(path)
  made[path] = nil
end
function M.cleanup()
  for path in pairs(made) do os.remove(path) end
  if temp then k32.RemoveDirectoryA(temp) end
  made, temp = {}, nil
end

---------------------------------------------------------------- processes

-- One quoted argument by the rules of the Windows command line.
local function quote(a)
  return '"' .. a:gsub('(\\*)"', '%1%1\\"'):gsub("(\\+)$", "%1%1") .. '"'
end

-- Starts a program without a window. args: the program and its arguments, UTF-8.
function M.spawn(args)
  local parts = {}
  for i, a in ipairs(args) do parts[i] = quote(a) end
  local si, pi = ffi.new("STARTUP4D"), ffi.new("PROCINFO4D")
  si.cb = ffi.sizeof(si)
  local line = win32.wide(table.concat(parts, " "))
  if k32.CreateProcessW(nil, line, nil, nil, 0, 0x08000000, nil, nil, si, pi) == 0 then
    return nil
  end
  k32.CloseHandle(pi.thread)
  return pi.process
end

-- Exit code, or nil if the program is still running.
function M.finished(process)
  if k32.WaitForSingleObject(process, 0) ~= 0 then return nil end
  local code = ffi.new("uint32_t[1]")
  k32.GetExitCodeProcess(process, code)
  k32.CloseHandle(process)
  return tonumber(code[0])
end

function M.kill(process)
  k32.TerminateProcess(process, 1)
  k32.WaitForSingleObject(process, 1000)
  k32.CloseHandle(process)
end

function M.sleep(ms) k32.Sleep(ms) end

---------------------------------------------------------------- clipboard

function M.paste()
  if u32.OpenClipboard(nil) == 0 then return "" end
  local h, text = u32.GetClipboardData(13), "" -- CF_UNICODETEXT
  if h ~= nil then
    local p = ffi.cast("const wchar_t*", k32.GlobalLock(h))
    if p ~= nil then
      text = fromWide(p, tonumber(ffi.C.wcslen(p)), 65001)
      k32.GlobalUnlock(h)
    end
  end
  u32.CloseClipboard()
  return text
end

function M.copy(text)
  if u32.OpenClipboard(nil) == 0 then return end
  u32.EmptyClipboard()
  local buf, n = win32.wide(text)
  local h = k32.GlobalAlloc(2, (n + 1) * 2)
  ffi.copy(k32.GlobalLock(h), buf, (n + 1) * 2)
  k32.GlobalUnlock(h)
  u32.SetClipboardData(13, h)
  u32.CloseClipboard()
end

return M
