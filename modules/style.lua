-- Style: selector matching, cascade and inheritance.

local css = require("modules.css")
local shallowEqual = require("core.document").shallowEqual

local UA = [[
head, script, style, title, meta, link, template, noscript { display: none }
html, body, div, p, h1, h2, h3, h4, h5, h6, ul, ol, dl, dt, dd, section, article,
aside, header, footer, main, nav, address, blockquote, figure, figcaption, form,
fieldset, pre, hr, details, summary, caption { display: block }
body { margin: 8px }
h1 { font-size: 2em; font-weight: bold; margin: 0.67em 0 }
h2 { font-size: 1.5em; font-weight: bold; margin: 0.83em 0 }
h3 { font-size: 1.17em; font-weight: bold; margin: 1em 0 }
h4, h5, h6 { font-weight: bold; margin: 1.33em 0 }
p, ul, ol, dl, pre { margin: 1em 0 }
blockquote, figure { margin: 1em 40px }
ul, ol { padding-left: 40px }
dd { margin-left: 40px }
li { display: list-item }
table { display: table }
thead, tbody, tfoot { display: table-row-group }
tr { display: table-row }
td, th { display: table-cell; padding: 1px; vertical-align: middle }
caption, th { text-align: center }
b, strong, th { font-weight: bold }
i, em, cite, dfn { font-style: italic }
u { text-decoration: underline }
small { font-size: 0.83em }
a { color: #0b57d0; text-decoration: underline }
pre { white-space: pre }
pre, code, kbd, samp { font-family: monospace }
hr { border-top: 1px solid #999; margin: 8px 0 }
button { display: inline-block; padding: 4px 12px; border: 1px solid #888;
  border-radius: 4px; background: #efefef; color: #000; text-align: center;
  line-height: normal; box-sizing: border-box }
]]

local FAMILY = { monospace = "Consolas", serif = "Times New Roman",
  ["sans-serif"] = "Segoe UI", ["system-ui"] = "Segoe UI" }
local FONT_SIZE = { small = 13, medium = 16, large = 18, ["x-large"] = 24 }

-- Inherited fields and their initial values.
local INITIAL = { fs = 16, lhk = 0, color = 0x000000FF, weight = 400, italic = false,
  family = "Segoe UI", align = "left", underline = false, pre = false, list = "disc" }
local INHERITED = {}
for k in pairs(INITIAL) do INHERITED[#INHERITED + 1] = k end

-- A length in pixels; for percentages nil and the fraction of the container.
local function length(v, fs)
  if not v then return nil end
  local num, unit = v:match("^([%-%+]?[%d%.]+)(%a*%%?)$")
  num = tonumber(num)
  if not num then return nil end
  if unit == "px" or (unit == "" and num == 0) then return num end
  if unit == "em" then return num * fs end
  if unit == "rem" then return num * 16 end
  if unit == "pt" then return num * 4 / 3 end
  if unit == "%" then return nil, num / 100 end
  return nil
end

local function finish(s)
  s.fontkey = s.family .. "|" .. s.fs .. "|" .. s.weight .. "|" .. (s.italic and 1 or 0)
  return s
end

local function inherit(parent)
  local s = {}
  for _, k in ipairs(INHERITED) do s[k] = parent[k] end
  return s
end

local DISPLAY = { block = true, inline = true, flex = true, none = true,
  ["inline-block"] = true, ["list-item"] = true, table = true, ["table-row"] = true,
  ["table-row-group"] = true, ["table-cell"] = true }
local SIDES = { top = "t", right = "r", bottom = "b", left = "l" }

local function compute(d, parent)
  local s = inherit(parent)

  local v = d["font-size"]
  if v then
    local px, pct = length(v, parent.fs)
    s.fs = FONT_SIZE[v] or px or (pct and pct * parent.fs) or parent.fs
    s.fs = math.max(1, s.fs)
  end
  local fs = s.fs

  v = d["font-weight"]
  if v then
    local num = tonumber(v)
    s.weight = v == "bold" and 700 or v == "normal" and 400
      or num and math.max(1, math.min(999, num)) or s.weight
  end
  v = d["font-style"]
  if v then s.italic = v == "italic" or v == "oblique" end
  v = d["font-family"]
  local first = v and v:match("^%s*[\"']?([^,\"']+)")
  if first then
    first = first:gsub("%s+$", "")
    s.family = FAMILY[first:lower()] or first
  end
  v = d["line-height"] -- lhk > 0: multiplier; lhk < 0: pixels; 0: from the font
  if v then
    if v == "normal" then s.lhk = 0
    elseif v:find("^[%d%.]+$") then s.lhk = tonumber(v) or 0
    else
      local px, pct = length(v, fs)
      px = px or (pct and pct * fs)
      if px then s.lhk = -px end
    end
  end
  v = d["color"]
  if v then s.color = css.color(v) or s.color end
  v = d["text-align"]
  if v == "left" or v == "right" or v == "center" then s.align = v end
  v = d["text-decoration"] or d["text-decoration-line"]
  if v then s.underline = v:find("underline", 1, true) ~= nil end
  v = d["white-space"]
  if v then s.pre = v == "pre" or v == "pre-wrap" end
  v = d["list-style"] or d["list-style-type"]
  if v then s.list = v end

  s.display = DISPLAY[d.display] and d.display or "inline"
  if d.display == "inline-flex" or d.display == "grid" then s.display = "flex" end
  s.border = d["box-sizing"] == "border-box"
  v = d["background-color"]
  s.bg = v and css.color(v) or 0
  s.radius = length(d["border-radius"], fs) or 0

  for side, k in pairs(SIDES) do
    local m = d["margin-" .. side]
    s["m" .. k] = m == "auto" and "auto" or length(m, fs) or 0
    s["p" .. k] = math.max(0, length(d["padding-" .. side], fs) or 0)
    s["b" .. k] = math.max(0, length(d["border-" .. side .. "-width"], fs) or 0)
    s["bc" .. k] = css.color(d["border-" .. side .. "-color"] or "") or s.color
  end

  s.width, s.widthPct = length(d.width, fs)
  s.minw, s.minwPct = length(d["min-width"], fs)
  s.maxw, s.maxwPct = length(d["max-width"], fs)
  s.height = length(d.height, fs)
  s.minh = length(d["min-height"], fs)

  s.column = d["flex-direction"] == "column"
  s.wrap = d["flex-wrap"] == "wrap"
  s.justify = d["justify-content"] or "flex-start"
  s.items = d["align-items"] or "stretch"
  s.self = d["align-self"]
  s.gap = length(d.gap, fs) or 0
  s.spacing = d["border-collapse"] == "collapse" and 0 or length(d["border-spacing"], fs) or 2
  s.valign = d["vertical-align"] or "baseline"
  s.grow = tonumber(d["flex-grow"]) or 0
  s.shrink = tonumber(d["flex-shrink"]) or 1
  s.basis, s.basisPct = length(d["flex-basis"], fs)
  return finish(s)
end

local function textStyle(parent)
  local s = inherit(parent)
  s.display = "inline"
  for _, k in pairs(SIDES) do s["m" .. k], s["p" .. k], s["b" .. k] = 0, 0, 0 end
  s.bg, s.radius, s.gap, s.grow, s.shrink = 0, 0, 0, 0, 1
  return finish(s)
end

local function classSet(value)
  local out = {}
  for c in (value or ""):gmatch("%S+") do out[c] = true end
  return out
end

-- Adds style computation: doc.style:get(id)
local function install(doc)
  local g = doc.graph
  local uaRules = css.parse(UA)
  for _, r in ipairs(uaRules) do r.sel.spec = -1 end

  -- Rules are indexed by the last part of the selector, so few have to be checked.
  local sheet = g:derive("sheet", function()
    local rules = {}
    for i, r in ipairs(uaRules) do rules[i] = r end
    for _, id in ipairs(doc.styleTexts) do css.parse(doc.text:get(id), rules) end
    local index = {}
    for _, r in ipairs(rules) do
      local last = r.sel.parts[#r.sel.parts]
      local key = last.id and "#" .. last.id
        or last.classes[1] and "." .. last.classes[1] or last.tag or "*"
      index[key] = index[key] or {}
      table.insert(index[key], r)
    end
    return index
  end)

  local classes = g:derive("classes", function(id)
    return classSet(doc.attrs:get(id).class)
  end, shallowEqual)

  -- view tells where attributes come from: computed ones (for styles) or source
  -- ones (for scripts: computed values cannot be read inside a change).
  local function matchOne(c, id, view)
    if not doc.tag[id] or (c.tag and c.tag ~= doc.tag[id]) then return false end
    if c.id and c.id ~= view.attrs(id).id then return false end
    if #c.classes > 0 then
      local have = view.classes(id)
      for _, name in ipairs(c.classes) do if not have[name] then return false end end
    end
    return true
  end

  local function matchUp(parts, i, id, view)
    if not matchOne(parts[i], id, view) then return false end
    if i == 1 then return true end
    local up = doc.parent:get(id)
    if parts[i].child then return up ~= nil and matchUp(parts, i - 1, up, view) end
    while up do
      if matchUp(parts, i - 1, up, view) then return true end
      up = doc.parent:get(up)
    end
    return false
  end

  local computed = {
    attrs = function(id) return doc.attrs:get(id) end,
    classes = function(id) return classes:get(id) end,
  }
  local raw = {
    attrs = function(id) return doc.rawAttrs:get(id) end,
    classes = function(id) return classSet(doc.rawAttrs:get(id).class) end,
  }
  doc.matches = function(sel, id) return matchUp(sel.parts, #sel.parts, id, computed) end
  doc.matchesRaw = function(sel, id) return matchUp(sel.parts, #sel.parts, id, raw) end

  local style
  style = g:derive("style", function(id)
    local up = doc.parent:get(id)
    local parent = up and style:get(up) or INITIAL
    if not doc.tag[id] then return textStyle(parent) end
    if doc.tag[id] == "#root" then return compute({ display = "block" }, parent) end

    local index, attrs, found = sheet:get(0), doc.attrs:get(id), {}
    local function try(list)
      for _, r in ipairs(list or {}) do
        if doc.matches(r.sel, id) then found[#found + 1] = r end
      end
    end
    try(index["*"])
    try(index[doc.tag[id]])
    if attrs.id then try(index["#" .. attrs.id]) end
    if attrs.class then
      for c in pairs(classes:get(id)) do try(index["." .. c]) end
    end
    table.sort(found, function(a, b)
      if a.sel.spec ~= b.sel.spec then return a.sel.spec < b.sel.spec end
      return a.order < b.order
    end)
    local decls = {}
    for _, r in ipairs(found) do
      for k, v in pairs(r.decls) do decls[k] = v end
    end
    if attrs.style then
      for k, v in pairs(css.declarations(attrs.style)) do decls[k] = v end
    end
    return compute(decls, parent)
  end, shallowEqual)
  doc.style = style
end

return { install = install }
