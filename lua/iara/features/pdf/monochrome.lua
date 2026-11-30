--- Invert luminance for dark, monochrome PDF reading.
local M = {}
local recolored = setmetatable({}, { __mode = "k" })

function M.frame(frame)
  if not frame.monochrome then
    local source = frame.raster
    local raster = recolored[source]
    if not raster then
      raster = vim.tbl_extend("force", {}, source, {
        palette = source.palette:gsub(
          "#(%d+);2;(%d+);(%d+);(%d+)",
          function(id, r, g, b)
            local gray = 100
              - math.floor((r * 2126 + g * 7152 + b * 722) / 10000 + 0.5)
            return ("#%s;2;%d;%d;%d"):format(id, gray, gray, gray)
          end
        ),
      })
      recolored[source] = raster
    end
    frame.monochrome = {
      raster = raster,
      first = frame.first,
      last = frame.last,
      bands = frame.bands,
    }
  end
  return frame.monochrome
end

local function finish(entry, target, ready, result)
  entry.mono_job = nil
  if entry.mono_discarded then
    vim.uv.fs_unlink(target)
    return
  end
  entry.mono_path = result.code == 0 and vim.uv.fs_stat(target) and target
  if not entry.mono_path then
    entry.mono_failed = true
    vim.uv.fs_unlink(target)
    local reason = (result.stderr or ""):match("[^\r\n]+")
    vim.notify(reason or "Could not recolor PDF page.", vim.log.levels.WARN)
  end
  ready()
end

function M.path(entry, ready)
  if entry.mono_path or entry.mono_failed or entry.mono_job then
    return entry.mono_path
  end
  local target = entry.path .. ".mono.png"
  local converter = vim.fn.executable("magick") == 1 and "magick" or "convert"
  local argv = {
    converter,
    "-limit",
    "thread",
    "2",
    entry.path,
    "-colorspace",
    "Gray",
    "-negate",
    target,
  }
  entry.mono_job = require("iara.core.proc").spawn(argv, {
    cwd = vim.fs.dirname(entry.path),
    timeout_ms = 10000,
    on_complete = function(result)
      finish(entry, target, ready, result)
    end,
  })
end

function M.discard(entry)
  entry.mono_discarded = true
  if entry.mono_job then
    entry.mono_job:cancel("PDF raster discarded")
  end
  if entry.mono_path then
    vim.uv.fs_unlink(entry.mono_path)
  end
end

return M
