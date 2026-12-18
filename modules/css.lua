-- CSS parser: rules, selectors, values.

local M = {}

local NAMED = {
  black = 0x000000, white = 0xFFFFFF, red = 0xFF0000, green = 0x008000,
  blue = 0x0000FF, yellow = 0xFFFF00, orange = 0xFFA500, purple = 0x800080,
  gray = 0x808080, grey = 0x808080, silver = 0xC0C0C0, maroon = 0x800000,
  navy = 0x000080, teal = 0x008080, olive = 0x808000, lime = 0x00FF00,
  aqua = 0x00FFFF, cyan = 0x00FFFF, fuchsia = 0xFF00FF, magenta = 0xFF00FF,
  pink = 0xFFC0CB, gold = 0xFFD700, tomato = 0xFF6347, coral = 0xFF7F50,
  crimson = 0xDC143C, indigo = 0x4B0082, violet = 0xEE82EE, brown = 0xA52A2A,
  lightgray = 0xD3D3D3, darkgray = 0xA9A9A9, whitesmoke = 0xF5F5F5,
  steelblue = 0x4682B4, skyblue = 0x87CEEB, seagreen = 0x2E8B57,
}

-- A color is one integer made of 0xRRGGBB and a separate opacity:
-- rgb * 256 + alpha. nil means the color was not recognised.
local function pack(rgb, a) return rgb * 256 + a end

