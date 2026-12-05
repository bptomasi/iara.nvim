--- Encode visible bands of Poppler's PPM pages in a libuv worker.
local ffi = require("ffi")
ffi.cdef("int memcmp(const void *, const void *, size_t);")
local memcmp = ffi.C.memcmp

local LEVELS = 64
local WHITE = LEVELS - 1
local MAX_EDGE = 4096
local MAX_BYTES = 8 * 1024 * 1024
local MAX_PIXELS = 12 * 1024 * 1024
local INK_BLOCK = 48
local floor = math.floor
local color_codec
local gray_palette

local function color_palette()
  if not color_codec then
    local source = debug.getinfo(1, "S").source:sub(2)
    color_codec = dofile(source:gsub("sixel_ppm%.lua$", "sixel_palette.lua"))
  end
  return color_codec
end

local function sample_at(from, ratio, position)
  local at = (position + 0.5) * ratio - 0.5
  return math.max(0, math.min(from - 1, at))
end

local function source_rows(height, target, span)
  local ratio = height / target
  local first = floor(sample_at(height, ratio, span.offset))
  local last = sample_at(height, ratio, span.offset + span.rows - 1)
  return first, math.min(height - 1, floor(last) + 1)
end

local function read_ppm(path, target, span)
  local file = io.open(path, "rb")
  if not file then
    return
  end
  local magic, dimensions, range = file:read("*l", "*l", "*l")
  local width, height = (dimensions or ""):match("^(%d+) (%d+)$")
  width, height = tonumber(width), tonumber(height)
  if magic ~= "P6" or range ~= "255" or not width or not height then
    file:close()
    return
  end
  if width < 1 or height < 1 or math.max(width, height) > MAX_EDGE then
    file:close()
    return
  end
  local first, last = 0, height - 1
  if span.grayscale == true or span.colors then
    first, last = source_rows(height, target, span)
  end
  local length = width * (last - first + 1) * 3
  local position = file:seek("cur", width * first * 3)
  local rgb = position and file:read(length)
  file:close()
  if rgb and #rgb == length then
    return rgb, width, height, first
  end
end

local function is_gray(pixels, bytes)
  for offset = 0, bytes - 3, 3 do
    local red = pixels[offset]
    if red ~= pixels[offset + 1] or red ~= pixels[offset + 2] then
      return false, offset
    end
  end
  return true
end

local function samples(from, to, count, offset, stride)
  local lower = ffi.new("int[?]", count)
  local upper = ffi.new("int[?]", count)
  local fraction = ffi.new("float[?]", count)
  local ratio = from / to
  for x = 0, count - 1 do
    local at = sample_at(from, ratio, x + offset)
    local left = floor(at)
    lower[x] = left * stride
    upper[x] = math.min(from - 1, left + 1) * stride
    fraction[x] = at - left
  end
  return { lower = lower, upper = upper, fraction = fraction }
end

local function write_number(out, pos, number)
  local places = number >= 1000 and 1000 or (number >= 100 and 100 or 1)
  if places == 1 and number >= 10 then
    places = 10
  end
  while places >= 1 do
    local digit = floor(number / places)
    out[pos] = 48 + digit
    pos = pos + 1
    number = number - digit * places
    places = places / 10
  end
  return pos
end

local function write_run(out, pos, pattern, count)
  if count >= 4 then
    out[pos] = 33
    pos = write_number(out, pos + 1, count)
    out[pos] = pattern
    return pos + 1
  end
  for i = 0, count - 1 do
    out[pos + i] = pattern
  end
  return pos + count
end

local function skip_empty(masks, words, x, last)
  while x <= last and x % 4 ~= 0 do
    if masks[x] ~= 0 then
      return x
    end
    x = x + 1
  end
  while x + 3 <= last and words[x / 4] == 0 do
    x = x + 4
  end
  while x <= last and masks[x] == 0 do
    x = x + 1
  end
  return x
end

local function color_plane(out, pos, masks, words, first, last)
  local x = first
  while x <= last do
    local pattern, start = masks[x], x
    x = x + 1
    if pattern == 0 then
      x = skip_empty(masks, words, x, last)
    else
      while x <= last and masks[x] == pattern do
        x = x + 1
      end
    end
    pos = write_run(out, pos, pattern + 63, x - start)
  end
  return pos
end

local function paint_band(out, masks, first, last, width, count, white)
  -- PDF pages are opaque. Paint white first, then overprint darker pixels.
  out[0] = 35
  local pos = write_number(out, 1, white)
  out[pos] = 33
  pos = write_number(out, pos + 1, width)
  out[pos] = 126
  pos = pos + 1
  local words = ffi.cast("const uint32_t*", masks)
  for color = 0, count - 1 do
    if last[color] >= 0 then
      out[pos], out[pos + 1] = 36, 35
      pos = write_number(out, pos + 2, color)
      pos = write_run(out, pos, 63, first[color])
      local base = color * width
      pos = color_plane(
        out,
        pos,
        masks,
        words,
        base + first[color],
        base + last[color]
      )
      ffi.fill(masks + base + first[color], last[color] - first[color] + 1)
      first[color] = width
      last[color] = -1
    end
  end
  return ffi.string(out, pos)
