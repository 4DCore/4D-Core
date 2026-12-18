-- A dependency graph in which time is part of the data.
--
-- * input  - source data (document nodes, page state);
-- * derive - computed values (style, sizes, layout).
--
-- A cell does not hold one value but a list of entries
--     { from, to, value, deps, vals }
-- where [from, to] is the range of versions in which the value is valid. The
-- range of a derived entry is the intersection of the ranges of all it has read.
-- So the past is not replayed, it is simply read. If some moment was never asked
-- for before, it is computed on demand.

local Graph = {}
Graph.__index = Graph

local INF = math.huge
local max, min = math.max, math.min

local function new()
  return setmetatable({
    now = 0,          -- the latest version
    view = nil,       -- the version being read (nil = now)
    frame = nil,      -- the entry being computed right now
    committing = false,
    ticked = false,
    cells = {},
    log = {},         -- log[version] = label of the change
    oldest = 1,
    epoch = 0,        -- frame number, used by garbage collection
    computed = 0, verified = 0, reused = 0,
  }, Graph)
end

-- Starts a new frame: resets the counters.
function Graph:beginFrame()
  self.epoch = self.epoch + 1
  self.computed, self.verified, self.reused = 0, 0, 0
end

-- Index of the last entry that started no later than version t (0 if none).
local function locate(entries, t)
  local lo, hi = 1, #entries
  if hi > 0 and entries[hi].from <= t then return hi end
  while lo <= hi do
    local mid = math.floor((lo + hi) / 2)
    if entries[mid].from <= t then lo = mid + 1 else hi = mid - 1 end
  end
  return hi
end

