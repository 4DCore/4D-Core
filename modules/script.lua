-- Page scripts in Lua instead of JavaScript: <script> ... </script>
--
--   state.count = 0                         state that has history
--   on("click", "#plus", function(el) end)  one event = one new version
--   bind("#n", function() return state.count end)          live text
--   bind("#box", "class", function() return ... end)       live attribute
--   every(1000, function() end)             timer
--   get(sel), all(sel)                      find elements
--
-- A script that runs longer than LIMIT seconds in a row is stopped.
-- This is NOT a complete security boundary: memory is not limited.
-- Open only pages you trust.

local css = require("modules.css")
local html = require("modules.html")

local LIMIT = 2

-- Runs page code under supervision. The instruction counter works only in the
-- interpreter, so JIT is switched off for page scripts (see install).
local function guarded(fn, ...)
  local deadline = os.clock() + LIMIT
  local function check()
    if os.clock() < deadline then return end
    -- From now on interrupt every instruction of the page, so that its own
    -- pcall cannot hide the stop. Engine code is left alone.
    debug.sethook(check, "", 1)
    if debug.getinfo(2, "S").source:find("^=script") then
      error("the script ran longer than " .. LIMIT .. " s and was stopped", 0)
    end
  end
  debug.sethook(check, "", 10000)
  local r = { pcall(fn, ...) }
  debug.sethook()
  return unpack(r, 1, table.maxn(r))
end

local function copy(t)
  local out = {}
  for k, v in pairs(t) do out[k] = v end
  return out
end

local function install(doc, log)
  local g = doc.graph
  local handlers, timers = {}, {}

  local function selector(s)
    local sel = type(s) == "string" and css.selector(s)
    if not sel then error("bad selector: " .. tostring(s), 3) end
    return sel
  end

  ---------------------------------------------------------------- elements

  local methods, owners = {}, setmetatable({}, { __mode = "k" })
  local ids = setmetatable({}, {
    __index = function(_, el)
      local id = owners[el]
      if not id then error("this is not a page element", 3) end
      if not doc.tag[id] then error("the element was removed long ago", 3) end
      return id
    end,
  })
  local meta = {
    __index = function(el, k)
      if k == "text" then return doc:getText(ids[el]) end
      if k == "tag" then return doc.tag[ids[el]] end
      return methods[k]
    end,
    __newindex = function(el, k, v)
      if k ~= "text" then error("an element has no field " .. tostring(k), 2) end
      doc:setText(ids[el], v)
    end,
    __eq = function(a, b) return owners[a] == owners[b] end,
    __metatable = false,
  }
  local function wrap(id)
    local el = {}
    owners[el] = id
    return setmetatable(el, meta)
  end

  function methods.attr(el, name, ...)
    if select("#", ...) == 0 then return doc.rawAttrs:get(ids[el])[name] end
    local v = ...
    doc:setAttr(ids[el], name, v ~= nil and tostring(v) or nil)
  end
  function methods.hasClass(el, name)
    for c in (doc.rawAttrs:get(ids[el]).class or ""):gmatch("%S+") do
      if c == name then return true end
    end
    return false
  end
  function methods.toggleClass(el, name, on)
    if on == nil then on = not el:hasClass(name) end
    local out = {}
    for c in (doc.rawAttrs:get(ids[el]).class or ""):gmatch("%S+") do
      if c ~= name then out[#out + 1] = c end
    end
    if on then out[#out + 1] = name end
    doc:setAttr(ids[el], "class", table.concat(out, " "))
  end
  function methods.append(el, source)
    for _, node in ipairs(html.parse(source).children) do doc:append(ids[el], node) end
  end
  function methods.remove(el) doc:remove(ids[el]) end

  ---------------------------------------------------------------- environment

  local env = {
    math = copy(math), table = copy(table), string = copy(string),
    tostring = tostring, tonumber = tonumber, type = type, select = select,
    pairs = pairs, ipairs = ipairs, next = next, unpack = unpack,
    error = error, assert = assert, pcall = pcall,
  }
  env.string.dump = nil

  env.state = setmetatable({}, {
    __index = function(_, k) return doc.state:get(k) end,
    __newindex = function(_, k, v)
      local t = type(v)
      if t ~= "number" and t ~= "string" and t ~= "boolean" and t ~= "nil" then
        -- Changing a table from the inside would bypass the history.
        error("state can hold only numbers, strings and true/false", 2)
      end
      doc.state:set(k, v)
    end,
    __metatable = false,
  })

  function env.print(...)
    local out = {}
    for i = 1, select("#", ...) do out[i] = tostring((select(i, ...))) end
    log(table.concat(out, "\t"))
  end

  function env.get(s)
    local sel, found = selector(s), nil
    doc:walk(function(id)
      if doc.matchesRaw(sel, id) then found = id return true end
    end)
    return found and wrap(found) or nil
  end

  function env.all(s)
    local sel, out = selector(s), {}
    doc:walk(function(id)
      if doc.matchesRaw(sel, id) then out[#out + 1] = wrap(id) end
    end)
    return out
  end

  function env.on(event, s, fn)
    if event ~= "click" then error("unsupported event: " .. tostring(event), 2) end
    assert(type(fn) == "function", "on: a function is needed")
    handlers[#handlers + 1] = { sel = selector(s), name = s, fn = fn }
  end

  function env.every(ms, fn)
    assert(type(fn) == "function", "every: a function is needed")
    timers[#timers + 1] = { ms = math.max(10, tonumber(ms) or 1000), fn = fn }
  end

  function env.bind(s, what, fn)
    if type(what) == "function" then what, fn = "text", what end
    assert(type(fn) == "function", "bind: a function is needed")
    local list = env.all(s)
    if #list == 0 then error("bind: not found: " .. s, 2) end
    for _, el in ipairs(list) do
      doc:bind(ids[el], what, function()
        local ok, v = guarded(fn)
        if ok then return v end
        return "[error: " .. tostring(v) .. "]"
      end)
    end
  end

  -- Runs fn as one change; an error rolls all of it back.
  local function run(label, fn, ...)
    local args, n = { ... }, select("#", ...)
    local ok, err = pcall(g.commit, g, label, function()
      local done, why = guarded(fn, unpack(args, 1, n))
      if not done then error(why, 0) end
    end)
    if not ok then log("error (" .. label .. "): " .. tostring(err)) end
    return ok
  end

  for i, source in ipairs(doc.scripts) do
    local fn, err = load(source, "=script" .. i, "t", env)
    if fn then
      jit.off(fn, true) -- together with all nested functions
      run("script", fn)
    else 
      log("error: " .. err)
    end
  end

  return {
    timers = timers,
    -- Handlers for node id and its ancestors: a list of { el, handler }.
    find = function(id)
      local out = {}
      while id do
        if doc.tag[id] then
          for _, h in ipairs(handlers) do
            if doc.matches(h.sel, id) then out[#out + 1] = { id = id, h = h } end
          end
        end
        id = doc.parent:get(id)
      end
      return out
    end,
    run = run, wrap = wrap,
  }
end

return { install = install }
