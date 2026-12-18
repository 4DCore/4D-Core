-- Display list: flat FFI arrays (structure of arrays) instead of an object for
-- every rectangle. The drawing module just walks through them in order.

local ffi = require("ffi")

local M = {}
M.RECT, M.STROKE, M.TEXT, M.IMAGE, M.CLIP, M.UNCLIP = 1, 2, 3, 4, 5, 6

local List = {}
List.__index = List

local function allocate(self, cap)
  local old, n = self.kind and self, self.n
  local fields = { kind = "uint8_t[?]", x = "float[?]", y = "float[?]", w = "float[?]",
    h = "float[?]", radius = "float[?]", stroke = "float[?]", color = "double[?]" }
  for name, ctype in pairs(fields) do
    local arr = ffi.new(ctype, cap)
    if old then ffi.copy(arr, old[name], n * ffi.sizeof(arr) / cap) end
    self[name] = arr
  end
  self.cap = cap
end

function M.new()
  local self = setmetatable({ n = 0, str = {}, style = {} }, List)
  allocate(self, 256)
  return self
end

function List:clear() self.n = 0 end

local function add(self, kind, x, y, w, h, color)
  local i = self.n
  if i >= self.cap then allocate(self, self.cap * 2) end
  self.kind[i], self.x[i], self.y[i], self.w[i], self.h[i] = kind, x, y, w, h
  self.color[i], self.radius[i], self.stroke[i] = color, 0, 0
  self.n = i + 1
  return i
end

-- color: rgb * 256 + alpha, as in modules/css
function List:rect(x, y, w, h, color, radius)
  if color % 256 == 0 or w <= 0 or h <= 0 then return end
  local i = add(self, M.RECT, x, y, w, h, color)
  self.radius[i] = radius or 0
end

function List:border(x, y, w, h, color, thickness, radius)
  if color % 256 == 0 then return end
  local i = add(self, M.STROKE, x, y, w, h, color)
  self.radius[i], self.stroke[i] = radius or 0, thickness
end

function List:text(str, style, x, y, w, h, color)
  local i = add(self, M.TEXT, x, y, w, h, color or style.color)
  self.str[i], self.style[i] = str, style
end

-- image is a platform image (on Windows see M.image in platform/d2d).
function List:image(image, x, y, w, h)
  self.str[add(self, M.IMAGE, x, y, w, h, 255)] = image
end

-- Everything between clip and unclip is cut to the rectangle.
function List:clip(x, y, w, h) add(self, M.CLIP, x, y, w, h, 255) end
function List:unclip() add(self, M.UNCLIP, 0, 0, 0, 0, 255) end

-- Draws the visible part of the document. hits receives the boxes for the mouse.
function M.page(doc, list, hits, width, top, viewH)
  local style, layout = doc.style, doc.layout
  local bottom = top + viewH

  local function borders(s, x, y, w, h)
    if s.bt == 0 and s.br == 0 and s.bb == 0 and s.bl == 0 then return end
    if s.bt == s.br and s.bt == s.bb and s.bt == s.bl
      and s.bct == s.bcr and s.bct == s.bcb and s.bct == s.bcl then
      list:border(x, y, w, h, s.bct, s.bt, s.radius)
      return
    end
    list:rect(x, y, w, s.bt, s.bct)
    list:rect(x, y + h - s.bb, w, s.bb, s.bcb)
    list:rect(x, y, s.bl, h, s.bcl)
    list:rect(x + w - s.br, y, s.br, h, s.bcr)
  end

  local function visit(id, x, y, w, h, f, shift)
    if y > bottom or y + h < top then return end
    local sy = y - top
    if doc.tag[id] then
      local s = style:get(id)
      list:rect(x, sy, w, h, s.bg, s.radius)
      borders(s, x, sy, w, h)
      hits[#hits + 1] = { id, x, sy, w, h }
      if doc.replaced.size(id) then
        doc.replaced.paint(list, id, x + s.bl + s.pl, sy + s.bt + s.pt,
          w - s.bl - s.pl - s.br - s.pr, h - s.bt - s.pt - s.bb - s.pb, s)
        return
      end
    end
    f = f or layout:get(id, w)
    y, sy = y + (shift or 0), sy + (shift or 0)
    for _, r in ipairs(f.runs) do
      local rx, ry = x + r.x, sy + r.y
      if ry < viewH and ry + r.h > 0 then
        if r.bg then list:rect(rx, ry, r.w, r.h, r.bg) end
        list:text(r.str, r.s, rx, ry, r.w, r.h)
        hits[#hits + 1] = { r.id, rx, ry, r.w, r.h }
      end
    end
    for _, k in ipairs(f.kids) do visit(k.id, x + k.x, y + k.y, k.w, k.h, k.frag, k.shift) end
  end

  local height = doc.size:get(doc.root, width).h
  visit(doc.root, 0, 0, width, height)
  return height
end

-- The background of the whole page comes from body, then from html.
function M.canvas(doc)
  local color = 0xFFFFFFFF
  for _, name in ipairs({ "html", "body" }) do
    doc:walk(function(id)
      if doc.tag[id] == name then
        local bg = doc.style:get(id).bg
        if bg % 256 > 0 then color = bg end
        return true
      end
    end)
  end
  return color
end

return M
