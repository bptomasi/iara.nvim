--- Project page-relative text boxes to clipped raster pixels.
local geometry = require("iara.features.pdf.geometry")

local M = {}

function M.boxes(marks, slot, cell, crop, clip_top, clip_height, native)
  local shape = geometry.pixels(slot, cell)
  local page_height = native and math.floor(slot.height * cell.cell_height)
    or (crop and crop.page_height or shape.height)
  local top = clip_top + (crop and crop.y or 0)
  local boxes = {}
  for _, mark in ipairs(marks) do
    local left = math.floor(mark.left * shape.page_width) - shape.offset
    local right = mark.caret and left + 2
      or math.ceil(mark.right * shape.page_width) - shape.offset
    local first = math.max(0, math.floor(mark.top * page_height) - top)
    local last =
      math.min(clip_height, math.ceil(mark.bottom * page_height) - top)
    left, right = math.max(0, left), math.min(shape.width, right)
    if left < right and first < last then
      boxes[#boxes + 1] = {
        left = left,
        right = right,
        top = first,
        bottom = last,
        caret = mark.caret,
        kind = mark.kind,
      }
    end
  end
  return boxes
end

return M
