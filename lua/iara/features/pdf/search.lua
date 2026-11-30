--- Cancellable literal search over batches of PDF text in reading order.
local source = require("iara.features.pdf.source")
local Search = {}
Search.__index = Search

local batch_size = 8
local cache_pages = 64

local function join_lines(lines)
  local parts, spans, offset = {}, {}, 0
  for index, line in ipairs(lines) do
    local text = type(line) == "table" and line.text or line
    local first, last = text:find("%S.*%S")
    if not first then
      first, last = text:find("%S")
    end
    if first then
      parts[#parts + 1] = text:sub(first, last)
      local finish = offset + last - first + 1
      spans[#spans + 1] = { offset, finish, first - 1, index }
      offset = finish + 1
    end
  end
  return table.concat(parts, " "), spans
end

local function range(line, index, left, right)
  local mark = { line = index, col = left, end_col = right }
  if type(line) == "table" then
    local first = vim.fn.strchars(line.text:sub(1, left), true) + 1
    local last = vim.fn.strchars(line.text:sub(1, right), true) + 1
    mark.top, mark.bottom = line.top, line.bottom
    mark.left, mark.right =
      line.x[first] or line.right, line.x[last] or line.right
  end
  return mark
end

local function hits(lines, pattern)
  local text, spans = join_lines(lines)
  local found, offset, index = {}, 0, 1
  while offset < #text do
    local _, first, last = unpack(vim.fn.matchstrpos(text, pattern, offset))
    if first < 0 then
      break
    end
    while spans[index][2] <= first do
      index = index + 1
    end
    local marks = {}
    for i = index, #spans do
      local start, finish, indent, row = unpack(spans[i])
      if start >= last then
        break
      end
      local left = math.max(first, start) - start + indent
      local right = math.min(last, finish) - start + indent
      marks[#marks + 1] = range(lines[row], row, left, right)
    end
    found[#found + 1] = marks
    offset = last
  end
  return found
end

function Search.new(path, count, term, graphical, current)
  local ignore = vim.o.ignorecase
    and (not vim.o.smartcase or vim.fn.tolower(term) == term)
  local case = ignore and [[\c]] or [[\C]]
  return setmetatable({
    path = path,
    count = count,
    graphical = graphical,
    current = current,
    pattern = case .. [[\V]] .. vim.fn.escape(term, [[\]]),
    pages = {},
    drawn = {},
    order = {},
    visible = true,
  }, Search)
end

function Search:cancel()
  self.pending = nil
  if self.job then
    local job = self.job
    self.job = nil
    job:cancel("PDF search changed")
  end
end

function Search:hide()
  self:cancel()
  self.visible = false
end

local function remember(search, page, lines)
  search.pages[page] = hits(lines, search.pattern)
  search.order[#search.order + 1] = page
  if #search.order > cache_pages then
    local expired = table.remove(search.order, 1)
    search.pages[expired], search.drawn[expired] = nil, nil
  end
end

local function first_index(matches, op)
  if op.index then
    return op.index + op.step
  end
  local start = op.step > 0 and 1 or #matches
  if not op.start then
    return start
  end
  local stop = op.step > 0 and #matches or 1
  for i = start, stop, op.step do
    local mark = matches[i][1]
    local point = mark.top or mark.line
    if (point - op.start) * op.step >= 0 then
      return i
    end
  end
  return stop + op.step
end

local function advance(search, op)
  op.start, op.index = nil, nil
  op.skipped = op.skipped + 1
  op.page = op.page + op.step
  if op.page < 1 or op.page > search.count then
    if not op.wrap then
      return false
    end
    op.page = op.step > 0 and 1 or search.count
    op.wrapped = true
  end
  return op.skipped <= search.count
end

local run

local function finish(search, op, index, err)
  search.pending = nil
  local match
  if index then
    match = search.pages[op.page][index]
    if search.active then
      search.drawn[search.active.page] = nil
    end
    search.drawn[op.page] = nil
    search.active = { page = op.page, index = index, owner = op.owner }
  end
  op.done(match, op.page, err, op.wrapped, op.reported)
end

local function load(search, op)
  local first, last = op.page, op.page
  for i = 1, batch_size - 1 do
    local page = op.page + i * op.step
    if page < 1 or page > search.count or search.pages[page] then
      break
    end
    first, last = math.min(first, page), math.max(last, page)
  end
  search.job = source.search_pages(
    search.path,
    first,
    last,
    search.graphical,
    function(pages, err)
      if search.pending ~= op then
        return
      end
      search.job = nil
      if not search.current() then
        return search:cancel()
      end
      if not pages then
        return finish(search, op, nil, err)
      end
      for page = first, last do
        remember(search, page, pages[page] or {})
      end
      run(search, op)
    end
  )
end

run = function(search, op)
  for _ = 1, batch_size * 2 do
    local matches = search.pages[op.page]
    if not matches then
      return load(search, op)
    end
    local index = first_index(matches, op)
    local count = op.step > 0 and #matches - index + 1 or index
    if count >= op.remaining then
      return finish(search, op, index + (op.remaining - 1) * op.step)
    end
    if count > 0 then
      op.remaining, op.skipped = op.remaining - count, 0
    end
    if not advance(search, op) then
      return finish(search, op)
    end
  end
  vim.schedule(function()
    if search.pending == op and search.current() then
      run(search, op)
    end
  end)
end

function Search:move(page, start, owner, step, count, wrap, done)
  self.visible = true
  local pending = self.pending
  if pending and pending.step == step and pending.owner == owner then
    pending.remaining = pending.remaining + count
    return
  end
  self:cancel()
  local active = self.active
  local op = {
    owner = owner,
    page = page,
    start = start,
    index = active
        and active.page == page
        and active.owner == owner
        and active.index
      or nil,
    step = step,
    remaining = count,
    skipped = 0,
    wrap = wrap,
    done = done,
  }
  self.pending = op
  run(self, op)
end

function Search:marks(page)
  local matches = self.pages[page]
  if not self.visible or not matches or #matches == 0 then
    return
  end
  if self.drawn[page] then
    return self.drawn[page]
  end
  local active = self.active
  local selected = active and active.page == page and active.index
  local marks = {}
  for index, match in ipairs(matches) do
    for _, mark in ipairs(match) do
      local box = vim.tbl_extend("force", mark, {
        kind = index == selected and "match" or "search",
      })
      marks[#marks + 1] = box
    end
  end
  self.drawn[page] = marks
  return marks
end

return Search
