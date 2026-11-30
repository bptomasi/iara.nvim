--- Draw a clipped RGBA layer above the PDF's Kitty image.
local ffi = require("ffi")
local M = {}
local active = {}
local blue = string.char(70, 150, 255, 82)
local cursor = string.char(18, 90, 220, 255)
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
  return ("\27_Ga=d,d=I,q=2,i=%d;\27\\"):format(id(win))
end

function M.clear(win)
  if active[win] then
    active[win] = nil
    vim.api.nvim_ui_send(delete(win))
  end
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
    local row = (box.caret and cursor or blue):rep(box.right - box.left)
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
  for start = 1, #payload, 4096 do
    local last = math.min(#payload, start + 4095)
    out[#out + 1] = "\27_G"
      .. control
      .. "m="
      .. (last < #payload and 1 or 0)
      .. ";"
      .. payload:sub(start, last)
      .. "\27\\"
    control = ""
  end
  return table.concat(out)
end

function M.draw(win, origin, cell, boxes)
  if #boxes == 0 then
    return M.clear(win)
  end
  local old = active[win]
  local signature = { row = origin.row, col = origin.col, boxes = boxes }
  if vim.deep_equal(old, signature) then
    return
  end
  local rect = dimensions(cell, boxes)
  local move = ("\27[%d;%dH"):format(
    origin.row + rect.row,
    origin.col + rect.col
  )
  local draw = packet(win, rect, boxes)
  active[win] = signature
  vim.api.nvim_ui_send(
    "\27[?2026h\0277"
      .. (old and delete(win) or "")
      .. move
      .. draw
      .. "\0278\27[?2026l"
  )
end

return M
