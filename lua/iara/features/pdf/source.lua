--- Bounded Poppler requests shared by the viewer and the picker.
local proc = require("iara.core.proc")

local M = {}
M.fast_png_threshold = 1536

local function run(path, argv, options, callback)
  return proc.spawn(argv, {
    cwd = vim.fs.dirname(path),
    env = { LC_ALL = "C" },
    timeout_ms = options.timeout,
    stdout = options.stdout,
    stderr = options.stderr,
    on_complete = function(result)
      if result.status == "exited" and result.code == 0 then
        callback(result.stdout or "")
      elseif result.status == "cancelled" then
        callback(nil, nil)
      elseif result.status == "timeout" then
        callback(nil, "PDF processing timed out.")
      else
        local message = result.error and result.error.message
        callback(
          nil,
          message
            or (result.stderr or ""):match("[^\r\n]+")
            or "Could not read PDF."
        )
      end
    end,
  })
end

local function page_ratios(output)
  local ratios = {}
  for page, w, h in
    output:gmatch("\nPage%s+(%d+) size:%s*([%d.]+) x ([%d.]+) pts")
  do
    local width, height = tonumber(w), tonumber(h)
    if width and height and width > 0 and height > 0 then
      ratios[tonumber(page)] = width / height
    end
  end
  for page, rotation in output:gmatch("\nPage%s+(%d+) rot:%s*(%-?%d+)") do
    local index = tonumber(page)
    if ratios[index] and tonumber(rotation) % 180 == 90 then
      ratios[index] = 1 / ratios[index]
    end
  end
  return ratios
end

function M.info(path, callback)
  return run(path, { "pdfinfo", "-l", "2147483647", path }, {
    timeout = 5000,
    stdout = { max_bytes = 4 * 1024 * 1024 },
  }, function(output, err)
    if not output then
      return callback(nil, err)
    end
    local count = tonumber(output:match("\nPages:%s*(%d+)"))
    if not count or count < 1 then
      return callback(nil, "Could not read PDF page count.")
    end
    local ratios = page_ratios(output)
    callback({ count = count, ratios = ratios })
  end)
end

function M.outline(path, callback)
  -- Poppler includes the whole outline even when only page one is
  -- converted. Ignore images so it never creates auxiliary files.
  local argv = {
    "pdftohtml",
    "-xml",
    "-i",
    "-stdout",
    "-q",
    "-f",
    "1",
    "-l",
    "1",
    path,
  }
  return run(path, argv, {
    timeout = 8000,
    stdout = { max_bytes = 4 * 1024 * 1024 },
  }, function(output, err)
    if not output then
      return callback(nil, err)
    end
    callback(require("iara.features.pdf.outline").parse(output))
  end)
end

function M.directory()
  return vim.uv.fs_mkdtemp(vim.fn.tempname() .. "-pdf-XXXXXX")
end

