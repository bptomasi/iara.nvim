--- Render and reuse native-resolution PDF crops within a fixed cache budget.
local geometry = require("iara.features.pdf.geometry")
local graphics = require("iara.features.pdf.graphics")
local source = require("iara.features.pdf.source")
local M = {}
local cache_limit = 24 * 1024 * 1024
local cache_entries = 4

function M.new(path, dir, ready, current)
  return {
    path = path,
    dir = dir,
    ready = ready,
    current = current,
    sequence = 0,
    cache = {},
    bytes = 0,
  }
end

function M.discard(entry)
  if entry.path then
    graphics.forget(entry.path)
    vim.uv.fs_unlink(entry.path)
    entry.path = nil
  elseif entry.job and not entry.cancelled then
    entry.cancelled = true
    entry.job:cancel("PDF detail viewport moved")
  end
end

local function remove(state, index)
  local entry = table.remove(state.cache, index)
  state.bytes = state.bytes - entry.bytes
  return entry
end

local function remember(state, entry)
  if not entry.path or state.closed then
    return M.discard(entry)
  end
  table.insert(state.cache, entry)
  state.bytes = state.bytes + entry.bytes
  while state.bytes > cache_limit or #state.cache > cache_entries do
    M.discard(remove(state, 1))
  end
end

function M.prune(state, pane, first, last)
  if not state then
    return
  end
  for page, entry in pairs(pane.detail or {}) do
    if not first or page < first or page > last then
      pane.detail[page] = nil
      remember(state, entry)
    end
  end
  local work = state.work
  if not first and work and work.ahead and work.pane == pane then
    M.discard(work)
  end
end

function M.close(state, panes)
  if not state then
    return
  end
  state.closed = true
  for _, pane in pairs(panes) do
    M.prune(state, pane)
  end
  if state.work then
    M.discard(state.work)
  end
  while #state.cache > 0 do
    M.discard(remove(state, #state.cache))
  end
end

local function variant(page, slot, cell)
  return table.concat({
    page,
    slot.width,
    slot.height,
    slot.visible_width,
    cell.cell_width,
    cell.cell_height,
  }, ":")
end

local function covers(entry, key, first, last, shape)
  return entry
    and not entry.cancelled
    and entry.key == key
    and entry.crop.first <= first
    and entry.crop.last >= last
    and entry.crop.x <= shape.offset
    and entry.crop.x + entry.crop.width >= shape.offset + shape.width
end

local function cached(state, key, first, last, shape)
  for index = #state.cache, 1, -1 do
    if covers(state.cache[index], key, first, last, shape) then
      return index
    end
  end
end

local function attach(state, pane, page, entry)
  local previous = pane.detail[page]
  if previous then
    remember(state, previous)
  end
  pane.detail[page] = entry
end

local function finish(state, entry, path, bytes)
  state.work, entry.job, entry.pane = nil, nil, nil
  local current = not state.closed and (not state.current or state.current())
  if path then
    entry.path = path
    entry.bytes = bytes or entry.crop.width * entry.crop.height * 3
    if not current or entry.cancelled then
      M.discard(entry)
    elseif entry.ahead then
      remember(state, entry)
      if entry.path then
        graphics.warm_zoom(entry.path, entry.warm)
      end
      entry.warm = nil
    end
  elseif entry.ahead and not entry.cancelled then
    state.failed_ahead = entry
  end
  if current then
    state.ready()
  end
end

local function start(state, pane, page, entry)
  if not entry.ahead then
    attach(state, pane, page, entry)
  end
  state.sequence = state.sequence + 1
  state.work = entry
  local prefix = ("%s/detail-%d"):format(state.dir, state.sequence)
  entry.job = source.crop(
    state.path,
    page,
    prefix,
    entry.crop,
    function(path, _, bytes)
      finish(state, entry, path, bytes)
    end
  )
end

local function crop_view(slot, cell, crop, first, last)
  return {
    raster_pixels = geometry.crop_pixels(slot, cell, crop),
    skip = first - crop.first,
    rows = last - first,
  }
end

local function warm_view(slot, cell, crop, first, last)
  -- Allow a wheel step past the predicted position without encoding
  -- the entire margin of a large crop.
  first = math.max(crop.first, first - 3)
  last = math.min(crop.last, last + 3)
  return crop_view(slot, cell, crop, first, last)
end

local function usable(entry, slot, screen, first, last)
  return entry
    and (
      not screen.moving
      or graphics.zoom_ready(
        entry.path,
        crop_view(slot, screen.cell, entry.crop, first, last)
      )
    )
end

function M.picture(state, pane, page, slot, screen)
  local first, last = geometry.visible(slot, screen)
  if first >= last or not geometry.needs_detail(slot, screen.cell) then
    return
  end
  pane.detail = pane.detail or {}
  local entry = pane.detail[page]
  local key = variant(page, slot, screen.cell)
  local shape = geometry.pixels(slot, screen.cell)
  if covers(entry, key, first, last, shape) then
    return entry.path and entry
  end
  if entry and state.work == entry then
    M.discard(entry)
  end
  local index = cached(state, key, first, last, shape)
  local next_crop = index and state.cache[index]
  -- Use a prepared crop during motion only when its visible bands are ready.
  if usable(next_crop, slot, screen, first, last) then
    attach(state, pane, page, remove(state, index))
    return next_crop
  end
  if screen.moving then
    return
  end
  if state.work or not screen.settled then
    return
  end
  local crop = geometry.detail(slot, screen, first, last)
  if crop then
    start(state, pane, page, {
      key = key,
      crop = crop,
    })
  end
end

function M.prefetch(state, pane, page, slot, screen, first, last)
  if state.work or first >= last then
    return
  end
  local key = variant(page, slot, screen.cell)
  local shape = geometry.pixels(slot, screen.cell)
  local entry = pane.detail and pane.detail[page]
  if
    covers(entry, key, first, last, shape)
    or covers(state.failed_ahead, key, first, last, shape)
    or cached(state, key, first, last, shape)
  then
    return
  end
  local crop = geometry.detail(slot, screen, first, last)
  if crop then
    start(state, pane, page, {
      key = key,
      crop = crop,
      pane = pane,
      ahead = true,
      warm = warm_view(slot, screen.cell, crop, first, last),
    })
  end
end

return M
