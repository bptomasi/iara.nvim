--- Pixel geometry shared by Sixel placement and Poppler's detail crops.
local M = { raster_limit = 3072 }
local max_crop_edge = 4096
local max_crop_pixels = 6 * 1024 * 1024

local function border_cell(side)
  local glyph = type(side) == "table" and side[1] or side
  return glyph and glyph ~= "" and 1 or 0
end

function M.window_rect(win, config)
  local pos = vim.fn.win_screenpos(win)
  local border = type(config.border) == "table" and config.border or {}
  return {
    row = pos[1],
    col = pos[2],
    rows = vim.api.nvim_win_get_height(win)
      + border_cell(border[2])
      + border_cell(border[6]),
    cols = vim.api.nvim_win_get_width(win)
      + border_cell(border[4])
      + border_cell(border[8]),
  }
end

function M.overlaps(a, b)
  return a.row < b.row + b.rows
    and b.row < a.row + a.rows
    and a.col < b.col + b.cols
    and b.col < a.col + a.cols
end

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
  if not M.overlaps(rect, overlay) then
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

function M.uncovered(slice, overlays)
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

function M.intersection(a, b)
  if not M.overlaps(a, b) then
    return
  end
  local row, col = math.max(a.row, b.row), math.max(a.col, b.col)
  return {
    row = row,
    col = col,
    rows = math.min(a.row + a.rows, b.row + b.rows) - row,
    cols = math.min(a.col + a.cols, b.col + b.cols) - col,
  }
end

function M.layered_windows()
  local layers = {}
  for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    local config = vim.api.nvim_win_get_config(win)
    if config.relative ~= "" and not config.hide then
      layers[#layers + 1] = {
        win = win,
        z = config.zindex,
        rect = M.window_rect(win, config),
      }
    end
  end
  return layers
end

function M.overlays(win, layers)
  local z = vim.api.nvim_win_get_config(win).zindex or 0
  local overlays = {}
  for _, layer in ipairs(layers) do
    if layer.win ~= win and layer.z > z then
      overlays[#overlays + 1] = layer.rect
    end
  end
  return overlays
end

function M.pixels(rect, cell)
  if rect.raster_pixels then
    return rect.raster_pixels
  end
  local visible = rect.visible_width or rect.width
  local width = math.max(1, math.floor(visible * cell.cell_width))
  local page_width = math.max(1, math.floor(rect.width * cell.cell_width))
  local overflow = rect.width - visible
  local position = overflow > 0 and (rect.offset or overflow / 2) / overflow
    or 0
  return {
    width = width,
    height = math.max(6, math.floor(rect.height * cell.cell_height / 6) * 6),
    page_width = page_width,
    offset = math.floor((page_width - width) * position + 0.5),
  }
end

function M.crop_pixels(slot, cell, crop)
  local shape = M.pixels(slot, cell)
  shape.offset = shape.offset - crop.x
  shape.page_width = crop.width
  shape.height = crop.height
  return shape
end

function M.visible(slot, screen)
  local start = screen.top - slot.row - 1
  return math.max(0, start), math.min(slot.height, start + screen.rows)
end

function M.needs_detail(slot, cell)
  return math.max(slot.width * cell.cell_width, slot.height * cell.cell_height)
    > M.raster_limit
end

local function horizontal_crop(shape, height)
  local budget = math.min(max_crop_edge, math.floor(max_crop_pixels / height))
  local margin = math.min(
    math.floor(shape.width / 4),
    shape.page_width - shape.width,
    budget - shape.width
  )
  local width = shape.width + margin
  local left = math.max(0, shape.offset - math.floor(margin / 2))
  return math.min(left, shape.page_width - width), width
end

function M.detail(slot, screen, first, last)
  local shape = M.pixels(slot, screen.cell)
  local needed = last - first
  local height = screen.cell.cell_height
  local budget = math.min(max_crop_edge, max_crop_pixels / shape.width)
  local max_rows = math.floor(budget / height)
  if
    math.max(shape.page_width, shape.height) <= M.raster_limit
    or shape.width > max_crop_edge
    or needed < 1
    or needed > max_rows
  then
    return
  end
  -- Include a small margin so a short scroll can reuse the same crop.
  local margin = math.min(math.floor(needed / 3), max_rows - needed)
  local top = math.max(0, first - math.floor(margin / 3))
  local bottom = math.min(slot.height, top + needed + margin)
  local pixels = math.max(6, math.floor((bottom - top) * height / 6) * 6)
  local x, width = horizontal_crop(shape, pixels)
  return {
    first = top,
    last = bottom,
    x = x,
    y = math.floor(top * height),
    width = width,
    height = pixels,
    page_width = shape.page_width,
    page_height = math.ceil(slot.height * height),
  }
end

return M
