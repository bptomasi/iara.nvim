--- Reading-order lines and carets in page-relative coordinates.
local M = {}

local function add_word(line, text, left, right)
  if #line.parts > 0 then
    line.parts[#line.parts + 1] = " "
    line.x[#line.x + 1] = line.right
  end
  line.parts[#line.parts + 1] = text
  local length = vim.fn.strchars(text, true)
  for index = 0, length - 1 do
    line.x[#line.x + 1] = left + (right - left) * index / length
  end
  line.right = right
end

local function finish(line, lines)
  if line and #line.parts > 0 then
    line.text = table.concat(line.parts)
    line.parts = nil
    line.x[#line.x + 1] = line.right
    lines[#lines + 1] = line
  end
end

---Poppler reports exact line and word boxes. Estimate the positions of
---individual graphemes within each word and keep its original UTF-8 text.
function M.parse_pages(tsv)
  local pages, lines, line, width, height = {}, nil, nil, nil, nil
  local first
  for row in tsv:gmatch("[^\r\n]+") do
    local level, page, x, y, w, h, text = row:match(
      "^(%d)\t(%d+)\t%d+\t%d+\t%d+\t%d+\t([%d.%-]+)\t([%d.%-]+)"
        .. "\t([%d.%-]+)\t([%d.%-]+)\t[^\t]+\t(.*)$"
    )
    x, y, w, h = tonumber(x), tonumber(y), tonumber(w), tonumber(h)
    if level == "1" then
      finish(line, lines)
      line, width, height = nil, nil, nil
      if w > 0 and h > 0 then
        page = tonumber(page)
        lines = {}
        pages[page] = lines
        first = first or page
        width, height = w, h
      end
    elseif width and level == "4" then
      finish(line, lines)
      line = { top = y / height, bottom = (y + h) / height, x = {}, parts = {} }
    elseif line and level == "5" and text ~= "" then
      add_word(line, text, x / width, (x + w) / width)
    end
  end
  finish(line, lines)
  return pages, first
end

function M.parse(tsv)
  local pages, first = M.parse_pages(tsv)
  return pages[first] or {}
end

function M.column(line, x)
  for index = 1, #line.x - 1 do
    if x < line.x[index + 1] then
      return index
    end
  end
  return #line.x - 1
end

function M.nearest(lines, x, y)
  local closest, best = nil, math.huge
  for index, line in ipairs(lines) do
    local dx = math.max(line.x[1] - x, x - line.right, 0)
    local dy = math.max(line.top - y, y - line.bottom, 0)
    local distance = dx * dx + dy * dy
    if distance < best then
      closest, best = index, distance
    end
  end
  return closest, closest and M.column(lines[closest], x)
end

local function after(a, b)
  if a.page ~= b.page then
    return a.page > b.page
  end
  if a.line ~= b.line then
    return a.line > b.line
  end
  return a.column > b.column
end

function M.ordered(anchor, cursor)
  if after(anchor, cursor) then
    return cursor, anchor
  end
  return anchor, cursor
end

---The caret is on the outside edge of the active selected character.
function M.caret(line, anchor, cursor)
  local column = cursor.column + (after(anchor, cursor) and 0 or 1)
  return line.x[column]
end

---Call `use` with the inclusive character range of each selected line.
function M.each_line(lines, page, first, last, use)
  if page < first.page or page > last.page then
    return
  end
  local start = page == first.page and first.line or 1
  local stop = page == last.page and last.line or #lines
  for index = start, stop do
    local line = lines[index]
    local left = page == first.page and index == first.line and first.column
      or 1
    local right = page == last.page and index == last.line and last.column
      or #line.x - 1
    use(line, left, right)
  end
end

return M
