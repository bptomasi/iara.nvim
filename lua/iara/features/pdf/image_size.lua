--- Read the dimensions from a Poppler raster header.
local M = {}

function M.read(path)
  local file = assert(io.open(path, "rb"))
  if vim.endswith(path, ".ppm") then
    local magic, size, maximum = file:read("*l", "*l", "*l")
    local offset = file:seek()
    file:close()
    local w, h = (size or ""):match("^(%d+) (%d+)$")
    assert(
      magic == "P6" and maximum == "255" and w and h and offset,
      "Could not read the PDF thumbnail."
    )
    return tonumber(w), tonumber(h), offset
  end
  local header = file:read(24)
  file:close()
  assert(
    header and #header == 24 and header:sub(13, 16) == "IHDR",
    "Could not read the PDF thumbnail."
  )
  local function uint(at)
    local a, b, c, d = header:byte(at, at + 3)
    return ((a * 256 + b) * 256 + c) * 256 + d
  end
  return uint(17), uint(21)
end

return M
