--- Composite Kitty PDF pages from rectangular placements of each PNG.
local geometry = require("iara.features.pdf.geometry")
local images = require("iara.features.pdf.kitty_images")
local protocol = require("iara.features.pdf.kitty_protocol")
local api = vim.api

local M = {}
local pictures, outgoing, windows = {}, {}, {}
local next_placement = 0
local pending, registered, exiting = false, false, false
local changed, has_layers = false, false

local function screen_for(win, screens, layers)
  if screens[win] ~= nil then
    return screens[win]
  end
  screens[win] = false
  if
    not api.nvim_win_is_valid(win)
    or api.nvim_win_get_tabpage(win) ~= api.nvim_get_current_tabpage()
    or api.nvim_win_get_config(win).hide
  then
    return
  end
  local info = vim.fn.getwininfo(win)[1]
  local origin = vim.fn.screenpos(win, info.topline, 1)
  if origin.row == 0 or origin.col == 0 then
    return
  end
  local screen = {
    buf = api.nvim_win_get_buf(win),
    row = origin.row,
    col = origin.col,
    rows = api.nvim_win_get_height(win),
    cols = info.width - info.textoff,
    top = info.topline,
    covered = geometry.overlays(win, layers),
  }
  screens[win] = screen
  return screen
end

local function picture_bounds(picture, screens, layers)
  local screen = screen_for(picture.win, screens, layers)
  if not screen or screen.buf ~= picture.buf then
    return
  end
  local rect = picture.rect
  local top = rect.topline and rect.topline() or screen.top
  local page = {
    row = screen.row + rect.y - (rect.preview and 0 or top - 1),
    col = screen.col + rect.x,
    rows = rect.height,
    cols = rect.width,
  }
  local visible = geometry.intersection(page, screen)
  return page, visible and geometry.uncovered(visible, screen.covered), top
end

local function same_rect(a, b)
  return a == b
    or (
      a
      and b
      and a.row == b.row
      and a.col == b.col
      and a.rows == b.rows
      and a.cols == b.cols
    )
end

local function placement_id(picture, index)
  if not picture.ids[index] then
    next_placement = next_placement + 1
    picture.ids[index] = next_placement
  end
  return picture.ids[index]
end

local function placement(picture, page, rect, index)
  local image = picture.image
  local x = math.floor((rect.col - page.col) * image.width / page.cols)
  local y = math.floor((rect.row - page.row) * image.height / page.rows)
  local right =
    math.floor((rect.col - page.col + rect.cols) * image.width / page.cols)
  local bottom =
    math.floor((rect.row - page.row + rect.rows) * image.height / page.rows)
  local control = "a=p,q=%d,C=1,z=-1,i=%d,p=%d,x=%d,y=%d,w=%d,h=%d,c=%d,r=%d"
  return protocol.move(rect.row, rect.col)
    .. protocol.packet(
      control:format(
        image.can_retry and 1 or 2,
        image.id,
        placement_id(picture, index),
        x,
        y,
        math.max(1, right - x),
        math.max(1, bottom - y),
        rect.cols,
        rect.rows
      )
    )
end

local function erase_placement(picture, index)
  return protocol.packet(
    ("a=d,d=i,q=2,i=%d,p=%d"):format(picture.image.id, picture.ids[index])
  )
end

local function upload(picture, out)
  local ok, err = images.upload(picture.image, out)
  if not ok then
    picture:clear()
    if picture.rect.on_error then
      vim.schedule(function()
        picture.rect.on_error(err)
      end)
    end
  end
  return ok
end

local function update(picture, screens, layers, out)
  local page, parts, top = picture_bounds(picture, screens, layers)
  parts = parts or {}
  if #parts > 0 and not upload(picture, out) then
    return
  end
  local revision = picture.image.revision
  local moved = not same_rect(page, picture.page)
    or picture.revision ~= revision
  for index, part in ipairs(parts) do
    if moved or not same_rect(part, picture.parts[index]) then
      out[#out + 1] = placement(picture, page, part, index)
    end
  end
  for index = #parts + 1, #picture.parts do
    out[#out + 1] = erase_placement(picture, index)
  end
  picture.page, picture.parts, picture.revision = page, parts, revision
  picture.drawn_top = #parts > 0 and top or nil
end

--- Whether the visible placements have been updated for this viewport.
function M.page_drawn(picture, top)
  return picture.drawn_top == top
end

function M.refresh()
  if exiting or pending or (#outgoing == 0 and not next(pictures)) then
    return
  end
  pending = true
  vim.schedule(function()
    pending = false
    local out, screens = outgoing, {}
    local layers = geometry.layered_windows()
    has_layers = #layers > 0
    outgoing = {}
    for picture in pairs(pictures) do
      update(picture, screens, layers, out)
    end
    protocol.send(out)
    local selection = package.loaded["iara.features.pdf.kitty_selection"]
    if selection then
      selection.repaint(layers)
    end
  end)
end

local function watch_redraws()
  api.nvim_set_decoration_provider(api.nvim_create_namespace("iara.kitty"), {
    on_start = function()
      changed = false
      return next(windows) ~= nil
    end,
    on_win = function(_, win)
      changed = changed
        or windows[win] ~= nil
        or api.nvim_win_get_config(win).relative ~= ""
      return false
    end,
    on_end = function()
      -- A hidden float may disappear without visiting its window again.
      if changed or has_layers then
        M.refresh()
      end
    end,
  })
  api.nvim_create_autocmd({ "WinNew", "WinClosed", "WinResized", "TabEnter" }, {
    callback = M.refresh,
  })
end

local function register()
  if not registered then
    registered = true
    watch_redraws()
    api.nvim_create_autocmd("TermResponse", {
      callback = function(args)
        if args.data and images.missing(args.data.sequence) then
          M.refresh()
        end
      end,
    })
    api.nvim_create_autocmd("VimLeavePre", {
      callback = function()
        exiting = true
        images.clear(outgoing)
        protocol.send(outgoing)
        outgoing = {}
      end,
    })
  end
end

function M.forget(path)
  images.forget(path, outgoing)
  M.refresh()
end

function M.picture(path, win, buf, rect)
  register()
  local picture = {
    image = images.hold(path),
    win = win,
    buf = buf,
    rect = rect,
    parts = {},
    ids = {},
  }
  function picture:clear()
    if not pictures[self] then
      return
    end
    pictures[self] = nil
    windows[win] = windows[win] > 1 and windows[win] - 1 or nil
    for index in ipairs(self.parts) do
      outgoing[#outgoing + 1] = erase_placement(self, index)
    end
    images.release(self.image, outgoing)
    M.refresh()
  end
  pictures[picture] = true
  windows[win] = (windows[win] or 0) + 1
  M.refresh()
  return picture
end

return M
