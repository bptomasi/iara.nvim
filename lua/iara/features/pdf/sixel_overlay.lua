--- Repaint the parts of a PDF frame outside Neovim's floating windows.
local data = require("iara.features.pdf.sixel_data")
local geometry = require("iara.features.pdf.geometry")
local M = {}

local function clip_marks(boxes, top, height, left, right)
  local marks = {}
  for _, box in ipairs(boxes) do
    local mark = {
      top = math.max(0, box.top - top),
      bottom = math.min(height, box.bottom - top),
      left = math.max(0, box.left - left),
      right = math.min(right, box.right) - left,
      caret = box.caret,
      kind = box.kind,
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
  for _, rect in ipairs(geometry.uncovered(slice, overlays)) do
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
