-- A one-line text field: text, caret, selection.
-- Positions are byte counts from the left, always on a UTF-8 character boundary.

local Field = {}
Field.__index = Field

-- measure(str, style) -> width
local function new(text, measure)
  return setmetatable({ text = text, caret = #text, anchor = #text, offset = 0,
    measure = measure }, Field)
end

local function isTail(s, i)
  local b = s:byte(i)
  return b and b >= 128 and b < 192
end
local function nextPos(s, i)
  i = math.min(#s, i + 1)
  while i < #s and isTail(s, i + 1) do i = i + 1 end
  return i
end
local function prevPos(s, i)
  i = math.max(0, i - 1)
  while i > 0 and isTail(s, i + 1) do i = i - 1 end
  return i
end

function Field:set(text)
  self.text, self.caret, self.anchor, self.offset = text, #text, #text, 0
end
function Field:selectAll() self.anchor, self.caret = 0, #self.text end

function Field:selection()
  return math.min(self.caret, self.anchor), math.max(self.caret, self.anchor)
end
function Field:selected()
  local a, b = self:selection()
  return self.text:sub(a + 1, b)
end

-- Inserts text in place of the selection.
function Field:insert(str)
  str = str:gsub("[%z\1-\31\127]+", " ")
  local a, b = self:selection()
  self.text = self.text:sub(1, a) .. str .. self.text:sub(b + 1)
  self.caret = a + #str
  self.anchor = self.caret
end

local function move(self, to, shift)
  self.caret = to
  if not shift then self.anchor = to end
end

-- Handles a key. Returns true if the key belongs to the field, and true as the
-- second value if the text has changed.
-- clipboard: { copy(text), paste() -> text }
function Field:key(name, shift, ctrl, clipboard)
  local a, b = self:selection()
  if name == "left" then
    move(self, (a ~= b and not shift) and a or ctrl and 0 or prevPos(self.text, self.caret), shift)
  elseif name == "right" then
    move(self, (a ~= b and not shift) and b or ctrl and #self.text or nextPos(self.text, self.caret), shift)
  elseif name == "home" then move(self, 0, shift)
  elseif name == "end" then move(self, #self.text, shift)
  elseif name == "backspace" or name == "delete" then
    if a == b then
      self.anchor = name == "delete" and nextPos(self.text, a) or prevPos(self.text, a)
      if self.anchor == self.caret then return true, false end
    end
    self:insert("")
    return true, true
  elseif name == "a" then self:selectAll()
  elseif name == "c" or name == "x" then
    if a == b then return true, false end
    clipboard.copy(self:selected())
    if name == "x" then self:insert("") return true, true end
  elseif name == "v" then
    local text = clipboard.paste()
    if text == "" then return true, false end
    self:insert(text)
    return true, true
  else
    return false, false
  end
  return true, false
end

-- Puts the caret at the point x from the left edge of the field.
function Field:click(x, style, shift)
  x = x + self.offset
  local i, left = 0, 0
  while i < #self.text do
    local j = nextPos(self.text, i)
    local right = self.measure(self.text:sub(1, j), style)
    if x < (left + right) / 2 then break end
    i, left = j, right
  end
  move(self, i, shift)
end

-- Draws the field in a rectangle; focused shows the caret and the selection.
function Field:draw(list, x, y, w, h, style, focused)
  local function at(i) return self.measure(self.text:sub(1, i), style) end
  local caret = at(self.caret)
  if focused then
    self.offset = math.max(caret - w + 2, math.min(self.offset, caret))
    self.offset = math.max(0, math.min(self.offset, math.max(0, at(#self.text) - w + 2)))
  else
    self.offset = 0
  end
  list:clip(x - 1, y, w + 2, h)
  local a, b = self:selection()
  if focused and a ~= b then
    local l, r = at(a), at(b)
    list:rect(x + l - self.offset, y, r - l, h, 0xB5D3FFFF)
  end
  list:text(self.text, style, x - self.offset, y, at(#self.text), h)
  if focused then list:rect(x + caret - self.offset, y, 1.5, h, style.color) end
  list:unclip()
end

return { new = new }
