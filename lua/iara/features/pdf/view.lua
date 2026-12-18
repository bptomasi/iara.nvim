--- Read-only PDF buffer with native window scrolling and a small raster cache.
local reading_store = require("iara.features.pdf.reading")
local disk = require("iara.features.pdf.disk")
local source = require("iara.features.pdf.source")
local Document = require("iara.features.pdf.document")
local graphics = require("iara.features.pdf.graphics")
local layout = require("iara.features.pdf.layout")
local geometry = require("iara.features.pdf.geometry")
local detail = require("iara.features.pdf.detail")
local scrollbar = require("iara.features.pdf.scrollbar")
local raster_cache = require("iara.features.pdf.raster_cache")
local raster_queue = require("iara.features.pdf.raster_queue")
local search_ui = require("iara.features.pdf.search_ui")
local scroll_delay = raster_queue.scroll_delay
local api = vim.api

local M = {}
local CACHE_PAGES = 6
local CACHE_BYTES = 24 * 1024 * 1024
local ENDPOINT_PREFETCH_DELAY_MS = 200
local refresh
local go
local zoom_step = 25
local views, pointer_views = {}, {}
local pointer_listener
local drag
local follow_selection
local update_native_selection
local map_selection_keys
local show_selection_menu

local function unwatch_pointer(buf)
  pointer_views[buf] = nil
  if drag and drag.view.buf == buf then
    drag = nil
  end
  if pointer_listener and not next(pointer_views) then
    vim.on_key(nil, pointer_listener)
    pointer_listener = nil
  end
end

local function end_selection(view, win)
  local selection = view.selections[win]
  if selection then
    selection:close()
    view.selections[win] = nil
    graphics.clear_selection(win)
  end
end

local function clear_selections(view)
  for win in pairs(view.selections) do
    end_selection(view, win)
  end
end

local function replace(view, lines)
  local options = vim.bo[view.buf]
  options.modifiable = true
  api.nvim_buf_set_lines(view.buf, 0, -1, false, lines)
  options.modified = false
  options.modifiable = false
end

local function show_text(view, body)
  local header = view.name
  if view.info then
    header = ("%s  ·  %d/%d  ·  j/k page  ·  :N go to  ·  q close"):format(
      header,
      view.page,
      view.info.count
    )
  end
  replace(view, vim.list_extend({ header, "" }, body))
  for _, win in ipairs(vim.fn.win_findbuf(view.buf)) do
    api.nvim_win_set_cursor(win, { 1, 0 })
  end
end

local function text_page(view)
  if view.job then
    view.job:cancel("PDF page changed")
    return
  end
  local page = view.page
  view.text_loaded_page = nil
  show_text(view, { "Loading page…" })
  view.job = source.text(view.path, page, function(lines, err)
    view.job = nil
    if view.closed or not view.document:check() then
      return
    end
    -- A quick reversal may return to the same page before cancellation
    -- completes. The source reports cancellation as two nil values.
    if page ~= view.page or (not lines and not err) then
      return text_page(view)
    end
    view.text_loaded_page = lines and page or nil
    show_text(view, lines or { err or "Could not extract PDF text." })
    search_ui.text(view)
  end)
end

local function clear_pictures(view)
  for win, pictures in pairs(view.pictures) do
    graphics.clear_selection(win)
    graphics.clear(pictures)
    view.pictures[win] = nil
  end
end

local function window_layout(view, win)
  if view.virtual then
    return view.panes[win]
  end
  return view
end

local function get_pane(view, win)
  local pane = view.panes[win]
  if not pane then
    pane = { zoom = 100, zoom_direction = 1 }
    view.panes[win] = pane
  end
  return pane
end

local function unmap_selection_keys(view)
  if view.selection_keys then
    local keys = { "v", "y", "<C-r>", "h", "l", "<Left>", "<Right>" }
    for _, lhs in ipairs(keys) do
      vim.keymap.del("n", lhs, { buffer = view.buf })
    end
    view.selection_keys = nil
  end
  if view.ask_key then
    vim.keymap.del("n", "<leader>ai", { buffer = view.buf })
    view.ask_key = nil
  end
end

local function unmap_scroll_keys(view)
  for _, lhs in ipairs(view.scroll_keys) do
    pcall(vim.keymap.del, "n", lhs, { buffer = view.buf })
  end
  view.scroll_keys = {}
end

local function use_text(view, reason, page)
  clear_selections(view)
  search_ui.reset(view)
  unmap_selection_keys(view)
  unmap_scroll_keys(view)
  clear_pictures(view)
  detail.close(view.detail, view.panes)
  local windows = vim.fn.win_findbuf(view.buf)
  local display = windows[1]
  local pane = display and window_layout(view, display)
  if page then
    view.page = page
  elseif pane and pane.pages then
    local row = view.virtual and view.tops[display]
      or api.nvim_win_get_cursor(display)[1]
    view.page = layout.page_at(pane.pages, row)
  end
  view.pages, view.panes, view.graphical = nil, {}, false
  unwatch_pointer(view.buf)
  for _, win in ipairs(windows) do
    vim.w[win].iara_pdf_page = nil
  end
  if reason then
    vim.notify("Iara PDF: " .. tostring(reason), vim.log.levels.WARN)
  end
  vim.keymap.set("n", "j", function()
    go(view, view.page + vim.v.count1)
  end, { buffer = view.buf, desc = "Next PDF page" })
  vim.keymap.set("n", "k", function()
    go(view, view.page - vim.v.count1)
  end, { buffer = view.buf, desc = "Previous PDF page" })
  view.scroll_keys = { "j", "k" }
  text_page(view)
end

local function enqueue(view, moving)
  if view.closed or view.pending then
    return
  end
  view.pending = true
  local function update()
    view.pending = false
    if moving then
      view.motion_at = vim.uv.now()
    end
    if view.graphical and not view.closed then
      refresh(view)
    end
  end
  local remaining = view.motion_at and 12 - (vim.uv.now() - view.motion_at)
  if moving and remaining and remaining > 0 then
    vim.defer_fn(update, remaining)
  else
    vim.schedule(update)
  end
end

local function display_size(view, slot)
  return math.max(slot.width * view.cell_width, slot.height * view.cell_height)
end

local function slot_size(view, slot)
  local longest = display_size(view, slot)
  return math.min(
    geometry.raster_limit,
    math.max(768, math.ceil(longest / 256) * 256)
  )
end

local function raster_size(view, page)
  return slot_size(view, view.slots[page])
end

local function visible_size(view, page)
  local size = raster_size(view, page)
  if view.step_slot and page == view.page_step.page then
    return size
  end
  return scroll_delay(view) > 0 and math.min(768, size) or size
end

local function prefetch_size(view, page)
  local size = visible_size(view, page)
  if page == view.next_page then
    return size
  end
  -- Keep a short run at reading resolution so Poppler can stream it
  -- in one pass. Bound speculative work at high zoom.
  for _, neighbor in ipairs(view.upcoming) do
    if neighbor.page == page then
      return math.min(2304, size)
    end
  end
  return math.min(1536, size)
end

local function step_upgrade(view, page)
  local slot = view.step_slot
  local raster = view.rasters[page]
  if not slot or page ~= view.page_step.page or not raster then
    return
  end
  local minimum = math.min(geometry.raster_limit, display_size(view, slot))
  local size = slot_size(view, slot)
  if
    raster.size < minimum
    and raster.failed_size ~= size
    and view.raster_recovery[page] == nil
  then
    return size
  end
end

local function discard(entry)
  if package.loaded["iara.features.pdf.monochrome"] then
    require("iara.features.pdf.monochrome").discard(entry)
  end
  graphics.forget(entry.path)
  vim.uv.fs_unlink(entry.path)
  if entry.fallback then
    discard(entry.fallback)
  end
end

local function raster_format(view, size)
  if
    view.virtual or (size > source.fast_png_threshold and graphics.local_rgb())
  then
    return "ppm"
  end
  return "png"
end

local function raster_prefix(view, page, size)
  return ("%s/page-%d-%d"):format(view.dir, page, size)
end

local function store_page(view, page, size, path, bytes)
  local previous = view.rasters[page]
  view.rasters[page] = {
    page = page,
    path = path,
    size = size,
    bytes = bytes,
    touched = view.tick,
  }
  if previous then
    if previous.fallback then
      discard(previous.fallback)
    end
    if package.loaded["iara.features.pdf.monochrome"] then
      require("iara.features.pdf.monochrome").discard(previous)
    end
    graphics.retain(previous.path, path, previous.size)
    vim.uv.fs_unlink(previous.path)
  end
end

local function clear_raster_work(view)
  view.job, view.loading, view.batch, view.raster_work = nil, nil, nil, nil
end

local function finish_raster_work(view, request)
  if view.retiring == request then
    view.retiring = nil
    enqueue(view)
  elseif view.raster_work == request then
    clear_raster_work(view)
    return true
  end
  return false
end

local function preempt_raster(view)
  local request, job = view.raster_work, view.job
  if not request or view.retiring then
    return false
  end
  -- Allow one cancelling process to drain while the visible page renders.
  view.retiring, request.cancelled = request, true
  clear_raster_work(view)
  job:cancel("PDF viewport moved")
  return true
end

local function recover_raster(view, page, size, reason)
  view.recovery_slots[page] = view.slots[page]
  if view.raster_recovery[page] == nil and size > 256 then
    view.raster_recovery[page] = math.max(256, math.floor(size / 2))
  else
    view.raster_recovery[page] = false
    vim.notify(
      ("Iara PDF: page %d could not be rendered. %s"):format(page, reason),
      vim.log.levels.WARN
    )
  end
  enqueue(view)
end

local function finish_picture_retry(view, page, request, path, err, bytes)
  local failure = request.picture_retry
  if view.rasters[page] ~= failure.raster then
    if path then
      vim.uv.fs_unlink(path)
    end
  elseif path then
    failure.raster.fallback =
      { path = path, bytes = bytes, size = request.size }
  elseif err then
    failure.final = true
  end
  enqueue(view)
end

