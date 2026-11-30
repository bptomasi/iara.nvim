--- Map paper and ink to the current terminal's reading colors.
local M = {}
local recolored = setmetatable({}, { __mode = "k" })
local terminal = {}
local watching = false
local refresh_pending = false

local function component(value)
  if #value <= 4 then
    return math.floor(tonumber(value, 16) * 255 / (16 ^ #value - 1) + 0.5)
  end
end

local function terminal_color(args)
  local sequence = args.data.sequence:gsub("\027\\$", ""):gsub("\007$", "")
  local code, red, green, blue =
    sequence:match("^\027%](1[01]);rgb:(%x+)/(%x+)/(%x+)$")
  if not code then
    return
  end
  local r, g, b = component(red), component(green), component(blue)
  if not (r and g and b) then
    return
  end
  local key = code == "11" and "bg" or "fg"
  local color = r * 65536 + g * 256 + b
  if terminal[key] == color then
    return
  end
  terminal[key] = color
  if not refresh_pending then
    refresh_pending = true
    vim.schedule(function()
      refresh_pending = false
      vim.api.nvim_exec_autocmds("User", {
        pattern = "IaraPdfColorsChanged",
        modeline = false,
      })
    end)
  end
end

function M.query_terminal()
  local normal = vim.api.nvim_get_hl(0, { name = "Normal", link = false })
  if normal.bg and normal.fg then
    return
  end
  if not watching then
    vim.api.nvim_create_autocmd("TermResponse", { callback = terminal_color })
    watching = true
  end
  local background = not normal.bg and "\027]11;?\027\\" or ""
  local foreground = not normal.fg and "\027]10;?\027\\" or ""
  vim.api.nvim_ui_send(background .. foreground)
end

local function luminance(r, g, b)
  return 0.2126 * r + 0.7152 * g + 0.0722 * b
end

local function rgb(color)
  return math.floor(color / 65536), math.floor(color / 256) % 256, color % 256
end

local function colors()
  local normal = vim.api.nvim_get_hl(0, { name = "Normal", link = false })
  local bg = normal.bg
    or terminal.bg
    or (vim.o.background == "dark" and 0x171717 or 0xffffff)
  local fg = normal.fg
    or terminal.fg
    or (luminance(rgb(bg)) < 128 and 0xffffff or 0x000000)
  return fg, bg
end

local function palette(source, fg, bg)
  local fr, fg_green, fb = rgb(fg)
  local br, bg_green, bb = rgb(bg)
  local function mix(ink, paper, light)
    return math.floor((ink + (paper - ink) * light) / 2.55 + 0.5)
  end
  return (
    source:gsub("#(%d+);2;(%d+);(%d+);(%d+)", function(id, r, g, b)
      local light = luminance(tonumber(r), tonumber(g), tonumber(b)) / 100
      return ("#%s;2;%d;%d;%d"):format(
        id,
        mix(fr, br, light),
        mix(fg_green, bg_green, light),
        mix(fb, bb, light)
      )
    end)
  )
end

function M.frame(frame)
  local fg, bg = colors()
  local key = fg * 0x1000000 + bg
  if frame.monochrome_key ~= key then
    local source = frame.raster
    local cached = recolored[source]
    if not cached or cached.key ~= key then
      cached = {
        key = key,
        raster = vim.tbl_extend("force", {}, source, {
          palette = palette(source.palette, fg, bg),
        }),
      }
      recolored[source] = cached
    end
    frame.monochrome_key = key
    frame.monochrome = {
      raster = cached.raster,
      first = frame.first,
      last = frame.last,
      bands = frame.bands,
    }
  end
  return frame.monochrome
end

local function finish(entry, request, ready, result)
  request.job = nil
  if entry.mono ~= request then
    vim.uv.fs_unlink(request.path)
    return
  end
  request.ready = result.code == 0 and vim.uv.fs_stat(request.path) ~= nil
  if not request.ready then
    vim.uv.fs_unlink(request.path)
    local reason = (result.stderr or ""):match("[^\r\n]+")
    vim.notify(reason or "Could not recolor PDF page.", vim.log.levels.WARN)
  end
  ready()
end

function M.path(entry, ready)
  local fg, bg = colors()
  local key = ("#%06x,#%06x"):format(fg, bg)
  local current = entry.mono
  if current and current.key == key then
    return current.ready and current.path or nil
  end
  M.discard(entry)
  local target = ("%s.mono-%.0f.png"):format(entry.path, vim.uv.hrtime())
  local request = { key = key, path = target }
  entry.mono = request
  local converter = vim.fn.executable("magick") == 1 and "magick" or "convert"
  local argv = {
    converter,
    "-limit",
    "thread",
    "2",
    entry.path,
    "-colorspace",
    "Gray",
    "-colorspace",
    "sRGB",
    "+level-colors",
    key,
    target,
  }
  request.job = require("iara.core.proc").spawn(argv, {
    cwd = vim.fs.dirname(entry.path),
    timeout_ms = 10000,
    on_complete = function(result)
      finish(entry, request, ready, result)
    end,
  })
end

function M.discard(entry)
  local request = entry.mono
  entry.mono = nil
  if not request then
    return
  end
  if request.job then
    request.job:cancel("PDF reading colors changed")
  elseif request.ready then
    require("iara.features.pdf.graphics").forget(request.path)
    vim.uv.fs_unlink(request.path)
  end
end

return M