local function raster_command(path, first, last, prefix, size, format, progress)
  local argv = { "pdftoppm", "-f", tostring(first), "-l", tostring(last) }
  if format ~= "ppm" then
    argv[#argv + 1] = "-png"
  end
  if first == last then
    argv[#argv + 1] = "-singlefile"
  end
  if progress then
    argv[#argv + 1] = "-progress"
  end
  return vim.list_extend(argv, { "-scale-to", tostring(size), path, prefix })
end

local raster_options = { timeout = 15000, stdout = { mode = "discard" } }

local function render(path, argv, output_path, callback)
  return run(path, argv, raster_options, function(output, err)
    local info = output and vim.uv.fs_stat(output_path)
    if info then
      return callback(output_path, nil, info.size)
    end
    vim.uv.fs_unlink(output_path)
    callback(nil, err or (output and "Could not rasterize PDF page."))
  end)
end

local function raster_page(path, page, prefix, size, callback, format)
  local output_path = prefix .. (format == "ppm" and ".ppm" or ".png")
  local argv = raster_command(path, page, page, prefix, size, format)
  return render(path, argv, output_path, callback)
end

-- Large PNGs compress faster at level 1. Keep Poppler's pixels and fall
-- back to its own PNG writer if the converter cannot publish the image.
local function large_png(path, page, prefix, size, callback, converter)
  local output = prefix .. ".png"
  local request = {}
  function request:cancel(reason)
    return self.job:cancel(reason)
  end
  local function convert(ppm, err)
    if not ppm then
      return callback(nil, err)
    end
    local argv = {
      converter,
      "-limit",
      "thread",
      "2",
      ppm,
      "-define",
      "png:compression-level=1",
      "-define",
      "png:compression-filter=0",
      "PNG24:" .. output,
    }
    request.job = render(path, argv, output, function(png, failure, bytes)
      vim.uv.fs_unlink(ppm)
      if png or not failure then
        return callback(png, failure, bytes)
      end
      request.job = raster_page(path, page, prefix, size, callback, "png")
    end)
  end
  request.job = raster_page(path, page, prefix, size, convert, "ppm")
  return request
end

function M.raster(path, page, prefix, size, callback, format)
  if format == "png" and size > M.fast_png_threshold then
    local converter = vim.fn.executable("magick") == 1 and "magick"
      or vim.fn.executable("convert") == 1 and "convert"
    if converter then
      return large_png(path, page, prefix, size, callback, converter)
    end
  end
  return raster_page(path, page, prefix, size, callback, format)
end

function M.crop(path, page, prefix, crop, callback)
  local number = tostring(page)
  local argv = { "pdftoppm", "-f", number, "-l", number, "-singlefile" }
  vim.list_extend(argv, {
    "-scale-to-x",
    tostring(crop.page_width),
    "-scale-to-y",
    tostring(crop.page_height),
    "-x",
    tostring(crop.x),
    "-y",
    tostring(crop.y),
    "-W",
    tostring(crop.width),
    "-H",
    tostring(crop.height),
    path,
    prefix,
  })
  return render(path, argv, prefix .. ".ppm", callback)
end

local function batch_page(path)
  local stat = vim.uv.fs_stat(path)
  if stat and stat.type == "file" then
    return { path = path, bytes = stat.size }
  end
end

local function batch_files(dir, first, last, format)
  local pages = {}
  local files = vim.uv.fs_scandir(dir)
  if not files then
    return pages
  end
  while true do
    local name = vim.uv.fs_scandir_next(files)
    if not name then
      break
    end
    local page = tonumber(name:match("^page%-(%d+)%." .. format .. "$"))
    if page and page >= first and page <= last then
      pages[page] = batch_page(dir .. "/" .. name)
    end
  end
  return pages
end

local function progress_stream(dir, first, last, format, on_page)
  local prefix = dir .. "/"
  local name = "^page%-(%d+)%." .. format .. "$"
  local function publish(line)
    -- Poppler prints the output path on stderr after closing the page file.
    local number, file = line:match("^(%d+)%s+%d+%s+(.+)$")
    local page = tonumber(number)
    if not page or page < first or page > last then
      return
    end
    if vim.startswith(file, prefix) then
      local index = tonumber(file:sub(#prefix + 1):match(name))
      local raster = index == page and batch_page(file)
      if raster then
        on_page(page, raster)
      end
    end
  end
  return {
    mode = "lines",
    on_data = function(lines)
      for _, line in ipairs(lines) do
        publish(line)
      end
    end,
  }
end

---Read only the numbered outputs from this job's own temporary directory.
function M.batch(path, first, last, dir, size, format, callback, on_page)
  local argv =
    raster_command(path, first, last, dir .. "/page", size, format, on_page)
  local options = vim.tbl_extend("force", {}, raster_options)
  if on_page then
    options.stderr = progress_stream(dir, first, last, format, on_page)
  end
  return run(path, argv, options, function(output)
    callback(output and batch_files(dir, first, last, format) or {})
  end)
end

local function text_command(path, first, last, format)
  return {
    "pdftotext",
    "-f",
    tostring(first),
    "-l",
    tostring(last),
    format,
    path,
    "-",
  }
end

local function text_lines(output)
  local clean = output:gsub("[%z\r\f]", "")
  return vim.split(clean, "\n", { plain = true, trimempty = true })
end

function M.text(path, page, callback)
  local argv = text_command(path, page, page, "-layout")
  return run(path, argv, { timeout = 15000 }, function(output, err)
    if not output then
      return callback(nil, err)
    end
    local lines = text_lines(output)
    if #lines == 0 then
      lines = { "This page has no extractable text." }
    end
    callback(lines)
  end)
end

function M.text_layout(path, page, callback)
  return M.search_pages(path, page, page, true, function(pages, err)
    callback(pages and (pages[page] or {}), err)
  end)
end

function M.search_pages(path, first, last, graphical, callback)
  local format = graphical and "-tsv" or "-layout"
  local argv = text_command(path, first, last, format)
  return run(path, argv, {
    timeout = 15000,
    stdout = { max_bytes = (last - first + 1) * 4 * 1024 * 1024 },
  }, function(output, err)
    if not output then
      return callback(nil, err)
    end
    if graphical then
      local pages = require("iara.features.pdf.text_layout").parse_pages(output)
      return callback(pages)
    end
    local pages = {}
    for index, body in ipairs(vim.split(output, "\f", { plain = true })) do
      if first + index - 1 > last then
        break
      end
      pages[first + index - 1] = text_lines(body)
    end
    callback(pages)
  end)
end

return M
