--- A page-wide palette and RGB lookup shared by its Sixel bands.
local ffi = require("ffi")
local bit = require("bit")
local M = {}

local BINS = 32768
local SAMPLE_COUNT = 32768
local SHIFT = { 10, 5, 0 }

local function index(r, g, b)
  return bit.lshift(bit.rshift(r, 3), 10)
    + bit.lshift(bit.rshift(g, 3), 5)
    + bit.rshift(b, 3)
end

M.index = index

local function sample(pixels, size, extra)
  local counts = ffi.new("uint32_t[?]", BINS * 4)
  local keys = {}
  local step = math.floor(size / SAMPLE_COUNT)
  step = math.max(1, step + (1 - step % 2))
  local function add(offset)
    local r, g, b = pixels[offset], pixels[offset + 1], pixels[offset + 2]
    if r == g and g == b and (r == 0 or r == 255) then
      return
    end
    local bin = index(r, g, b)
    local base = bin * 4
    if counts[base] == 0 then
      keys[#keys + 1] = bin
    end
    counts[base] = counts[base] + 1
    counts[base + 1] = counts[base + 1] + r
    counts[base + 2] = counts[base + 2] + g
    counts[base + 3] = counts[base + 3] + b
  end
  for pixel = 0, size - 1, step do
    add(pixel * 3)
  end
  if extra then
    add(extra)
  end
  return counts, keys
end

local function component(bin, axis)
  return bit.band(bit.rshift(bin, SHIFT[axis]), 31)
end

local function box(counts, keys)
  local lo, hi = { 31, 31, 31 }, { 0, 0, 0 }
  local weight = 0
  local sum = { 0, 0, 0 }
  for _, bin in ipairs(keys) do
    local offset = bin * 4
    weight = weight + counts[offset]
    for axis = 1, 3 do
      local value = component(bin, axis)
      lo[axis] = math.min(lo[axis], value)
      hi[axis] = math.max(hi[axis], value)
      sum[axis] = sum[axis] + counts[offset + axis]
    end
  end
  local axis, range = 1, -1
  for channel = 1, 3 do
    local span = hi[channel] - lo[channel]
    if span > range then
      axis, range = channel, span
    end
  end
  return {
    keys = keys,
    score = range * range * weight,
    weight = weight,
    sum = sum,
    axis = axis,
    low = lo[axis],
    high = hi[axis],
  }
end

local function weighted_cut(counts, parent)
  local weights = ffi.new("uint32_t[32]")
  for _, bin in ipairs(parent.keys) do
    local level = component(bin, parent.axis)
    weights[level] = weights[level] + counts[bin * 4]
  end
  local cut, weight = parent.low, weights[parent.low]
  while cut < parent.high - 1 and weight * 2 < parent.weight do
    cut = cut + 1
    weight = weight + weights[cut]
  end
  return cut
end

local function split(counts, parent)
  local cut = weighted_cut(counts, parent)
  local left, right = {}, {}
  for _, bin in ipairs(parent.keys) do
    local side = component(bin, parent.axis) <= cut and left or right
    side[#side + 1] = bin
  end
  return box(counts, left), box(counts, right)
end

local function palette_boxes(counts, keys)
  local boxes = { box(counts, keys) }
  while #boxes < 254 do
    local best, score = nil, 0
    for i, candidate in ipairs(boxes) do
      if candidate.score > score then
        best, score = i, candidate.score
      end
    end
    if not best then
      break
    end
    local left, right = split(counts, boxes[best])
    boxes[best] = left
    boxes[#boxes + 1] = right
  end
  return boxes
end

local function colors(pixels, length, extra)
  local counts, keys = sample(pixels, length / 3, extra)
  local output = { "\255\255\255", "\0\0\0" }
  if #keys > 0 then
    for _, cell in ipairs(palette_boxes(counts, keys)) do
      local sum, count = cell.sum, cell.weight
      output[#output + 1] = string.char(
        math.floor(sum[1] / count + 0.5),
        math.floor(sum[2] / count + 0.5),
        math.floor(sum[3] / count + 0.5)
      )
    end
  end
  return table.concat(output)
end

local UNASSIGNED = 0xffff

local function distances()
  local values = ffi.new("uint16_t[?]", BINS)
  ffi.fill(values, BINS * 2, 255)
  return values
end

local function first_nearer(pos, old, cost, old_cost, weight)
  -- Starting at the next integer keeps ties with the earlier color.
  local crossing = (cost - old_cost + weight * (pos * pos - old * old))
    / (2 * weight * (pos - old))
  return math.floor(crossing) + 1
end

local function nearest_intervals(axis, base)
  local stride, weight = axis.stride, axis.weight
  local sites, starts, count = axis.sites, axis.starts, 0
  for pos = 0, 31 do
    local cost = axis.prior[base + pos * stride]
    if cost ~= UNASSIGNED then
      local start = 0
      while count > 0 do
        local old = sites[count]
        local old_cost = axis.prior[base + old * stride]
        start = first_nearer(pos, old, cost, old_cost, weight)
        if start > starts[count] then
          break
        end
        count = count - 1
      end
      if start < 32 then
        count = count + 1
        sites[count], starts[count] = pos, math.max(start, 0)
      end
    end
  end
  return count
end

local function nearest_line(axis, base)
  local count = nearest_intervals(axis, base)
  if count == 0 then
    return
  end
  local stride, site = axis.stride, 1
  for pos = 0, 31 do
    if site < count and pos == axis.starts[site + 1] then
      site = site + 1
    end
    local nearest = axis.sites[site]
    local bin, source = base + pos * stride, base + nearest * stride
    local delta = pos - nearest
    axis.costs[bin] = axis.prior[source] + axis.weight * delta * delta
    axis.owners[bin] = axis.ids[source]
  end
end

local function nearest_axis(prior, ids, stride, weight)
  local axis = {
    prior = prior,
    ids = ids,
    stride = stride,
    weight = weight,
    costs = distances(),
    owners = ffi.new("uint8_t[?]", BINS),
    sites = ffi.new("int[33]"),
    starts = ffi.new("int[33]"),
  }
  -- Each candidate is nearest over one interval or can be discarded.
  for block = 0, BINS - 1, stride * 32 do
    for base = block, block + stride - 1 do
      nearest_line(axis, base)
    end
  end
  return axis.costs, axis.owners
end

local function lookup(rgb)
  local bytes = ffi.cast("const uint8_t*", rgb)
  local costs, owners = distances(), ffi.new("uint8_t[?]", BINS)
  for offset = 0, #rgb - 3, 3 do
    local bin = index(bytes[offset], bytes[offset + 1], bytes[offset + 2])
    costs[bin], owners[bin] = 0, offset / 3
  end
  -- Weighted squared RGB distance separates into one pass per channel.
  costs, owners = nearest_axis(costs, owners, 1, 1)
  costs, owners = nearest_axis(costs, owners, 32, 3)
  local _, final = nearest_axis(costs, owners, 1024, 2)
  return ffi.string(final, BINS)
end

function M.build(pixels, length, extra)
  local rgb = colors(pixels, length, extra)
  return lookup(rgb) .. rgb
end

function M.unpack(bytes)
  local rgb = ffi.cast("const uint8_t*", bytes) + BINS
  local count = (#bytes - BINS) / 3
  local definitions = {}
  for color = 0, count - 1 do
    local pos = color * 3
    definitions[#definitions + 1] = ("#%d;2;%d;%d;%d"):format(
      color,
      math.floor(rgb[pos] * 100 / 255 + 0.5),
      math.floor(rgb[pos + 1] * 100 / 255 + 0.5),
      math.floor(rgb[pos + 2] * 100 / 255 + 0.5)
    )
  end
  return ffi.cast("const uint8_t*", bytes), count, table.concat(definitions)
end

return M
