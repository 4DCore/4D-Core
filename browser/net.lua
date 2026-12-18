-- Network. Every request runs in a separate curl process (Windows and macOS
-- already have it): the window never freezes, and curl checks the certificates.

local system = require("browser.system")
local url = require("browser.url")

local M = {}

local PARALLEL, REDIRECTS = 8, 10
local MAX_BYTES, SECONDS = 30000000, 30
local LANGUAGE = (system.LANGUAGE or ""):gsub("_", "-")
if not LANGUAGE:find("^%a%a") then LANGUAGE = "en-US" end
local SHORT = LANGUAGE:match("^%a+"):lower()
local ACCEPT = LANGUAGE .. "," .. SHORT .. ";q=0.9" .. (SHORT ~= "en" and ",en;q=0.8" or "")
-- Encoding of old pages that do not name one: it depends on the country.
local CYRILLIC = { ru = true, uk = true, be = true, bg = true, sr = true, mk = true }
local LEGACY = CYRILLIC[SHORT] and 1251 or 1252
local AGENT = "Mozilla/5.0 (" .. system.SYSTEM .. ") 4DCore/0.1"

local queue, running = {}, {}

local ERRORS = {
  [2] = "cannot start curl",
  [3] = "bad address", [6] = "site not found (no such name)",
  [7] = "the site does not respond", [28] = "no answer for too long",
  [35] = "cannot set up a secure connection",
  [52] = "the site sent nothing back", [56] = "the connection was lost",
  [60] = "the certificate of the site is not valid", [63] = "the file is too large",
}

