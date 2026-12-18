-- A page: wires the modules around a document and responds to actions.

local Document = require("core.document")

local Page = {}
Page.__index = Page

-- Any module can be replaced: Page.open(src, text, { layout = my_layout }).
--   html.document(source) -> tree
--   style.install(doc)          creates doc.style, doc.matches, doc.matchesRaw
--   layout.install(doc, text)   creates doc.layout and doc.size
--   paint.new(), paint.page(...), paint.canvas(doc)
--   script.install(doc, log) -> { timers, find, run, wrap }
local MODULES = { "html", "style", "layout", "paint", "script" }

-- text is the font measurer (see modules/layout).
-- options: module replacements, and also
--   log  - receives messages from the page
--   replaced(doc) -> { size, paint } - images, input fields and anything else
--     the core cannot draw by itself.
--     size(id) -> nil or { w, h, fixed }; fixed means: do not keep proportions.
--       It reads data through the graph, so an arriving image updates the layout.
--     paint(list, id, x, y, w, h, style) draws the content inside the box.
--   keep - how many latest versions to remember
local function open(source, text, options)
  options = options or {}
  local use = {}
  for _, name in ipairs(MODULES) do use[name] = options[name] or require("modules." .. name) end
  local doc = Document.new(use.html.document(source))
  use.style.install(doc)
  doc.replaced = options.replaced and options.replaced(doc)
    or { size = function() end, paint = function() end }
  use.layout.install(doc, text)
  local self = setmetatable({
    doc = doc, graph = doc.graph, view = nil, -- view: a version in the past, or nil
    paint = use.paint, keep = options.keep or 2000, limit = 20000,
    list = use.paint.new(), hits = {}, height = 0, canvas = 0xFFFFFFFF,
  }, Page)
  self.script = use.script.install(doc, options.log or print)
  return self
end

function Page:version() return self.view or self.graph.now end

function Page:travel(t)
  local g = self.graph
  t = math.max(g.oldest, math.min(t, g.now))
  self.view = t < g.now and t or nil
end

-- Prepares the display list for a window of width x viewH scrolled down to top.
function Page:frame(width, top, viewH)
  self.graph:beginFrame()
  self.list:clear()
  self.hits = {}
  self.graph:at(self:version(), function()
    self.canvas = self.paint.canvas(self.doc)
    self.height = self.paint.page(self.doc, self.list, self.hits, width, top, viewH)
  end)
  -- Collect garbage once there are twice as many cells as after the last time.
  if #self.graph.cells > self.limit then
    self.graph:collect()
    self.limit = math.max(20000, #self.graph.cells * 2)
  end
  return self.list
end

function Page:hit(x, y)
  for i = #self.hits, 1, -1 do
    local h = self.hits[i]
    if x >= h[2] and y >= h[3] and x < h[2] + h[4] and y < h[3] + h[5] then return h[1] end
  end
end

-- What a click on the node would do: its handlers and the link address.
function Page:target(id)
  if not id then return {}, nil end
  local found, href
  self.graph:at(self:version(), function()
    found = self.script.find(id)
    local up = id
    while up and not href do
      if self.doc.tag[up] == "a" then href = self.doc.attrs:get(up).href end
      up = self.doc.parent:get(up)
    end
  end)
  return found, href
end

-- A change made in the past first returns the page to that moment and then
-- acts. Together this is one new version.
function Page:act(label, fn, ...)
  local view = self.view
  self.view = nil
  local before = self.graph.now
  local ok = self.script.run(label, function(...)
    if view then self.graph:restore(view) end
    fn(...)
  end, ...)
  if not ok then self.view = view end
  if self.graph.now - self.graph.oldest > self.keep * 1.25 then
    self.graph:trim(self.graph.now - self.keep)
    self.doc:purge()
    self.graph:collect()
  end
  return self.graph.now > before
end

-- A click; returns the address if a link was clicked.
function Page:click(id)
  local found, href = self:target(id)
  if #found > 0 then
    self:act("click " .. found[1].h.name, function()
      for _, f in ipairs(found) do f.h.fn(self.script.wrap(f.id)) end
    end)
  end
  return href
end

function Page:restore()
  if self.view then self:act("back to version " .. self.view, function() end) end
end

-- Clicks the first element that matches the selector (for tests and screenshots).
function Page:clickSelector(text)
  local sel = assert(require("modules.css").selector(text), "bad selector")
  local found
  self.graph:at(self:version(), function()
    self.doc:walk(function(id)
      if self.doc.matches(sel, id) then found = id return true end
    end)
  end)
  assert(found, "not found: " .. text)
  return self:click(found)
end

return { open = open }
