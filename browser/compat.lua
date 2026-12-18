-- Translates pages from the web into what the engine understands: unfolds @media
-- and CSS variables, removes foreign scripts, replaces form fields.
-- The engine itself knows nothing about these tricks.

local url = require("browser.url")

local M = {}

---------------------------------------------------------------- CSS

-- Calls fn(head, body) for every top-level block.
local function eachBlock(src, fn)
  local i = 1
  while true do
    local open = src:find("{", i, true)
    if not open then return end
    local head = src:sub(i, open - 1):gsub("^%s*@[%w-]+[^;{]*;", ""):gsub("^.*;", "")
    local _, close = src:find("%b{}", open)
    close = close or #src + 1
    fn(head:match("^%s*(.-)%s*$"), src:sub(open + 1, close - 1))
    i = close + 1
  end
end

local function mediaLength(v)
  local n, unit = v:match("^%s*([%d.]+)(%a*)%s*$")
  n = tonumber(n)
  return n and ((unit == "em" or unit == "rem") and n * 16 or n)
end

local function mediaFeature(f, env)
  local name, v = f:match("^%s*([%w-]+)%s*:%s*(.-)%s*$")
  if name then
    local edge, side = name:match("^(m%a%a)%-(%a+)$")
    local size = side == "width" and env.vw or side == "height" and env.vh
    if size then
      local n = mediaLength(v)
      if not n then return false end
      return edge == "min" and size >= n or edge == "max" and size <= n
    end
    if name == "prefers-color-scheme" then return v == "light" end
    if name == "orientation" then return (v == "landscape") == (env.vw >= env.vh) end
    if name == "hover" or name == "any-hover" then return v == "hover" end
    if name == "pointer" or name == "any-pointer" then return v == "fine" end
    return v == "no-preference"
  end
  local side, op, n = f:match("^%s*(%a+)%s*([<>]=?)%s*(.-)%s*$")
  local size, limit = side == "width" and env.vw or side == "height" and env.vh, n and mediaLength(n)
  if not size or not limit then return false end
  if op == ">=" then return size >= limit elseif op == "<=" then return size <= limit
  elseif op == ">" then return size > limit else return size < limit end
end

function M.media(query, env)
  for one in (query:lower() .. ","):gmatch("([^,]*),") do
    local ok, negate = true, false
    one = one:gsub("^%s*only%s+", ""):gsub("^%s*not%s+", function() negate = true return "" end)
    for f in one:gmatch("%(([^()]*)%)") do ok = ok and mediaFeature(f, env) end
    local kind = one:gsub("%b()", ""):gsub("%f[%a]and%f[%A]", ""):match("%a+")
    if kind and kind ~= "all" and kind ~= "screen" then ok = false end
    if ok ~= negate then return true end
  end
  return false
end

