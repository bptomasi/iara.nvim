--- Draw a clipped RGBA layer above the PDF's Kitty image.
local ffi = require("ffi")
local geometry = require("iara.features.pdf.geometry")
local protocol = require("iara.features.pdf.kitty_protocol")
local api = vim.api
local M = {}
local active, requested = {}, {}
local blue = string.char(70, 150, 255, 82)
local cursor = string.char(18, 90, 220, 255)
local colors = {
  search = string.char(250, 199, 57, 100),
  match = string.char(255, 130, 38, 145),
}
local loaded, zlib = pcall(ffi.load, "libz.so.1")

ffi.cdef([[
  unsigned long compressBound(unsigned long sourceLen);
  int compress2(unsigned char *dest, unsigned long *destLen,
    const unsigned char *source, unsigned long sourceLen, int level);
]])

local function id(win)
  return 2147483648 + win
end

local function delete(win)
  return protocol.packet(("a=d,d=I,q=2,i=%d"):format(id(win)))
end

local function erase(win)
  if active[win] then
    active[win] = nil
    protocol.send({ delete(win) })
  end
end

function M.clear(win)
  requested[win] = nil
  erase(win)
end

local function dimensions(cell, boxes)
  local x, y, right, bottom = math.huge, math.huge, 0, 0
  for _, box in ipairs(boxes) do
    x, y = math.min(x, box.left), math.min(y, box.top)
    right, bottom = math.max(right, box.right), math.max(bottom, box.bottom)
  end
  local col = math.floor(x / cell.cell_width)
  local row = math.floor(y / cell.cell_height)
  return {
    x = x,
    y = y,
    col = col,
    row = row,
    width = right - x,
    height = bottom - y,
    dx = x - math.floor(col * cell.cell_width),
    dy = y - math.floor(row * cell.cell_height),
  }
end

local function pixels(rect, boxes)
  local count = rect.width * rect.height * 4
  local raw = ffi.new("unsigned char[?]", count)
  for _, box in ipairs(boxes) do
    local fill = box.caret and cursor or colors[box.kind] or blue
    local row = fill:rep(box.right - box.left)
    for y = box.top, box.bottom - 1 do
      local offset = (y - rect.y) * rect.width + box.left - rect.x
      ffi.copy(raw + offset * 4, row, #row)
    end
  end
  if not loaded then
    return ffi.string(raw, count), ""
  end
  local size = zlib.compressBound(count)
  local compressed = ffi.new("unsigned char[?]", size)
  local length = ffi.new("unsigned long[1]", size)
  if zlib.compress2(compressed, length, raw, count, 1) == 0 then
    return ffi.string(compressed, length[0]), ",o=z"
  end
  return ffi.string(raw, count), ""
end

local function packet(win, rect, boxes)
  local raw, compression = pixels(rect, boxes)
  local payload = vim.base64.encode(raw)
  local control = ("a=T,f=32,q=2,C=1,z=1,i=%d,s=%d,v=%d,X=%d,Y=%d%s,"):format(
    id(win),
    rect.width,
    rect.height,
    rect.dx,
    rect.dy,
    compression
  )
  local out = {}
  protocol.chunks(control, payload, out)
  return table.concat(out)
end

local function pixel_overlays(win, origin, cell, layers)
  local result = {}
  for _, cover in ipairs(geometry.overlays(win, layers)) do
    local row = math.floor((cover.row - origin.row) * cell.cell_height)
    local col = math.floor((cover.col - origin.col) * cell.cell_width)
    result[#result + 1] = {
      row = row,
      col = col,
      rows = math.floor(cover.rows * cell.cell_height),
      cols = math.floor(cover.cols * cell.cell_width),
    }
  end
  return result
end

local function exposed(win, origin, cell, boxes, layers)
  local overlays = pixel_overlays(win, origin, cell, layers)
  if #overlays == 0 then
    return boxes
  end
  local result = {}
  for _, box in ipairs(boxes) do
    local area = {
      row = box.top,
      col = box.left,
      rows = box.bottom - box.top,
      cols = box.right - box.left,
    }
    for _, rect in ipairs(geometry.uncovered(area, overlays)) do
      result[#result + 1] = {
        left = rect.col,
        right = rect.col + rect.cols,
        top = rect.row,
        bottom = rect.row + rect.rows,
        caret = box.caret,
        kind = box.kind,
      }
    end
  end
  return result
end

local function paint(win, origin, cell, boxes)
  if #boxes == 0 then
    return erase(win)
  end
  local old = active[win]
  local signature = { row = origin.row, col = origin.col, boxes = boxes }
  if vim.deep_equal(old, signature) then
    return
  end
  local rect = dimensions(cell, boxes)
  local move = protocol.move(origin.row + rect.row, origin.col + rect.col)
  local draw = packet(win, rect, boxes)
  active[win] = signature
  protocol.send({ old and delete(win) or "", move, draw })
end

function M.repaint(layers)
  for win, item in pairs(requested) do
    if
      not api.nvim_win_is_valid(win)
      or api.nvim_win_get_tabpage(win) ~= api.nvim_get_current_tabpage()
    then
      erase(win)
    else
      local origin, cell = item.origin, item.cell
      paint(win, origin, cell, exposed(win, origin, cell, item.boxes, layers))
    end
  end
end

function M.draw(win, origin, cell, boxes)
  if #boxes == 0 or origin.row == 0 or origin.col == 0 then
    return M.clear(win)
  end
  requested[win] = { origin = origin, cell = cell, boxes = boxes }
  M.repaint(geometry.layered_windows())
end

return M
