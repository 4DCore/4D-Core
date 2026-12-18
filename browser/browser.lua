-- The browser: address bar on top, the page, the timeline at the bottom.
-- Loading is part of the page history too: arriving styles and images create new
-- versions, so you can go back to the moment before the images came.

local host = require("platform.host")
local sys, draw = host.sys, host.draw
local paint = require("modules.paint")
local html = require("modules.html")
local Page = require("core.page")
local shallowEqual = require("core.document").shallowEqual
local system = require("browser.system")
local net = require("browser.net")
local url = require("browser.url")
local compat = require("browser.compat")
local images = require("browser.images")
local Field = require("browser.field")

local TOP, BAR = 48, 42        -- heights of the top bar and of the timeline
local STYLE_WAIT = 4000        -- ms to wait for styles before the first paint
local ALIVE = 8                -- how many neighbouring history pages stay in memory

local Browser = {}
Browser.__index = Browser

local function font(family, fs, weight, color)
  return { family = family, fs = fs, weight = weight, italic = false, underline = false,
    color = color, fontkey = family .. "|" .. fs .. "|" .. weight .. "|0" }
end
local ADDRESS = font("Segoe UI", 14, 400, 0x1B2230FF)
local LABEL = font("Segoe UI", 12, 600, 0xF2F4F8FF)
local HINT = font("Segoe UI", 12, 400, 0x9AA3B2FF)
local ICON = font("Segoe UI Symbol", 16, 400, 0x2B3445FF)
local ICON_OFF = font("Segoe UI Symbol", 16, 400, 0xB4BCCAFF)
local GRAY = 0x8A94A6FF

local function escape(s)
  return (s:gsub("[&<>\"]", { ["&"] = "&amp;", ["<"] = "&lt;", [">"] = "&gt;", ['"'] = "&quot;" }))
end

-- home is the path to the home page file.
local function new(width, height, home)
  return setmetatable({ w = width, h = height, home = home, ui = paint.new(), ms = 0,
    entries = {}, index = 0, address = Field.new("", draw.measure) }, Browser)
end

function Browser:current() return self.entries[self.index] end
function Browser:page() local e = self:current() return e and e.page end
function Browser:viewH() return math.max(1, self.h - TOP - BAR) end

---------------------------------------------------------------- loading

function Browser:stop()
  local load = self.load
  if not load then return end
  for _, job in ipairs(load.jobs) do net.cancel(job) end
  self.load = nil
end

function Browser:showAddress(address)
  self.address:set(address == "about:home" and "" or url.pretty(address))
end

-- A request that belongs to a load. Pages from the web cannot read local files.
local function fetch(load, request, done)
  load.total = load.total + 1
  if request.url:find("^file:") then
    load.done = load.done + 1
    local body = not load.remote and system.read(system.ansi(url.filePath(request.url)))
    done({ url = request.url, body = body or nil, error = not body and "file not found" or nil })
    return
  end
  load.pending = load.pending + 1
  load.jobs[#load.jobs + 1] = net.get(request, function(res)
    load.pending, load.done = load.pending - 1, load.done + 1
    done(res)
  end)
end

-- Opens an address. opt: at - number of the history entry to replace;
-- scroll - scroll position after opening; post - form data.
function Browser:go(target, opt)
  opt = opt or {}
  local from = self:current()
  self.message, self.focus = nil, nil
  if from and from.page and not opt.at and not opt.post and target:find("#", 1, true)
    and target:gsub("#.*$", "") == from.url:gsub("#.*$", "") then
    from.url = target
    self:showAddress(target)
    self:toFragment()
    return
  end

  self:stop()
  local load = { url = target, at = opt.at, scroll = opt.scroll, jobs = {},
    total = 0, done = 0, pending = 0, waiting = 0, arrived = {} }
  self.load = load
  self:showAddress(target)

  if target == "about:home" or target:find("^file:") then
    local path = target == "about:home" and self.home or system.ansi(url.filePath(target))
    local body, err = system.read(path)
    load.base = target == "about:home" and url.fromFile(system.toUtf8(self.home, 0)) or target
    if body then self:receive(load, { url = target, body = body })
    else self:fail(load, "cannot open the file: " .. tostring(err)) end
  elseif target:find("^https?:") then
    load.remote = true
    fetch(load, { url = target, post = opt.post }, function(res)
      load.url, load.base = res.url, res.url
      if res.error then self:fail(load, res.error) else self:receive(load, res) end
    end)
  else
    self.load = nil
    self.message = "The browser cannot open such addresses: " .. target
  end
