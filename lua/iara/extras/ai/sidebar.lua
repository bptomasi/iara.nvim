--- Context, quick actions and a navigable index of the current conversation.
local float = require("iara.core.float")
local layout = require("iara.features.picker.layout")
local api = vim.api
local M = {}

local statuses = {
  done = { "✓", "IaraAskSidebarDone" },
  running = { "…", "IaraAskSpinner" },
  failed = { "!", "IaraAskError" },
  cancelled = { "–", "IaraAskMeta" },
}

local function add(rows, text, group, action)
  rows[#rows + 1] = { text = text, group = group, run = action }
end

local function history(popup, rows, handlers)
  add(rows, "", nil)
  add(rows, "This conversation", "IaraAskSection")
  local turns = popup.conversation.turns
  if #turns == 0 then
    add(rows, "No questions yet", "IaraAskMeta")
    return
  end
  for index, turn in ipairs(turns) do
    local status = statuses[turn.status] or statuses.done
    local question = turn.question:gsub("%s+", " ")
    local text = ("%s %d. %s"):format(status[1], index, question)
    add(rows, text, status[2], function()
      handlers.jump(popup, index)
    end)
    rows[#rows].turn = index
  end
end

local function add_context(popup, rows, handlers)
  local source = popup.source == "pdf" and "PDF" or popup.filetype
  if source == "" then
    source = "Text"
  end
  local count = #popup.excerpt
  add(rows, "Context", "IaraAskSection")
  add(rows, vim.fs.basename(popup.location), "IaraAskSidebarSource")
  local details = ("%s · %d %s"):format(
    source,
    count,
    count == 1 and "line" or "lines"
  )
  add(rows, details, "IaraAskMeta")
  add(rows, "View excerpt", nil, handlers.context)
  add(rows, "", nil)
end

local function workspace(popup, rows, handlers)
  local chat = popup.conversation
  if not chat.cwd then
    return
  end
  local directory = vim.fs.basename(chat.cwd)
  add(rows, "Workspace", "IaraAskSection")
  add(
    rows,
    vim.fn.strtrans(directory ~= "" and directory or chat.cwd),
    "IaraAskSidebarSource"
  )
  add(rows, chat.model or "Model · CLI default", nil, handlers.model)
  if chat.effort then
    add(rows, "Effort · " .. chat.effort, "IaraAskMeta")
  end
end

local function entries(popup)
  local rows = {}
  local handlers = popup.sidebar.handlers
  workspace(popup, rows, handlers)
  local has_context = #popup.excerpt > 0
  if has_context then
    add_context(popup, rows, handlers)
  end
  add(rows, "Quick actions", "IaraAskSection")
  local actions = has_context and "Actions and templates" or "Actions"
  add(rows, actions, nil, handlers.actions)
  if handlers.history then
    add(rows, "Search saved history", nil, handlers.history)
  end
  local follow = popup.autoscroll and "Pause auto-scroll"
    or "Resume auto-scroll"
  add(rows, follow, nil, handlers.follow)
  if #popup.conversation.turns > 0 then
    add(rows, "Copy conversation", nil, handlers.transcript)
  end
  history(popup, rows, handlers)
  return rows
end

local function present(row, width)
  local prefix = row.run and (row.turn and " " or " › ") or " "
  return float.truncate(prefix .. row.text, width - layout.BAR_WIDTH - 1)
end

function M.render(popup)
  local side = popup.sidebar
  if not (side and side.visible and api.nvim_win_is_valid(side.win)) then
    return
  end
  local rows, lines, highlights = entries(popup), {}, {}
  local width = api.nvim_win_get_width(side.win)
  for i, row in ipairs(rows) do
    lines[i] = present(row, width)
    if row.group then
      highlights[#highlights + 1] = { i - 1, row.group }
    end
  end
  side.rows = rows
  vim.bo[side.buf].modifiable = true
  api.nvim_buf_set_lines(side.buf, 0, -1, false, lines)
  vim.bo[side.buf].modifiable = false
  api.nvim_buf_clear_namespace(side.buf, side.ns, 0, -1)
  for _, mark in ipairs(highlights) do
    api.nvim_buf_set_extmark(side.buf, side.ns, mark[1], 0, {
      end_col = #lines[mark[1] + 1],
      hl_group = mark[2],
    })
  end
end

local function row_at_cursor(side)
  return side.rows[api.nvim_win_get_cursor(side.win)[1]]
end

local function bindings(popup, side)
  local handlers = side.handlers
  local function map(key, use, desc)
    vim.keymap.set("n", key, use, { buffer = side.buf, desc = desc })
  end
  local function with_turn(use)
    return function()
      local row = row_at_cursor(side)
      if row and row.turn then
        use(popup, row.turn)
      end
    end
  end
  map("<CR>", function()
    local row = row_at_cursor(side)
    if row and row.run then
      row.run(popup)
    end
  end, "Open the highlighted session item")
  map("e", with_turn(handlers.edit_turn), "Reuse the highlighted question")
  map("y", with_turn(handlers.copy_turn), "Copy the highlighted answer")
  map("<C-l>", function()
    handlers.input(popup)
  end, "Focus the question")
  map("<Tab>", function()
    handlers.input(popup)
  end, "Focus the question")
  map("<C-g>", function()
    handlers.actions(popup)
  end, "Show Ask AI actions")
  local function close()
    handlers.close(popup)
  end
  map("q", close, "Close the Ask AI popup")
  vim.keymap.set({ "n", "x" }, "<C-c>", close, {
    buffer = side.buf,
    desc = "Close the Ask AI popup",
  })
end

function M.setup(popup, handlers)
  local buf = api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = "hide"
  local side = {
    buf = buf,
    handlers = handlers,
    ns = api.nvim_create_namespace("IaraAskSidebar"),
    rows = {},
  }
  popup.sidebar = side
  bindings(popup, side)
end

function M.place(popup, config)
  local side = popup.sidebar
  local was_visible = side.visible
  side.visible = config ~= nil
  if not config then
    if was_visible and api.nvim_win_is_valid(side.win) then
      if side.win == api.nvim_get_current_win() then
        api.nvim_set_current_win(popup.win)
      end
      vim.wo[side.win].cursorline = false
      api.nvim_win_set_config(side.win, { hide = true })
    end
    return
  end
  if side.win and api.nvim_win_is_valid(side.win) then
    config.style = nil
    api.nvim_win_set_config(side.win, config)
    -- The sidebar has a fixed width. Refresh its rows only after hiding.
    if not was_visible then
      M.render(popup)
    end
    return
  end
  side.win = api.nvim_open_win(side.buf, false, config)
  local wo = vim.wo[side.win]
  wo.wrap = false
  wo.cursorline = false
  wo.cursorlineopt = "line"
  wo.statuscolumn = layout.BAR
  wo.winhighlight = "Normal:NormalFloat,NormalNC:NormalFloat,"
    .. "CursorLine:IaraSearchSelection"
  M.render(popup)
end

local function focus_first_action(side)
  for index, row in ipairs(side.rows) do
    if row.run then
      api.nvim_win_set_cursor(side.win, { index, 0 })
      return
    end
  end
end

function M.focus(popup)
  local side = popup.sidebar
  if side.visible and side.win and api.nvim_win_is_valid(side.win) then
    vim.cmd.stopinsert()
    api.nvim_set_current_win(side.win)
    if api.nvim_win_get_cursor(side.win)[1] == 1 then
      focus_first_action(side)
    end
    return
  end
  local available = vim.tbl_filter(function(row)
    return row.run ~= nil
  end, entries(popup))
  local editing = vim.fn.mode():sub(1, 1) == "i"
  vim.ui.select(available, {
    prompt = "Session · " .. popup.location,
    format_item = function(row)
      return row.text
    end,
  }, function(row)
    if row and not popup.closed then
      row.run(popup)
    end
    if
      editing
      and not popup.closed
      and api.nvim_get_current_win() == popup.input_win
    then
      vim.cmd.startinsert()
    end
  end)
end

function M.click(popup, mouse)
  local side = popup.sidebar
  if not (side and side.visible and side.win and mouse.winid == side.win) then
    return false
  end
  local row = side.rows[mouse.line]
  if row and row.run then
    vim.schedule(function()
      if
        not popup.closed
        and side.visible
        and api.nvim_win_is_valid(side.win)
      then
        vim.cmd.stopinsert()
        api.nvim_set_current_win(side.win)
        api.nvim_win_set_cursor(side.win, { mouse.line, 0 })
        row.run(popup)
      end
    end)
    return true
  end
  return false
end

function M.close(popup)
  local side = popup.sidebar
  if side.win and api.nvim_win_is_valid(side.win) then
    api.nvim_win_close(side.win, true)
  end
  if api.nvim_buf_is_valid(side.buf) then
    api.nvim_buf_delete(side.buf, { force = true })
  end
end

return M
