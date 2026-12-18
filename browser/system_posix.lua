-- Linux and macOS functions for the browser: processes, files, clipboard, encodings.
-- The same set as in system_windows.lua.

local ffi = require("ffi")
local bit = require("bit")
local sys = require("platform.host").sys

ffi.cdef([[
int posix_spawnp(int*, const char*, const void*, const void*, char* const*, char* const*);
int waitpid(int, int*, int);
int kill(int, int);
int poll(void*, unsigned long, int);
char* mkdtemp(char*);
int rmdir(const char*);
void* iconv_open(const char*, const char*);
size_t iconv(void*, char**, size_t*, char**, size_t*);
int iconv_close(void*);
]])
local C, iconvLib = ffi.C, ffi.C
if jit.os == "OSX" then
  ffi.cdef("char*** _NSGetEnviron(void);")
  iconvLib = nil
  for _, path in ipairs({ "/usr/lib/libiconv.2.dylib", "/usr/lib/libiconv.dylib", "iconv" }) do
    local ok, lib = pcall(ffi.load, path)
    if ok then iconvLib = lib break end
  end
else
  ffi.cdef("extern char** environ;")
end

local M = { CURL = "curl", copy = sys.copy, paste = sys.paste,
  LANGUAGE = (os.getenv("LANG") or ""):match("^%a%a+_?%a*"),
  SYSTEM = jit.os == "OSX" and "Macintosh" or "X11; Linux" }

---------------------------------------------------------------- encodings

local NAMES = { [866] = "CP866", [932] = "SHIFT_JIS", [936] = "GBK", [949] = "EUC-KR",
  [950] = "BIG5", [20866] = "KOI8-R", [21866] = "KOI8-U", [54936] = "GB18030" }

local function encodingOf(page)
  if page >= 1250 and page <= 1258 then return "CP" .. page end
  if page > 28590 and page <= 28606 then return "ISO-8859-" .. page - 28590 end
  return NAMES[page]
end

-- Text from a code page to UTF-8; nil if the code page is unknown.
-- 0 is the system encoding, which is always UTF-8 here.
function M.toUtf8(s, page)
  if s == "" or page == 65001 or page == 0 then return s end
  local name = encodingOf(page)
  if not name or not iconvLib then return nil end
  local cd = iconvLib.iconv_open("UTF-8", name)
  if ffi.cast("intptr_t", cd) == -1 then return nil end
  local size = #s * 4 + 16
  local input, output = ffi.new("char[?]", #s + 1, s), ffi.new("char[?]", size)
  local from, to = ffi.new("char*[1]", input), ffi.new("char*[1]", output)
  local left, room = ffi.new("size_t[1]", #s), ffi.new("size_t[1]", size)
  while left[0] > 0 do
    iconvLib.iconv(cd, from, left, to, room)
    if left[0] > 0 then -- a bad byte: replace it and go on
      if room[0] == 0 then break end
      to[0][0] = 63
      to[0], room[0] = to[0] + 1, room[0] - 1
      from[0], left[0] = from[0] + 1, left[0] - 1
    end
  end
  iconvLib.iconv_close(cd)
  return ffi.string(output, size - tonumber(room[0]))
end

function M.ansi(s) return s end

-- The last n command line arguments.
function M.args(n)
  local all, out = _G.arg, {}
  for i = #all - n + 1, #all do out[#out + 1] = all[i] end
  return out
end

function M.currentDir()
  local p = io.popen("pwd")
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
  if not s then return nil, "not a file" end
  return s
end

local temp, made, counter = nil, {}, 0
function M.tempFile()
  if not temp then
    local name = (os.getenv("TMPDIR") or "/tmp"):gsub("/+$", "") .. "/4d-browser-XXXXXX"
    local buf = ffi.new("char[?]", #name + 1, name)
    assert(C.mkdtemp(buf) ~= nil, "cannot create a temporary folder")
    temp = ffi.string(buf)
  end
  counter = counter + 1
  local path = temp .. "/" .. counter
  made[path] = true
  return path
end
function M.delete(path)
  os.remove(path)
  made[path] = nil
end
function M.cleanup()
  for path in pairs(made) do os.remove(path) end
  if temp then C.rmdir(temp) end
  made, temp = {}, nil
end

---------------------------------------------------------------- processes

-- Starts a program with a list of arguments. No shell is involved, so the
-- address of a page can never turn into a command.
function M.spawn(args)
  local argv = ffi.new("char*[?]", #args + 1)
  local keep = {}
  for i, a in ipairs(args) do
    keep[i] = ffi.new("char[?]", #a + 1, a)
    argv[i - 1] = keep[i]
  end
  local env = jit.os == "OSX" and C._NSGetEnviron()[0] or C.environ
  local pid = ffi.new("int[1]")
  local code = C.posix_spawnp(pid, args[1], nil, nil, argv, env)
  return code == 0 and #keep > 0 and pid[0] or nil
end

-- Exit code, or nil if the program is still running.
function M.finished(pid)
  local status = ffi.new("int[1]")
  local r = C.waitpid(pid, status, 1) -- WNOHANG
  if r == 0 then return nil end
  if r < 0 or bit.band(status[0], 127) ~= 0 then return 1 end
  return bit.band(bit.rshift(status[0], 8), 255)
end

function M.kill(pid)
  C.kill(pid, 9)
  C.waitpid(pid, nil, 0)
end

function M.sleep(ms) C.poll(nil, 0, ms) end

return M
