--- PDF search commands and highlights for the text-only viewer.
local Search = require("iara.features.pdf.search")
local api = vim.api
local ns = api.nvim_create_namespace("iara.pdf.search")
local M = {}

local function notify(message, level)
  vim.notify("Iara PDF: " .. message, level)
end

local function shows_pdf(view, win)
  return not view.closed
    and api.nvim_win_is_valid(win)
    and api.nvim_win_get_buf(win) == view.buf
end

function M.text(view)
  api.nvim_buf_clear_namespace(view.buf, ns, 0, -1)
  local marks = view.search and view.search:marks(view.text_loaded_page)
  for _, mark in ipairs(marks or {}) do
    api.nvim_buf_set_extmark(view.buf, ns, mark.line + 1, mark.col, {
      end_col = mark.end_col,
      hl_group = mark.kind == "match" and "CurSearch" or "Search",
      priority = 110,
      strict = false,
    })
  end
  local target = view.search_target
  if target and target.page == view.text_loaded_page then
    view.search_target = nil
    if
      shows_pdf(view, target.win)
      and target.mark.line + 2 <= api.nvim_buf_line_count(view.buf)
    then
      api.nvim_win_set_cursor(
        target.win,
        { target.mark.line + 2, target.mark.col }
      )
    end
  end
end

function M.reset(view)
  if view.search then
    view.search:cancel()
    view.search = nil
  end
  view.search_target = nil
end

function M.hide(view)
  if view.search then
    view.search:hide()
    view.search_target = nil
    if not view.graphical then
      M.text(view)
    end
  end
end

function M.marks(view, win, page)
  local search = view.search and view.search:marks(page)
  local selection = view.selections[win]
  local selected = selection and selection:marks(page)
  if search and selected then
    return vim.list_extend(vim.list_slice(search), selected)
  end
  return search or selected
end

local function result_handler(view, win, hooks)
  return function(match, target, err, wrapped, reported)
    if not shows_pdf(view, win) then
      return
    end
    if match then
      hooks.reveal(view, win, target, match[1])
      if api.nvim_get_current_win() == win and (wrapped or reported) then
        local message = wrapped and "PDF search wrapped" or ""
        api.nvim_echo({ { message, "WarningMsg" } }, false, {})
      end
    else
      hooks.redraw(view)
      notify(
        err or ("No further match for %q."):format(view.search_term),
        err and vim.log.levels.WARN or vim.log.levels.INFO
      )
    end
  end
end

local function progress(view, search, pending)
  vim.defer_fn(function()
    if
      search.pending == pending
      and shows_pdf(view, pending.owner)
      and api.nvim_get_current_win() == pending.owner
    then
      pending.reported = true
      api.nvim_echo({ { "Searching PDF…", "ModeMsg" } }, false, {})
    end
  end, 350)
end

local function start(view, request, hooks)
  if
    not shows_pdf(view, request.win)
    or not view.info
    or not view.document:check()
  then
    return
  end
  if not view.search_term then
    return notify("Enter a search term with / or ?.", vim.log.levels.INFO)
  end
  if not view.search then
    view.search = Search.new(
      view.path,
      view.info.count,
      view.search_term,
      view.graphical,
      function()
        return not view.closed and view.document:check()
      end
    )
  end
  local page, position = hooks.locate(view, request.win)
  local previous = view.search.pending
  view.search:move(
    page,
    position,
    request.win,
    request.direction,
    request.count,
    vim.o.wrapscan,
    result_handler(view, request.win, hooks)
  )
  if view.search.pending and view.search.pending ~= previous then
    progress(view, view.search, view.search.pending)
  end
end

local function prompt(view, direction, hooks)
  local win, count = api.nvim_get_current_win(), vim.v.count1
  vim.ui.input({ prompt = direction > 0 and "/" or "?" }, function(value)
    if value == nil or not shows_pdf(view, win) then
      return
    end
    local term = vim.trim(value:gsub("%s+", " "))
    if term ~= "" and term ~= view.search_term then
      M.reset(view)
      view.search_term = term
      hooks.redraw(view)
    end
    view.search_direction = direction
    start(view, { win = win, direction = direction, count = count }, hooks)
  end)
end

function M.bind(view, map, hooks)
  map("/", function()
    prompt(view, 1, hooks)
  end, "Search PDF forward")
  map("?", function()
    prompt(view, -1, hooks)
  end, "Search PDF backward")
  local function repeat_search(multiplier)
    return function()
      start(view, {
        win = api.nvim_get_current_win(),
        direction = multiplier * (view.search_direction or 1),
        count = vim.v.count1,
      }, hooks)
    end
  end
  map("n", repeat_search(1), "Next PDF search match")
  map("N", repeat_search(-1), "Previous PDF search match")
end

return M
