--- Tint the existing Sixel pixels under a selection. The overlay is
--- transparent outside the requested boxes, including between lines.
local spans = require("iara.features.pdf.sixel_spans")
local M = {}
local palette_cache = setmetatable({}, { __mode = "k" })
local tints = {
  search = { 31, 25, 7 },
  match = { 32, 17, 5 },
  selection = { 9, 19, 32 },
}
local paint_order = { "search", "match", "selection" }

local function tinted_palette(raster, kind)
  palette_cache[raster] = palette_cache[raster] or {}
  local variants = palette_cache[raster]
  local cached = variants[kind]
  if not cached then
    local tint = tints[kind]
    cached = raster.palette:gsub(
      "#(%d+);2;(%d+);(%d+);(%d+)",
      function(id, r, g, b)
        return ("#%s;2;%d;%d;%d"):format(
          id,
          math.floor(r * 0.68 + tint[1]),
          math.floor(g * 0.68 + tint[2]),
          math.floor(b * 0.68 + tint[3])
        )
      end
    )
    variants[kind] = cached
  end
  return cached
end

local function prepare(boxes)
  local selected, caret = {}, nil
  for _, box in ipairs(boxes) do
    if box.caret then
      caret = box
    else
      local kind = box.kind or "selection"
      selected[kind] = selected[kind] or {}
      local bands = selected[kind]
      for index = math.floor(box.top / 6), math.floor((box.bottom - 1) / 6) do
        bands[index] = bands[index] or {}
        bands[index][#bands[index] + 1] = box
      end
    end
  end
  return selected, caret
end

local function bits_in(box, index)
  local top = math.max(0, box.top - index * 6)
  local bottom = math.min(6, box.bottom - index * 6)
  return 2 ^ bottom - 2 ^ top
end

local function packet(width, height, palette)
  return { ('\27P0;1;0q"1;1;%d;%d'):format(width, height), palette }
end

local function caret_packet(width, height, caret)
  local out = packet(width, height, "#0;2;7;29;69#0")
  local first = math.floor(caret.top / 6)
  out[#out + 1] = ("-"):rep(first)
  for index = first, math.floor((caret.bottom - 1) / 6) do
    out[#out + 1] = spans.run(caret.left, 0)
      .. spans.run(caret.right - caret.left, bits_in(caret, index))
      .. "-"
  end
  out[#out] = out[#out]:sub(1, -2) .. "\27\\"
  return table.concat(out)
end

local function tint_packet(frame, width, height, bands, kind)
  local out = packet(width, height, tinted_palette(frame.raster, kind))
  for band, data in ipairs(frame.bands) do
    local index = band - 1
    for _, box in ipairs(bands[index] or {}) do
      spans.clip(out, data, box, bits_in(box, index))
      out[#out + 1] = "$"
    end
    if band < #frame.bands then
      out[#out + 1] = "-"
    end
  end
  out[#out + 1] = "\27\\"
  return table.concat(out)
end

function M.pack(frame, boxes)
  local selected, caret = prepare(boxes)
  local width, height = frame.raster.width, frame.height or #frame.bands * 6
  local packets = {}
  for _, kind in ipairs(paint_order) do
    if selected[kind] then
      packets[#packets + 1] =
        tint_packet(frame, width, height, selected[kind], kind)
    end
  end
  if caret then
    packets[#packets + 1] = caret_packet(width, height, caret)
  end
  return packets
end

local function box_key(box)
  return ("%d:%d:%d:%d:%s"):format(
    box.left,
    box.right,
    box.top,
    box.bottom,
    box.caret and "caret" or box.kind or "selection"
  )
end

---Rows that must be restored before painting the changed selection.
function M.dirty_rows(before, after, cell)
  local changed = {}
  for side, boxes in ipairs({ before, after }) do
    for _, box in ipairs(boxes) do
      local key = box_key(box)
      if side == 1 then
        changed[key] = box
      elseif changed[key] then
        changed[key] = nil
      else
        changed[key] = box
      end
    end
  end
  local rows = {}
  for _, box in pairs(changed) do
    local first = math.floor(box.top / cell)
    local last = math.floor((box.bottom - 1) / cell)
    for row = first, last do
      rows[row] = true
    end
  end
  return rows
end

return M