-- Closes the open entries of everything that depends on the cell.
local function invalidate(self, cell)
  local stack, top = { cell }, 1
  while top > 0 do
    local c = stack[top]
    stack[top] = nil
    top = top - 1
    local dependents = c.dependents
    if next(dependents) then
      c.dependents = {}
      for d in pairs(dependents) do
        local last = d.entries[#d.entries]
        if last and last.to == INF then
          last.to = self.now - 1
          top = top + 1
          stack[top] = d
        end
      end
    end
  end
end

-- Tells the entry being computed that it has read a cell.
local function track(self, cell, value, from, to)
  local f = self.frame
  if not f then return end
  if from > f.from then f.from = from end
  if to < f.to then f.to = to end
  if not f.seen[cell] then
    f.seen[cell] = true
    local n = f.n + 1
    f.n = n
    f.deps[n] = cell
    f.vals[n] = value
  end
end

local function newCell(self, family)
  local cell = { family = family, entries = {}, dependents = {} }
  self.cells[#self.cells + 1] = cell
  return cell
end

---------------------------------------------------------------- input

local Input = {}
Input.__index = Input

function Graph:input(name)
  return setmetatable({ graph = self, name = name, byKey = {} }, Input)
end

function Input:cell(key)
  local c = self.byKey[key]
  if not c then
    c = newCell(self.graph, self)
    c.isInput, c.key = true, key
    self.byKey[key] = c
  end
  return c
end

function Input:get(key)
  local g = self.graph
  local cell = self:cell(key)
  local entries = cell.entries
  local i = locate(entries, g.view or g.now)
  local e = entries[i]
  if e then
    track(g, cell, e.value, e.from, e.to)
    return e.value
  end
  local first = entries[1] -- there was no value yet
  track(g, cell, nil, 0, first and first.from - 1 or INF)
  return nil
end

function Input:set(key, value)
  local g = self.graph
  if g.frame then
    error("cannot change data inside a computation (" .. self.name .. ")", 2)
  end
  if not g.committing then
    return g:commit(self.name, function() self:set(key, value) end)
  end
  local cell = self:cell(key)
  local entries = cell.entries
  local last = entries[#entries]
  if last and rawequal(last.value, value) then return end
  if not last and value == nil then return end
  if not g.ticked then
    g.ticked = true
    g.now = g.now + 1
    g.log[g.now] = g.label
  end
  if last and last.from == g.now then
    last.value = value
  else
    if last then last.to = g.now - 1 end
    entries[#entries + 1] = { from = g.now, to = INF, value = value }
  end
  invalidate(g, cell)
end

-- All changes made inside fn become one new version.
-- If fn fails, the document stays as it was.
function Graph:commit(label, fn)
  if self.committing then return fn() end
  assert(not self.view, "cannot change the past: restore it first")
  self.committing, self.ticked, self.label = true, false, label
  local before = self.now
  local ok, err = xpcall(fn, debug.traceback)
  if not ok and self.ticked then
    for _, cell in ipairs(self.cells) do
      local entries = cell.entries
      local last = entries[#entries]
      if cell.isInput and last and last.from == self.now then
        entries[#entries] = nil
        if entries[#entries] then entries[#entries].to = INF end
      end
    end
    self.log[self.now] = nil
    self.now = before
  end
  self.committing = false
  if not ok then error(err, 0) end
  return self.now > before
end

-- Runs fn as if the current version were t.
function Graph:at(t, fn, ...)
  local saved = self.view
  t = max(self.oldest, min(t, self.now))
  self.view = t < self.now and t or nil
  local r = { pcall(fn, ...) }
  self.view = saved
  if not r[1] then error(r[2], 0) end
  return unpack(r, 2, table.maxn(r))
end

-- Returns the document to version t. This is a new version: no history is lost.
function Graph:restore(t)
  t = max(self.oldest, min(t, self.now))
  return self:commit("back to version " .. t, function()
    for _, cell in ipairs(self.cells) do
      if cell.isInput then
        local e = cell.entries[locate(cell.entries, t)]
        local old
        if e then old = e.value end
        cell.family:set(cell.key, old)
      end
    end
  end)
end

-- Forgets everything that ended before version t.
function Graph:trim(t)
  t = min(t, self.now)
  if t <= self.oldest then return end
  for _, cell in ipairs(self.cells) do
    local entries, kept = cell.entries, {}
    for i = 1, #entries do
      if entries[i].to >= t then kept[#kept + 1] = entries[i] end
    end
    -- The last closed entry is kept for a quick check.
    if #kept == 0 and #entries > 0 then kept[1] = entries[#entries] end
    cell.entries = kept
  end
  for v = self.oldest, t - 1 do self.log[v] = nil end
  self.oldest = t
end

-- Forgets the source data under this key (the node is gone for good).
function Input:drop(key)
  local cell = self.byKey[key]
  if cell then
    cell.dead = true
    self.byKey[key] = nil
  end
end

-- Drops computed values nobody needs any more: layout for an old window width,
-- styles of removed nodes. What was read in the last frames stays, together with
-- everything it depends on, including the stored history.
function Graph:collect()
  local stack, top, live = {}, 0, {}
  local function mark(cell)
    if not live[cell] then
      live[cell] = true
      top = top + 1
      stack[top] = cell
    end
  end
  for _, cell in ipairs(self.cells) do
    if not cell.dead and (cell.isInput or cell.used >= self.epoch - 1) then mark(cell) end
  end
  while top > 0 do
    local cell = stack[top]
    stack[top] = nil
    top = top - 1
    for _, e in ipairs(cell.entries) do
      for i = 1, e.n or 0 do mark(e.deps[i]) end
    end
  end

  local kept = {}
  for _, cell in ipairs(self.cells) do
    if live[cell] then
      kept[#kept + 1] = cell
      for d in pairs(cell.dependents) do
        if not live[d] then cell.dependents[d] = nil end
      end
    elseif not cell.isInput then
      local row = cell.family.byKey[cell.a]
      row[cell.k] = nil
      if next(row) == nil then cell.family.byKey[cell.a] = nil end
    end
  end
  self.cells = kept
end

---------------------------------------------------------------- derive

local Derived = {}
Derived.__index = Derived

-- fn(a, b) must depend only on its arguments and on the cells it reads.
-- equal(x, y): if the new value equals the old one, dependents are not recomputed.
function Graph:derive(name, fn, equal)
  return setmetatable({
    graph = self, name = name, fn = fn, equal = equal or rawequal, byKey = {},
  }, Derived)
end

local function register(cell, deps, n)
  for i = 1, n do deps[i].dependents[cell] = true end
end

local function read(self, cell)
  if cell.isInput then return cell.family:get(cell.key) end
  return cell.family:read(cell)
end

-- Inserts an entry at i+1, trimming it to fit between its neighbours.
local function place(entries, i, e, equal)
  local prev, nxt = entries[i], entries[i + 1]
  if prev and e.from <= prev.to then e.from = prev.to + 1 end
  if nxt and e.to >= nxt.from then e.to = nxt.from - 1 end
  if prev and equal(prev.value, e.value) then
    e.value = prev.value
    if prev.to + 1 == e.from then
      prev.to, prev.deps, prev.vals, prev.n = e.to, e.deps, e.vals, e.n
      return prev
    end
  elseif nxt and equal(nxt.value, e.value) then
    e.value = nxt.value
  end
  table.insert(entries, i + 1, e)
  return e
end

local function runTracked(self, cell, body)
  if cell.busy then
    error("circular dependency: " .. cell.family.name, 0)
  end
  local frame = { from = 0, to = INF, n = 0, deps = {}, vals = {}, seen = {} }
  local saved = self.frame
  self.frame, cell.busy = frame, true
  local ok, value = pcall(body, cell, frame)
  self.frame, cell.busy = saved, false
  if not ok then error(value, 0) end
  return value, frame
end

local function compute(cell)
  return cell.family.fn(cell.a, cell.b)
end

-- Reads the previous dependencies again; true if none of them changed.
local function unchanged(cell, frame)
  local e = cell.entries[#cell.entries]
  for i = 1, e.n do
    if not rawequal(read(frame.graph, e.deps[i]), e.vals[i]) then return false end
  end
  return true
end

function Derived:read(cell)
  local g = self.graph
  if g.committing then
    error("cannot read a computed value (" .. self.name .. ") inside a change", 0)
  end
  cell.used = g.epoch
  local t = g.view or g.now
  local entries = cell.entries
  local i = locate(entries, t)
  local e = entries[i]

  if e and t <= e.to then
    g.reused = g.reused + 1
    track(g, cell, e.value, e.from, e.to)
    return e.value
  end

  local value, frame
  if e and i == #entries then
    local same
    same, frame = runTracked(g, cell, function(c, f)
      f.graph = g
      return unchanged(c, f)
    end)
    if same then
      g.verified = g.verified + 1
      value = e.value
    else
      frame = nil
    end
  end
  if not frame then
    value, frame = runTracked(g, cell, compute)
    g.computed = g.computed + 1
  end

  e = place(entries, i, {
    from = frame.from, to = frame.to, value = value,
    deps = frame.deps, vals = frame.vals, n = frame.n,
  }, self.equal)
  if e.to == INF then register(cell, frame.deps, frame.n) end
  track(g, cell, e.value, e.from, e.to)
  return e.value
end

function Derived:get(a, b)
  local row = self.byKey[a]
  if not row then row = {} self.byKey[a] = row end
  local k = b == nil and 0 or b
  local cell = row[k]
  if not cell then
    cell = newCell(self.graph, self)
    cell.a, cell.b, cell.k = a, b, k
    row[k] = cell
  end
  return self:read(cell)
end

return { new = new }
