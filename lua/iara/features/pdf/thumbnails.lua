--- A bounded strip of thumbnails. Only one Poppler job runs at a time.
local api = vim.api
local graphics = require("iara.features.pdf.graphics")
local source = require("iara.features.pdf.source")
local M = {}

local function clear(strip)
  strip.serial = strip.serial + 1
  if strip.job then
    strip.job:cancel("Thumbnail range changed")
    strip.job = nil
  end
  for _, picture in ipairs(strip.images) do
    picture:clear()
  end
  strip.images = {}
  for _, path in ipairs(strip.files) do
    graphics.forget(path)
    vim.uv.fs_unlink(path)
  end
  strip.files = {}
  graphics.refresh()
end

local function render(strip, index)
  if not strip.dir or index > strip.count then
    return
  end
  local serial = strip.serial
  local page = strip.first + index - 1
  local prefix = ("%s/%d-%d"):format(strip.dir, serial, page)
  local format = graphics.virtual_scroll() and "ppm" or "png"
  local function done(path, err)
    if serial ~= strip.serial then
      if path then
        vim.uv.fs_unlink(path)
      end
      return
    end
    strip.job = nil
    if path then
      table.insert(strip.files, path)
      local ratio = strip.info.ratios[page] or 0.707
      local w, h = graphics.fit(ratio, strip.width - 2, strip.rows - 2)
      local image = graphics.picture(path, strip.win, strip.buf, {
        preview = true,
        x = math.floor((strip.width - w) / 2),
        y = (index - 1) * strip.rows + 1,
        width = w,
        height = h,
      })
      table.insert(strip.images, image)
      graphics.refresh()
    elseif err then
      vim.notify(err, vim.log.levels.WARN)
    end
    render(strip, index + 1)
  end
  strip.job = source.raster(strip.path, page, prefix, 384, done, format)
end

local function display(strip, page)
  strip.page = math.max(1, math.min(strip.info.count, page))
  local first = math.floor((strip.page - 1) / strip.capacity) * strip.capacity
    + 1
  if first ~= strip.first then
    clear(strip)
    strip.first = first
    strip.count = math.min(strip.capacity, strip.info.count - first + 1)
    local lines = {}
    for i = 1, strip.count do
      table.insert(lines, ("  Page %d"):format(first + i - 1))
      for _ = 2, strip.rows do
        table.insert(lines, "")
      end
    end
    vim.bo[strip.buf].modifiable = true
    api.nvim_buf_set_lines(strip.buf, 0, -1, false, lines)
    vim.bo[strip.buf].modifiable = false
    render(strip, 1)
  end
  api.nvim_win_set_cursor(
    strip.win,
    { (strip.page - first) * strip.rows + 1, 0 }
  )
end

local function create(view)
  local height = math.max(1, vim.o.lines - 6)
  local width = math.min(32, math.max(1, vim.o.columns - 4))
  local rows = view.graphical and math.min(12, height) or 1
  local buf = api.nvim_create_buf(false, true)
  local win = api.nvim_open_win(buf, true, {
    relative = "editor",
    row = 1,
    col = 1,
    width = width,
    height = height,
    border = "single",
    style = "minimal",
    title = " Pages ",
  })
  return {
    buf = buf,
    win = win,
    info = view.info,
    path = view.path,
    width = width,
    rows = rows,
    capacity = math.max(1, math.floor(height / rows)),
    dir = rows >= 4 and source.directory(),
    images = {},
    files = {},
    serial = 0,
  }
end

function M.open(view, page, jump)
  local strip = create(view)
  local win, buf = strip.win, strip.buf
  vim.wo[win].cursorline = true
  vim.bo[buf].bufhidden = "wipe"
  api.nvim_create_autocmd("WinClosed", {
    pattern = tostring(win),
    once = true,
    callback = function()
      clear(strip)
      if strip.dir then
        vim.fn.delete(strip.dir, "rf")
      end
    end,
  })
  local function close()
    api.nvim_win_close(win, true)
  end
  local opts = { buffer = buf }
  vim.keymap.set("n", "q", close, opts)
  vim.keymap.set("n", "<Esc>", close, opts)
  vim.keymap.set("n", "j", function()
    display(strip, strip.page + vim.v.count1)
  end, opts)
  vim.keymap.set("n", "k", function()
    display(strip, strip.page - vim.v.count1)
  end, opts)
  vim.keymap.set("n", "<CR>", function()
    close()
    jump({ page = strip.page })
  end, opts)
  display(strip, page)
end

return M
