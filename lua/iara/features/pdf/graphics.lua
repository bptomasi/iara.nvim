--- Show Poppler's PNG in a PDF buffer using the host terminal protocol.
local M = {}
local api = vim.api
local image
local sixel
local kitty
local kitty_selection

local function backend()
  if #api.nvim_list_uis() == 0 or vim.uv.guess_handle(1) ~= "tty" then
    return
  end
  local term = vim.env.TERM or ""
  local program = vim.env.TERM_PROGRAM
  if term == "foot" or term == "foot-extra" then
    return "sixel"
  end
  if
    vim.env.KITTY_WINDOW_ID
    or vim.env.GHOSTTY_RESOURCES_DIR
    or term == "xterm-kitty"
    or term == "xterm-ghostty"
    or program == "ghostty"
    or program == "WezTerm"
  then
    return "kitty"
  end
end

function M.options()
  return {
    backend = backend() or "kitty",
    processor = "magick_cli",
    integrations = {
      markdown = { enabled = false },
      asciidoc = { enabled = false },
      neorg = { enabled = false },
      rst = { enabled = false },
      typst = { enabled = false },
      syslang = { enabled = false },
    },
    hijack_file_patterns = {},
    max_width_window_percentage = 100,
    max_height_window_percentage = 100,
  }
end

function M.available()
  local protocol = backend()
  if not protocol or vim.fn.executable("pdftoppm") == 0 then
    return false
  end
  if vim.fn.executable("magick") == 0 and vim.fn.executable("convert") == 0 then
    return false
  end
  if not image then
    local ok, plugin = pcall(require, "image")
    if not ok then
      return false, plugin
    end
    image = plugin
  end
  if protocol == "sixel" then
    sixel = sixel or require("iara.features.pdf.sixel")
  else
    kitty = kitty or require("iara.features.pdf.kitty")
  end
  return true
end

-- Only native local Kitty can be assumed to support file offsets.
-- Other protocol implementations and remote sessions keep PNG.
function M.local_rgb()
  return vim.env.KITTY_WINDOW_ID ~= nil
    and vim.env.TERM == "xterm-kitty"
    and not vim.env.SSH_CONNECTION
    and not vim.env.SSH_TTY
end

function M.virtual_scroll()
  return sixel ~= nil
end

function M.warm(path, rect, backward)
  if sixel then
    sixel.warm(path, rect, backward)
  end
end

function M.refresh()
  if sixel then
    sixel.refresh()
  elseif kitty then
    kitty.refresh()
  end
end

function M.clear_selection(win)
  if kitty_selection then
    kitty_selection.clear(win)
  end
end

function M.selection(win, origin, cell, boxes)
  if backend() ~= "kitty" then
    return
  end
  kitty_selection = kitty_selection
    or require("iara.features.pdf.kitty_selection")
  kitty_selection.draw(win, origin, cell, boxes)
end

function M.invalidate(win)
  if sixel then
    sixel.invalidate(win)
  end
end

function M.forget(path)
  if sixel then
    sixel.forget(path)
  elseif kitty then
    kitty.forget(path)
  end
end

function M.ready(path, rect)
  return not sixel or sixel.ready(path, rect)
end

--- Whether the renderer has drawn this page at the requested viewport.
function M.page_drawn(win, top, picture)
  if sixel then
    return sixel.page_drawn(win, top)
  end
  return not kitty or kitty.page_drawn(picture, top)
end

function M.warm_zoom(path, rect)
  if sixel then
    sixel.warm_zoom(path, rect)
  end
end

function M.zoom_ready(path, rect)
  return not sixel or sixel.zoom_ready(path, rect)
end

function M.retain(path, replacement, max_size)
  if sixel then
    sixel.retain(path, replacement, max_size)
  elseif kitty then
    kitty.forget(path)
  end
end

--- Use the same measured cell aspect ratio as the terminal renderer.
function M.size()
  return require("image/utils/term").get_size()
end

function M.fit(ratio, cols, rows, zoom, crop, size)
  size = size or M.size()
  local cells = ratio * size.cell_height / size.cell_width
  local available = cols
  if zoom and zoom ~= 100 then
    local scale = zoom / 100
    local fitted = math.min(rows, cols / cells)
    rows = math.max(1, math.ceil(fitted * scale))
    cols = math.max(1, math.floor(fitted * scale * cells))
    if not crop then
      cols = math.min(cols, available)
    end
  end
  local width = math.max(1, math.min(cols, math.floor(rows * cells)))
  local height = math.max(1, math.min(rows, math.ceil(width / cells)))
  return width, height, math.min(width, available)
end

function M.picture(path, win, buf, rect)
  if sixel then
    return sixel.picture(path, win, buf, rect)
  end
  return kitty.picture(path, win, buf, rect)
end

function M.clear(pictures)
  for page, picture in pairs(pictures) do
    picture.image:clear()
    pictures[page] = nil
  end
end

return M
