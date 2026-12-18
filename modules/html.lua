-- Parses HTML into a plain tree:
--   { tag = "p", attrs = {...}, children = {...} }  or  { text = "..." }
-- Broken markup does not stop the parser: unclosed tags are closed automatically.

local M = {}

local VOID = {}
for t in ("area base br col embed hr img input link meta source track wbr"):gmatch("%S+") do
  VOID[t] = true
end
local RAW = { script = true, style = true, title = true, textarea = true }

-- Opening the tag on the right closes an unclosed tag on the left.
local BLOCK = {}
for t in ([[address article aside blockquote div dl fieldset footer form h1 h2 h3 h4
  h5 h6 header hr main nav ol p pre section table ul]]):gmatch("%S+") do
  BLOCK[t] = true
end
local CLOSES = {
  li = { li = true },
  dt = { dt = true, dd = true }, dd = { dt = true, dd = true },
  tr = { tr = true, td = true, th = true },
  tbody = { tr = true, td = true, th = true, thead = true, tbody = true },
  tfoot = { tr = true, td = true, th = true, thead = true, tbody = true },
  td = { td = true, th = true }, th = { td = true, th = true },
  option = { option = true },
}
-- Automatic closing never goes above these tags.
local SCOPE = { ul = true, ol = true, dl = true, table = true, select = true,
  div = true, section = true, article = true, body = true, html = true, button = true }

-- Tags nested deeper than this become siblings (browsers do the same),
-- otherwise a page made of thousands of <div> would overflow the stack.
local MAX_DEPTH = 200

local ENTITY = {
  amp = "&", lt = "<", gt = ">", quot = '"', apos = "'", nbsp = "\194\160",
  copy = "©", reg = "®", trade = "™", mdash = "—", ndash = "–", hellip = "…",
  laquo = "«", raquo = "»", ldquo = "“", rdquo = "”", lsquo = "‘", rsquo = "’",
  bull = "•", middot = "·", times = "×", minus = "−", deg = "°",
  larr = "←", rarr = "→", uarr = "↑", darr = "↓", euro = "€",
}

local function utf8char(c)
  local char, floor = string.char, math.floor
  if c < 0x80 then return char(c) end
  if c < 0x800 then return char(0xC0 + floor(c / 64), 0x80 + c % 64) end
  if c < 0x10000 then
    return char(0xE0 + floor(c / 4096), 0x80 + floor(c / 64) % 64, 0x80 + c % 64)
  end
  return char(0xF0 + floor(c / 262144), 0x80 + floor(c / 4096) % 64,
    0x80 + floor(c / 64) % 64, 0x80 + c % 64)
end

local function decode(s)
  if not s:find("&", 1, true) then return s end
  return (s:gsub("&(#?)([xX]?)(%w+);", function(hash, x, body)
    if hash == "" then return ENTITY[x .. body] end
    local code = tonumber(body, x ~= "" and 16 or 10)
    if not code or code == 0 or code > 0x10FFFF or (code >= 0xD800 and code < 0xE000) then
      return "\239\191\189"
    end
    return utf8char(code)
  end))
end
M.decode, M.utf8char = decode, utf8char

local function parseAttrs(src, i)
  local attrs, selfClosing = {}, false
  while true do
    i = src:find("%S", i)
    if not i then return attrs, #src + 1, selfClosing end
    local c = src:sub(i, i)
    if c == ">" then return attrs, i + 1, selfClosing end
    if c == "/" then
      selfClosing = src:sub(i + 1, i + 1) == ">"
      i = i + 1
    else
      local _, e, name = src:find("^([^%s=>/]+)%s*", i)
      if not name then
        i = i + 1
      else
        i = e + 1
        local value = ""
        if src:sub(i, i) == "=" then
          i = src:find("%S", i + 1) or #src + 1
          local q = src:sub(i, i)
          if q == '"' or q == "'" then
            local close = src:find(q, i + 1, true) or #src + 1
            value = src:sub(i + 1, close - 1)
            i = close + 1
          else
            local _, e2, v = src:find("^([^%s>]*)", i)
            value, i = v, e2 + 1
          end
        end
        name = name:lower()
        if attrs[name] == nil then attrs[name] = decode(value) end
      end
    end
  end
