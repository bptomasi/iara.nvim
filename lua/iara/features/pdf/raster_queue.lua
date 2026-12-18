--- Prioritize visible PDF pages over detail and prefetch work.
local M = {}

function M.scroll_delay(view)
  return view.scrolled_at and 120 - (vim.uv.now() - view.scrolled_at) or 0
end

local function urgent_raster(view, pages, visible, work)
  for index = 1, visible do
    local page = pages[index]
    local size = work.step_upgrade(view, page)
    if
      size or (not view.rasters[page] and view.raster_recovery[page] ~= false)
    then
      return page, size
    end
  end
end

local function cancel_obsolete(view, wanted, urgent)
  if view.batch then
    local batch = view.batch
    local working = batch.next
    local obsolete = batch.next <= batch.last and not wanted[batch.next]
    -- A streamed batch on the visible page can deliver it directly.
    if (urgent and urgent ~= working) or view.zoom_at or obsolete then
      batch.cancelled = true
      view.job:cancel("PDF viewport moved")
    end
  elseif
    (urgent and urgent ~= view.loading)
    or not wanted[view.loading]
    or (view.rasters[view.loading] and M.scroll_delay(view) > 0)
  then
    view.job:cancel("PDF viewport moved")
  end
end

function M.first_idle(view, pages, visible, size_for)
  for index = visible + 1, #pages do
    local page = pages[index]
    local size = size_for(view, page)
    local entry = view.rasters[page]
    local upgrade = page == view.next_page
      and entry
      and entry.size < size
      and entry.failed_size ~= size
    if
      (not entry or upgrade)
      and view.raster_recovery[page] == nil
      and view.prefetch_failed[page] ~= size
    then
      return page, size
    end
  end
end

function M.batch_end(view, wanted, first, size, size_for)
  local last = first
  for page = first + 1, first + 2 do
    if
      not wanted[page]
      or view.rasters[page]
      or view.raster_recovery[page] ~= nil
      or size_for(view, page) ~= size
      or view.prefetch_failed[page] == size
    then
      break
    end
    last = page
  end
  return last
end

local function load_visible(view, pages, count, first, work, upgrade)
  local size = upgrade or view.raster_recovery[first]
  if size then
    return work.load(view, first, false, size)
  end
  size = work.visible_size(view, first)
  -- Page one can reuse the shared preview raster on the single-page path.
  if
    first > 1
    and count > 1
    and not view.zoom_at
    and view.prefetch_failed[first] ~= size
  then
    local visible = {}
    for index = 1, count do
      visible[pages[index]] = true
    end
    local last = M.batch_end(view, visible, first, size, work.visible_size)
    if last > first then
      return work.batch(view, first, last, size)
    end
  end
  return work.load(view, first, false, size)
end

function M.dispatch(view, pages, wanted, visible, neighbor, work)
  work.trim(view, wanted)
  local urgent, size = urgent_raster(view, pages, visible, work)
  if not urgent and not view.zoom_at then
    work.warm(view, neighbor)
  end
  if view.job then
    local working = view.batch and view.batch.next or view.loading
    if not (urgent and urgent ~= working and work.preempt(view)) then
      return cancel_obsolete(view, wanted, urgent)
    end
  end
  if urgent then
    return load_visible(view, pages, visible, urgent, work, size)
  end
  if view.retiring or view.zoom_at or (view.detail and view.detail.work) then
    return
  end
  if view.picture_retry and work.retry_picture(view) then
    return
  end
  local sharpen = work.sharpen(view, pages, visible)
  if sharpen then
    return work.load(view, sharpen)
  end
  work.prefetch(view, pages, wanted, visible)
end

return M