local function publish_page_cache(view, request, path, bytes)
  local identity = request.identity
  if
    identity and identity == raster_cache.identity(view.path, request.format)
  then
    raster_cache.publish(identity, path, request.format, request.size, bytes)
  end
end

local function accept_page(view, page, request, path, bytes)
  if not request.cached then
    disk.store(view, page, request.size, path)
  end
  store_page(view, page, request.size, path, bytes)
  publish_page_cache(view, request, path, bytes)
end

local function finish_page(view, page, request, path, err, bytes)
  if not finish_raster_work(view, request) then
    if path then
      vim.uv.fs_unlink(path)
    end
    return
  end
  if view.closed or not view.document:check() then
    return
  end
  if not view.graphical then
    return text_page(view)
  end
  if request.picture_retry then
    return finish_picture_retry(view, page, request, path, err, bytes)
  end
  local previous = view.rasters[page]
  if err and not previous and not request.optional then
    if request.slot ~= view.slots[page] then
      return enqueue(view)
    end
    return recover_raster(view, page, request.size, err)
  end
  if path then
    accept_page(view, page, request, path, bytes)
  elseif err and previous then
    previous.failed_size = request.size
  elseif err then
    view.prefetch_failed[page] = request.size
  end
  enqueue(view)
end

local function link_cached_page(view, page, request, prefix)
  if not request.identity or view.rasters[page] then
    return false
  end
  -- A higher-resolution Poppler run must never overwrite the shared inode.
  local path = prefix .. "-cached." .. request.format
  local size = request.size
  local cached, bytes =
    raster_cache.link(request.identity, path, size, size * 0.75)
  if not cached then
    return false
  end
  store_page(view, page, cached, path, bytes)
  return true
end

local function render_page(view, page, request, prefix)
  view.job = source.raster(
    view.path,
    page,
    prefix,
    request.size,
    function(path, err, bytes)
      finish_page(view, page, request, path, err, bytes)
    end,
    request.format
  )
end

local function fetch_page(view, page, request, prefix)
  view.loading, view.raster_work = page, request
  if request.picture_retry then
    return render_page(view, page, request, prefix)
  end
  local target = prefix .. "." .. request.format
  local function complete(bytes, cancelled)
    if
      not bytes
      and not cancelled
      and not view.closed
      and view.raster_work == request
    then
      return render_page(view, page, request, prefix)
    end
    request.cached = true
    finish_page(view, page, request, bytes and target, nil, bytes)
  end
  local bytes, job =
    disk.link(view, page, request.size, request.format, target, complete)
  if job then
    view.job = job
  else
    complete(bytes)
  end
end

local function load_page(view, page, optional, size, picture_retry)
  size = size or raster_size(view, page)
  local prefix = raster_prefix(view, page, size)
  local format = raster_format(view, size)
  local identity = page == 1
    and not picture_retry
    and view.raster_recovery[page] == nil
    and raster_cache.identity(view.path, format)
  local request = {
    identity = identity,
    size = size,
    format = format,
    optional = optional,
    slot = view.slots[page],
    picture_retry = picture_retry,
  }
  if link_cached_page(view, page, request, prefix) then
    return enqueue(view)
  end
  -- A retiring render can still clean up its own output after a retry starts.
  view.raster_serial = (view.raster_serial or 0) + 1
  prefix = prefix .. "-" .. view.raster_serial
  fetch_page(view, page, request, prefix)
end

local function raster_bytes(entry)
  return entry.bytes + (entry.fallback and entry.fallback.bytes or 0)
end

local function keep_endpoint(view, entry)
  return (entry.page == 1 or entry.page == view.info.count)
    and raster_bytes(entry) <= CACHE_BYTES / 3
end

