-- Layout. layout(id, w) returns a fragment in its own coordinates (from the top
-- left corner of the box), so moving a block does not invalidate anything:
--   { h, base, kids = { {id, x, y, w, h} }, runs = { {id, str, s, x, y, w, h} } }
-- A child may carry its own frag (a table lays out its rows itself) and shift,
-- which moves the content down (vertical-align in cells).
-- A parent reads only size(id, w). If the height of a child did not change,
-- the recomputation ends there.

local shallowEqual = require("core.document").shallowEqual
local max, min = math.max, math.min

local SPACE_RUN = "[^ \t\n\r\f]+" -- a word: anything but spaces
local NOT_BLANK = "[^ \t\n\r\f]"

-- text: { measure(str, style) -> width, metrics(style) -> ascent, descent }
local function install(doc, text)
  local g = doc.graph
  local style = doc.style
  local replaced = doc.replaced.size
  local layout, size, intrinsic

  local function hext(s) return s.pl + s.pr + s.bl + s.br end
  local function vext(s) return s.pt + s.pb + s.bt + s.bb end
  local function auto0(m) return m == "auto" and 0 or m end

  local function clampWidth(s, w, cw)
    local ext = s.border and 0 or hext(s)
    local hi = s.maxw or (s.maxwPct and cw and s.maxwPct * cw)
    local lo = s.minw or (s.minwPct and cw and s.minwPct * cw)
    if hi then w = min(w, hi + ext) end
    if lo then w = max(w, lo + ext) end
    return max(w, hext(s))
  end

  -- Explicit width of the box, or nil.
  local function fixedWidth(s, cw)
    local w = s.width or (s.widthPct and cw and s.widthPct * cw)
    if not w then return nil end
    return s.border and w or w + hext(s)
  end

  local function shrinkWidth(id, s, cw)
    local w = fixedWidth(s, cw)
    if not w then
      local i = intrinsic:get(id)
      w = max(i.min, min(i.max, cw))
    elseif s.display == "table" then
      w = max(w, intrinsic:get(id).min)
    end
    return clampWidth(s, w, cw)
  end

  -- Top and bottom of a line relative to the baseline, including line-height.
  local function leading(s)
    local asc, desc = text.metrics(s)
    local h = s.lhk == 0 and asc + desc or s.lhk > 0 and s.lhk * s.fs or -s.lhk
    local a = asc + (h - asc - desc) / 2
    return a, h - a, asc, desc
  end

  local function isBlank(id)
    return not doc.tag[id] and not style:get(id).pre and not doc.text:get(id):find(NOT_BLANK)
  end

  local function isInline(id)
    if not doc.tag[id] then return true end
    local d = style:get(id).display
    return d == "inline" or d == "inline-block"
  end

  ---------------------------------------------------------------- lines

  -- Turns inline content into a flat list of words and boxes.
  local function collect(ids)
    local items, space = {}, nil -- space: style of the pending space

    local function push(item)
      item.sp = space and text.measure(" ", space) or 0
      space = nil
      items[#items + 1] = item
    end
    local function words(id, str, s, bg)
      if s.pre then
        str = str:gsub("\t", "    ")
        local first = true
        for line in (str .. "\n"):gmatch("([^\n]*)\n") do
          if not first then items[#items + 1] = { br = true, s = s, sp = 0 } end
          first = false
          if line ~= "" then
            push({ id = id, str = line, s = s, bg = bg, w = text.measure(line, s) })
          end
        end
        return
      end
      local i = 1
      while i <= #str do
        local a, b = str:find(SPACE_RUN, i)
        if not a then space = space or s break end
        if a > i then space = space or s end
        local word = str:sub(a, b)
        push({ id = id, str = word, s = s, bg = bg, w = text.measure(word, s) })
        i = b + 1
      end
    end
    local function visit(id, bg)
      local s = style:get(id)
      local tag = doc.tag[id]
      if not tag then words(id, doc.text:get(id), s, bg) return end
      if s.display == "none" then return end
      if tag == "br" then
        space = nil
        items[#items + 1] = { br = true, s = s, sp = 0 }
      elseif replaced(id) then
        push({ id = id, atomic = true, s = s })
      elseif tag == "img" then
        local alt = doc.attrs:get(id).alt
        if alt and alt ~= "" then words(id, "[" .. alt .. "]", s, bg) end
      elseif s.display == "inline" then
        if s.bg % 256 > 0 then bg = s.bg end
        for _, k in ipairs(doc.children:get(id)) do visit(k, bg) end
      else
        push({ id = id, atomic = true, s = s })
      end
    end
    for _, id in ipairs(ids) do visit(id, nil) end
    return items
  end

  -- Breaks words into lines; returns the new y.
  local function flowLines(out, ids, s, x0, y, inner)
    local items = collect(ids)
    if #items == 0 then return y end

    for _, it in ipairs(items) do
      if it.atomic then
        local m = auto0(it.s.ml) + auto0(it.s.mr)
        it.bw = shrinkWidth(it.id, it.s, max(0, inner - m))
        it.w = it.bw + m
      end
    end
    -- gw: width including whatever is glued to it ("word" + ",").
    for i = #items, 1, -1 do
      local it, nxt = items[i], items[i + 1]
      it.glue = it.w and not it.atomic and nxt and nxt.w and nxt.sp == 0 and not nxt.atomic
      it.gw = (it.w or 0) + (it.glue and nxt.gw or 0)
    end

    local strutA, strutD = leading(s)
    local line, lineW = {}, 0

    local function flush()
      local A, D = strutA, strutD
      for _, it in ipairs(line) do
        if it.atomic then
          local box = size:get(it.id, it.bw)
          local mt, mb = auto0(it.s.mt), auto0(it.s.mb)
          it.boxH = box.h
          it.a = mt + (box.base or box.h)
          A, D = max(A, it.a), max(D, box.h + mt + mb - it.a)
        else
          local a, d
          a, d, it.asc, it.desc = leading(it.s)
          A, D = max(A, a), max(D, d)
        end
      end
      local x = x0
      if s.align == "center" then x = x + max(0, (inner - lineW) / 2)
      elseif s.align == "right" then x = x + max(0, inner - lineW) end

      local run, parts
      local function close()
        if run then run.str = table.concat(parts) run = nil end
      end
      for i, it in ipairs(line) do
        local sp = i > 1 and it.sp or 0
        if it.atomic then
          close()
          out.kids[#out.kids + 1] = { id = it.id, x = x + sp + auto0(it.s.ml),
            y = y + A - it.a + auto0(it.s.mt), w = it.bw, h = it.boxH }
        elseif run and run.id == it.id then
          if sp > 0 then parts[#parts + 1] = " " end
          parts[#parts + 1] = it.str
          run.w = run.w + sp + it.w
        else
          close()
          run = { id = it.id, s = it.s, bg = it.bg, x = x + sp, y = y + A - it.asc,
            w = it.w, h = it.asc + it.desc }
          parts = { it.str }
          out.runs[#out.runs + 1] = run
        end
        x = x + sp + it.w
      end
      close()
      out.base = y + A
      y = y + A + D
      line, lineW = {}, 0
    end

    for i, it in ipairs(items) do
      if it.br then
        flush()
      else
        local glued = i > 1 and items[i - 1].glue
        if #line > 0 and not glued and lineW + it.sp + it.gw > inner + 0.01 then flush() end
        lineW = lineW + (#line > 0 and it.sp or 0) + it.w
        line[#line + 1] = it
      end
    end
    if #line > 0 then flush() end
    return y
  end

  ---------------------------------------------------------------- blocks

  local function flowBlocks(out, ids, s, x0, y0, inner)
    local y, pending, run = y0, 0, {}

    local function flush()
      if #run == 0 then return end
      local y2 = flowLines(out, run, s, x0, y + pending, inner)
      if y2 > y + pending then y, pending = y2, 0 end
      run = {}
    end
    for _, id in ipairs(ids) do
      if isInline(id) then
        run[#run + 1] = id
      else
        local cs = style:get(id)
        if cs.display ~= "none" then
          flush()
          local ml, mr = auto0(cs.ml), auto0(cs.mr)
          local w = (replaced(id) or cs.display == "table") and shrinkWidth(id, cs, inner - ml - mr)
            or clampWidth(cs, fixedWidth(cs, inner) or inner - ml - mr, inner)
          local x, free = x0 + ml, max(0, inner - w - ml - mr)
          if cs.ml == "auto" then x = x + (cs.mr == "auto" and free / 2 or free) end
          -- Adjacent vertical margins collapse into the larger one.
          y = y + max(pending, auto0(cs.mt))
          local h = size:get(id, w).h
          out.kids[#out.kids + 1] = { id = id, x = x, y = y, w = w, h = h }
          y, pending = y + h, auto0(cs.mb)
        end
      end
    end
    flush()
    return y + pending
  end

  ---------------------------------------------------------------- flex

  local function flexItems(ids)
    local items = {}
    for _, id in ipairs(ids) do
      local cs = style:get(id)
      if cs.display ~= "none" and not isBlank(id) then
        items[#items + 1] = { id = id, s = cs,
          mw = auto0(cs.ml) + auto0(cs.mr), mh = auto0(cs.mt) + auto0(cs.mb) }
      end
    end
    return items
  end

  -- Offset before the first item and extra gap between items for justify-content.
  local function justify(kind, free, n)
    if free <= 0 then return 0, 0 end
    if kind == "center" then return free / 2, 0 end
    if kind == "flex-end" or kind == "end" then return free, 0 end
    if kind == "space-between" and n > 1 then return 0, free / (n - 1) end
    if kind == "space-around" then return free / n / 2, free / n end
    if kind == "space-evenly" then return free / (n + 1), free / (n + 1) end
    return 0, 0
  end

  -- Shares the free (or missing) space between the items of a line.
  local function resolveFlex(line, inner, gaps)
    local used = gaps
    for _, it in ipairs(line) do used = used + it.base + it.mw end
    local growing = used <= inner
    local function weightOf(it)
      return growing and it.s.grow or it.s.shrink * it.base
    end
    for _ = 1, #line do
      local free, weight = inner - gaps, 0
      for _, it in ipairs(line) do
        free = free - it.mw - (it.w or it.base)
        if not it.w then weight = weight + weightOf(it) end
      end
      if weight == 0 or math.abs(free) < 0.01 then break end
      local clamped = false
      for _, it in ipairs(line) do
        if not it.w then
          local want = it.base + free * weightOf(it) / weight
          local got = clampWidth(it.s, want, inner)
          if not growing then got = max(got, min(it.base, it.min)) end
          it.try = got
          if math.abs(got - want) > 0.01 then it.w, clamped = got, true end
        end
      end
      if not clamped then
        for _, it in ipairs(line) do it.w = it.w or it.try end
        break
      end
    end
    for _, it in ipairs(line) do it.w = it.w or it.base end
  end

  local function flexRow(out, items, s, x0, y0, inner, fixedH)
    local lines, line, used = {}, {}, 0
    for _, it in ipairs(items) do
      local cs, i = it.s, intrinsic:get(it.id)
      local basis = cs.basis or (cs.basisPct and cs.basisPct * inner)
      if basis and not cs.border then basis = basis + hext(cs) end
      it.base = clampWidth(cs, basis or fixedWidth(cs, inner) or i.max, inner)
      it.min = i.min
      local need = it.base + it.mw
      if s.wrap and #line > 0 and used + s.gap + need > inner + 0.01 then
        lines[#lines + 1] = line
        line, used = {}, 0
      end
      used = used + need + (#line > 0 and s.gap or 0)
      line[#line + 1] = it
    end
    if #line > 0 then lines[#lines + 1] = line end

    local y = y0
    for li, ln in ipairs(lines) do
      local gaps = s.gap * (#ln - 1)
      resolveFlex(ln, inner, gaps)
      local cross, total, autos = 0, gaps, 0
      for _, it in ipairs(ln) do
        it.h = size:get(it.id, it.w).h
        cross = max(cross, it.h + it.mh)
        total = total + it.w + it.mw
        if it.s.ml == "auto" then autos = autos + 1 end
        if it.s.mr == "auto" then autos = autos + 1 end
      end
      if fixedH and #lines == 1 then cross = max(cross, fixedH) end
      local free = max(0, inner - total)
      local autoM = autos > 0 and free / autos or 0
      local lead, between = justify(s.justify, autos > 0 and 0 or free, #ln)
      local x = x0 + lead
      for _, it in ipairs(ln) do
        local cs = it.s
        local how, top, h = cs.self or s.items, auto0(cs.mt), it.h
        if how == "center" then top = top + (cross - it.h - it.mh) / 2
        elseif how == "flex-end" or how == "end" then top = top + cross - it.h - it.mh
        elseif how == "stretch" and not cs.height and not replaced(it.id) then h = cross - it.mh end
        x = x + (cs.ml == "auto" and autoM or cs.ml)
        out.kids[#out.kids + 1] = { id = it.id, x = x, y = y + top, w = it.w, h = h }
        x = x + it.w + (cs.mr == "auto" and autoM or cs.mr) + s.gap + between
      end
      y = y + cross + (li < #lines and s.gap or 0)
    end
    return y
  end

  local function flexColumn(out, items, s, x0, y0, inner, fixedH)
    local total, grow = s.gap * max(0, #items - 1), 0
    for _, it in ipairs(items) do
      local cs = it.s
      local how = cs.self or s.items
      if how == "stretch" and cs.ml ~= "auto" and cs.mr ~= "auto" and not replaced(it.id) then
        it.w = clampWidth(cs, fixedWidth(cs, inner) or inner - it.mw, inner)
      else
        it.w = shrinkWidth(it.id, cs, max(0, inner - it.mw))
      end
      local free = inner - it.w - it.mw
      if how == "center" or (cs.ml == "auto" and cs.mr == "auto") then it.x = free / 2
      elseif how == "flex-end" or how == "end" or cs.ml == "auto" then it.x = free
      else it.x = 0 end
      it.h = size:get(it.id, it.w).h
      total = total + it.h + it.mh
      grow = grow + cs.grow
    end
    local free = fixedH and max(0, fixedH - total) or 0
    local lead, between = justify(s.justify, grow > 0 and 0 or free, #items)
    local y = y0 + lead
    for i, it in ipairs(items) do
      local h = it.h + (grow > 0 and free * it.s.grow / grow or 0)
      y = y + auto0(it.s.mt)
      out.kids[#out.kids + 1] = { id = it.id, x = x0 + it.x + auto0(it.s.ml), y = y,
        w = it.w, h = h }
      y = y + h + auto0(it.s.mb) + (i < #items and s.gap + between or 0)
    end
    return y
  end

  ---------------------------------------------------------------- tables

  -- Collects rows and cells: { rows, cols, others }. others is everything in the
  -- table that is not a cell (a caption, for example); it goes on top.
  local function tableGrid(id)
    local rows, others, cols = {}, {}, 0
    local taken = {} -- taken[column] = how many more rows are occupied by rowspan

    local function addRow(rowId, group, ids)
      local row, c = { id = rowId, group = group, cells = {} }, 1
      for _, k in ipairs(ids) do
        local cs = doc.tag[k] and style:get(k)
        if cs and cs.display ~= "none" then
          local a = doc.attrs:get(k)
          while (taken[c] or 0) > 0 do c = c + 1 end
          local span = max(1, min(100, math.floor(tonumber(a.colspan) or 1)))
          local down = max(1, min(1000, math.floor(tonumber(a.rowspan) or 1)))
          row.cells[#row.cells + 1] = { id = k, s = cs, col = c, span = span, down = down }
          for i = c, c + span - 1 do taken[i] = down end
          c = c + span
        end
      end
      for i, left in pairs(taken) do taken[i] = left > 0 and left - 1 or 0 end
      cols = max(cols, c - 1)
      rows[#rows + 1] = row
    end
    local function visit(parent, group)
      local loose = {}
      local function flush()
        if #loose > 0 then addRow(nil, group, loose) loose = {} end
      end
      for _, k in ipairs(doc.children:get(parent)) do
        local d = doc.tag[k] and style:get(k).display
        if d == "table-cell" then loose[#loose + 1] = k
        elseif d == "table-row" then flush() addRow(k, group, doc.children:get(k))
        elseif d == "table-row-group" and not group then flush() visit(k, k)
        elseif d ~= "none" and not isBlank(k) then others[#others + 1] = k end
      end
      flush()
    end
    visit(id, nil)
    return { rows = rows, cols = cols, others = others }
  end

  -- Smallest and preferred width of every column.
  local function columnWidths(grid, spacing)
    local lo, hi, pct, fixed = {}, {}, {}, {}
    for c = 1, grid.cols do lo[c], hi[c] = 0, 0 end
    for pass = 1, 2 do -- plain cells first, then spanning ones
      for _, row in ipairs(grid.rows) do
        for _, cell in ipairs(row.cells) do
          local c, cs, i = cell.col, cell.s, intrinsic:get(cell.id)
          if pass == 1 and cell.span == 1 then
            lo[c], hi[c] = max(lo[c], i.min), max(hi[c], i.max)
            if cs.widthPct then pct[c] = max(pct[c] or 0, cs.widthPct) end
            if cs.width then fixed[c] = true end
          elseif pass == 2 and cell.span > 1 then
            local a, b = (cell.span - 1) * spacing, (cell.span - 1) * spacing
            for k = c, c + cell.span - 1 do a, b = a + lo[k], b + hi[k] end
            local last = c + cell.span - 1
            if i.min > a then
              for k = c, last do lo[k] = lo[k] + (i.min - a) / cell.span end
            end
            if i.max > b then
              for k = c, last do hi[k] = hi[k] + (i.max - b) / cell.span end
            end
          end
        end
      end
    end
    for c = 1, grid.cols do hi[c] = max(hi[c], lo[c]) end
    return lo, hi, pct, fixed
  end

  -- Shares the width room between the columns.
  local function shareColumns(room, cols, lo, hi, pct, fixed)
    local w, sumLo, sumHi, flexible = {}, 0, 0, 0
    for c = 1, cols do
      if pct[c] then hi[c] = max(lo[c], pct[c] * room) end
      sumLo, sumHi = sumLo + lo[c], sumHi + hi[c]
      if not pct[c] and not fixed[c] then flexible = flexible + hi[c] end
    end
    for c = 1, cols do
      if room >= sumHi then
        local extra, part = room - sumHi, 0
        if flexible > 0 then part = (pct[c] or fixed[c]) and 0 or hi[c] / flexible
        elseif sumHi > 0 then part = hi[c] / sumHi else part = 1 / cols end
        w[c] = hi[c] + extra * part
      elseif room <= sumLo then
        w[c] = lo[c]
      else
        w[c] = lo[c] + (hi[c] - lo[c]) * (room - sumLo) / (sumHi - sumLo)
      end
    end
    return w
  end

  local function layoutTable(out, id, s, x0, y0, inner)
    local grid, gap = tableGrid(id), s.spacing
    local y = flowBlocks(out, grid.others, s, x0, y0, inner)
    if grid.cols == 0 then return y end
    local lo, hi, pct, fixed = columnWidths(grid, gap)
    local widths = shareColumns(max(0, inner - gap * (grid.cols + 1)), grid.cols, lo, hi, pct, fixed)
    local left, x = {}, gap
    for c = 1, grid.cols do
      left[c] = x
      x = x + widths[c] + gap
    end

    -- Row heights; a cell with rowspan stretches the last of its rows.
    local heights, pending = {}, {}
    for r, row in ipairs(grid.rows) do
      local h = row.id and style:get(row.id).height or 0
      for _, cell in ipairs(row.cells) do
        cell.w = gap * (cell.span - 1)
        for c = cell.col, cell.col + cell.span - 1 do cell.w = cell.w + widths[c] end
        cell.h = size:get(cell.id, cell.w).h
        -- In CSS the height of a cell is a minimum; the content is aligned inside.
        local want = cell.s.height or 0
        cell.need = max(cell.h, cell.s.border and want or want > 0 and want + vext(cell.s) or 0)
        cell.last = min(#grid.rows, r + cell.down - 1)
        if cell.last == r then h = max(h, cell.need) else pending[#pending + 1] = { cell, r } end
      end
      for _, p in ipairs(pending) do
        if p[1].last == r then
          local above = 0
          for k = p[2], r - 1 do above = above + heights[k] + gap end
          h = max(h, p[1].need - above)
        end
      end
      heights[r] = h
    end

    y = y + gap
    local group -- current row group: its background goes under the rows
    for r, row in ipairs(grid.rows) do
      local kids = {}
      for _, cell in ipairs(row.cells) do
        local h = gap * (cell.last - r)
        for k = r, cell.last do h = h + heights[k] end
        local v, shift = cell.s.valign, 0
        if v == "middle" then shift = (h - cell.h) / 2 elseif v == "bottom" then shift = h - cell.h end
        kids[#kids + 1] = { id = cell.id, x = left[cell.col], y = 0, w = cell.w, h = h, shift = shift }
      end
      if not group or group.id ~= row.group then
        group = { id = row.group, x = x0, y = y, w = inner, h = 0, frag = { runs = {}, kids = {} } }
        if row.group then out.kids[#out.kids + 1] = group end
      end
      local top, into = 0, out.kids
      local ox = x0
      if row.group then top, into, ox = group.y, group.frag.kids, 0 end
      if row.id then
        into[#into + 1] = { id = row.id, x = ox, y = y - top, w = inner, h = heights[r],
          frag = { runs = {}, kids = kids } }
      else
        for _, k in ipairs(kids) do
          k.x, k.y = k.x + ox, y - top
          into[#into + 1] = k
        end
      end
      group.h = y + heights[r] - group.y
      y = y + heights[r] + gap
    end
    return y
  end

  ---------------------------------------------------------------- graph cells

  local function content(id)
    return doc.tag[id] and doc.children:get(id) or { id }
  end

  local marker = g:derive("marker", function(id)
    if style:get(id).list == "none" then return false end
    local up = doc.parent:get(id)
    if not up or doc.tag[up] ~= "ol" then return "•" end
    local n = 0
    for _, k in ipairs(doc.children:get(up)) do
      if doc.tag[k] == "li" then n = n + 1 end
      if k == id then break end
    end
    return n .. "."
  end)

  layout = g:derive("layout", function(id, w)
    local s = style:get(id)
    local out = { kids = {}, runs = {} }
    local x0, y0 = s.bl + s.pl, s.bt + s.pt
    local inner = max(0, w - hext(s))
    local ext = vext(s)
    local fixed = s.height and (s.border and max(0, s.height - ext) or s.height)
    if s.display == "table-cell" then fixed = nil end -- the table decides this
    local minh = s.minh and (s.border and max(0, s.minh - ext) or s.minh)

    local r = replaced(id)
    if r then
      local h = fixed or (r.fixed or r.w <= 0) and r.h or inner * r.h / r.w
      out.h = max(h, minh or 0) + ext
      return out
    end

    if s.display == "list-item" then
      local m = marker:get(id)
      if m then
        local a, _, asc, desc = leading(s)
        local mw = text.measure(m, s)
        out.runs[1] = { id = id, str = m, s = s, x = x0 - mw - 8, y = y0 + a - asc,
          w = mw, h = asc + desc }
      end
    end

    local y
    if s.display == "flex" then
      local arrange = s.column and flexColumn or flexRow
      y = arrange(out, flexItems(content(id)), s, x0, y0, inner, fixed or minh)
    elseif s.display == "table" then
      y = layoutTable(out, id, s, x0, y0, inner)
      if fixed then fixed = max(fixed, y - y0) end
    else
      y = flowBlocks(out, content(id), s, x0, y0, inner)
    end
    out.h = (fixed or max(y - y0, minh or 0)) + ext
    return out
  end)

  size = g:derive("size", function(id, w)
    local f = layout:get(id, w)
    return { h = f.h, base = f.base }
  end, shallowEqual)

  -- The narrowest and the widest natural width of the box.
  intrinsic = g:derive("intrinsic", function(id)
    local s = style:get(id)
    local fixed = fixedWidth(s)
    if fixed and s.display ~= "table" then
      fixed = clampWidth(s, fixed)
      return { min = fixed, max = fixed }
    end
    local r = replaced(id)
    if r then
      local w = r.w
      if not r.fixed and s.height and r.h > 0 then
        w = (s.border and max(0, s.height - vext(s)) or s.height) * r.w / r.h
      end
      w = clampWidth(s, w + hext(s))
      return { min = s.maxwPct and hext(s) or w, max = w }
    end
    local lo, hi = 0, 0
    if s.display == "table" then
      local grid = tableGrid(id)
      local a, b = columnWidths(grid, s.spacing)
      for c = 1, grid.cols do lo, hi = lo + a[c], hi + b[c] end
      local gaps = grid.cols > 0 and s.spacing * (grid.cols + 1) or 0
      lo, hi = lo + gaps, hi + gaps
    elseif s.display == "flex" then
      local items = flexItems(content(id))
      local gaps = s.gap * max(0, #items - 1)
      for _, it in ipairs(items) do
        local i = intrinsic:get(it.id)
        if s.column then
          lo, hi = max(lo, i.min + it.mw), max(hi, i.max + it.mw)
        else
          lo = s.wrap and max(lo, i.min + it.mw) or lo + i.min + it.mw
          hi = hi + i.max + it.mw
        end
      end
      if not s.column then
        hi = hi + gaps
        if not s.wrap then lo = lo + gaps end
      end
    else
      local run = {}
      local function flush()
        local lineW = 0
        for _, it in ipairs(collect(run)) do
          if it.br then lineW = 0
          else
            local a, b = it.w, it.w
            if it.atomic then
              local i, m = intrinsic:get(it.id), auto0(it.s.ml) + auto0(it.s.mr)
              a, b = i.min + m, i.max + m
            end
            lo = max(lo, a)
            lineW = lineW + (lineW > 0 and it.sp or 0) + b
            hi = max(hi, lineW)
          end
        end
        run = {}
      end
      for _, k in ipairs(content(id)) do
        if isInline(k) then run[#run + 1] = k
        else
          local cs = style:get(k)
          if cs.display ~= "none" then
            flush()
            local i, m = intrinsic:get(k), auto0(cs.ml) + auto0(cs.mr)
            lo, hi = max(lo, i.min + m), max(hi, i.max + m)
          end
        end
      end
      flush()
    end
    -- Round up, or the last word may wrap.
    return { min = clampWidth(s, math.ceil(lo) + hext(s)),
             max = clampWidth(s, math.ceil(hi) + hext(s)) }
  end, shallowEqual)

  doc.layout, doc.size, doc.intrinsic = layout, size, intrinsic
end

return { install = install }