local colorCache = {}
local function parseColor(s)
  s = s:lower()
  if s == "transparent" then return 0 end
  if NAMED[s] then return pack(NAMED[s], 255) end
  local hex = s:match("^#(%x+)$")
  if hex then
    if #hex == 3 or #hex == 4 then hex = hex:gsub("%x", "%0%0") end
    if #hex == 6 then return pack(tonumber(hex, 16), 255) end
    if #hex == 8 then return tonumber(hex, 16) end
    return nil
  end
  local body = s:match("^rgba?%((.*)%)$")
  if body then
    local v = {}
    for num, pct in body:gmatch("([%d%.]+)(%%?)") do
      v[#v + 1] = { tonumber(num) or 0, pct == "%" }
    end
    if #v < 3 then return nil end
    local function chan(c)
      local x = c[2] and c[1] * 2.55 or c[1]
      return math.floor(math.min(255, x) + 0.5)
    end
    local a = 255
    if v[4] then
      a = math.floor(math.min(1, v[4][2] and v[4][1] / 100 or v[4][1]) * 255 + 0.5)
    end
    return pack(chan(v[1]) * 65536 + chan(v[2]) * 256 + chan(v[3]), a)
  end
  return nil
end
function M.color(s)
  local c = colorCache[s]
  if c == nil then c = parseColor(s) or false colorCache[s] = c end
  return c or nil
end

---------------------------------------------------------------- selectors

-- One compound selector: { tag, id, classes = {...} }; nil if not supported.
local function parseCompound(s)
  local c = { classes = {} }
  local i = 1
  while i <= #s do
    local _, e, kind, name = s:find("^([#%.]?)([%w_%-\128-\255%*]+)", i)
    if not e then return nil end
    if kind == "#" then c.id = name
    elseif kind == "." then c.classes[#c.classes + 1] = name
    elseif i > 1 then return nil
    elseif name ~= "*" then c.tag = name:lower() end
    i = e + 1
  end
  return c
end

-- "nav > a.x" -> { {compound}, {compound, child = true} }, matched from right to
-- left. child: there is a ">" between this part and the previous one.
function M.selector(s)
  local parts, child = {}, false
  s = s:gsub(">", " > ")
  for word in s:gmatch("%S+") do
    if word == ">" then
      if child or #parts == 0 then return nil end
      child = true
    else
      local c = parseCompound(word)
      if not c then return nil end
      c.child = child
      child = false
      parts[#parts + 1] = c
    end
  end
  if #parts == 0 or child then return nil end
  local spec = 0
  for _, c in ipairs(parts) do
    spec = spec + (c.id and 10000 or 0) + #c.classes * 100 + (c.tag and 1 or 0)
  end
  return { parts = parts, spec = spec }
end

---------------------------------------------------------------- declarations

local SIDES = { "top", "right", "bottom", "left" }

local function splitWords(s)
  local out = {}
  -- rgb(1 2 3) counts as one word
  s = s:gsub("%b()", function(p) return (p:gsub("%s+", ",")) end)
  for w in s:gmatch("%S+") do out[#out + 1] = w end
  return out
end

local function setBorder(out, side, value)
  for _, w in ipairs(splitWords(value)) do
    if w == "none" then out["border-" .. side .. "-width"] = "0"
    elseif w:find("^[%d%.]") then out["border-" .. side .. "-width"] = w
    elseif M.color(w) then out["border-" .. side .. "-color"] = w end
  end
end

local EXPAND = {}
for _, prop in ipairs({ "margin", "padding" }) do
  EXPAND[prop] = function(out, value)
    local v = splitWords(value)
    out[prop .. "-top"] = v[1]
    out[prop .. "-right"] = v[2] or v[1]
    out[prop .. "-bottom"] = v[3] or v[1]
    out[prop .. "-left"] = v[4] or v[2] or v[1]
  end
end
EXPAND["border"] = function(out, value)
  for _, side in ipairs(SIDES) do setBorder(out, side, value) end
end
for _, side in ipairs(SIDES) do
  EXPAND["border-" .. side] = function(out, value) setBorder(out, side, value) end
end
for _, what in ipairs({ "width", "color" }) do
  EXPAND["border-" .. what] = function(out, value)
    local v = splitWords(value)
    out["border-top-" .. what] = v[1]
    out["border-right-" .. what] = v[2] or v[1]
    out["border-bottom-" .. what] = v[3] or v[1]
    out["border-left-" .. what] = v[4] or v[2] or v[1]
  end
end
EXPAND["background"] = function(out, value)
  for _, w in ipairs(splitWords(value)) do
    if w == "none" then out["background-color"] = "transparent"
    elseif M.color(w) then out["background-color"] = w end
  end
end
EXPAND["flex"] = function(out, value)
  local v = splitWords(value)
  if v[1] == "none" then out["flex-grow"], out["flex-shrink"] = "0", "0" return end
  if v[1] == "auto" then out["flex-grow"], out["flex-basis"] = "1", "auto" return end
  out["flex-grow"] = v[1]
  if v[2] and v[2]:find("^[%d%.]+$") then
    out["flex-shrink"] = v[2]
    out["flex-basis"] = v[3] or "0"
  else
    out["flex-basis"] = v[2] or "0"
  end
end

function M.declarations(body)
  local out = {}
  for decl in (body .. ";"):gmatch("([^;]*);") do
    local prop, value = decl:match("^%s*([%w%-]+)%s*:%s*(.-)%s*$")
    if prop and value ~= "" then
      prop = prop:lower()
      value = value:gsub("%s*!important$", "")
      if EXPAND[prop] then EXPAND[prop](out, value) else out[prop] = value end
    end
  end
  return out
end

---------------------------------------------------------------- style sheets

-- Returns a list of { sel, decls, order }. @-rules are skipped.
function M.parse(src, rules)
  rules = rules or {}
  src = src:gsub("/%*.-%*/", " ")
  local i = 1
  while true do
    local open = src:find("{", i, true)
    if not open then break end
    local head = src:sub(i, open - 1)
    local semi = head:match("^%s*@[^;{]*;()") -- @import ...;
    if semi then
      i = i + semi - 1
    elseif head:find("^%s*@") then
      local _, e = src:find("%b{}", open)
      i = (e or #src) + 1
    else
      local close = src:find("}", open, true) or #src + 1
      local decls = M.declarations(src:sub(open + 1, close - 1))
      for one in head:gmatch("[^,]+") do
        local sel = M.selector(one)
        if sel then
          rules[#rules + 1] = { sel = sel, decls = decls, order = #rules + 1 }
        end
      end
      i = close + 1
    end
  end
  return rules
end

return M