end

function M.parse(src)
  src = src:gsub("^\239\187\191", ""):gsub("\r\n?", "\n")
  local root = { tag = "#root", attrs = {}, children = {} }
  local stack = { root }

  local function add(node)
    local kids = stack[#stack].children
    kids[#kids + 1] = node
  end
  local function addText(s)
    if s ~= "" then add({ text = s }) end
  end
  local function autoClose(tag)
    local closes = CLOSES[tag]
    for k = #stack, 2, -1 do
      local open = stack[k].tag
      if (closes and closes[open]) or (BLOCK[tag] and open == "p") then
        while #stack >= k do stack[#stack] = nil end
      elseif SCOPE[open] then
        return
      end
    end
  end

  local i, n = 1, #src
  while i <= n do
    local lt = src:find("<", i, true)
    if not lt then addText(decode(src:sub(i))) break end
    if lt > i then addText(decode(src:sub(i, lt - 1))) end

    if src:sub(lt, lt + 3) == "<!--" then
      local _, e = src:find("-->", lt + 4, true)
      i = (e or n) + 1
    elseif src:find("^<[!?]", lt) then
      i = (src:find(">", lt, true) or n) + 1
    elseif src:find("^</%a", lt) then
      local _, e, name = src:find("^</([^%s>/]+)[^>]*>?", lt)
      name = name:lower()
      for k = #stack, 2, -1 do
        if stack[k].tag == name then
          while #stack >= k do stack[#stack] = nil end
          break
        end
      end
      i = e + 1
    elseif src:find("^<%a", lt) then
      local _, e, name = src:find("^<([^%s>/]+)", lt)
      name = name:lower()
      local attrs, after, selfClosing = parseAttrs(src, e + 1)
      autoClose(name)
      local node = { tag = name, attrs = attrs, children = {} }
      add(node)
      i = after
      if RAW[name] then
        local s, e2 = i, nil
        while true do -- look for the closing tag, ignoring case
          local a, b, close = src:find("</(%a+)%s*>", s)
          if not a then s, e2 = n + 1, n break end
          if close:lower() == name then s, e2 = a, b break end
          s = b + 1
        end
        local body = src:sub(i, s - 1)
        if name == "title" or name == "textarea" then body = decode(body) end
        if body ~= "" then node.children[1] = { text = body } end
        i = e2 + 1
      elseif not VOID[name] and not selfClosing and #stack < MAX_DEPTH then
        stack[#stack + 1] = node
      end
    else
      addText("<")
      i = lt + 1
    end
  end
  return root
end

local HEAD = { title = true, style = true, meta = true, link = true, base = true }

-- Like parse, but html, head and body always exist, even if nobody wrote them.
function M.document(src)
  local root = M.parse(src)
  local page = { tag = "html", attrs = {}, children = {} }
  local head = { tag = "head", attrs = {}, children = {} }
  local body = { tag = "body", attrs = {}, children = {} }
  local function sort(node)
    for _, kid in ipairs(node.children) do
      if kid.tag == "html" then page.attrs = kid.attrs sort(kid)
      elseif kid.tag == "head" then
        for _, k in ipairs(kid.children) do head.children[#head.children + 1] = k end
      elseif kid.tag == "body" then
        body.attrs = kid.attrs
        for _, k in ipairs(kid.children) do body.children[#body.children + 1] = k end
      else
        local to = HEAD[kid.tag] and #body.children == 0 and head or body
        if to == head or #body.children > 0 or kid.tag or kid.text:find("%S") then
          to.children[#to.children + 1] = kid
        end
      end
    end
  end
  sort(root)
  page.children = { head, body }
  return { tag = "#root", attrs = {}, children = { page } }
end

return M