local function update_cache(view, wanted)
  local entries, total = {}, 0
  for page, entry in pairs(view.rasters) do
    if wanted[page] then
      entry.touched = view.tick
    else
      entries[#entries + 1] = entry
      total = total + raster_bytes(entry)
    end
  end
  if #entries <= CACHE_PAGES and total <= CACHE_BYTES then
    return
  end
  table.sort(entries, function(a, b)
    local first, second = keep_endpoint(view, a), keep_endpoint(view, b)
    if first ~= second then
      return first
    end
    return a.touched > b.touched
  end)
  local bytes = 0
  for i, entry in ipairs(entries) do
    bytes = bytes + raster_bytes(entry)
    if i > CACHE_PAGES or bytes > CACHE_BYTES then
      discard(entry)
      view.rasters[entry.page] = nil
    end
  end
end

local function publish_batch_page(view, batch, page, raster)
  if batch.published[page] then
    return true
  end
  local target = raster_prefix(view, page, batch.size) .. "." .. batch.format
  if not raster or not vim.uv.fs_rename(raster.path, target) then
    return false
  end
  disk.store(view, page, batch.size, target)
  store_page(view, page, batch.size, target, raster.bytes)
  batch.published[page] = true
  while batch.published[batch.next] do
    batch.next = batch.next + 1
  end
  return true
end

local function batch_current(view, batch)
  return not view.closed
    and view.graphical
    and not batch.cancelled
    and view.document:check()
end

local function batch_result(view, batch, pages)
  if not finish_raster_work(view, batch) then
    return vim.fn.delete(batch.dir, "rf")
  end
  if batch_current(view, batch) then
    for page = batch.first, batch.last do
      if not publish_batch_page(view, batch, page, pages[page]) then
        view.prefetch_failed[page] = batch.size
      end
    end
  end
  vim.fn.delete(batch.dir, "rf")
  if not view.closed and not view.graphical then
    return text_page(view)
  end
  enqueue(view)
end

local function batch_dir(view, first, last, size, format)
  -- Large PNGs go through the single-page writer for faster compression.
  if format == "png" and size > source.fast_png_threshold then
    return
  end
  last = disk.batch_end(view, first, last, size, format)
  if last <= first then
    return
  end
  local dir = vim.uv.fs_mkdtemp(view.dir .. "/batch-XXXXXX")
  return dir, last
end

local function start_batch(view, first, last, size, optional)
  local format = raster_format(view, size)
  local dir, stop = batch_dir(view, first, last, size, format)
  if not dir then
    return load_page(view, first, optional, size)
  end
  local batch = {
    dir = dir,
    first = first,
    last = stop,
    next = first,
    published = {},
    size = size,
    format = format,
  }
  view.batch, view.raster_work = batch, batch
  view.job = source.batch(
    view.path,
    first,
    stop,
    dir,
    size,
    batch.format,
    function(pages)
      batch_result(view, batch, pages)
    end,
    function(page, raster)
      if
        batch_current(view, batch)
        and publish_batch_page(view, batch, page, raster)
      then
        enqueue(view)
      end
    end
  )
end

local function prefetch(view, queue, wanted, visible_count)
  local first, size =
    raster_queue.first_idle(view, queue, visible_count, prefetch_size)
  if not first then
    return
  end

  -- Poppler processes batches in ascending order. Going back, render
  -- the nearest previous page first even if another page is missing.
  if view.detail_direction ~= -1 and first ~= 1 then
    local last =
      raster_queue.batch_end(view, wanted, first, size, prefetch_size)
    if last > first then
      return start_batch(view, first, last, size, true)
    end
  end
  load_page(view, first, true, size)
end

local function settle_after_scroll(view)
  local remaining = scroll_delay(view)
  if view.closed or remaining <= 0 then
    return false
  end
  if not view.settle_pending then
    view.settle_pending = true
    vim.defer_fn(function()
      view.settle_pending = false
      if not settle_after_scroll(view) then
        enqueue(view)
      end
    end, remaining)
  end
  return true
end

local function warm_next(view, neighbor)
  local raster = neighbor and view.rasters[neighbor.page]
  if not raster then
    return
  end
  local slot, backward = neighbor.slot, neighbor.backward
  if neighbor.page == view.next_page and scroll_delay(view) <= 0 then
    local minimum = math.min(geometry.raster_limit, display_size(view, slot))
    if
      raster.size < minimum and raster.failed_size ~= slot_size(view, slot)
    then
      return
    end
  end
  local warmed = raster.warmed
  if
    warmed
    and warmed.slot == slot
    and warmed.offset == slot.offset
    and warmed.backward == backward
  then
    return
  end
  raster.warmed = { slot = slot, offset = slot.offset, backward = backward }
  graphics.warm(raster.path, slot, backward)
end

local function warm_neighbors(view, neighbor)
  warm_next(view, neighbor)
  if not view.virtual or scroll_delay(view) > 0 then
    return
  end
  for _, upcoming in ipairs(view.upcoming) do
    local raster = view.rasters[upcoming.page]
    if not raster or raster.size < display_size(view, upcoming.slot) then
      break
    end
    warm_next(view, upcoming)
  end
end

local function sharpen_page(view, queue, visible_count)
  for index = 1, visible_count do
    local page = queue[index]
    local entry = view.rasters[page]
    local size = raster_size(view, page)
    if
      entry
      and view.raster_recovery[page] == nil
      and size > entry.size
      and size ~= entry.failed_size
      and graphics.ready(entry.path, view.slots[page])
    then
      return scroll_delay(view) <= 0 and page or nil
    end
  end
end

local function retry_picture(view)
  local retry = view.picture_retry
  if not retry or view.rasters[retry.page] ~= retry.raster then
    return false
  end
  local size = math.max(256, math.floor(retry.raster.size / 2))
  load_page(view, retry.page, false, size, retry)
  return true
end

local raster_work = {
  trim = update_cache,
  warm = warm_neighbors,
  load = load_page,
  batch = start_batch,
  preempt = preempt_raster,
  visible_size = visible_size,
  step_upgrade = step_upgrade,
  sharpen = sharpen_page,
  retry_picture = retry_picture,
  prefetch = prefetch,
}

local function dimensions(windows)
  local cols, rows = math.huge, math.huge
  for _, win in ipairs(windows) do
    cols = math.min(cols, api.nvim_win_get_width(win))
    rows = math.min(rows, api.nvim_win_get_height(win))
  end
  return cols, math.max(1, rows - 3)
end

local function arrange_native(view, windows)
  local cols, rows = dimensions(windows)
  local size = graphics.size()
  if
    view.cols == cols
    and view.rows == rows
    and view.cell_width == size.cell_width
    and view.cell_height == size.cell_height
    and view.layout_zoom == view.zoom
  then
    return
  end
  local saved = {}
  for _, win in ipairs(windows) do
    saved[win] = (view.positions and view.positions[win])
      or view.hidden_position
      or api.nvim_win_call(win, vim.fn.winsaveview)
    view.hidden_position = nil
  end
  view.positions = nil
  local previous = view.pages
  local pages, lines =
    layout.arrange(view.info, cols, rows, view.zoom, false, size)
  clear_pictures(view)
  view.pages, view.cols, view.rows = pages, cols, rows
  view.cell_width, view.cell_height = size.cell_width, size.cell_height
  view.layout_zoom = view.zoom
  replace(view, lines)
  for win, position in pairs(saved) do
    position.lnum = layout.relocate(previous, pages, position.lnum)
    position.topline = layout.relocate(previous, pages, position.topline)
    position.col, position.leftcol = 0, 0
    api.nvim_win_call(win, function()
      vim.fn.winrestview(position)
    end)
  end
end

local function arrange_pane(view, win, size)
  local pane = get_pane(view, win)
  local cols = api.nvim_win_get_width(win)
  local rows = math.max(1, api.nvim_win_get_height(win) - 3)
  if
    pane.cols == cols
    and pane.rows == rows
    and pane.cell_width == size.cell_width
    and pane.cell_height == size.cell_height
    and pane.layout_zoom == pane.zoom
  then
    return
  end
  local pages, _, last =
    layout.arrange(view.info, cols, rows, pane.zoom, true, size)
  detail.prune(view.detail, pane)
  local previous = pane.pages or (view.anchor and view.anchor.pages)
  local top = view.tops[win] or (view.anchor and view.anchor.top) or 1
  pane.pages, pane.last_row = pages, last
  pane.cols, pane.rows, pane.layout_zoom = cols, rows, pane.zoom
  pane.cell_width, pane.cell_height = size.cell_width, size.cell_height
  view.tops[win] = layout.relocate(previous, pages, top)
end

local function arrange(view, windows)
  if not view.virtual then
    return arrange_native(view, windows)
  end
  local size = graphics.size()
  view.cell_width, view.cell_height = size.cell_width, size.cell_height
  for _, win in ipairs(windows) do
    arrange_pane(view, win, size)
  end
  if not view.virtual_grid then
    replace(view, { "" })
    view.virtual_grid = true
  end
end

local function topline(view, win)
  if view.virtual then
    return view.tops[win] or 1
  end
  return vim.fn.getwininfo(win)[1].topline
end

local function use_detail_rect(view, rect, slot, tile)
  rect.y = rect.y + tile.crop.first
  rect.height = tile.crop.last - tile.crop.first
  rect.width, rect.offset = rect.visible_width, nil
  local cell = { cell_width = view.cell_width, cell_height = view.cell_height }
  rect.raster_pixels = geometry.crop_pixels(slot, cell, tile.crop)
  rect.on_error = function()
    detail.discard(tile)
    enqueue(view)
  end
end

local function recover_picture(view, target, reason)
  local win, page = target.win, target.page
  if
    view.closed
    or view.rasters[page] ~= target.raster
    or not view.document:check()
  then
    return
  end
  local pictures = view.pictures[win]
  if pictures and pictures[page] then
    pictures[page].image:clear()
    pictures[page] = nil
  end
  local failures = view.picture_failures[win] or {}
  view.picture_failures[win] = failures
  target.final = target.fallback or target.raster.size <= 256
  failures[page] = target
  if target.final then
    vim.notify(
      ("Iara PDF: page %d could not be drawn. %s"):format(page, reason),
      vim.log.levels.WARN
    )
  end
  enqueue(view)
end

local function page_rect(view, target, x, tile)
  local win, page, slot = target.win, target.page, target.slot
  local pane = view.panes[win]
  local rect = {
    x = x,
    y = slot.row - 1,
    width = slot.width,
    visible_width = slot.visible_width,
    offset = slot.offset,
    height = slot.height,
    scrollbar = pane and function()
      return pane.bar
    end or nil,
    topline = function()
      return view.presented[win]
    end,
    selection = function()
      return search_ui.marks(view, win, page)
    end,
    selection_slot = slot,
    selection_crop = tile and tile.crop,
    monochrome = view.virtual and function()
      return view.monochrome[win]
    end or nil,
    on_ready = function()
      enqueue(view)
    end,
  }
  rect.on_error = function(reason)
    local current = view.pictures[win] and view.pictures[win][page]
    if current and current.rect == rect then
      recover_picture(view, target, reason)
    end
  end
  if tile then
    use_detail_rect(view, rect, slot, tile)
  end
  return rect
end

local function picture_failure(view, win, page, slot, raster)
  local failures = view.picture_failures[win]
  local failed = failures and failures[page]
  if not failed then
    return
  end
  if
    failed.slot ~= slot
    or failed.offset ~= slot.offset
    or failed.raster ~= raster
  then
    failures[page] = nil
    return
  end
  return failed
end

local function display_path(view, win, raster, tile)
  if tile then
    return tile.path
  end
  if view.monochrome[win] and not view.virtual then
    local mono = require("iara.features.pdf.monochrome").path(raster, function()
      enqueue(view)
    end)
    return mono or raster.path
  end
  return raster.path
end

local function place_page(view, pictures, target, path, tile)
  local win, page, slot = target.win, target.page, target.slot
  local x = math.floor((api.nvim_win_get_width(win) - slot.visible_width) / 2)
  local current = pictures[page]
  if
    current
    and current.x == x
    and current.path == path
    and current.slot == slot
    and current.offset == slot.offset
  then
    return
  end
  if current then
    current.image:clear()
    pictures[page] = nil
  end
  local rect = page_rect(view, target, x, tile)
  local ok, picture = pcall(graphics.picture, path, win, view.buf, rect)
  if not ok then
    if tile then
      return rect.on_error(picture)
    end
    return recover_picture(view, target, picture)
  end
  pictures[page] = {
    x = x,
    image = picture,
    path = path,
    slot = slot,
    rect = rect,
    offset = slot.offset,
  }
end

local function draw_page(view, win, page, slot, pictures, tile)
  local raster = view.rasters[page]
  if not raster then
    return
  end
  local failed = picture_failure(view, win, page, slot, raster)
  if failed and failed.final then
    return
  end
  if failed and not raster.fallback then
    view.picture_retry = view.picture_retry or failed
    return
  end
  local fallback = failed and raster.fallback
  tile = not fallback and tile or nil
  local path = display_path(view, win, fallback or raster, tile)
  place_page(view, pictures, {
    win = win,
    page = page,
    slot = slot,
    raster = raster,
    offset = slot.offset,
    fallback = fallback ~= nil,
  }, path, tile)
end

local function page_failed(view, win, page)
  if view.raster_recovery[page] == false then
    return true
  end
  local pane = window_layout(view, win)
  local slot = pane and pane.pages and pane.pages[page]
  local failed = slot
    and picture_failure(view, win, page, slot, view.rasters[page])
  return failed and failed.final or false
end

local function set_page_counter(view, win, first)
  local mode = view.selections[win] and " SELECT " or ""
  local counter = ("%s %d/%d "):format(mode, first, view.info.count)
  if page_failed(view, win, first) then
    counter = counter .. "· Render failed "
  end
  if vim.w[win].iara_pdf_page ~= counter then
    vim.w[win].iara_pdf_page = counter
    api.nvim__redraw({ win = win, statusline = true, flush = false })
  end
end

local function clamp_zoom(value, virtual)
  return math.max(50, math.min(virtual and 600 or 300, value))
end

local function zoom_rect(view, win, pane, slot, width, height, visible)
  local offset = math.max(0, topline(view, win) - slot.row)
  local skip = math.max(0, math.floor(offset * height / slot.height + 0.5) - 1)
  return {
    width = width,
    height = height,
    visible_width = visible,
    offset = scrollbar.offset(width, visible, pane.pan),
    skip = skip,
    rows = api.nvim_win_get_height(win),
  }
end

local function prepare_zoom(view, win, pane, page)
  local entry = view.rasters[page]
  local slot = pane.pages[page]
  if
    not entry
    or entry.hint == slot
    or win ~= api.nvim_get_current_win()
    or scroll_delay(view) > 0
    or not graphics.ready(entry.path, slot)
  then
    return
  end
  entry.hint = slot
  local scale = clamp_zoom(pane.zoom + zoom_step * pane.zoom_direction, true)
  local ratio = view.info.ratios[page] or 210 / 297
  local width, height, visible =
    graphics.fit(ratio, math.max(1, pane.cols - 2), pane.rows, scale, true)
  if width == slot.width and height == slot.height then
    return
  end
  vim.defer_fn(function()
    if
      not view.closed
      and view.panes[win] == pane
      and pane.pages[page] == slot
      and view.rasters[page] == entry
      and api.nvim_get_current_win() == win
      and layout.page_at(pane.pages, topline(view, win)) == page
      and scroll_delay(view) <= 0
    then
      local rect = zoom_rect(view, win, pane, slot, width, height, visible)
      graphics.warm_zoom(entry.path, rect)
    elseif entry.hint == slot then
      entry.hint = nil
    end
  end, 100)
end

local function pane_scrollbar(pane, first, last)
  for page = first, last do
    local bar = scrollbar.track(pane.pages[page], pane.cols, pane.pan)
    if bar then
      return bar
    end
  end
end

local function sampled_pan(view, win, pane, top)
  local sample = pane.pan_sample
  if sample and sample.top == top and sample.pages == pane.pages then
    if sample.position == pane.pan then
      return pane.pan
    end
    for _, picture in pairs(view.pictures[win] or {}) do
      if not graphics.ready(picture.path, picture.rect) then
        -- Finish the current crop. The worker's completion will pick up
        -- the latest pointer position while the thumb keeps following it.
        return sample.position
      end
    end
  end
  pane.pan_sample = { top = top, pages = pane.pages, position = pane.pan }
  return pane.pan
end

local function visible_slots(view, win, pane, top, add)
  local height = api.nvim_win_get_height(win)
  local first = layout.page_at(pane.pages, top)
  if view.virtual and height > 2 then
    -- Only consider pages that still have space after reserving the bar.
    local last = layout.page_at(pane.pages, math.max(top, top + height - 3))
    pane.bar = pane_scrollbar(pane, first, last)
    height = height - (pane.bar and 1 or 0)
  else
    pane.bar = nil
  end
  local last = layout.page_at(pane.pages, math.max(top, top + height - 2))
  local position = view.virtual and sampled_pan(view, win, pane, top) or nil
  for page = first, last do
    local slot = pane.pages[page]
    slot.offset = scrollbar.offset(slot.width, slot.visible_width, position)
    add(page, slot, true)
  end
  return first, last
end

local function viewport_ready(view, pane, first, last, top)
  for page = first, last do
    local slot = pane.pages[page]
    local end_row = slot.row + slot.height - (view.virtual and 0 or 1)
    if
      top <= end_row
      and not view.rasters[page]
      and view.raster_recovery[page] ~= false
    then
      return false
    end
  end
  return true
end

local function detail_span(slot, screen, direction, previous)
  local first, last = geometry.visible(slot, screen)
  if direction > 0 then
    last = math.min(slot.height, first + screen.rows)
  else
    first = math.max(0, last - screen.rows)
  end
  if previous then
    -- Target the first viewport that would outgrow the current crop.
    -- A crop centered farther ahead can miss the transition by a few rows.
    local rows = last - first
    if direction > 0 and last > previous.last then
      first = math.min(first, math.max(0, previous.last - rows + 1))
      last = first + rows
    elseif direction < 0 and first < previous.first then
      first = math.max(first, previous.first - 1)
      last = math.min(slot.height, first + rows)
    end
  end
  return first, last
end

local function prefetch_detail(view, pane, screen, win)
  local direction = view.detail_direction
  if
    not screen
    or screen.settled
    or not direction
    or view.zoom_at
    or view.scroll_win ~= win
    or view.detail.work
  then
    return
  end
  local opposite = direction > 0 and screen.top or screen.top + screen.rows - 2
  local current = layout.page_at(pane.pages, opposite)
  local distance = math.max(1, math.floor(screen.rows / 3))
  local limit = math.max(1, pane.last_row - screen.rows + 1)
  screen.top = math.max(1, math.min(screen.top + distance * direction, limit))
  local edge = direction > 0 and screen.top + screen.rows - 2 or screen.top
  local page = layout.page_at(pane.pages, edge)
  local crop = pane.detail and pane.detail[page]
  if
    (page == current and not (crop and crop.path)) or not view.rasters[page]
  then
    return
  end
  local slot = pane.pages[page]
  local previous = page == current and crop.crop or nil
  local first, last = detail_span(slot, screen, direction, previous)
  local offset = scrollbar.offset(slot.width, slot.visible_width, pane.pan)
  local target = vim.tbl_extend("force", slot, { offset = offset })
  detail.prefetch(view.detail, pane, page, target, screen, first, last)
end

local function draw_pages(view, win, pane, first, last, top)
  local pictures = view.pictures[win] or {}
  view.pictures[win] = pictures
  for page, picture in pairs(pictures) do
    if page < first or page > last then
      picture.image:clear()
      pictures[page] = nil
    end
  end
  local screen = view.detail
    and {
      top = top,
      rows = api.nvim_win_get_height(win) - (pane.bar and 1 or 0),
      cell = { cell_width = view.cell_width, cell_height = view.cell_height },
      moving = scroll_delay(view) > 0,
      settled = not view.zoom_at and scroll_delay(view) <= 0,
    }
  for page = first, last do
    local slot = pane.pages[page]
    local tile = screen
      and detail.picture(view.detail, pane, page, slot, screen)
    draw_page(view, win, page, slot, pictures, tile)
  end
  prefetch_detail(view, pane, screen, win)
end

local function window_pages(view, win, pane, add)
  local top = topline(view, win)
  local first, last = visible_slots(view, win, pane, top, add)
  for page in pairs(view.picture_failures[win] or {}) do
    if page < first or page > last then
      view.picture_failures[win][page] = nil
    end
  end
  detail.prune(view.detail, pane, first, last)
  local selection = view.selections[win]
  if selection then
    selection:visible(first, last)
  end
  local step = view.page_step
  if step and step.win == win and step.page == first and step.row == top then
    view.step_slot = pane.pages[first]
    if step_upgrade(view, first) then
      return first - 1, last + 1
    end
  end
  -- Keep requesting new pages while the last complete viewport stays up.
  if not viewport_ready(view, pane, first, last, top) then
    return first - 1, last + 1
  end
  view.presented[win] = top
  if view.virtual then
    pane.presented_pages = pane.pages
  end
  if view.virtual and win == api.nvim_get_current_win() then
    view.anchor = { pages = pane.pages, top = top }
  end
  draw_pages(view, win, pane, first, last, top)
  set_page_counter(view, win, first)
  if view.virtual then
    prepare_zoom(view, win, pane, first)
  end
  return first - 1, last + 1
end

local function visible_windows(view)
  local windows, visible = {}, {}
  local tab = api.nvim_get_current_tabpage()
  local preferred = scroll_delay(view) > 0 and view.scroll_win
    or api.nvim_get_current_win()
  for _, win in ipairs(vim.fn.win_findbuf(view.buf)) do
    if
      api.nvim_win_get_tabpage(win) == tab
      and api.nvim_win_get_config(win).relative == ""
    then
      visible[win] = true
      if win == preferred then
        table.insert(windows, 1, win)
      else
        windows[#windows + 1] = win
      end
    end
  end
  return windows, visible
end

local function collect_neighbors(
  adjacent,
  pane,
  before,
  after,
  backward,
  whole_page
)
  local function append(page, from_bottom)
    local slot = pane.pages[page]
    if slot then
      slot.offset = scrollbar.offset(slot.width, slot.visible_width, pane.pan)
      adjacent[#adjacent + 1] = {
        page = page,
        slot = slot,
        backward = from_bottom and not whole_page,
      }
    end
  end
  local first, step = after, 1
  if backward then
    first, step = before, -1
  end
  for offset = 0, (pane.prefetch_depth or 2) do
    append(first + offset * step, backward)
  end
  local run_end = #adjacent
  append(backward and after or before, not backward)
  return run_end
end

local function prepare_endpoints(view, win, add)
  if not view.prefetch_endpoints or view.zoom_at or scroll_delay(view) > 0 then
    return
  end
  local pane = window_layout(view, win)
  for _, page in ipairs({ 1, view.info.count }) do
    if not view.slots[page] then
      local slot = pane.pages[page]
      if view.rasters[page] then
        slot.offset = scrollbar.offset(slot.width, slot.visible_width, pane.pan)
        warm_next(view, { page = page, slot = slot, backward = false })
      else
        add(page, slot, false)
      end
    end
  end
end

local function draw_visible(view, windows, queue, add)
  local adjacent, primary_end = {}, nil
  for _, win in ipairs(windows) do
    local pane = window_layout(view, win)
    local before, after = window_pages(view, win, pane, add)
    local backward = view.scroll_win == win and view.detail_direction == -1
    local step = view.page_step
    local ahead = view.scroll_win == win and view.fast_until
    pane.prefetch_depth = ahead and vim.uv.now() < ahead and 4 or 2
    local run_end = collect_neighbors(
      adjacent,
      pane,
      before,
      after,
      backward,
      step and step.win == win
    )
    primary_end = primary_end or run_end
  end
  local visible_count = #queue
  local next_neighbor
  view.upcoming = {}
  for index, neighbor in ipairs(adjacent) do
    if add(neighbor.page, neighbor.slot, false) then
      if not next_neighbor then
        next_neighbor = neighbor
      elseif index <= primary_end then
        view.upcoming[#view.upcoming + 1] = neighbor
      end
    end
  end
  prepare_endpoints(view, windows[1], add)
  return visible_count, next_neighbor
end

local function page_requests(view, windows)
  local queue, wanted, visible_pages = {}, {}, {}
  view.slots = {}
  view.step_slot = nil
  view.picture_retry = nil
  local function add(page, slot, visible)
    local old = view.slots[page]
    if
      not old
      or (
        visible == visible_pages[page]
        and slot_size(view, slot) > slot_size(view, old)
      )
    then
      view.slots[page] = slot
    end
    visible_pages[page] = visible_pages[page] or visible
    if not wanted[page] then
      wanted[page] = true
      queue[#queue + 1] = page
      return true
    end
  end
  local visible, neighbor = draw_visible(view, windows, queue, add)
  view.next_page = neighbor and neighbor.page
  for page, slot in pairs(view.recovery_slots) do
    if not visible_pages[page] or view.slots[page] ~= slot then
      view.recovery_slots[page], view.raster_recovery[page] = nil, nil
    end
  end
  return queue, wanted, visible, neighbor
end

local function clear_window_pictures(view, win, pictures)
  graphics.clear_selection(win)
  graphics.clear(pictures)
  view.pictures[win] = nil
  view.picture_failures[win] = nil
  local pane = view.panes[win]
  if not pane then
    return
  end
  pane.bar = nil
  if
    not api.nvim_win_is_valid(win)
    or api.nvim_win_get_buf(win) ~= view.buf
    or api.nvim_win_get_tabpage(win) ~= api.nvim_get_current_tabpage()
  then
    detail.prune(view.detail, pane)
  end
end

local function reveal_x(pane, slot, x)
  local offset = scrollbar.offset(slot.width, slot.visible_width, pane.pan)
  if
    slot.width > slot.visible_width
    and (x < offset or x >= offset + slot.visible_width)
  then
    local overflow = slot.width - slot.visible_width
    pane.pan = math.max(0, math.min(1, (x - slot.visible_width / 2) / overflow))
    pane.pan_sample = nil
  end
end

local function restore_position(view)
  local saved = view.resume_position
  if not saved then
    return
  end
  view.resume_position = nil
  local win = saved.win
  if
    not api.nvim_win_is_valid(win) or api.nvim_win_get_buf(win) ~= view.buf
  then
    return
  end
  local pane = window_layout(view, win)
  local slot = pane.pages[math.min(saved.page, view.info.count)]
  local row = slot.row + math.floor((saved.offset or 0) * slot.height + 0.5)
  if view.virtual then
    view.tops[win] = row
    pane.pan = saved.pan
  else
    api.nvim_win_call(win, function()
      vim.fn.winrestview({ lnum = row, topline = row, col = 0 })
    end)
  end
end

local function reveal_search(view)
  local target = view.search_target
  if not target then
    return
  end
  local win, mark = target.win, target.mark
  if
    not api.nvim_win_is_valid(win) or api.nvim_win_get_buf(win) ~= view.buf
  then
    view.search_target = nil
    return
  end
  local pane = window_layout(view, win)
  local slot = pane and pane.pages and pane.pages[target.page]
  if not slot then
    return
  end
  view.search_target = nil
  local offset = math.min(slot.height - 1, math.floor(mark.top * slot.height))
  local row = slot.row + offset
  local margin = math.floor(api.nvim_win_get_height(win) / 3)
  local top = math.max(slot.row, row - margin)
  if view.virtual then
    view.tops[win] = top
    reveal_x(pane, slot, mark.left * slot.width)
  else
    api.nvim_win_call(win, function()
      vim.fn.winrestview({ lnum = row, topline = top })
    end)
  end
end

refresh = function(view)
  local windows, showing = visible_windows(view)
  for win, pictures in pairs(view.pictures) do
    if not showing[win] then
      clear_window_pictures(view, win, pictures)
    end
  end
  if #windows == 0 then
    return
  end
  arrange(view, windows)
  restore_position(view)
  reveal_search(view)
  for win, selection in pairs(view.selections) do
    if selection.reveal then
      selection.reveal = nil
      follow_selection(view, win, selection)
    end
  end
  local queue, wanted, visible, neighbor = page_requests(view, windows)
  view.tick = view.tick + 1
  raster_queue.dispatch(view, queue, wanted, visible, neighbor, raster_work)
  if not view.virtual and (view.search or next(view.selections)) then
    update_native_selection(view, windows)
  end
  if view.repair then
    view.repair = false
    for _, win in ipairs(windows) do
      graphics.invalidate(win)
    end
  end
  graphics.refresh()
end

local function mark_motion(view, win, direction)
  if view.page_step and view.page_step.win == win then
    view.page_step = nil
  end
  view.scroll_win = win
  view.detail_direction = direction
  local now = vim.uv.now()
  view.fast_until = view.scrolled_at
    and now - view.scrolled_at < 45
    and now + 150
  view.scrolled_at = now
  settle_after_scroll(view)
  enqueue(view, true)
end

local function scroll_virtual(view, win, rows)
  local pane = view.panes[win]
  if not pane or not pane.pages or view.closed or not view.graphical then
    return
  end
  local top = topline(view, win)
  local height = api.nvim_win_get_height(win) - (pane.bar and 1 or 0)
  local limit = math.max(top, pane.last_row - height + 1)
  local target = math.max(1, math.min(top + rows, limit))
  if target ~= top then
    view.tops[win] = target
    mark_motion(view, win, target > top and 1 or -1)
  end
end

local function move_pan(view, win, position)
  local pane = view.panes[win]
  if pane and pane.bar and pane.pan ~= position then
    pane.pan = position
    mark_motion(view, win)
  end
end

local function pan_by(view, win, amount)
  local pane = view.panes[win]
  if pane and pane.bar then
    local position = (pane.pan or 0.5) + amount / pane.bar.overflow
    move_pan(view, win, math.max(0, math.min(1, position)))
  end
end

local function content_origin(win)
  local info = vim.fn.getwininfo(win)[1]
  return vim.fn.screenpos(win, info.topline, 1)
end

local function native_boxes(view, win, cell)
  local boxes = {}
  local top = view.presented[win] or topline(view, win)
  local bottom = top + api.nvim_win_get_height(win)
  local project = require("iara.features.pdf.selection_geometry")
  for page, picture in pairs(view.pictures[win] or {}) do
    local slot, marks = picture.slot, search_ui.marks(view, win, page)
    if marks then
      local first, last =
        math.max(slot.row, top), math.min(slot.row + slot.height, bottom)
      local clip = (first - slot.row) * cell.cell_height
      local height = math.floor((last - first) * cell.cell_height)
      local dx, dy =
        math.floor(picture.x * cell.cell_width),
        math.floor((first - top) * cell.cell_height)
      for _, box in
        ipairs(project.boxes(marks, slot, cell, nil, clip, height, true))
      do
        box.left, box.right = box.left + dx, box.right + dx
        box.top, box.bottom = box.top + dy, box.bottom + dy
        boxes[#boxes + 1] = box
      end
    end
  end
  return boxes
end

update_native_selection = function(view, windows)
  local cell = { cell_width = view.cell_width, cell_height = view.cell_height }
  for _, win in ipairs(windows) do
    local boxes = native_boxes(view, win, cell)
    graphics.selection(win, content_origin(win), cell, boxes)
  end
end

local function selection_cursor(view, win, selection)
  local cursor = selection.cursor
  local pane = window_layout(view, win)
  local slot = pane and pane.pages and cursor and pane.pages[cursor.page]
  if not slot then
    return
  end
  local line = selection.pages[cursor.page][cursor.line]
  local row = slot.row + math.floor(line.top * slot.height)
  local bottom = slot.row + math.ceil(line.bottom * slot.height)
  return row, bottom, selection:caret() * slot.width, slot
end

follow_selection = function(view, win, selection)
  if
    not api.nvim_win_is_valid(win) or api.nvim_win_get_buf(win) ~= view.buf
  then
    return
  end
  local row, bottom, x, slot = selection_cursor(view, win, selection)
  if not row then
    return
  end
  local top = topline(view, win)
  local pane = window_layout(view, win)
  local height = api.nvim_win_get_height(win) - (pane.bar and 1 or 0)
  local target = row < top and row or math.max(top, bottom - height + 1)
  if view.virtual then
    view.tops[win] = target
    reveal_x(pane, slot, x)
  elseif target ~= top then
    api.nvim_win_call(win, function()
      vim.fn.winrestview({ lnum = row, topline = target })
    end)
  end
end

local function begin_selection(view, win, page, x, y, reveal)
  end_selection(view, win)
  local selection
  selection = require("iara.features.pdf.selection").new(
    view.path,
    view.info.count,
    function(follow)
      if
        view.selections[win] ~= selection or not api.nvim_win_is_valid(win)
      then
        return
      end
      if follow then
        follow_selection(view, win, selection)
      end
      enqueue(view)
    end,
    function()
      return view.document:check()
    end
  )
  view.selections[win] = selection
  selection:point(page, x, y, function()
    if view.selections[win] == selection then
      end_selection(view, win)
      enqueue(view)
    end
  end, reveal)
  return selection
end

local function page_hit(view, win, mouse)
  local pane = window_layout(view, win)
  local pages = pane and (view.virtual and pane.presented_pages or pane.pages)
  if not pages then
    return
  end
  local origin = content_origin(win)
  local top = view.presented[win] or topline(view, win)
  if not top then
    return
  end
  local row = top + mouse.screenrow - origin.row
  local page = layout.page_at(pages, row)
  local slot = pages[page]
  local y = (row - slot.row + 0.5) / slot.height
  local left =
    math.floor((api.nvim_win_get_width(win) - slot.visible_width) / 2)
  local col = mouse.screencol - origin.col - left
  if y < 0 or y >= 1 or col < 0 or col >= slot.visible_width then
    return
  end
  return page, (col + (slot.offset or 0) + 0.5) / slot.width, y
end

local function press_text(mouse, view)
  local win = mouse.winid
  local page, x, y = page_hit(view, win, mouse)
  if not page then
    return
  end
  drag = { view = view, win = win, text = true }
  vim.schedule(function()
    if api.nvim_win_is_valid(win) and api.nvim_win_get_buf(win) == view.buf then
      api.nvim_set_current_win(win)
      begin_selection(view, win, page, x, y)
    end
  end)
  return ""
end

local function drag_text(current, mouse)
  local view, win = current.view, current.win
  if mouse.winid == win then
    local page, x, y = page_hit(view, win, mouse)
    if page then
      vim.schedule(function()
        local selection = view.selections[win]
        if selection then
          selection:point(page, x, y)
        end
      end)
    end
  end
end

local function drag_bar(mouse, finished)
  local win = drag.win
  local pane = drag.view.panes[win]
  if
    not pane
    or not pane.bar
    or not api.nvim_win_is_valid(win)
    or api.nvim_win_get_buf(win) ~= drag.view.buf
  then
    drag = nil
    return
  end
  local col = mouse.screencol - content_origin(win).col + 1
  move_pan(drag.view, win, scrollbar.position(pane.bar, col, drag.grab))
  if finished and pane.pan_sample and pane.pan_sample.position ~= pane.pan then
    -- Prioritize the final position over a crop the pointer has passed.
    pane.pan_sample = nil
    enqueue(drag.view, true)
  end
end

local function press_bar(mouse, view)
  local win = mouse.winid
  local pane = view.panes[win]
  local bar = pane and pane.bar
  if not bar then
    return
  end
  local origin = content_origin(win)
  local col = mouse.screencol - origin.col + 1
  if
    mouse.screenrow ~= origin.row + api.nvim_win_get_height(win) - 1
    or col <= bar.x
    or col > bar.x + bar.width
  then
    return
  end
  local grab, on_thumb = scrollbar.drag_offset(bar, col)
  drag = { view = view, win = win, grab = grab }
  if not on_thumb then
    drag_bar(mouse)
  end
  return ""
end

local function wheel(view, win, axis, direction)
  local amount = tonumber(vim.o.mousescroll:match(axis .. ":(%d+)")) or 3
  if axis == "hor" then
    if not view.panes[win] or not view.panes[win].bar then
      return
    end
    pan_by(view, win, direction * amount)
  else
    scroll_virtual(view, win, direction * amount)
  end
  return ""
end

local function continue_drag(finished)
  local mouse = vim.fn.getmousepos()
  if drag.text then
    drag_text(drag, mouse)
  else
    drag_bar(mouse, finished)
  end
  if finished then
    drag = nil
  end
  return ""
end

local function handle_pointer(key, events, buttons)
  if drag and (key == buttons.move or key == buttons.release) then
    return continue_drag(key == buttons.release)
  end
  local event = events[key]
  if not event and key ~= buttons.press and key ~= buttons.context then
    return
  end
  local mouse = vim.fn.getmousepos()
  local win = mouse.winid
  local hovered = win ~= 0 and pointer_views[api.nvim_win_get_buf(win)]
  if hovered and event and hovered.virtual then
    return wheel(hovered, win, event[1], event[2])
  end
  if hovered and key == buttons.press then
    return press_bar(mouse, hovered) or press_text(mouse, hovered)
  end
  if hovered and key == buttons.context then
    vim.schedule(function()
      show_selection_menu(hovered, win, mouse)
    end)
    return ""
  end
end

local function watch_pointer(view)
  pointer_views[view.buf] = view
  if pointer_listener then
    return
  end
  local events = {
    [vim.keycode("<ScrollWheelUp>")] = { "ver", -1 },
    [vim.keycode("<ScrollWheelDown>")] = { "ver", 1 },
    [vim.keycode("<ScrollWheelLeft>")] = { "hor", -1 },
    [vim.keycode("<ScrollWheelRight>")] = { "hor", 1 },
    [vim.keycode("<S-ScrollWheelUp>")] = { "hor", -1 },
    [vim.keycode("<S-ScrollWheelDown>")] = { "hor", 1 },
  }
  local buttons = {
    press = vim.keycode("<LeftMouse>"),
    move = vim.keycode("<LeftDrag>"),
    release = vim.keycode("<LeftRelease>"),
    context = vim.keycode("<RightMouse>"),
  }
  pointer_listener = vim.on_key(function(key)
    return handle_pointer(key, events, buttons)
  end)
end

local function bind_pan(view)
  for lhs, direction in pairs({
    h = -1,
    l = 1,
    ["<Left>"] = -1,
    ["<Right>"] = 1,
  }) do
    vim.keymap.set("n", lhs, function()
      local win = api.nvim_get_current_win()
      local selection = view.selections[win]
      if selection then
        return selection:horizontal(direction)
      end
      if not view.virtual then
        local key = direction < 0 and "h" or "l"
        return vim.cmd.normal({ args = { vim.v.count1 .. key }, bang = true })
      end
      pan_by(view, win, 3 * direction * vim.v.count1)
    end, { buffer = view.buf, desc = "Pan PDF horizontally" })
  end
end

local function bind_scroll_key(view, key, direction)
  local native = vim.keycode(direction > 0 and "<C-e>" or "<C-y>")
  vim.keymap.set("n", key, function()
    local win = api.nvim_get_current_win()
    local selection = view.selections[win]
    if selection then
      return selection:vertical(direction)
    end
    local rows = vim.v.count1
    if view.virtual then
      scroll_virtual(view, win, rows * direction)
    else
      vim.cmd.normal({ args = { rows .. native }, bang = true })
    end
  end, { buffer = view.buf, desc = "Scroll PDF" })
end

local function bind_scroll_keys(view)
  bind_scroll_key(view, "j", 1)
  bind_scroll_key(view, "k", -1)
  view.scroll_keys = { "j", "k" }
end

local function virtual_keys(view)
  local function bind(key, step, by_height)
    table.insert(view.scroll_keys, key)
    vim.keymap.set("n", key, function()
      local win = api.nvim_get_current_win()
      local selection = view.selections[win]
      if selection and (key == "<Up>" or key == "<Down>") then
        return selection:vertical(step)
      end
      local height = by_height and math.max(1, api.nvim_win_get_height(win) - 2)
        or 1
      local rows = math.max(1, math.floor(height * math.abs(step)))
      scroll_virtual(view, win, rows * vim.v.count1 * (step > 0 and 1 or -1))
    end, { buffer = view.buf, desc = "Scroll PDF" })
  end
  for key, step in pairs({
    ["<Down>"] = 1,
    ["<Up>"] = -1,
    ["<C-e>"] = 1,
    ["<C-y>"] = -1,
  }) do
    bind(key, step, false)
  end
  for key, step in pairs({
    ["<C-d>"] = 0.5,
    ["<C-u>"] = -0.5,
    ["<C-f>"] = 1,
    ["<C-b>"] = -1,
    ["<PageDown>"] = 1,
    ["<PageUp>"] = -1,
  }) do
    bind(key, step, true)
  end
end

local function defer_pdf_detail(view)
  -- Start an isolated zoom sooner. Burst input still waits until the
  -- scale settles so intermediate detail requests cannot pile up.
  local stamp = vim.uv.hrtime()
  local burst = view.last_zoom_at and stamp - view.last_zoom_at < 160 * 1e6
  view.last_zoom_at = stamp
  view.zoom_at = stamp
  if view.job and view.rasters[view.loading] then
    view.job:cancel("PDF zoom changed")
  end
  vim.defer_fn(function()
    if view.zoom_at == stamp then
      view.zoom_at = nil
      enqueue(view)
    end
  end, burst and 140 or 70)
end

local function reveal_after_zoom(view)
  local current = api.nvim_get_current_win()
  for win, selection in pairs(view.selections) do
    if not view.virtual or win == current then
      selection.reveal = true
    end
  end
end

local function zoom(view, change)
  if not view.graphical then
    return
  end
  local pane = view.virtual and get_pane(view, api.nvim_get_current_win())
    or view
  local target = change and clamp_zoom(pane.zoom + change, view.virtual) or 100
  if not change then
    pane.pan = nil
  end
  if target ~= pane.zoom then
    view.detail_direction = nil
    view.page_step = nil
    pane.zoom_direction = (target >= pane.zoom or target == 100) and 1 or -1
    pane.zoom = target
    if view.virtual then
      defer_pdf_detail(view)
    end
    reveal_after_zoom(view)
    enqueue(view)
  end
end

local function start(view, info, err, initial_page)
  if not info then
    return show_text(view, { err or "Could not read PDF." })
  end
  view.info = info
  view.page = math.min(view.page, info.count)
  local available, reason = graphics.available()
  if available and graphics.size() then
    view.dir, reason = source.directory()
  end
  view.graphical = view.dir ~= nil
  view.virtual = view.graphical and graphics.virtual_scroll()
  if not view.graphical then
    return use_text(view, reason, initial_page)
  end
  bind_scroll_keys(view)
  bind_pan(view)
  watch_pointer(view)
  map_selection_keys(view)
  if view.virtual then
    view.detail = detail.new(view.path, view.dir, function()
      enqueue(view)
    end, function()
      return view.document:check()
    end)
    virtual_keys(view)
  end
  -- Let the initial page and its neighbors take the first render slots.
  vim.defer_fn(function()
    view.prefetch_endpoints = true
    enqueue(view)
  end, ENDPOINT_PREFETCH_DELAY_MS)
  enqueue(view)
end

local function current_page(view)
  local win = api.nvim_get_current_win()
  local pane = window_layout(view, win)
  if not pane or not pane.pages then
    return view.page
  end
  return layout.page_at(pane.pages, topline(view, win))
end

local function prepare_step(view, win, direction)
  -- Whole-page steps have a known landing position. They can prepare
  -- a full resolution frame even while the key is repeating.
  view.scroll_win, view.detail_direction = win, direction
  local now = vim.uv.now()
  view.fast_until = view.last_step and now - view.last_step < 150 and now + 150
  view.last_step = now
  view.scrolled_at = nil
end

go = function(view, target, direction)
  if not view.info then
    return
  end
  view.detail_direction = nil
  view.page_step = nil
  local page = math.min(math.max(target, 1), view.info.count)
  local previous = current_page(view)
  if page ~= previous then
    reading_store.push(view.history, { page = previous })
  end
  local win = api.nvim_get_current_win()
  local pane = window_layout(view, win)
  if pane and pane.pages then
    local row = pane.pages[page].row
    if direction and topline(view, win) == row then
      return
    end
    if view.virtual then
      view.tops[win] = row
    else
      vim.fn.winrestview({ lnum = row, col = 0, topline = row })
    end
    if direction then
      prepare_step(view, win, direction)
    end
    enqueue(view)
    return page, row
  elseif page ~= view.page and not view.graphical then
    view.page = page
    text_page(view)
    return page
  end
end

local function go_to_number(view, win, page)
  if
    view.closed
    or not view.info
    or not api.nvim_win_is_valid(win)
    or api.nvim_win_get_buf(win) ~= view.buf
  then
    return
  end
  local count = view.info.count
  if not page or page < 1 or page > count then
    vim.notify(
      ("Enter a PDF page from 1 to %d."):format(count),
      vim.log.levels.WARN
    )
    return
  end
  api.nvim_win_call(win, function()
    go(view, page)
  end)
end

local function page_number(input)
  return tonumber(input:match("^%s*(%d+)%s*$"))
end

local function prompt_page(view)
  if not view.info then
    return
  end
  local win, count = api.nvim_get_current_win(), view.info.count
  vim.ui.input(
    { prompt = ("PDF page (1–%d): "):format(count) },
    function(input)
      if input then
        go_to_number(view, win, page_number(input))
      end
    end
  )
end

local function outline_origin(view, win)
  return not view.closed
    and api.nvim_win_is_valid(win)
    and api.nvim_win_get_buf(win) == view.buf
    and view.document:check()
end

local function show_outline(view, win)
  if api.nvim_get_current_win() ~= win or not outline_origin(view, win) then
    return
  end
  if #view.outline == 0 then
    return vim.notify("This PDF has no table of contents.", vim.log.levels.INFO)
  end
  view.outline_view = require("iara.features.pdf.outline_view").open(
    win,
    view.outline,
    current_page(view),
    function(page)
      if outline_origin(view, win) and page <= view.info.count then
        api.nvim_win_call(win, function()
          go(view, page)
        end)
      end
    end
  )
end

local function open_outline(view)
  if not view.info then
    return
  end
  local win = api.nvim_get_current_win()
  if view.outline then
    return show_outline(view, win)
  end
  if vim.fn.executable("pdftohtml") == 0 then
    return vim.notify("PDF contents require pdftohtml.", vim.log.levels.WARN)
  end
  view.outline_win = win
  if not view.outline_job then
    view.outline_job = source.outline(view.path, function(entries, err)
      view.outline_job = nil
      if view.closed or not view.document:check() then
        return
      end
      if not entries then
        return vim.notify(
          err or "Could not read PDF contents.",
          vim.log.levels.WARN
        )
      end
      view.outline = entries
      show_outline(view, view.outline_win)
    end)
  end
end

local function watch_page_address(view)
  api.nvim_create_autocmd("CmdlineLeave", {
    group = view.group,
    buffer = view.buf,
    callback = function(args)
      if args.match ~= ":" or vim.v.event.abort then
        return
      end
      local page = page_number(vim.fn.getcmdline())
      if not page then
        return
      end
      local win = api.nvim_get_current_win()
      -- Consume the Ex address and jump once the command line has closed.
      vim.cmd("let v:event.abort = v:true")
      vim.schedule(function()
        go_to_number(view, win, page)
      end)
    end,
  })
end

local function search_position(view, win)
  local target = view.search_target
  if target and target.win == win then
    return target.page, target.mark.top or target.mark.line
  end
  if not view.graphical then
    return view.page, math.max(1, api.nvim_win_get_cursor(win)[1] - 2)
  end
  local pane = window_layout(view, win)
  if not pane or not pane.pages then
    return view.page, 0
  end
  local top = topline(view, win)
  local page = layout.page_at(pane.pages, top)
  local slot = pane.pages[page]
  return page, (top - slot.row) / slot.height
end

local function redraw_search(view)
  if view.graphical then
    enqueue(view)
  else
    search_ui.text(view)
  end
end

local function display_search_match(view, win, page, mark)
  view.detail_direction = nil
  view.search_target = { win = win, page = page, mark = mark }
  if not view.graphical then
    go(view, page)
  end
  redraw_search(view)
end

local function location_page(view, request, count)
  local win = request.win
  if
    not api.nvim_win_is_valid(win) or api.nvim_win_get_buf(win) ~= view.buf
  then
    return
  end
  return math.min(request.page, count)
end

local function reveal_location(view, request, page)
  if view.graphical then
    local position = request.position or { top = 0, left = 0.5 }
    display_search_match(view, request.win, page, position)
  else
    api.nvim_win_call(request.win, function()
      go(view, page)
    end)
  end
end

local function restore_reading(view, win, position)
  local pane = view.virtual and get_pane(view, win) or view
  if position.zoom then
    pane.zoom = clamp_zoom(position.zoom, view.virtual)
  end
  view.resume_position = vim.tbl_extend("force", position, { win = win })
  enqueue(view)
end

local function metadata_ready(view, info, err)
  local request = view.pending_location
  view.pending_location = nil
  local page = info and request and location_page(view, request, info.count)
  local saved = not request
    and not view.reloading
    and (view.saved_position or reading_store.restore(view))
  view.saved_position = nil
  local win = vim.fn.win_findbuf(view.buf)[1]
  if saved and info and win then
    page = math.min(saved.page, info.count)
  end
  start(view, info, err, page)
  if saved and page and view.graphical then
    return restore_reading(view, win, saved)
  end
  if page and view.graphical then
    reveal_location(view, request, page)
  end
end

---Reveal a saved position once the PDF metadata and viewport are ready.
function M.reveal(win, page, position)
  local view = views[api.nvim_win_get_buf(win)]
  if not view or view.closed then
    return nil, "the source is not open in the Iara PDF viewer"
  end
  local request = { win = win, page = page, position = position }
  if not view.document:check() then
    request.position = nil
    view.pending_location = request
  elseif view.info then
    reveal_location(view, request, math.min(page, view.info.count))
  elseif view.job then
    view.pending_location = request
  else
    return nil, "the source PDF could not be read"
  end
  return true
end

local search_hooks = {
  locate = search_position,
  reveal = display_search_match,
  redraw = redraw_search,
}

local function escape(view)
  local win = api.nvim_get_current_win()
  if view.selections[win] then
    end_selection(view, win)
    enqueue(view)
  else
    search_ui.hide(view)
    enqueue(view)
  end
  vim.cmd.nohlsearch()
end

local function bind_outline(view, map)
  local function contents()
    open_outline(view)
  end
  map("gO", contents, "Open PDF contents")
  api.nvim_buf_create_user_command(view.buf, "IaraPDFContents", contents, {
    desc = "Open PDF contents",
    force = true,
  })
end

local function page_step_pending(view, win, page, direction)
  local step = view.page_step
  if
    not step
    or step.win ~= win
    or step.page ~= page
    or step.direction ~= direction
  then
    return false
  end
  if not view.graphical then
    return view.job ~= nil
  end
  if topline(view, win) ~= step.row then
    return false
  end
  if page_failed(view, win, page) then
    return false
  end
  local picture = view.pictures[win] and view.pictures[win][page]
  return view.presented[win] ~= step.row
    or not picture
    or not graphics.page_drawn(win, step.row, picture.image)
end

local function step_page(view, direction)
  local win = api.nvim_get_current_win()
  local current = current_page(view)
  -- Keep one page in flight. Auto-repeat should never build up jumps that
  -- replay after the key is released or cancel the page about to be shown.
  if vim.v.count == 0 and page_step_pending(view, win, current, direction) then
    return
  end
  local page, row = go(view, current + direction * vim.v.count1, direction)
  if page then
    view.page_step =
      { win = win, page = page, row = row, direction = direction }
  end
end

local function bind_page_steps(view, map)
  map("J", function()
    step_page(view, 1)
  end, "Next PDF page")
  map("K", function()
    step_page(view, -1)
  end, "Previous PDF page")
  map("]p", function()
    go(view, current_page(view) + vim.v.count1)
  end, "Next PDF page")
  map("[p", function()
    go(view, current_page(view) - vim.v.count1)
  end, "Previous PDF page")
end

local function position_at(view, win)
  local page, offset = search_position(view, win)
  local pane = view.virtual and get_pane(view, win) or view
  return {
    page = page,
    zoom = pane.zoom,
    pan = pane.pan,
    offset = view.graphical and math.max(0, math.min(offset or 0, 1)) or 0,
  }
end

function M.position(win)
  local view = views[api.nvim_win_get_buf(win)]
  if view and view.info then
    return position_at(view, win)
  end
end

function M.resume(win, position)
  local view = views[api.nvim_win_get_buf(win)]
  if not view then
    return
  end
  if not view.info then
    view.saved_position = position
  elseif view.graphical then
    restore_reading(view, win, position)
  else
    go(view, position.page)
  end
end

local function bind_reading(view, map)
  reading_store.bind(view, map, function()
    return position_at(view, api.nvim_get_current_win())
  end, function(position)
    if not view.info or api.nvim_get_current_buf() ~= view.buf then
      return
    end
    go(view, position.page)
    if view.graphical and position.zoom then
      restore_reading(view, api.nvim_get_current_win(), position)
    end
  end)
end

local function map_keys(view)
  local function map(lhs, action, desc)
    vim.keymap.set("n", lhs, action, { buffer = view.buf, desc = desc })
  end
  bind_reading(view, map)
  search_ui.bind(view, map, search_hooks)
  bind_outline(view, map)
  bind_page_steps(view, map)
  map("<Esc>", function()
    escape(view)
  end, "Clear PDF selection or search highlights")
  map("gg", function()
    go(view, 1)
  end, "First PDF page")
  map("G", function()
    local count = vim.v.count
    go(view, count > 0 and count or (view.info and view.info.count or 1))
  end, "Go to PDF page or last page")
  map("gp", function()
    prompt_page(view)
  end, "Go to PDF page by number")
  map("+", function()
    zoom(view, zoom_step * vim.v.count1)
  end, "Zoom in PDF")
  map("-", function()
    zoom(view, -zoom_step * vim.v.count1)
  end, "Zoom out PDF")
  map("0", function()
    zoom(view)
  end, "Reset PDF zoom")
  map("q", function()
    api.nvim_buf_delete(view.buf, {})
  end, "Close PDF")
end

local function select_visible(view)
  local win = api.nvim_get_current_win()
  local pane = window_layout(view, win)
  if not pane or not pane.pages then
    return vim.cmd.normal({ args = { "v" }, bang = true })
  end
  local top = topline(view, win)
  local page = layout.page_at(pane.pages, top)
  local slot = pane.pages[page]
  if top >= slot.row + slot.height and pane.pages[page + 1] then
    page, slot = page + 1, pane.pages[page + 1]
  end
  begin_selection(
    view,
    win,
    page,
    (slot.offset or 0) / slot.width,
    math.max(0, top - slot.row) / slot.height,
    true
  )
end

local function yank_selection(view, win, selection, register)
  if not selection then
    return
  end
  local option = vim.opt.clipboard:get()
  if register == '"' and vim.tbl_contains(option, "unnamedplus") then
    register = "+"
  elseif register == '"' and vim.tbl_contains(option, "unnamed") then
    register = "*"
  end
  if (register == "+" or register == "*") and vim.fn.has("clipboard") == 0 then
    register = '"'
  end
  selection:read(function(text)
    if text then
      vim.fn.setreg(register, text, "v")
      end_selection(view, win)
      enqueue(view)
    end
  end)
end

local function ai_selection(for_mapping)
  local ai = package.loaded["iara.extras.ai"]
  return ai and ai.pdf_enabled(for_mapping) and ai or nil
end

local function ask_selection(view, win, selection)
  local ai = ai_selection()
  if not ai or not selection or not selection.cursor then
    return vim.notify("Select PDF text first.", vim.log.levels.INFO)
  end
  selection:read(function(text, first, last, err, position)
    if
      api.nvim_get_current_win() ~= win
      or api.nvim_get_current_buf() ~= view.buf
    then
      return
    end
    if err then
      return vim.notify(err, vim.log.levels.WARN)
    end
    if text and text:find("%S") then
      ai.ask_pdf(
        view.buf,
        vim.fs.basename(view.path),
        text,
        first,
        last,
        position
      )
    end
  end, ai.PDF_SELECTION_LIMIT)
end

show_selection_menu = function(view, win, mouse)
  local selection = view.selections[win]
  if
    not selection
    or not selection.cursor
    or not api.nvim_win_is_valid(win)
    or api.nvim_win_get_buf(win) ~= view.buf
  then
    return
  end
  api.nvim_set_current_win(win)
  local items = { "Copy text" }
  if ai_selection() then
    items[#items + 1] = "Ask AI about selection"
  end
  view.selection_menu = require("iara.core.select").select(items, {
    prompt = "PDF selection",
    anchor = mouse,
  }, function(_, choice)
    view.selection_menu = nil
    if view.selections[win] ~= selection then
      return
    end
    if choice == 1 then
      yank_selection(view, win, selection, "+")
    elseif choice == 2 then
      ask_selection(view, win, selection)
    end
  end)
end

map_selection_keys = function(view)
  view.selection_keys = true
  local function map(lhs, action, desc)
    vim.keymap.set("n", lhs, function()
      local win = api.nvim_get_current_win()
      action(win, view.selections[win])
    end, { buffer = view.buf, desc = desc })
  end
  map("v", function(win, selection)
    if selection then
      end_selection(view, win)
      enqueue(view)
    else
      select_visible(view)
    end
  end, "Select PDF text")
  map("y", function(win, selection)
    yank_selection(view, win, selection, vim.v.register)
  end, "Yank PDF text")
  map("<C-r>", function(win)
    view.monochrome[win] = not view.monochrome[win] or nil
    if view.monochrome[win] then
      require("iara.features.pdf.monochrome").query_terminal()
    end
    enqueue(view)
  end, "Toggle PDF terminal colors")
  local ai = ai_selection(true)
  if ai then
    view.ask_key = true
    map("<leader>ai", function(win, selection)
      if selection then
        ask_selection(view, win, selection)
      else
        ai.open()
      end
    end, "Open Ask AI for the PDF selection or a general question")
  end
end

local function window_options(win)
  local options = vim.wo[win][0]
  options.number = false
  options.relativenumber = false
  options.signcolumn = "no"
  options.foldcolumn = "0"
  options.foldenable = false
  options.statuscolumn = ""
  options.cursorline = false
  options.list = false
  options.wrap = false
  options.scrolloff = 0
  options.sidescrolloff = 0
  api.nvim_win_call(win, function()
    vim.opt_local.fillchars:append({ eob = " " })
  end)
end

local function prepare_windows(view)
  for _, win in ipairs(vim.fn.win_findbuf(view.buf)) do
    window_options(win)
  end
end

local function close(view)
  if view.closed then
    return
  end
  view.closed = true
  views[view.buf] = nil
  view.document:close()
  search_ui.reset(view)
  if view.outline_job then
    view.outline_job:cancel("PDF closed")
  end
  if view.outline_view then
    view.outline_view.close()
  end
  unmap_scroll_keys(view)
  clear_selections(view)
  detail.close(view.detail, view.panes)
  unwatch_pointer(view.buf)
  if view.job then
    view.job:cancel("PDF closed")
  end
  clear_pictures(view)
  if view.dir then
    for _, entry in pairs(view.rasters) do
      graphics.forget(entry.path)
    end
    vim.fn.delete(view.dir, "rf")
  end
  api.nvim_del_augroup_by_id(view.group)
end

local function watch_buffer(view)
  api.nvim_create_autocmd("BufWinEnter", {
    group = view.group,
    buffer = view.buf,
    callback = function()
      view.document:check()
      prepare_windows(view)
      local win = vim.fn.win_findbuf(view.buf)[1]
      if win and view.cols and view.hidden_position then
        local position = view.hidden_position
        view.hidden_position = nil
        api.nvim_win_call(win, function()
          vim.fn.winrestview(position)
        end)
      end
      enqueue(view)
    end,
  })
  api.nvim_create_autocmd("BufWinLeave", {
    group = view.group,
    buffer = view.buf,
    callback = function()
      local win = vim.fn.win_findbuf(view.buf)[1]
      local pane = win and window_layout(view, win)
      if win and view.info then
        reading_store.remember(view, position_at(view, win))
      end
      if (view.virtual or view.cols) and pane and pane.pages then
        if view.virtual then
          view.anchor = { pages = pane.pages, top = topline(view, win) }
        else
          view.hidden_position = api.nvim_win_call(win, vim.fn.winsaveview)
        end
        view.page = layout.page_at(pane.pages, topline(view, win))
      end
      enqueue(view)
    end,
  })
end

local function close_pane(view, win)
  end_selection(view, win)
  view.monochrome[win] = nil
  local pane = view.panes[win]
  if pane then
    detail.prune(view.detail, pane)
  end
  view.repair = view.repair or view.pictures[win] ~= nil
  view.tops[win], view.presented[win], view.panes[win] = nil, nil, nil
end

local function watch_reading_colors(view)
  api.nvim_create_autocmd("User", {
    group = view.group,
    pattern = "IaraPdfColorsChanged",
    callback = function()
      if next(view.monochrome) then
        enqueue(view)
      end
    end,
  })
  api.nvim_create_autocmd("ColorScheme", {
    group = view.group,
    callback = function()
      if next(view.monochrome) then
        require("iara.features.pdf.monochrome").query_terminal()
        enqueue(view)
      end
    end,
  })
end

local function watch_file(view)
  api.nvim_create_autocmd("FocusGained", {
    group = view.group,
    callback = function()
      view.document:check()
    end,
  })
end

local function native_motion(view)
  -- WinScrolled can report several windows, with the terminal first.
  local event = vim.v.event
  local step = view.page_step
  for win in pairs(view.pictures) do
    local change = event[tostring(win)]
    local landing = step and step.win == win and topline(view, win) == step.row
    if change and change.topline ~= 0 and not landing then
      mark_motion(view, win, change.topline > 0 and 1 or -1)
      return
    end
  end
end

local function watch(view)
  view.group = api.nvim_create_augroup("IaraPDF" .. view.buf, { clear = true })
  watch_buffer(view)
  watch_page_address(view)
  watch_reading_colors(view)
  watch_file(view)
  api.nvim_create_autocmd("WinScrolled", {
    group = view.group,
    callback = function()
      if view.graphical and not view.virtual then
        native_motion(view)
      end
    end,
  })
  api.nvim_create_autocmd({
    "WinResized",
    "WinEnter",
    "WinNew",
    "WinClosed",
    "TabEnter",
    "VimResized",
  }, {
    group = view.group,
    callback = function(args)
      if args.event == "WinClosed" then
        close_pane(view, tonumber(args.match))
      end
      if view.graphical then
        enqueue(view)
      end
    end,
  })
  api.nvim_create_autocmd({ "BufUnload", "BufWipeout" }, {
    group = view.group,
    buffer = view.buf,
    callback = function()
      close(view)
    end,
  })
end

local function reading_state(view)
  local panes, positions = {}, view.positions or {}
  for win, pane in pairs(view.panes) do
    panes[win] = { zoom = pane.zoom, pan = pane.pan, pages = pane.pages }
  end
  if view.cols then
    for _, win in ipairs(vim.fn.win_findbuf(view.buf)) do
      positions[win] = api.nvim_win_call(win, vim.fn.winsaveview)
    end
  end
  local win = vim.fn.win_findbuf(view.buf)[1]
  local page = win
      and (view.virtual or view.cols)
      and api.nvim_win_call(win, function()
        return current_page(view)
      end)
    or view.page
  return {
    page = page,
    zoom = view.zoom,
    monochrome = view.monochrome,
    panes = panes,
    tops = view.tops,
    pages = view.pages,
    positions = positions,
    hidden_position = view.hidden_position,
    anchor = view.anchor,
    search_term = view.search_term,
    search_direction = view.search_direction,
  }
end

local function reload(view)
  local reading = reading_state(view)
  if view.pending_location then
    reading.pending_location = {
      win = view.pending_location.win,
      page = view.pending_location.page,
    }
  end
  unmap_selection_keys(view)
  close(view)
  M.open(view.buf, reading)
end

local function new_view(bufnr, reading)
  local path = api.nvim_buf_get_name(bufnr)
  local view = vim.tbl_extend("force", {
    path = path,
    buf = bufnr,
    name = vim.fn.strtrans(vim.fs.basename(path)),
    page = 1,
    zoom = 100,
    panes = {},
    tops = {},
    presented = {},
    selections = {},
    monochrome = {},
    pictures = {},
    rasters = {},
    -- A smaller retry size, or false when the page must be skipped.
    raster_recovery = {},
    recovery_slots = {},
    picture_failures = {},
    prefetch_failed = {},
    scroll_keys = {},
    tick = 0,
  }, reading or {})
  view.document = Document.new(path, function()
    reload(view)
  end)
  return view
end

function M.open(bufnr, reading)
  local previous = views[bufnr]
  if previous then
    reading = reading or reading_state(previous)
    unmap_selection_keys(previous)
    close(previous)
  end
  local view = new_view(bufnr, reading)
  view.reloading = reading ~= nil
  views[bufnr] = view
  local options = vim.bo[bufnr]
  options.buftype = "nofile"
  options.bufhidden = "hide"
  options.swapfile = false
  options.filetype = "iara-pdf"
  show_text(view, { "Reading PDF…" })
  prepare_windows(view)
  map_keys(view)
  watch(view)
  view.job = source.info(view.path, function(info, err)
    view.job = nil
    if not view.closed and view.document:check() then
      metadata_ready(view, info, err)
    end
  end)
end

return M
