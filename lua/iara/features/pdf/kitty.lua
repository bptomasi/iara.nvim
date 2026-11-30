--- Composite Kitty PDF pages from rectangular placements of each PNG.
local geometry = require("iara.features.pdf.geometry")
local protocol = require("iara.features.pdf.kitty_protocol")
local api = vim.api

local M = {}
local pictures = {}
local next_id = 0xB1000000
local pending, registered = false, false

local function picture_bounds(picture)
  local win, rect = picture.win, picture.rect
  if
    not api.nvim_win_is_valid(win)
    or api.nvim_win_get_buf(win) ~= picture.buf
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
  local viewport = {
    row = origin.row,
    col = origin.col,
    rows = api.nvim_win_get_height(win),
    cols = info.width - info.textoff,
  }
  local page = {
    row = origin.row + rect.y - (rect.preview and 0 or info.topline - 1),
    col = origin.col + rect.x,
    rows = rect.height,
    cols = rect.width,
  }
  return page, geometry.intersection(page, viewport)
end

local function upload(picture, out)
  local control = ("a=t,f=100,q=2,i=%d,"):format(picture.id)
  if not vim.env.SSH_CONNECTION and not vim.env.SSH_TTY then
    out[#out + 1] =
      protocol.packet(control .. "t=f", vim.base64.encode(picture.path))
    return true
  end
  local file, err = io.open(picture.path, "rb")
  if not file then
    return nil, err
  end
  local png, read_err = file:read("*a")
  file:close()
  if not png then
    return nil, read_err
  end
  protocol.chunks(control, vim.base64.encode(png), out)
  return true
end

local function placement(picture, page, rect, index)
  local x = math.floor((rect.col - page.col) * picture.width / page.cols)
  local y = math.floor((rect.row - page.row) * picture.height / page.rows)
  local right =
    math.floor((rect.col - page.col + rect.cols) * picture.width / page.cols)
  local bottom =
    math.floor((rect.row - page.row + rect.rows) * picture.height / page.rows)
  local control = "a=p,q=2,C=1,z=-1,i=%d,p=%d,x=%d,y=%d,w=%d,h=%d,c=%d,r=%d"
  return protocol.move(rect.row, rect.col)
    .. protocol.packet(
      control:format(
        picture.id,
        index,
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
  return protocol.packet(("a=d,d=i,q=2,i=%d,p=%d"):format(picture.id, index))
end

local function update(picture, layers, out)
  local page, visible = picture_bounds(picture)
  local parts = visible
      and geometry.uncovered(visible, geometry.overlays(picture.win, layers))
    or {}
  if
    vim.deep_equal(parts, picture.parts) and vim.deep_equal(page, picture.page)
  then
    return
  end
  if #parts > 0 and not picture.uploaded then
    local ok, err = upload(picture, out)
    if not ok then
      picture:clear()
      if picture.rect.on_error then
        vim.schedule(function()
          picture.rect.on_error(err)
        end)
      end
      return
    end
    picture.uploaded = true
  end
  for index, part in ipairs(parts) do
    out[#out + 1] = placement(picture, page, part, index)
  end
  for index = #parts + 1, #picture.parts do
    out[#out + 1] = erase_placement(picture, index)
  end
  picture.page, picture.parts = page, parts
end

function M.refresh()
  if pending or not next(pictures) then
    return
  end
  pending = true
  vim.schedule(function()
    pending = false
    local out, layers = {}, geometry.layered_windows()
    for _, picture in pairs(pictures) do
      update(picture, layers, out)
    end
    protocol.send(out)
    local selection = package.loaded["iara.features.pdf.kitty_selection"]
    if selection then
      selection.repaint(layers)
    end
  end)
end

local function register()
  if not registered then
    registered = true
    api.nvim_set_decoration_provider(api.nvim_create_namespace("iara.kitty"), {
      on_end = M.refresh,
    })
  end
end

function M.picture(path, win, buf, rect)
  register()
  local width, height = require("iara.features.pdf.image_size").read(path)
  next_id = next_id + 1
  local picture = {
    id = next_id,
    path = path,
    win = win,
    buf = buf,
    rect = rect,
    width = width,
    height = height,
    parts = {},
  }
  function picture:clear()
    pictures[self.id] = nil
    if self.uploaded then
      protocol.send({ protocol.packet(("a=d,d=I,q=2,i=%d"):format(self.id)) })
      self.uploaded = false
    end
  end
  pictures[picture.id] = picture
  M.refresh()
  return picture
end

return M
