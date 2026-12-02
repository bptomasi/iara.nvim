--- Reuse stationary Sixel rows when a split cannot scroll the host grid.
local data = require("iara.features.pdf.sixel_data")
local M = {}

local function comparable(old, new)
  return old.col == new.col
    and old.cols == new.cols
    and old.cell == new.cell
    and new.cell % 1 == 0
    and old.frame.raster == new.frame.raster
    and not (old.source or new.source or old.marks or new.marks)
end

local function same_pixels(old, new, before, after, height)
  local old_band = math.floor(before / 6) + 1
  local new_band = math.floor(after / 6) + 1
  if before % 6 == after % 6 then
    for offset = 0, math.floor((after % 6 + height - 1) / 6) do
      if old[old_band + offset] ~= new[new_band + offset] then
        return false
      end
    end
    return true
  end
  -- A solid band is identical at any pixel phase. This matters when a page
  -- moves by cells whose height is not a multiple of six pixels.
  local color = old[old_band]
  if color ~= new[new_band] or not color:match("^#%d+!%d+~$") then
    return false
  end
  for i = old_band + 1, math.ceil((before + height) / 6) do
    if old[i] ~= color then
      return false
    end
  end
  for i = new_band + 1, math.ceil((after + height) / 6) do
    if new[i] ~= color then
      return false
    end
  end
  return true
end

local function same_row(old, new, row)
  if row < old.row or row >= old.row + old.rows then
    return false
  end
  local cell = new.cell
  local before, after = (row - old.row) * cell, (row - new.row) * cell
  local old_bands, new_bands = old.frame.bands, new.frame.bands
  local height = math.min(cell, #new_bands * 6 - after)
  return height == math.min(cell, #old_bands * 6 - before)
    and same_pixels(old_bands, new_bands, before, after, height)
end

local function changed_rows(old, new)
  local ranges = {}
  for row = new.row, new.row + new.rows - 1 do
    if not same_row(old, new, row) then
      local previous = ranges[#ranges]
      if previous and row == previous.last + 1 then
        previous.last = row
      else
        if #ranges == 4 then
          return
        end
        ranges[#ranges + 1] = { first = row, last = row }
      end
    end
  end
  return ranges
end

local function pixel_bounds(slice, first, last)
  local frame, cell = slice.frame, slice.cell
  local start = (first - slice.row) * cell
  local finish = math.min((last + 1 - slice.row) * cell, #frame.bands * 6)
  local from = (frame.first - 1) * 6 + start
  return from, finish - start
end

local function align_start(slice, range, limit)
  local from, height = pixel_bounds(slice, range.first, range.last)
  local phase = from % 6
  if phase == 0 then
    return
  end
  for extra = 1, math.min(5, range.first - limit) do
    local pixels = extra * slice.cell
    if pixels % 6 == phase then
      local exact = data.row_bytes(slice.frame, from, height)
      local aligned =
        data.row_bytes(slice.frame, from - pixels, height + pixels)
      if exact and aligned and aligned < exact * 0.8 then
        range.first = range.first - extra
      end
      return
    end
  end
end

local function align_ranges(ranges, slice)
  -- Starting at a six-pixel boundary avoids splitting every band into
  -- two color planes. Repaint a few equal rows only where that helps.
  local first = slice.row
  local rows = 0
  for _, range in ipairs(ranges) do
    align_start(slice, range, first)
    rows = rows + range.last - range.first + 1
    first = range.last + 1
  end
  return rows
end

local function erase(slice, first, last)
  if first > last then
    return ""
  end
  return ("\27[%d;%d;%d;%d$z"):format(
    first,
    slice.col,
    last,
    slice.col + slice.cols - 1
  )
end

local function erase_exposed(old, new)
  local first, last = old.row, old.row + old.rows - 1
  return erase(old, first, math.min(last, new.row - 1))
    .. erase(old, math.max(first, new.row + new.rows), last)
end

local function paint_changed(new, ranges, out)
  local frame = new.frame
  if #ranges == 0 then
    return true
  end
  if align_ranges(ranges, new) > new.rows * 0.8 then
    return false
  end
  local size = 0
  for _, bytes in ipairs(frame.bands) do
    size = size + #bytes + 1
  end
  local full = size + #frame.raster.palette + 32
  local written = 0
  local overhead = #frame.raster.palette + 32
  for _, range in ipairs(ranges) do
    local start, height = pixel_bounds(new, range.first, range.last)
    local bytes = data.row_bytes(frame, start, height)
    if not bytes or written + bytes + overhead > full then
      return false
    end
    local packet = data.pack_rows(frame, start, height)
    if not packet then
      return false
    end
    local clear = erase(new, range.first, range.last)
    local move = ("\27[%d;%dH"):format(range.first, new.col)
    written = written + #clear + #move + #packet
    -- Foot must decode and composite each strip independently.
    if written > full then
      return false
    end
    out[#out + 1] = clear .. move .. packet
  end
  return true
end

function M.update(before, after)
  if #before.slices ~= #after.slices then
    return
  end
  local clears, out = {}, {}
  for i, slice in ipairs(after.slices) do
    local old = before.slices[i]
    if not comparable(old, slice) then
      return
    end
    local ranges = changed_rows(old, slice)
    if not ranges or not paint_changed(slice, ranges, out) then
      return
    end
    clears[i] = erase_exposed(old, slice)
  end
  return table.concat(clears) .. table.concat(out)
end

return M
