-- 4D Browser - a test browser built on the 4D Core engine
--   luajit browser/main.lua [address or search]
-- For checks, actions run one after another without a window:
--   luajit browser/main.lua address [--size 1100x760] --click "#id" --type "text"
--     --key enter --scroll 400 --at 2 --shot out.png --info

local base = (arg[0]:match("^(.*)[/\\][^/\\]*$") or ".") .. "/../"
package.path = base .. "?.lua;" .. package.path

require("platform.host").sys.utf8Console()
local system = require("browser.system")
local url = require("browser.url")

local arg = system.args(#arg)
local start, w, h, actions = nil, 1100, 760, {}
local i = 1
while arg[i] do
  local a = arg[i]
  if a == "--info" then
    actions[#actions + 1] = { a }
  elseif a:sub(1, 2) == "--" then
    i = i + 1
    local v = assert(arg[i], a .. " needs a value")
    if a == "--size" then
      w, h = v:match("^(%d+)x(%d+)$")
      w, h = assert(tonumber(w), "--size must look like 1100x760"), tonumber(h)
    else
      actions[#actions + 1] = { a, v }
    end
  else
    start = a
  end
  i = i + 1
end

-- A full path is needed so that links from a local page work from anywhere.
local home = base .. "browser/home.html"
if not home:find("^%a:") and home:sub(1, 1) ~= "/" then
  home = system.currentDir() .. "/" .. home
end

local browser = require("browser.browser").new(w, h, home)
local target = "about:home"
if start then
  local file = io.open(system.ansi(start), "rb")
  if file then -- a file on disk, possibly with a relative path
    file:close()
    if not start:find("^%a:") and start:sub(1, 1) ~= "/" then
      start = system.currentDir() .. "/" .. start
    end
    target = url.fromFile(start)
  else
    target = url.fromInput(start) or target
  end
end
browser:go(target)

if #actions == 0 then
  browser:run()
  return
end

local run = {
  ["--click"] = function(sel)
    local page, id = browser:page(), nil
    sel = assert(require("modules.css").selector(sel), "bad selector")
    page.doc:walk(function(k) if page.doc.matches(sel, k) then id = k return true end end)
    assert(id, "element not found")
    browser:click(id)
  end,
  ["--type"] = function(text) browser:char(text) end,
  ["--key"] = function(name) browser:key(name, {}) end,
  ["--scroll"] = function(d) browser:scrollBy(tonumber(d)) end,
  ["--at"] = function(v) browser:page():travel(tonumber(v)) end,
  ["--shot"] = function(path)
    require("platform.host").draw.shot(system.ansi(path), w, h, browser:frame())
  end,
  ["--info"] = function()
    local e, g = browser:current(), browser:page().graph
    print(("%s | %s | versions %d | cells %d | height %d | frame %.1f ms"):format(
      e.page.doc.title or "", e.url, g.now, #g.cells, e.page.height, browser.ms))
    if browser.message then print("message: " .. browser.message) end
  end,
}
local ok, err = xpcall(function()
  browser:settle()
  browser:frame()
  for _, a in ipairs(actions) do
    assert(run[a[1]], "unknown option " .. a[1])(a[2])
    browser:settle()
    browser:frame()
  end
end, debug.traceback)
browser:close()
if not ok then error(err, 0) end