end

function Browser:fail(load, reason)
  load.remote, load.failed = false, true
  local safe = escape(load.url)
  local http = load.url:match("^https(://.*)$")
  self:prepare(load, ([[<title>Page not opened</title>
    <style>body{margin:60px auto;max-width:560px;font-family:Segoe UI;line-height:1.5}
    h1{font-size:24px} .u{color:#667}</style>
    <h1>This page did not open</h1><p>Reason: %s.</p><p class="u">%s</p>
    <p><a href="%s">Try again</a>%s</p>]]):format(
    escape(reason), safe, safe,
    http and ' &nbsp; <a href="http' .. escape(http) .. '">Open without encryption (http)</a>' or ""))
end

function Browser:receive(load, res)
  local kind = ((res.headers or {})["content-type"] or "text/html"):lower():match("^[^;%s]*")
  local name = escape(load.url:match("([^/]+)/*$") or load.url)
  if not load.remote and load.url:lower():find("%.txt$") then kind = "text/plain" end
  if kind:find("html") or kind == "" then
    local text, page = net.text(res)
    load.page8 = page
    self:prepare(load, text)
  elseif kind:find("^image/") and not kind:find("svg") then
    self:prepare(load, ("<title>%s</title><body style='background:#222;text-align:center'><img src=\"%s\">")
      :format(name, escape(load.url)))
  elseif kind:find("^text/") or kind:find("json") or kind:find("xml") then
    self:prepare(load, "<title>" .. name .. "</title><pre>" .. escape(net.text(res)) .. "</pre>")
  else
    self:fail(load, "the browser cannot show files of type " .. kind)
  end
end

-- Parses the page and requests its styles.
function Browser:prepare(load, source)
  load.env = { url = load.base or load.url, remote = load.remote, vw = self.w, vh = self:viewH() }
  load.tree = html.document(source)
  load.info = compat.page(load.tree, load.env)
  load.since = sys.clock()
  for _, sheet in ipairs(load.info.sheets) do
    if sheet.url then
      load.waiting = load.waiting + 1
      fetch(load, { url = sheet.url }, function(res)
        load.waiting = load.waiting - 1
        if res.body and (res.status or 200) < 400 then
          sheet.raw = net.text(res, load.page8)
          load.restyle = load.page ~= nil
        end
      end)
    end
  end
  if load.waiting == 0 then self:show(load) end
end

-- Creates the engine page and puts it into the history.
function Browser:show(load)
  for i, text in ipairs(compat.styles(load.info.sheets, load.env)) do
    load.info.sheets[i].node.text = text
  end
  local entry = { url = load.url, base = load.info.base, remote = load.remote,
    failed = load.failed, scroll = load.scroll or 0 }
  entry.page = Page.open("", draw, {
    html = { document = function() return load.tree end },
    replaced = function(doc) return self:replacements(doc) end,
    log = function(m) self.message = m print(m) end,
    keep = 500,
  })
  load.tree, load.page = nil, entry.page

  if load.at then
    self.index = load.at
  else
    self.index = self.index + 1
    for i = #self.entries, self.index, -1 do self.entries[i] = nil end
  end
  self.entries[self.index] = entry
  for i, e in ipairs(self.entries) do
    if math.abs(i - self.index) > ALIVE then e.page = nil end
  end
  self:entered()
  if not load.scroll then self:toFragment() end

  local doc, asked = entry.page.doc, {}
  for id = 1, doc.count do
    local tag = doc.tag[id]
    if tag == "img" then
      local src = doc.rawAttrs:get(id)["data-src"]
      if src and not asked[src] then
        asked[src] = true
        fetch(load, { url = src }, function(res)
          local image = res.body and (res.status or 200) < 400 and images.decode(res.body)
          if image then load.arrived[#load.arrived + 1] = { src, image } end
        end)
      end
    elseif tag == "style" then
      local n = tonumber(doc.rawAttrs:get(id)["data-sheet"])
      if n then load.info.sheets[n].id = doc.children:get(id)[1] end
    end
  end
end

-- Updates the window after the current history entry has changed.
function Browser:entered()
  local entry = self:current()
  self:showAddress(entry.url)
  self.focus, self.hover, self.timers = nil, nil, {}
  for i, t in ipairs(entry.page.script.timers) do
    self.timers[i] = { t = t, next = sys.clock() + t.ms }
  end
  if self.win then self.win:title((entry.page.doc.title or entry.url) .. " — 4D Browser") end
end

-- Moves the load forward; true if the window has to be redrawn.
function Browser:tick()
  local changed = net.poll()
  local load = self.load
  if not load then return changed end
  if not load.page then
    if load.info and (load.waiting == 0 or sys.clock() - load.since > STYLE_WAIT) then
      self:show(load)
      changed = true
    end
  else
    local g, doc = load.page.graph, load.page.doc
    if load.restyle and load.waiting == 0 then
      load.restyle = false
      changed = true
      local texts = compat.styles(load.info.sheets, load.env)
      g:commit("styles", function()
        for i, sheet in ipairs(load.info.sheets) do doc.rawText:set(sheet.id, texts[i]) end
      end)
    end
    if #load.arrived > 0 then
      local list = load.arrived
      load.arrived, changed = {}, true
      g:commit("images: " .. #list, function()
        for _, r in ipairs(list) do doc.resources:set(r[1], r[2]) end
      end)
    end
  end
  if load.page and load.pending == 0 and #load.arrived == 0 and not load.restyle then
    self.load = nil
    changed = true
  end
  return changed
end

---------------------------------------------------------------- navigation

function Browser:travelHistory(step)
  local i = self.index + step
  local entry = self.entries[i]
  if not entry then return end
  if not entry.page then
    self:go(entry.url, { at = i, scroll = entry.scroll })
    return
  end
  self:stop()
  self.index, self.message = i, nil
  self:entered()
end

function Browser:reload()
  local e = self:current()
  if e then self:go(e.url, { at = self.index, scroll = e.scroll }) end
end

-- Follows a link from the page.
function Browser:follow(href)
  local e = self:current()
  if href:lower():find("^%s*javascript:") then
    self.message = "JavaScript is not supported"
    return
  end
  local target = href:find("^about:") and href or url.resolve(e.base, href)
  if href:find("^%s*#") then target = e.url:gsub("#.*$", "") .. target:match("#.*$") end
  if e.remote and not target:find("^https?:") then
    self.message = "A page from the web cannot open " .. target
    return
  end
  self:go(target)
end

-- Scrolls to the #fragment of the address.
function Browser:toFragment()
  local e = self:current()
  local name = e.url:match("#(.+)$")
  if not name then return end
  name = url.decode(name)
  local page, doc, goal = e.page, e.page.doc, nil
  page.graph:at(page:version(), function()
    doc:walk(function(id)
      local a = doc.tag[id] and doc.rawAttrs:get(id)
      if a and (a.id == name or (doc.tag[id] == "a" and a.name == name)) then goal = id return true end
    end)
  end)
  if not goal then return end
  page:frame(self.w, 0, 1e9)
  for _, h in ipairs(page.hits) do
    local id = h[1]
    while id and id ~= goal do id = doc.parent:get(id) end
    if id then e.scroll = h[3] return end
  end
end

---------------------------------------------------------------- images and form fields

local TEXTUAL = { text = true, search = true, url = true, email = true, tel = true, number = true }

function Browser:replacements(doc)
  doc.resources = doc.graph:input("resources")
  local KNOWN = { img = true, input = true, textarea = true }

  local size = doc.graph:derive("replaced", function(id)
    local a, tag = doc.attrs:get(id), doc.tag[id]
    if tag == "img" then
      local image = a["data-src"] and doc.resources:get(a["data-src"])
      local w, h = tonumber(a.width), tonumber(a.height)
      if image then
        if w then h = h or w * image.h / image.w
        elseif h then w = h * image.w / image.h
        else w, h = image.w, image.h end
      end
      return w and h and { w = w, h = h } or false
    end
    local s = doc.style:get(id)
    if a.type == "checkbox" or a.type == "radio" then return { w = 11, h = 11, fixed = true } end
    local asc, desc = draw.metrics(s)
    local cols = tonumber(a.size or a.cols) or (tag == "textarea" and 40 or 20)
    local rows = tag == "textarea" and tonumber(a.rows) or 1
    return { w = cols * s.fs * 0.5, h = math.ceil(asc + desc) * math.min(rows, 30), fixed = true }
  end, shallowEqual)

  local function paintOne(list, id, x, y, w, h, s)
    local a = doc.attrs:get(id)
    if doc.tag[id] == "img" then
      local image = doc.resources:get(a["data-src"] or "")
      if image then list:image(image, x, y, w, h) else list:rect(x, y, w, h, 0x8A94A620) end
      return
    end
    if a.type == "checkbox" or a.type == "radio" then
      if a.checked then list:rect(x - 1, y - 1, w + 2, h + 2, 0x2563EBFF, 2) end
      return
    end
    local asc, desc = draw.metrics(s)
    if doc.tag[id] == "input" then y = y + (h - asc - desc) / 2 end
    if self.focus == id then
      self.field:draw(list, x, y, w, asc + desc, s, true)
      return
    end
    local text, color = a.value or "", s.color
    if a.type == "password" then text = "passwords are not supported" end
    if a.type == "password" or text == "" then
      text, color = text ~= "" and text or a.placeholder or "", GRAY
    end
    if text ~= "" then
      list:clip(x, y, w, doc.tag[id] == "input" and asc + desc or h)
      list:text(text, s, x, y, w, asc + desc, color)
      list:unclip()
    end
  end

  return {
    size = function(id) return KNOWN[doc.tag[id]] and size:get(id) or nil end,
    paint = paintOne,
  }
end

function Browser:editable(id)
  local doc = self:page().doc
  local a = doc.rawAttrs:get(id)
  return (doc.tag[id] == "textarea" or (doc.tag[id] == "input" and TEXTUAL[a.type] ~= nil))
    and not a.disabled and not a.readonly
end

-- Submits the form that contains node id.
function Browser:submit(id)
  local e = self:current()
  local doc, form, pairsOut = e.page.doc, id, {}
  local data
  e.page.graph:at(e.page:version(), function()
    while form and doc.tag[form] ~= "form" do form = doc.parent:get(form) end
    if not form then return end
    local function add(name, value)
      pairsOut[#pairsOut + 1] = url.encode(name) .. "=" .. url.encode(value or "")
    end
    doc:walk(function(k)
      local tag = doc.tag[k]
      if tag ~= "input" and tag ~= "textarea" and tag ~= "button" then return end
      local a = doc.attrs:get(k)
      if not a.name or a.name == "" or a.disabled then return end
      if tag == "button" then
        if k == id then add(a.name, a.value) end
      elseif a.type == "checkbox" or a.type == "radio" then
        if a.checked then add(a.name, a.value or "on") end
      elseif a.type ~= "password" and a.type ~= "file" then
        add(a.name, a.value)
      end
    end, form)
    data = doc.attrs:get(form)
  end)
  if not form then return end
  local target = url.resolve(e.base, data.action or e.url):gsub("#.*$", "")
  if e.remote and not target:find("^https?:") then return end
  local body = table.concat(pairsOut, "&")
  if (data.method or ""):lower() == "post" then
    self:go(target, { post = body })
  else
    self:go(target:gsub("%?.*$", "") .. "?" .. body)
  end
end

-- A click on a page node; x is the position inside a field, if known.
function Browser:click(id, x)
  local page = self:page()
  local doc, control = page.doc, nil
  page.graph:at(page:version(), function()
    local up = id
    while up and not control do
      local tag = doc.tag[up]
      if tag == "input" or tag == "textarea" or tag == "button" then control = up end
      if tag == "a" then return end
      up = doc.parent:get(up)
    end
  end)
  if control and self:editable(control) then
    local value, s
    page.graph:at(page:version(), function()
      value, s = doc.attrs:get(control).value or "", doc.style:get(control)
    end)
    if self.focus ~= control then
      self.focus, self.field = control, Field.new(value, draw.measure)
    end
    if x then self.field:click(x - s.bl - s.pl, s) end
    return
  end
  self.focus = nil
  local handlers = #page:target(id) > 0
  local href = page:click(id)
  if href then self:follow(href) return end
  if not control or handlers then return end
  local a = doc.rawAttrs:get(control)
  if doc.tag[control] == "button" then
    if a.type ~= "button" and a.type ~= "reset" then self:submit(control) end
  elseif a.type == "checkbox" then
    page:act("checkbox", function()
      doc:setAttr(control, "checked", not doc.rawAttrs:get(control).checked and "" or nil)
    end)
  end
end

---------------------------------------------------------------- drawing

function Browser:buttons()
  local e = self:current()
  return {
    { x = 10, icon = "←", on = self.entries[self.index - 1] ~= nil, act = function() self:travelHistory(-1) end },
    { x = 44, icon = "→", on = self.entries[self.index + 1] ~= nil, act = function() self:travelHistory(1) end },
    { x = 78, icon = self.load and "✕" or "↻", on = self.load ~= nil or e ~= nil,
      act = function() if self.load then self:stop() else self:reload() end end },
    { x = 112, icon = "⌂", on = true, act = function() self:go("about:home") end },
  }
end
function Browser:addressBox() return 152, 9, math.max(40, self.w - 164), 30 end
function Browser:track() return 12, math.max(1, self.w - 24) end

function Browser:drawUI()
  local ui = self.ui
  ui:clear()
  ui:rect(0, 0, self.w, TOP, 0xE9EDF4FF)
  ui:rect(0, TOP - 1, self.w, 1, 0xC9D1DEFF)
  for _, b in ipairs(self:buttons()) do
    local s = b.on and ICON or ICON_OFF
    local w, asc, desc = draw.measure(b.icon, s), draw.metrics(s)
    ui:text(b.icon, s, b.x + (30 - w) / 2, 24 - (asc + desc) / 2, w, asc + desc)
  end

  local x, y, w, h = self:addressBox()
  local focused = self.focus == "address"
  ui:rect(x, y, w, h, 0xFFFFFFFF, 6)
  ui:border(x, y, w, h, focused and 0x2563EBFF or 0xB9C3D3FF, focused and 2 or 1, 6)
  local asc, desc = draw.metrics(ADDRESS)
  local ty = y + (h - asc - desc) / 2
  if self.address.text == "" and not focused then
    local hint = "Search or enter address"
    ui:text(hint, ADDRESS, x + 12, ty, draw.measure(hint, ADDRESS), asc + desc, GRAY)
  else
    self.address:draw(ui, x + 12, ty, w - 24, asc + desc, ADDRESS, focused)
  end
  if self.load then
    local part = (self.load.done + 0.3) / (self.load.total + 0.6)
    ui:rect(0, TOP - 3, self.w * math.min(1, part), 3, 0x2563EBFF)
  end

  local top = self.h - BAR
  ui:rect(0, top, self.w, BAR, 0x161A22FF)
  local page = self:page()
  if not page then return end
  local g, v = page.graph, page:version()
  local accent = page.view and 0xFFB020FF or 0x4C9AFFFF
  local tx, len = self:track()
  local span = g.now - g.oldest
  local pos = tx + len * (span == 0 and 1 or (v - g.oldest) / span)
  ui:rect(tx, top + 9, len, 4, 0x333B49FF, 2)
  ui:rect(tx, top + 9, pos - tx, 4, accent, 2)
  if span > 0 and span <= len / 6 then
    for t = g.oldest, g.now do
      ui:rect(tx + len * (t - g.oldest) / span - 1, top + 7, 2, 8, t <= v and accent or 0x5A6475FF)
    end
  end
  ui:rect(pos - 5, top + 6, 10, 10, 0xFFFFFFFF, 5)

  local function text(str, s, at, room)
    local a, d = draw.metrics(s)
    ui:clip(at, top, room, BAR)
    ui:text(str, s, at, top + 20, draw.measure(str, s), a + d)
    ui:unclip()
  end
  local label = ("Version %d of %d · %s"):format(v, g.now, g.log[v] or "")
  local lw = draw.measure(label, LABEL)
  text(label, LABEL, tx, len)
  local hint = self.message or self.hover
    or page.view and "the past  ·  Enter: continue from here  ·  End: back to now"
    or ("recomputed %d · %.1f ms"):format(g.computed, self.ms)
  hint = url.pretty(hint:match("^[^\n]*"))
  local room = len - lw - 30
  if room > 60 then
    local hw = math.min(room, draw.measure(hint, HINT))
    text(hint, HINT, tx + len - hw, hw)
  end
end

function Browser:scrollBy(d)
  local e = self:current()
  if e and e.page then
    e.scroll = math.max(0, math.min(math.max(0, e.page.height - self:viewH()), e.scroll + d))
  end
end

-- Prepares a frame; returns the background color and the display lists.
function Browser:frame()
  local e = self:current()
  local page, viewH = e and e.page, self:viewH()
  local lists, canvas = { self.ui }, 0xFFFFFFFF
  if page then
    local t0 = sys.clock()
    page:frame(self.w, e.scroll, viewH)
    local limit = math.max(0, page.height - viewH)
    if e.scroll > limit then
      e.scroll = limit
      page:frame(self.w, e.scroll, viewH)
    end
    self.ms = sys.clock() - t0
    page.list.oy = TOP
    lists, canvas = { page.list, self.ui }, page.canvas
  end
  self:drawUI()
  return canvas, lists
end

---------------------------------------------------------------- input

function Browser:focusAddress()
  self.focus = "address"
  self.address:selectAll()
end

function Browser:field_()
  if self.focus == "address" then return self.address end
  return self.focus and self.field
end

-- A field on the page has changed: store it in the document as a new version.
function Browser:typed()
  self.message = nil
  if self.focus == "address" then return end
  local page, id, text = self:page(), self.focus, self.field.text
  page:act("typing", function() page.doc:setAttr(id, "value", text) end)
end

function Browser:char(c)
  local f = self:field_()
  if not f then return end
  f:insert(c)
  self:typed()
end

-- mods: { shift, ctrl }
function Browser:key(name, mods)
  local f, page, e = self:field_(), self:page(), self:current()
  self.message = nil
  if name == "alt-left" then return self:travelHistory(-1) end
  if name == "alt-right" then return self:travelHistory(1) end
  if name == "f5" or (mods.ctrl and name == "r") then return self:reload() end
  if mods.ctrl and name == "l" then return self:focusAddress() end
  if name == "escape" then
    if self.focus == "address" and e then self:showAddress(e.url) end
    if not self.focus then self:stop() end
    self.focus = nil
    return
  end
  if f then
    if name == "enter" then
      if self.focus ~= "address" then return self:submit(self.focus) end
      local target = url.fromInput(self.address.text)
      if target then self:go(target) end
      return
    end
    local used, changed = f:key(name, mods.shift, mods.ctrl, system)
    if changed then self:typed() end
    if used then return end
  end
  if not page then return end
  if name == "left" then page:travel(page:version() - 1)
  elseif name == "right" then page:travel(page:version() + 1)
  elseif name == "home" then page:travel(0)
  elseif name == "end" then page:travel(math.huge)
  elseif name == "enter" then page:restore()
  elseif name == "up" then self:scrollBy(-60)
  elseif name == "down" then self:scrollBy(60)
  elseif name == "pageup" then self:scrollBy(-self:viewH() * 0.9)
  elseif name == "pagedown" then self:scrollBy(self:viewH() * 0.9) end
end

function Browser:seek(x)
  local page = self:page()
  if not page then return end
  local x0, len = self:track()
  local k = math.max(0, math.min(1, (x - x0) / len))
  local g = page.graph
  page:travel(math.floor(g.oldest + k * (g.now - g.oldest) + 0.5))
end

function Browser:down(x, y, shift)
  local page = self:page()
  self.message, self.pressed = nil, nil
  if y < TOP then
    local bx, _, bw = self:addressBox()
    if x >= bx and x < bx + bw then
      if self.focus == "address" then
        self.address:click(x - bx - 12, ADDRESS, shift)
        self.selecting = true
      else self:focusAddress() end
      return
    end
    self.focus = nil
    for _, b in ipairs(self:buttons()) do
      if x >= b.x and x < b.x + 32 and b.on then b.act() return end
    end
  elseif y >= self.h - BAR then
    self.focus, self.dragging = nil, true
    self:seek(x)
  elseif page then
    if self.focus == "address" then self.focus = nil end
    self.pressed = page:hit(x, y - TOP)
  end
end

function Browser:move(x, y)
  if self.dragging then self:seek(x) return true, true end
  if self.selecting then
    self.address:click(x - self:addressBox() - 12, ADDRESS, true)
    return true, false
  end
  local page, old = self:page(), self.hover
  if not page or y < TOP or y >= self.h - BAR then
    self.hover = nil
    return old ~= nil, y >= self.h - BAR or (y < TOP and x < 146)
  end
  local id = page:hit(x, y - TOP)
  local found, href = page:target(id)
  self.hover = href
  local hand = href ~= nil or #found > 0 or (id and page.doc.tag[id] == "button")
  return self.hover ~= old, hand and true or false
end

function Browser:up(x, y)
  local page, pressed = self:page(), self.pressed
  self.dragging, self.selecting, self.pressed = false, false, nil
  if not pressed or not page then return end
  if page:hit(x, y - TOP) ~= pressed then return end
  local left
  for _, h in ipairs(page.hits) do if h[1] == pressed then left = h[2] break end end
  self:click(pressed, left and x - left)
end

---------------------------------------------------------------- window

function Browser:run()
  local dirty, win, renderer = true, nil, nil
  local function render()
    local pw, ph = win:pixels()
    if pw == 0 or ph == 0 then dirty = false return end
    self.w, self.h = pw / win.scale, ph / win.scale
    dirty = not renderer.draw(self:frame())
  end
  local function mods() return { shift = win:pressed(0x10), ctrl = win:pressed(0x11) } end

  win = sys.window("4D Browser", self.w, self.h, {
    resize = render, paint = render,
    move = function(x, y)
      local redraw, hand = self:move(x, y)
      win.hand = hand
      if redraw then dirty = true end
    end,
    down = function(x, y) self:down(x, y, win:pressed(0x10)) dirty = true end,
    up = function(x, y) self:up(x, y) dirty = true end,
    wheel = function(d) self:scrollBy(-d * 100) dirty = true end,
    key = function(name) self:key(name, mods()) dirty = true end,
    char = function(c)
      if not win:pressed(0x11) or win:pressed(0x12) then self:char(c) dirty = true end
    end,
  })
  self.win, renderer = win, draw.forWindow(win)
  local e = self:current()
  if e and e.page then self:entered() end
  win:show()

  while win.alive do
    if self:tick() then dirty = true end
    local now, sleep, page = sys.clock(), 1000, self:page()
    for _, timer in ipairs(page and self.timers or {}) do
      if page.view or self.dragging then
        timer.next = now + timer.t.ms
      elseif now >= timer.next then
        timer.next = now + timer.t.ms
        if page:act("timer", timer.t.fn) then dirty = true end
      end
      sleep = math.min(sleep, math.max(1, timer.next - now))
    end
    if dirty then render() end
    if net.active() or self.load then sleep = math.min(sleep, 15) end
    win:wait(dirty and 1 or sleep)
  end
  self:close()
  if win.error then error(win.error, 0) end
end

function Browser:close()
  self:stop()
  net.close()
  system.cleanup()
end

-- Waits for the load to finish (for screenshots and tests).
function Browser:settle(ms)
  local limit = sys.clock() + (ms or 45000)
  repeat
    self:tick()
    if net.active() then system.sleep(5) end
  until not self.load or sys.clock() > limit
end

return { new = new }
