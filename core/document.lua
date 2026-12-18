-- The document: the source data of a page, stored in the graph.
-- A node is just a number. Its properties live in graph cells,
-- so every property has its full history.

local Graph = require("core.graph")

local Document = {}
Document.__index = Document

local function shallowEqual(a, b)
  if rawequal(a, b) then return true end
  if type(a) ~= "table" or type(b) ~= "table" then return false end
  for k, v in pairs(a) do if b[k] ~= v then return false end end
  for k in pairs(b) do if a[k] == nil then return false end end
  return true
end

local NONE = {}

-- tree is the result of modules/html.parse
local function new(tree)
  local g = Graph.new()
  local self = setmetatable({
    graph = g,
    tag = {},                       -- tag[id]; nil for text nodes. Never changes.
    count = 0,
    root = 1,
    parent = g:input("parent"),
    children = g:input("children"), -- immutable lists of node numbers
    rawText = g:input("text"),
    rawAttrs = g:input("attrs"),
    binding = g:input("binding"),   -- { text = fn } or { class = fn, ... }
    state = g:input("state"),       -- state of the page scripts
    scripts = {}, title = nil,
  }, Document)

  self.text = g:derive("text", function(id)
    local bound = self.binding:get(id)
    if bound then return tostring(bound.text()) end
    return self.rawText:get(id) or ""
  end)

  self.attrs = g:derive("attrs", function(id)
    local raw, bound = self.rawAttrs:get(id) or NONE, self.binding:get(id)
    if not bound then return raw end
    local out = {}
    for k, v in pairs(raw) do out[k] = v end
    for k, fn in pairs(bound) do
      local v = fn()
      out[k] = v and tostring(v) or nil
    end
    return out
  end, shallowEqual)

  local styles = {}
  g:commit("load", function()
    self.root = self:create(tree, nil)
    for id = 1, self.count do
      local tag = self.tag[id]
      local kid = tag and self.children:get(id)[1]
      if tag == "style" then
        styles[#styles + 1] = kid
      elseif tag == "script" and kid then
        self.scripts[#self.scripts + 1] = self.rawText:get(kid)
      elseif tag == "title" and kid and not self.title then
        self.title = self.rawText:get(kid)
      end
    end
  end)
  self.styleTexts = styles
  return self
end

-- Creates a node with its subtree and returns its number (inside a commit).
function Document:create(node, parent)
  self.count = self.count + 1
  local id = self.count
  self.parent:set(id, parent)
  if node.text then
    self.rawText:set(id, node.text)
    return id
  end
  self.tag[id] = node.tag
  self.rawAttrs:set(id, node.attrs or NONE)
  local kids = {}
  for i, child in ipairs(node.children or NONE) do kids[i] = self:create(child, id) end
  self.children:set(id, kids)
  return id
end

function Document:append(parent, node)
  local id = self:create(node, parent)
  local kids = { unpack(self.children:get(parent)) }
  kids[#kids + 1] = id
  self.children:set(parent, kids)
  return id
end

function Document:remove(id)
  local parent = self.parent:get(id)
  if not parent then return end
  local kids = {}
  for _, k in ipairs(self.children:get(parent)) do
    if k ~= id then kids[#kids + 1] = k end
  end
  self.children:set(parent, kids)
  self.parent:set(id, nil)
end

-- Frees nodes that are in none of the stored versions. A removed node can only
-- come back by travelling in time, and that is no longer possible for them.
function Document:purge()
  local dead = {}
  for id, cell in pairs(self.parent.byKey) do
    local first = cell.entries[1]
    if id ~= self.root and first and first.value == nil and #cell.entries == 1 then
      dead[#dead + 1] = id
    end
  end
  local function free(id)
    for _, k in ipairs(self.tag[id] and self.children:get(id) or NONE) do free(k) end
    self.tag[id] = nil
    for _, family in ipairs({ self.parent, self.children, self.rawText,
      self.rawAttrs, self.binding }) do family:drop(id) end
  end
  for _, id in ipairs(dead) do free(id) end
end

function Document:setAttr(id, name, value)
  local old = self.rawAttrs:get(id)
  if old[name] == value then return end
  local out = {}
  for k, v in pairs(old) do out[k] = v end
  out[name] = value
  self.rawAttrs:set(id, out)
end

-- Replaces the content of an element with a single text node and returns it.
function Document:textNode(id)
  local kids = self.children:get(id)
  if #kids == 1 and not self.tag[kids[1]] then return kids[1] end
  local node = self:create({ text = "" }, id)
  self.children:set(id, { node })
  return node
end

function Document:setText(id, value)
  local node = self:textNode(id)
  self.binding:set(node, nil)
  self.rawText:set(node, tostring(value))
end

function Document:getText(id)
  if not self.tag[id] then return self.rawText:get(id) or "" end
  local out = {}
  for _, k in ipairs(self.children:get(id)) do out[#out + 1] = self:getText(k) end
  return table.concat(out)
end

-- what: "text" or an attribute name. fn becomes part of the graph.
function Document:bind(id, what, fn)
  if what == "text" then
    self.binding:set(self:textNode(id), { text = fn })
    return
  end
  local out = {}
  for k, v in pairs(self.binding:get(id) or NONE) do out[k] = v end
  out[what] = fn
  self.binding:set(id, out)
end

-- Walks the tree from the top; fn(id) == true stops the walk.
function Document:walk(fn, id)
  id = id or self.root
  if fn(id) then return true end
  if self.tag[id] then
    for _, k in ipairs(self.children:get(id)) do
      if self:walk(fn, k) then return true end
    end
  end
end

return { new = new, shallowEqual = shallowEqual }
