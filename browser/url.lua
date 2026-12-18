-- Addresses: splitting, resolving against a base, encoding.

local M = {}

-- { scheme, host, path, query, fragment }; host includes the port.
function M.split(url)
  local u, rest = {}, url
  u.scheme, rest = rest:match("^(%a[%w+.-]*):(.*)$")
  if u.scheme then u.scheme = u.scheme:lower() else rest = url end
  rest, u.fragment = rest:match("^([^#]*)#?(.*)$")
  if not url:find("#", 1, true) then u.fragment = nil end
  local q = rest:find("?", 1, true)
  if q then rest, u.query = rest:sub(1, q - 1), rest:sub(q + 1) end
  local host, path = rest:match("^//([^/]*)(.*)$")
  if host then u.host, u.path = host:lower(), path else u.path = rest end
  return u
end

function M.join(u)
  return (u.scheme and u.scheme .. ":" or "") .. (u.host and "//" .. u.host or "") .. u.path
    .. (u.query and "?" .. u.query or "") .. (u.fragment and "#" .. u.fragment or "")
end

local function cleanDots(path)
  local out, trailing = {}, false
  for part in path:gmatch("[^/]+") do
    trailing = false
    if part == ".." then out[#out] = nil trailing = true
    elseif part == "." then trailing = true
    else out[#out + 1] = part end
  end
  local s = "/" .. table.concat(out, "/")
  if (trailing or path:find("/$")) and s ~= "/" then s = s .. "/" end
  return s
end

-- Spaces, quotes and non-ASCII letters become %XX; existing %XX is left alone.
local function escape(s)
  return s and (s:gsub("[^%w%-._~:/?#%[%]@!$&'()*+,;=%%]", function(c)
    return ("%%%02X"):format(c:byte())
  end))
end

-- The full address of link rel on page base.
function M.resolve(base, rel)
  rel = rel:gsub("^%s+", ""):gsub("%s+$", ""):gsub("[\t\r\n]", "")
  local r = M.split(rel)
  if not r.scheme then
    local b = M.split(base)
    r.scheme = b.scheme
    if not r.host then
      r.host = b.host
      if r.path == "" then
        r.path = b.path
        r.query = r.query or b.query
      elseif r.path:sub(1, 1) ~= "/" then
        r.path = (b.path:match("^(.*/)") or "/") .. r.path
      end
    end
  end
  if r.host then r.path = cleanDots(r.path) end
  r.path, r.query, r.fragment = escape(r.path), escape(r.query), escape(r.fragment)
  return M.join(r)
end

-- Encodes the value of a form field.
function M.encode(s)
  return (s:gsub("[^%w%-._~ ]", function(c) return ("%%%02X"):format(c:byte()) end)
    :gsub(" ", "+"))
end

function M.decode(s)
  return (s:gsub("%%(%x%x)", function(h) return string.char(tonumber(h, 16)) end))
end

-- An address for people: letters instead of %C3%A9, the rest as it is.
function M.pretty(address)
  return (address:gsub("[%%%x]+", function(run)
    if not run:find("%%[89A-Fa-f]%x") then return run end
    local s = run:gsub("%%([89A-Fa-f]%x)", function(h) return string.char(tonumber(h, 16)) end)
    -- An incomplete UTF-8 character stays in its original form.
    local rest = s:gsub("[\194-\223][\128-\191]", ""):gsub("[\224-\239][\128-\191][\128-\191]", "")
      :gsub("[\240-\244][\128-\191][\128-\191][\128-\191]", "")
    return rest:find("[\128-\255]") and run or s
  end))
end

-- file:///C:/a%20b.html -> C:/a b.html
function M.filePath(url)
  return (M.decode(M.split(url).path):gsub("^/(%a:)", "%1"))
end
function M.fromFile(path)
  path = path:gsub("\\", "/")
  return M.resolve("file:///", "file:///" .. path:gsub("%%", "%%25"):gsub("#", "%%23"):gsub("?", "%%3F"))
end

M.SEARCH = "https://html.duckduckgo.com/html/?q="

-- Turns what was typed in the address bar into an address; plain text is searched.
function M.fromInput(text)
  text = text:gsub("^%s+", ""):gsub("%s+$", "")
  if text == "" then return nil end
  if text:find("^about:") then return text end
  if text:find("^%a:[/\\]") or text:find("^/[^/]") then return M.fromFile(text) end
  if text:find("^%a[%w+.-]*://") then return M.resolve("https://x/", text) end
  local host = text:match("^([^/?#%s]+)")
  local named = host and (host:find("^localhost:?%d*$") or host:find("[^.]%.[^.%d][^.]*:?%d*$")
    or host:find("^%d+%.%d+%.%d+%.%d+:?%d*$"))
  if named and not text:find("%s") then
    local scheme = (host:find("^localhost") or host:find("^127%.")) and "http://" or "https://"
    return M.resolve("https://x/", scheme .. text)
  end
  return M.SEARCH .. M.encode(text)
end

return M