-- A list of { sel, body } without @-rules and nested blocks.
local function flatten(src, env, out)
  eachBlock(src, function(head, body)
    local at = head:match("^@([%w-]+)")
    if at == "media" then
      if M.media(head:sub(7), env) then flatten(body, env, out) end
    elseif at == "layer" then
      flatten(body, env, out)
    elseif not at then
      if body:find("{", 1, true) then body = body:gsub("[^;{}]*%b{}", "") end
      out[#out + 1] = { sel = head, body = body }
    end
  end)
  return out
end

local function selectors(head)
  local out = {}
  head = head:gsub("%b()", function(p) return (p:gsub(",", "\1")) end)
  for one in head:gmatch("[^,]+") do
    one = one:match("^%s*(.-)%s*$"):gsub("^:root", "html"):gsub(":link", ""):gsub(":any%-link", "")
      :gsub(":not%(:[%a-]+%)", function(p) -- :not(:hover) is almost always true
        return (p:find("hover") or p:find("focus") or p:find("active") or p:find("visited")) and "" or p
      end)
    if one ~= "" and not one:find("[:%[%]+~()&]") then out[#out + 1] = one end
  end
  return out
end

local function collectVars(rules, vars)
  for _, r in ipairs(rules) do
    if r.body:find("--", 1, true) then
      for _, sel in ipairs(selectors(r.sel)) do
        if sel == "html" or sel == "body" or sel == "*" then
          for name, value in r.body:gmatch("%-%-([%w_-]+)%s*:%s*([^;]*)") do vars[name] = value end
          break
        end
      end
    end
  end
end

-- nil if the variable is unknown and there is no fallback.
local function substitute(value, vars)
  for _ = 1, 12 do
    local a, b = value:find("var%b()")
    if not a then return value end
    local name, fallback = value:sub(a + 4, b - 1):match("^%s*%-%-([%w_-]+)%s*,?%s*(.-)%s*$")
    local v = name and vars[name] or fallback
    if not v or v == "" then return nil end
    value = value:sub(1, a - 1) .. v .. value:sub(b + 1)
  end
  return nil
end

local DISPLAY = { grid = "block", ["inline-grid"] = "inline-block", ["inline-table"] = "inline-block",
  ["flow-root"] = "block", contents = "block", ["table-caption"] = "block",
  ["table-header-group"] = "table-row-group", ["table-footer-group"] = "table-row-group",
  ["-webkit-box"] = "block" }

-- font: italic 700 14px/1.5 Arial
local function fontShorthand(value, out)
  local before, size, lh, family =
    value:match("^(.-)([%d.]+[%a%%]+)%s*/?%s*([%d.]*[%a%%]*)%s+(.+)$")
  if not size then return end
  out[#out + 1] = "font-size:" .. size .. ";font-family:" .. family
    .. ";line-height:" .. (lh ~= "" and lh or "normal")
  out[#out + 1] = "font-style:" .. (before:find("italic") and "italic" or "normal")
  out[#out + 1] = "font-weight:" .. (before:find("bold") and "bold" or before:match("%d+") or "normal")
end

-- Rewrites the declarations of one rule or of a style attribute.
function M.body(body, vars, env)
  local out, seen = {}, {}
  for decl in body:gmatch("[^;]+") do
    local prop, value = decl:match("^%s*([%a-]+)%s*:%s*(.-)%s*$")
    if prop and prop:sub(1, 2) ~= "--" then
      prop = prop:lower()
      if value:find("var(", 1, true) then value = substitute(value, vars) end
      if value then
        value = value:gsub("%s*!important", ""):gsub("([%d.]+)v([wh])%f[%A]", function(n, side)
          n = tonumber(n)
          return n and ("%.2fpx"):format(n * (side == "w" and env.vw or env.vh) / 100)
        end)
        if prop:find("mask%-image$") or prop == "mask" then -- an icon cut out with a mask
          out[#out + 1] = "background-color:transparent"
        end
        if prop == "display" then value = DISPLAY[value] or value end
        if prop == "font" then fontShorthand(value, out)
        else out[#out + 1] = prop .. ":" .. value end
        seen[prop] = value
      end
    end
  end
  -- The engine has no position or opacity, so hide what they hide in another way.
  local pos = seen.position
  if (pos == "absolute" or pos == "fixed") and (seen.clip or seen["clip-path"]
    or seen.opacity == "0" or seen.visibility == "hidden"
    or (seen.left or seen.top or seen["text-indent"] or ""):find("^%-%d%d%d%d")) then
    out[#out + 1] = "display:none"
  end
  return table.concat(out, ";")
end

-- sheets: a list of { raw }. Variables are collected from all sheets at once.
-- Returns the resulting texts in the same order.
function M.styles(sheets, env)
  local vars, parsed, out = {}, {}, {}
  for i, sheet in ipairs(sheets) do
    parsed[i] = flatten((sheet.raw or ""):gsub("/%*.-%*/", " "):gsub("<!%-%-", ""):gsub("%-%->", ""),
      env, {})
    collectVars(parsed[i], vars)
  end
  for i, rules in ipairs(parsed) do
    local text = {}
    for _, r in ipairs(rules) do
      local sels = selectors(r.sel)
      if #sels > 0 then
        local body = M.body(r.body, vars, env)
        if body ~= "" then text[#text + 1] = table.concat(sels, ",") .. "{" .. body .. "}" end
      end
    end
    out[i] = table.concat(text, "\n")
  end
  return out
end

---------------------------------------------------------------- HTML

local BASE_CSS = [[
center, legend, hgroup, menu, dir, search { display: block }
center { text-align: center }
center table { text-align: left }
center > table { margin: 0 auto }
dialog, datalist, option, rp { display: none }
sup, sub { font-size: 0.75em }
mark { background: #ff0 }
del, s { color: #777 }
input, textarea { display: inline-block; border: 1px solid #8a94a6; border-radius: 3px;
  padding: 3px 6px; background: #fff; color: #111; font-size: 14px; line-height: normal }
]]

local DROP = { script = true, svg = true, iframe = true, video = true, audio = true,
  canvas = true, object = true, embed = true, template = true }
local BUTTONS = { submit = "Submit", reset = "Reset", button = "", image = "Submit" }

local function addStyle(attrs, css) attrs.style = css .. ";" .. (attrs.style or "") end

local function textOf(node)
  if node.text then return node.text end
  local out = {}
  for _, k in ipairs(node.children) do out[#out + 1] = textOf(k) end
  return table.concat(out)
end

local function htmlColor(v)
  return v:find("^%x%x%x%x%x%x$") and "#" .. v or v
end

-- tree is the result of html.document. env: { url, remote, vw, vh }.
-- Changes the tree in place. Returns { sheets, base }, where every style sheet
-- is { node, raw } or { node, url }.
function M.page(tree, env)
  local info = { sheets = {}, base = env.url, padding = {} }

  local function visit(node, pad)
    pad = info.padding[node] or pad -- cellpadding of the nearest table
    local kids = {}
    local function keep(k) kids[#kids + 1] = k end

    for _, k in ipairs(node.children) do
      local tag, a = k.tag, k.attrs
      if not tag then
        keep(k)
      elseif DROP[tag] and (env.remote or tag ~= "script") then
        -- Scripts from the web never run: the engine cannot isolate them.
      elseif tag == "link" then
        local rel = (a.rel or ""):lower()
        if rel:find("stylesheet", 1, true) and not rel:find("alternate", 1, true) and a.href
          and (not a.media or M.media(a.media, env)) then
          local text = { text = "" }
          keep({ tag = "style", attrs = { ["data-sheet"] = tostring(#info.sheets + 1) },
            children = { text } })
          info.sheets[#info.sheets + 1] = { node = text, url = url.resolve(info.base, a.href) }
        end
      elseif tag == "style" then
        if not a.media or M.media(a.media, env) then
          local text = { text = "" }
          info.sheets[#info.sheets + 1] = { node = text, raw = textOf(k) }
          keep({ tag = "style", attrs = { ["data-sheet"] = tostring(#info.sheets) },
            children = { text } })
        end
      elseif tag == "base" then
        if a.href then info.base = url.resolve(env.url, a.href) end
      elseif tag == "select" then
        local chosen
        local function look(n)
          for _, o in ipairs(n.children or {}) do
            if o.tag == "option" and (not chosen or o.attrs.selected) then chosen = o end
            look(o)
          end
        end
        look(k)
        if chosen then
          local label = textOf(chosen)
          keep({ tag = "input", children = {}, attrs = { type = "hidden", name = a.name,
            value = chosen.attrs.value or label, style = "display:none" } })
          keep({ tag = "span", children = { { text = label .. " ▾" } }, attrs = {
            style = "display:inline-block;border:1px solid #8a94a6;border-radius:3px;padding:2px 6px" } })
        end
      elseif tag == "input" and BUTTONS[(a.type or ""):lower()] then
        local kind = a.type:lower()
        k.tag = "button"
        a.type = kind == "image" and "submit" or kind
        k.children = { { text = a.value or a.alt or BUTTONS[kind] } }
        keep(k)
      else
        if tag == "noscript" and env.remote then k.tag = "div"
        elseif tag == "input" then
          a.type = (a.type or "text"):lower()
          if a.type == "hidden" then addStyle(a, "display:none") end
          k.children = {}
        elseif tag == "textarea" then
          a.value = textOf(k)
          k.children = {}
        elseif tag == "img" then
          if a.src and a.src ~= "" and not a.src:find("^data:") then
            a["data-src"] = url.resolve(info.base, a.src)
          end
        elseif tag == "a" and not a.href then
          addStyle(a, "color:inherit;text-decoration:none")
        elseif tag == "font" then
          if a.color then addStyle(a, "color:" .. htmlColor(a.color)) end
        end
        if a.bgcolor then addStyle(a, "background-color:" .. htmlColor(a.bgcolor)) end
        if a.align == "center" or a.align == "right" then
          addStyle(a, tag == "table" and "margin:0 auto" or "text-align:" .. a.align)
        end
        if (tag == "td" or tag == "th" or tag == "table") and a.width then
          local n, pct = a.width:match("^(%d+)(%%?)")
          if n then
            addStyle(a, "width:" .. n .. (pct == "%" and "%" or "px"))
          end
        end
        if a.valign and (tag == "td" or tag == "th") then addStyle(a, "vertical-align:" .. a.valign) end
        if tag == "table" then
          local gap, pad = tonumber(a.cellspacing), tonumber(a.cellpadding)
          if gap then addStyle(a, "border-spacing:" .. gap .. "px") end
          if pad then info.padding[k] = pad end
        end
        if pad and (tag == "td" or tag == "th") then addStyle(a, "padding:" .. pad .. "px") end
        if a.style then a.style = M.body(a.style, {}, env) end
        if a.hidden then a.style = (a.style or "") .. ";display:none" end
        visit(k, pad)
        keep(k)
      end
    end
    node.children = kids
  end
  visit(tree)

  local head = tree.children[1].children[1]
  table.insert(head.children, 1, { tag = "style", attrs = {}, children = { { text = BASE_CSS } } })
  return info
end

return M
