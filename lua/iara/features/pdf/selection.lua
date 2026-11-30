--- Selection endpoints and asynchronous text extraction for one PDF pane.
local source = require("iara.features.pdf.source")
local text = require("iara.features.pdf.text_layout")

local M = {}
local Selection = {}
Selection.__index = Selection
local cache_pages = 8

function M.new(path, count, changed, current)
  return setmetatable({
    path = path,
    count = count,
    changed = changed,
    current = current,
    pages = {},
    history = {},
  }, Selection)
end

function Selection:remember(page, lines)
  local index = vim.fn.index(self.history, page)
  if index >= 0 then
    table.remove(self.history, index + 1)
  end
  self.history[#self.history + 1] = page
  self.pages[page] = lines
  self:trim(page)
end

function Selection:trim(keep)
  local index = 1
  while #self.history > cache_pages and index <= #self.history do
    local page = self.history[index]
    local visible = self.first and page >= self.first and page <= self.last
    if
      page ~= keep
      and not visible
      and (not self.cursor or page ~= self.cursor.page)
    then
      self.pages[table.remove(self.history, index)] = nil
    else
      index = index + 1
    end
  end
end

function Selection:valid()
  return not self.closed and (not self.current or self.current())
end

local fill_visible

local function finish_visible(self, page, lines)
  self.preview_job = nil
  if not self:valid() then
    return
  end
  if lines then
    self:remember(page, lines)
    self.changed(false)
  else
    self.unavailable[page] = true
    fill_visible(self)
  end
end

fill_visible = function(self)
  if self.preview_job or self.job or self.reading then
    return
  end
  for page = self.first, self.last do
    if not self.pages[page] and not self.unavailable[page] then
      self.preview_job = source.text_layout(self.path, page, function(lines)
        finish_visible(self, page, lines)
      end)
      return
    end
  end
end

function Selection:visible(first, last)
  if not self.cursor then
    return
  end
  local begin, finish = text.ordered(self.anchor, self.cursor)
  first, last = math.max(first, begin.page), math.min(last, finish.page)
  if first ~= self.first or last ~= self.last then
    self.first, self.last, self.unavailable = first, last, {}
    self:trim()
  end
  if not self.preview_job and self:valid() then
    fill_visible(self)
  end
end

function Selection:load(page, use)
  if not self:valid() then
    return
  end
  if self.pages[page] then
    local lines = self.pages[page]
    self:remember(page, lines)
    use(lines)
    return
  end
  if self.job then
    self.pending = { page, use }
    return
  end
  self.job = source.text_layout(self.path, page, function(lines, err)
    self.job = nil
    if not self:valid() then
      return
    end
    local pending = self.pending
    self.pending = nil
    if lines then
      self:remember(page, lines)
    elseif err then
      vim.notify("Iara PDF: " .. err, vim.log.levels.WARN)
    end
    use(lines)
    if pending and not self.closed then
      self:load(unpack(pending))
    end
  end)
end

function Selection:place(page, line, column, follow)
  self.cursor = { page = page, line = line, column = column }
  self.anchor = self.anchor or self.cursor
  self.mark_cache = {}
  self.changed(follow)
end

function Selection:point(page, x, y, unavailable, follow)
  if self.reading then
    return
  end
  self:load(page, function(lines)
    local line, column = text.nearest(lines or {}, x, y)
    if line then
      self.preferred_x = nil
      self:place(page, line, column, follow)
    elseif not self.anchor then
      if lines then
        vim.notify("This PDF page has no selectable text.", vim.log.levels.INFO)
      end
      if unavailable then
        unavailable()
      end
    end
  end)
end

function Selection:line(page, index, direction, x)
  self:load(page, function(lines)
    if not lines then
      return
    end
    index = index or (direction > 0 and 1 or #lines)
    local line = lines[index]
    if line then
      self:place(page, index, text.column(line, x), true)
    elseif page + direction >= 1 and page + direction <= self.count then
      self:line(page + direction, nil, direction, x)
    end
  end)
end

function Selection:vertical(direction)
  local cursor = self.cursor
  if not cursor or self.job or self.reading then
    return
  end
  local line = self.pages[cursor.page][cursor.line]
  local x = self.preferred_x or line.x[cursor.column]
  self.preferred_x = x
  self:line(cursor.page, cursor.line + direction, direction, x)
end

function Selection:horizontal(direction)
  local cursor = self.cursor
  if not cursor or self.job or self.reading then
    return
  end
  self.preferred_x = nil
  local line = self.pages[cursor.page][cursor.line]
  local column = cursor.column + direction
  if column > 0 and column < #line.x then
    return self:place(cursor.page, cursor.line, column, true)
  end
  self:line(
    cursor.page,
    cursor.line + direction,
    direction,
    direction < 0 and 1 or 0
  )
end

function Selection:caret()
  local cursor = self.cursor
  local line = self.pages[cursor.page][cursor.line]
  return text.caret(line, self.anchor, cursor)
end

function Selection:marks(page)
  local lines, cursor = self.pages[page], self.cursor
  if not lines or not cursor then
    return
  end
  local first, last = text.ordered(self.anchor, cursor)
  if page < first.page or page > last.page then
    return
  end
  if self.mark_cache[page] then
    return self.mark_cache[page]
  end
  local marks = {}
  text.each_line(lines, page, first, last, function(line, left, right)
    marks[#marks + 1] = {
      left = line.x[left],
      right = line.x[right + 1],
      top = line.top,
      bottom = line.bottom,
    }
  end)
  if page == cursor.page then
    local line = lines[cursor.line]
    local x = self:caret()
    marks[#marks + 1] = {
      left = x,
      right = x,
      top = line.top,
      bottom = line.bottom,
      caret = true,
    }
  end
  self.mark_cache[page] = marks
  return marks
end

local function read_page(lines, page, first, last)
  local parts = {}
  text.each_line(lines, page, first, last, function(line, left, right)
    parts[#parts + 1] =
      vim.fn.strcharpart(line.text, left - 1, right - left + 1, true)
  end)
  return #parts > 0 and table.concat(parts, "\n") or nil
end

local function append_page(excerpt, lines, page, first, last)
  local part = read_page(lines, page, first, last)
  if part then
    excerpt.bytes = excerpt.bytes + #part + (#excerpt > 0 and 1 or 0)
    excerpt[#excerpt + 1] = part
  end
  local line = page == first.page and lines[first.line]
  if line then
    return { top = line.top, left = line.x[first.column] }
  end
end

function Selection:read(use, max_bytes)
  if not self.cursor or self.job or self.reading or not self:valid() then
    return
  end
  self.reading = true
  local first, last = text.ordered(self.anchor, self.cursor)
  local selected = { bytes = 0 }
  local position
  local function finish(result, err)
    self.reading = nil
    use(result, first.page, last.page, err, position)
  end
  local function page_text(page)
    if not self:valid() then
      return
    end
    if page > last.page then
      return finish(table.concat(selected, "\n"))
    end
    self:load(page, function(lines)
      if not lines then
        self.reading = nil
        return
      end
      position = append_page(selected, lines, page, first, last) or position
      if max_bytes and selected.bytes > max_bytes then
        return finish(
          nil,
          "PDF selection is too long. Select a shorter excerpt."
        )
      end
      vim.schedule(function()
        page_text(page + 1)
      end)
    end)
  end
  page_text(first.page)
end

function Selection:close()
  self.closed = true
  if self.job then
    self.job:cancel("PDF selection ended")
  end
  if self.preview_job then
    self.preview_job:cancel("PDF selection ended")
  end
end

return M