end

local function mark(masks, first, last, width, x, color, mask, white)
  if color ~= white then
    local index = color * width + x
    masks[index] = masks[index] + mask
    first[color] = math.min(first[color], x)
    last[color] = math.max(last[color], x)
  end
end

local function sample_row(image, masks, first, last, y, mask, left_x, right_x)
  local cols, rows = image.cols, image.rows
  local row1 = (rows.lower[y] - image.source_first) * image.source_width
  local row2 = (rows.upper[y] - image.source_first) * image.source_width
  local dy = rows.fraction[y]
  local source = image.pixels
  for x = left_x, right_x - 1 do
    local left, right = cols.lower[x], cols.upper[x]
    local dx = cols.fraction[x]
    local a, b = source[row1 + left], source[row2 + left]
    a = a + (source[row1 + right] - a) * dx
    b = b + (source[row2 + right] - b) * dx
    local gray = floor((a + (b - a) * dy) * (WHITE / 255) + 0.5)
    mark(masks, first, last, image.width, x, gray, mask, WHITE)
  end
end

local function grayscale_palette()
  if gray_palette then
    return gray_palette
  end
  local colors = {}
  for gray = 0, WHITE do
    local value = floor(gray / WHITE * 100 + 0.5)
    colors[#colors + 1] = ("#%d;2;%d;%d;%d"):format(gray, value, value, value)
  end
  gray_palette = table.concat(colors)
  return gray_palette
end

local function rgb_index(image, r, g, b)
  if r == 255 and g == 255 and b == 255 then
    return 0
  end
  if r == 0 and g == 0 and b == 0 then
    return 1
  end
  return image.lookup[color_codec.index(r, g, b)]
end

local function interpolate(pixels, left, right, dx)
  local a = pixels[left]
  return a + (pixels[right] - a) * dx
end

local function channel(pixels, a, b, c, d, dx, dy)
  local upper = interpolate(pixels, a, b, dx)
  local lower = interpolate(pixels, c, d, dx)
  return floor(upper + (lower - upper) * dy + 0.5)
end

local function sample_color_row(
  image,
  masks,
  first,
  last,
  y,
  mask,
  left_x,
  right_x
)
  local cols, rows, pixels = image.cols, image.rows, image.pixels
  local upper = (rows.lower[y] - image.source_first) * image.source_width
  local lower = (rows.upper[y] - image.source_first) * image.source_width
  local dy = rows.fraction[y]
  for x = left_x, right_x - 1 do
    local left, right, dx = cols.lower[x], cols.upper[x], cols.fraction[x]
    local a, b = upper + left, upper + right
    local c, d = lower + left, lower + right
    local r = channel(pixels, a, b, c, d, dx, dy)
    local g = channel(pixels, a + 1, b + 1, c + 1, d + 1, dx, dy)
    local blue = channel(pixels, a + 2, b + 2, c + 2, d + 2, dx, dy)
    local index = rgb_index(image, r, g, blue)
    mark(masks, first, last, image.width, x, index, mask, 0)
  end
end

local function native_row(image, y)
  local row = (image.rows.lower[y] - image.source_first) * image.source_width
  return image.pixels + row + image.left
end

local function native_gray_row(
  image,
  masks,
  first,
  last,
  y,
  mask,
  left_x,
  right_x
)
  local pixels = native_row(image, y)
  for x = left_x, right_x - 1 do
    local gray = floor(pixels[x * 3] * (WHITE / 255) + 0.5)
    mark(masks, first, last, image.width, x, gray, mask, WHITE)
  end
end

local function native_color_row(
  image,
  masks,
  first,
  last,
  y,
  mask,
  left_x,
  right_x
)
  local pixels = native_row(image, y)
  for x = left_x, right_x - 1 do
    local offset = x * 3
    local color =
      rgb_index(image, pixels[offset], pixels[offset + 1], pixels[offset + 2])
    mark(masks, first, last, image.width, x, color, mask, 0)
  end
end

local function paper(image, pixels, first, last)
  local left = image.cols.lower[first]
  local right = image.cols.upper[last - 1]
  return memcmp(pixels + left, image.white, right - left + 3) == 0
end

local function source_ink(image, row)
  local index = row - image.source_first
  local cached = image.ink_right[index]
  if cached ~= 0 then
    return image.ink_left[index], cached
  end
  local pixels = image.pixels + index * image.source_width
  local first, last = 0, image.width
  if paper(image, pixels, first, last) then
    first, last = image.width, -1
  else
    -- Include the source texels on both sides of each interpolated pixel.
    while
      first + INK_BLOCK < last
      and paper(image, pixels, first, first + INK_BLOCK)
    do
      first = first + INK_BLOCK
    end
    while
      last - INK_BLOCK > first and paper(image, pixels, last - INK_BLOCK, last)
    do
      last = last - INK_BLOCK
    end
  end
  image.ink_left[index], image.ink_right[index] = first, last
  return first, last
end

local function row_ink(image, y)
  local lower, upper = image.rows.lower[y], image.rows.upper[y]
  local first, last = source_ink(image, lower)
  if image.native or lower == upper then
    return first, last
  end
  local other_first, other_last = source_ink(image, upper)
  return math.min(first, other_first), math.max(last, other_last)
end

local function row_sampler(native, grayscale)
  if native then
    return grayscale and native_gray_row or native_color_row
  end
  return grayscale and sample_row or sample_color_row
end

local function sample_band(image, sample, masks, first, last, row)
  local ink = false
  for bit = 0, 5 do
    local y = row + bit
    local left, right = row_ink(image, y)
    if left < right then
      sample(image, masks, first, last, y, 2 ^ bit, left, right)
      ink = true
    end
  end
  return ink
end

local function scan(image, rows, grayscale)
  local width = image.width
  local count = grayscale and LEVELS or image.color_count
  local white = grayscale and WHITE or 0
  local sample = row_sampler(image.native, grayscale)
  local masks = ffi.new("uint8_t[?]", width * count)
  local first = ffi.new("int[?]", count)
  local last = ffi.new("int[?]", count)
  for color = 0, count - 1 do
    first[color], last[color] = width, -1
  end
  local bands, bytes = {}, 0
  -- Each nonzero pixel mask and its preceding gap account for at most
  -- seven bytes per pixel. Include every plane's header and leading gap.
  local out = ffi.new("uint8_t[?]", width * 42 + count * 12 + 16)
  local blank
  for row = 0, rows - 1, 6 do
    local ink = sample_band(image, sample, masks, first, last, row)
    if not ink and not blank then
      blank = paint_band(out, masks, first, last, width, count, white)
    end
    local band = ink
        and paint_band(out, masks, first, last, width, count, white)
      or blank
    bytes = bytes + #band + 1
    if bytes > MAX_BYTES then
      -- The cache will request the remaining visible bands as needed.
      break
    end
    bands[#bands + 1] = band
  end
  return table.concat(bands, "-")
end

local function prepare(path, width, height, page_width, span)
  local rgb, source_width, source_height, first = read_ppm(path, height, span)
  if not rgb then
    return
  end
  local pixels = ffi.cast("const uint8_t*", rgb)
  local cols = samples(source_width, page_width, width, span.left, 3)
  local left, right = cols.lower[0], cols.upper[width - 1]
  local rows = #rgb / (source_width * 3)
  -- Poppler's detail crop already matches the requested pixel grid.
  local native = source_width == page_width
    and source_height == height
    and span.left % 1 == 0
    and span.left >= 0
    and span.left + width <= page_width
  return {
    ink_left = ffi.new("int[?]", rows),
    ink_right = ffi.new("int[?]", rows),
    left = left,
    white = ("\255"):rep(right - left + 3),
    bytes = rgb, -- Keep the string alive while sampling its bytes via FFI.
    pixels = pixels,
    source_width = source_width * 3,
    source_first = first,
    width = width,
    native = native,
    cols = cols,
    rows = samples(source_height, height, span.rows, span.offset, 1),
  }
end

local function encode(image, span)
  local gray, colored_pixel = span.grayscale, nil
  if gray == nil then
    gray, colored_pixel = is_gray(image.pixels, #image.bytes)
  end
  if gray then
    return scan(image, span.rows, true), grayscale_palette(), true
  end
  local palette = color_palette()
  local colors = span.colors
    or palette.build(image.pixels, #image.bytes, colored_pixel)
  local definitions
  image.lookup, image.color_count, definitions = palette.unpack(colors)
  return scan(image, span.rows, false), definitions, false, colors
end

return function(
  path,
  width,
  height,
  page_width,
  first_band,
  last_band,
  grayscale,
  left,
  colors
)
  first_band, last_band = first_band or 1, last_band or height / 6
  if width < 1 or height < 6 or height % 6 ~= 0 then
    return
  end
  if width > page_width or width > MAX_EDGE then
    return
  end
  local span = {
    offset = (first_band - 1) * 6,
    rows = (last_band - first_band + 1) * 6,
    grayscale = grayscale,
    left = left or floor((page_width - width) / 2),
    colors = colors,
  }
  if span.offset < 0 or span.rows < 6 or span.offset + span.rows > height then
    return
  end
  -- Return the leading bands if the window exceeds one worker's budget.
  -- The cache requests the tail without converting the full zoomed page.
  span.rows = math.min(span.rows, math.floor(MAX_PIXELS / (6 * width)) * 6)
  local image = prepare(path, width, height, page_width, span)
  if image then
    return encode(image, span)
  end
end
