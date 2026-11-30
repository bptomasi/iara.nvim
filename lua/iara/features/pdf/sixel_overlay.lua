--- Repaint the parts of a PDF frame outside Neovim's floating windows.
local data = require("iara.features.pdf.sixel_data")
local geometry = require("iara.features.pdf.geometry")
local M = {}

local function add(rects, row, col, bottom, right)
  if row < bottom and col < right then
    rects[#rects + 1] = {
      row = row,
      col = col,
      rows = bottom - row,
      cols = right - col,
    }
  end
end

local function subtract(rects, rect, overlay)
  if not geometry.overlaps(rect, overlay) then
    rects[#rects + 1] = rect
    return
  end
  local bottom, right = rect.row + rect.rows, rect.col + rect.cols
  local top = math.max(rect.row, overlay.row)
  local left = math.max(rect.col, overlay.col)
  local cut_bottom = math.min(bottom, overlay.row + overlay.rows)
  local cut_right = math.min(right, overlay.col + overlay.cols)
  add(rects, rect.row, rect.col, top, right)
  add(rects, cut_bottom, rect.col, bottom, right)
  add(rects, top, rect.col, cut_bottom, left)
  add(rects, top, cut_right, cut_bottom, right)
end

local function exposed(slice, overlays)
  local pieces = { slice }
  for _, overlay in ipairs(overlays) do
    local remaining = {}
    for _, rect in ipairs(pieces) do
      subtract(remaining, rect, overlay)
    end
    pieces = remaining
  end
  return pieces
end

local function clip_marks(boxes, top, height, left, right)
  local marks = {}
  for _, box in ipairs(boxes) do
    local mark = {
      top = math.max(0, box.top - top),
      bottom = math.min(height, box.bottom - top),
      left = math.max(0, box.left - left),
      right = math.min(right, box.right) - left,
      caret = box.caret,
    }
    if mark.top < mark.bottom and mark.left < mark.right then
      marks[#marks + 1] = mark
    end
  end
  return marks
end

local function fragment(slice, rect, cell_width, marks)
  local frame = slice.frame
  local source = slice.source or (frame.first - 1) * 6
  local stop = slice.limit or frame.last * 6
  local top = math.floor((rect.row - slice.row) * slice.cell)
  local bottom = math.floor((rect.row - slice.row + rect.rows) * slice.cell)
  local height = math.min(bottom, stop - source) - top
  local left = math.floor((rect.col - slice.col) * cell_width)
  local right = math.min(
    frame.raster.width,
    math.floor((rect.col - slice.col + rect.cols) * cell_width)
  )
  if height < 1 or left >= right then
    return
  end
  if #marks == 0 and left == 0 and right == frame.raster.width then
    return { bytes = data.pack_rows(frame, source + top, height), rect = rect }
  end
  local clipped = data.fragment(frame, source + top, height, left, right)
  if clipped then
    return {
      rect = rect,
      bytes = data.pack(clipped, clipped.first, clipped.last),
      marks = clip_marks(marks, top, height, left, right),
      frame = clipped,
    }
  end
end

function M.fragments(slice, overlays, cell_width, marks)
  local parts = {}
  for _, rect in ipairs(exposed(slice, overlays)) do
    local part = fragment(slice, rect, cell_width, marks)
    if part and part.bytes then
      parts[#parts + 1] = part
    end
  end
  return parts
end

function M.coverage(region, overlays)
  local viewport = {
    row = region.row,
    col = region.col,
    rows = region.height,
    cols = region.width,
  }
  local cover = {}
  for _, overlay in ipairs(overlays) do
    if geometry.overlaps(viewport, overlay) then
      cover[#cover + 1] = overlay
    end
  end
  return #cover > 0 and cover or nil
end

return M
