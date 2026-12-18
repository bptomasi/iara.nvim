--- Local reading positions, named bookmarks and annotations.
local state = require("iara.core.state")
local api = vim.api
local M = {}

local function read(view)
  local data = state.read("reading", view.path) or {}
  data.marks = type(data.marks) == "table" and data.marks or {}
  data.notes = vim.islist(data.notes) and data.notes or {}
  return data
end

local function save(view, data)
  local ok, err = state.write("reading", view.path, data)
  if not ok then
    vim.notify("PDF: " .. err, vim.log.levels.WARN)
  end
  return ok
end

function M.restore(view)
  local position = read(view).position
  if
    type(position) == "table"
    and type(position.page) == "number"
    and position.page > 0
    and position.page % 1 == 0
    and (not position.zoom or type(position.zoom) == "number")
    and (not position.pan or type(position.pan) == "number")
    and (not position.offset or type(position.offset) == "number")
  then
    return position
  end
end

function M.remember(view, position)
  if not view.info or view.closed then
    return
  end
  local data = read(view)
  if vim.deep_equal(data.position, position) then
    return
  end
  data.position = position
  save(view, data)
end

function M.push(history, position)
  if history.replaying then
    return
  end
  local back = history.back
  if back[#back] ~= position.page then
    table.insert(back, position.page)
    if #back > 100 then
      table.remove(back, 1)
    end
  end
  history.forward = {}
end

local function travel(history, current, jump, reverse)
  local from = reverse and history.back or history.forward
  local to = reverse and history.forward or history.back
  local page = table.remove(from)
  if page then
    table.insert(to, current().page)
    history.replaying = true
    jump({ page = page })
    history.replaying = false
  end
end

local function mark(view, current, jump, writing)
  local key = vim.fn.getcharstr()
  if not key:match("^%a$") then
    return
  end
  local data = read(view)
  if writing then
    data.marks[key] = current()
    if not save(view, data) then
      return
    end
    vim.notify(("PDF: %s · page %d"):format(key, data.marks[key].page))
  elseif data.marks[key] then
    jump(data.marks[key])
  else
    vim.notify("PDF: no bookmark " .. key)
  end
end

local function annotate(view, current)
  local position = current()
  local function prompt(text, page, _, err, location)
    if err then
      return vim.notify(err, vim.log.levels.WARN)
    end
    if location then
      position.page, position.offset = page, location.top
    end
    vim.ui.input({ prompt = "PDF note: " }, function(note)
      if note and vim.trim(note) ~= "" then
        local data = read(view)
        position.note, position.text = note, text
        table.insert(data.notes, position)
        save(view, data)
      end
    end)
  end
  local selection = view.selections[api.nvim_get_current_win()]
  if selection then
    selection:read(prompt, 4096)
  else
    prompt()
  end
end

local function browse(view, jump)
  local data = read(view)
  local entries = {}
  for key, position in pairs(data.marks) do
    table.insert(entries, { label = "'" .. key, position = position })
  end
  for _, note in ipairs(data.notes) do
    local text = note.text and " · " .. note.text:gsub("%s+", " ") or ""
    table.insert(entries, { label = note.note .. text, position = note })
  end
  table.sort(entries, function(a, b)
    return a.position.page < b.position.page
  end)
  vim.ui.select(entries, {
    prompt = "PDF bookmarks and notes",
    format_item = function(item)
      return ("%4d  %s"):format(item.position.page, item.label)
    end,
  }, function(item)
    if item and not view.closed then
      jump(item.position)
    end
  end)
end

-- Both options are global. Only hide them while the slide tab is active.
local function enter_slides()
  if vim.t.iara_presentation then
    vim.t.iara_bars = { vim.o.laststatus, vim.o.showtabline }
    vim.o.laststatus, vim.o.showtabline = 0, 0
  end
end

local function leave_slides()
  local bars = vim.t.iara_bars
  if bars then
    vim.o.laststatus, vim.o.showtabline = bars[1], bars[2]
    vim.t.iara_bars = nil
  end
end

local function setup_slides()
  local group = api.nvim_create_augroup("IaraPresentation", { clear = true })
  api.nvim_create_autocmd(
    "TabEnter",
    { group = group, callback = enter_slides }
  )
  api.nvim_create_autocmd(
    "TabLeave",
    { group = group, callback = leave_slides }
  )
end

local function present(view, current, jump)
  if vim.t.iara_presentation == view.buf then
    local page = current()
    local original = vim.t.iara_original
    if #api.nvim_list_tabpages() > 1 then
      vim.cmd.tabclose()
    else
      leave_slides()
      vim.t.iara_presentation, vim.t.iara_original = nil, nil
    end
    if api.nvim_win_is_valid(original.win) then
      api.nvim_set_current_win(original.win)
    end
    page.zoom, page.pan = original.zoom, original.pan
    if api.nvim_get_current_buf() == view.buf then
      jump(page)
    end
    return
  end
  local position = current()
  local win = api.nvim_get_current_win()
  vim.cmd("tab split")
  vim.t.iara_original = { win = win, zoom = position.zoom, pan = position.pan }
  setup_slides()
  vim.t.iara_presentation = view.buf
  enter_slides()
  position.zoom, position.offset, position.pan = 100, 0, 0
  jump(position)
end

function M.bind(view, map, current, jump)
  view.history = { back = {}, forward = {} }
  map("m", function()
    mark(view, current, jump, true)
  end, "Set PDF bookmark")
  map("'", function()
    mark(view, current, jump, false)
  end, "Go to PDF bookmark")
  map("gn", function()
    annotate(view, current)
  end, "Annotate page or selection")
  map("gm", function()
    browse(view, jump)
  end, "PDF bookmarks and notes")
  map("<C-o>", function()
    travel(view.history, current, jump, true)
  end, "Previous PDF jump")
  map("<C-i>", function()
    travel(view.history, current, jump, false)
  end, "Next PDF jump")
  map("gP", function()
    present(view, current, jump)
  end, "Toggle presentation")
  map("gt", function()
    if view.info then
      require("iara.features.pdf.thumbnails").open(view, current().page, jump)
    end
  end, "Browse page thumbnails")
end

return M