local function start(job)
  -- The address is passed to another program. After resolve it has no quotes or
  -- spaces, but the host name has to be checked separately.
  if job.url:find('[%s"\\%c]') or not job.url:find("^https?://[^/]") then
    job.code = 3
    return false
  end
  job.bodyFile, job.headFile = system.tempFile(), system.tempFile()
  local utf8 = function(path) return system.toUtf8(path, 0) end
  local cmd = { system.CURL, "-q", "-s", "--globoff", "--compressed",
    "--proto", "=http,https", "--max-time", tostring(SECONDS),
    "--max-filesize", ("%d"):format(MAX_BYTES), "-A", AGENT,
    "-H", "Accept-Language: " .. ACCEPT, "-D", utf8(job.headFile), "-o", utf8(job.bodyFile) }
  if job.post then
    job.postFile = system.tempFile()
    local f = assert(io.open(job.postFile, "wb"))
    f:write(job.post)
    f:close()
    cmd[#cmd + 1] = "--data-binary"
    cmd[#cmd + 1] = "@" .. utf8(job.postFile)
  end
  cmd[#cmd + 1] = job.url
  job.process = system.spawn(cmd)
  return job.process ~= nil
end

local function removeFiles(job)
  for _, k in ipairs({ "bodyFile", "headFile", "postFile" }) do
    if job[k] then system.delete(job[k]) job[k] = nil end
  end
end

-- Status and headers of the last response (1xx responses may come before it).
function M.parseHead(text)
  local status, headers = nil, {}
  for line in (text or ""):gmatch("[^\r\n]+") do
    local code = line:match("^HTTP/%S+%s+(%d+)")
    if code then status, headers = tonumber(code), {}
    else
      local k, v = line:match("^([^:%s]+):%s*(.-)%s*$")
      if k then headers[k:lower()] = v end
    end
  end
  return status, headers
end

local function finish(job, code)
  local status, headers = M.parseHead(job.headFile and system.read(job.headFile))
  local to = headers.location
  if code == 0 and to and status >= 300 and status < 400 then
    removeFiles(job)
    job.hops = job.hops + 1
    if job.hops > REDIRECTS then
      job.done({ url = job.url, error = "the site redirects in circles" })
      return
    end
    local old = url.split(job.url)
    job.url = url.resolve(job.url, to)
    local new = url.split(job.url)
    new.fragment = new.fragment or old.fragment
    job.url = url.join(new)
    if status < 307 then job.post = nil end
    queue[#queue + 1] = job
    return
  end
  local res = { url = job.url, status = status, headers = headers }
  if code == 0 then res.body = system.read(job.bodyFile) or ""
  else res.error = ERRORS[code] or ("network error " .. code) end
  removeFiles(job)
  job.done(res)
end

-- request: { url, post }. done receives { url, status, headers, body } or
-- { url, error }. Returns a job that can be cancelled.
function M.get(request, done)
  local job = { url = request.url, post = request.post, done = done, hops = 0 }
  queue[#queue + 1] = job
  return job
end

function M.cancel(job)
  job.done = function() end
  job.cancelled = true
  if job.process then system.kill(job.process) job.process = nil end
  removeFiles(job)
end

-- Starts waiting jobs and hands out finished responses.
-- Returns true if something has finished.
function M.poll()
  local any, still, ready = false, {}, {}
  for _, job in ipairs(running) do
    if not job.cancelled then
      local code = system.finished(job.process)
      if code then
        job.process = nil
        ready[#ready + 1] = { job, code }
      else
        still[#still + 1] = job
      end
    end
  end
  running = still
  for _, r in ipairs(ready) do
    any = true
    if not r[1].cancelled then finish(r[1], r[2]) end
  end
  while #running < PARALLEL and #queue > 0 do
    local job = table.remove(queue, 1)
    if not job.cancelled then
      if start(job) then running[#running + 1] = job
      else
        any = true
        removeFiles(job)
        finish(job, job.code or 2)
      end
    end
  end
  return any
end

function M.active() return #running + #queue > 0 end

function M.close()
  for _, job in ipairs(running) do M.cancel(job) end
  running, queue = {}, {}
end

---------------------------------------------------------------- page encoding

local PAGES = { ["utf-8"] = 65001, utf8 = 65001, ["us-ascii"] = 65001, ["koi8-r"] = 20866,
  ["koi8-u"] = 21866, cp866 = 866, ibm866 = 866, ["iso-8859-1"] = 1252, latin1 = 1252,
  ["shift_jis"] = 932, gb2312 = 936, gbk = 936, gb18030 = 54936, big5 = 950, ["euc-kr"] = 949 }

local function pageOf(name)
  if not name then return nil end
  name = name:lower()
  local win = name:match("^windows%-(%d+)$") or name:match("^cp(125%d)$")
  if win then return tonumber(win) end
  local iso = name:match("^iso%-8859%-(%d+)$")
  return PAGES[name] or (iso and 28590 + tonumber(iso))
end

local function validUtf8(s)
  local i, n = 1, #s
  while true do
    i = s:find("[\128-\255]", i)
    if not i then return true end
    local _, e = s:find("^[\194-\223][\128-\191]", i)
    if not e then _, e = s:find("^[\224-\239][\128-\191][\128-\191]", i) end
    if not e then _, e = s:find("^[\240-\244][\128-\191][\128-\191][\128-\191]", i) end
    if not e then return n - i < 3 end -- a cut-off last character does not count
    i = e + 1
  end
end

-- Converts a response to UTF-8: by the header, then by <meta>, then by a guess.
function M.text(res, fallback)
  local body = res.body
  if body:sub(1, 3) == "\239\187\191" then return body:sub(4) end
  if body:sub(1, 2) == "\255\254" then
    local ffi = require("ffi")
    local out = {}
    local p, utf8char = ffi.cast("const uint8_t*", body), require("modules.html").utf8char
    local i = 2
    while i + 1 < #body do
      local c = p[i] + p[i + 1] * 256
      i = i + 2
      if c >= 0xD800 and c < 0xDC00 and i + 1 < #body then
        c = 0x10000 + (c - 0xD800) * 1024 + p[i] + p[i + 1] * 256 - 0xDC00
        i = i + 2
      end
      out[#out + 1] = utf8char(c)
    end
    return table.concat(out)
  end
  local kind = res.headers and res.headers["content-type"] or ""
  local name = kind:match("charset=[\"']?([%w_%-]+)")
    or body:sub(1, 4096):match("<[mM][eE][tT][aA][^>]-charset=[\"']?([%w_%-]+)")
  local page = pageOf(name) or fallback or (validUtf8(body) and 65001 or LEGACY)
  return system.toUtf8(body, page) or body, page
end

return M
