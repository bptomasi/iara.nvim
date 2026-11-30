--- Ask AI conversation, composer and optional session sidebar.
local conversation = require("iara.extras.ai.conversation")
local float = require("iara.core.float")
local sidebar = require("iara.extras.ai.sidebar")
local ui = require("iara.core.ui")

local M = {}

local api = vim.api

---Excerpt lines shown while the excerpt is collapsed; an excerpt
---collapses when it has more than two lines beyond these.
M.EXCERPT_LINES = 6

M.INPUT_HEIGHT = 3

local SPINNER =
  { "⠋", "⠙", "⠹", "⠸", "⠼", "⠴", "⠦", "⠧", "⠇", "⠏" }
local SPINNER_MS = 100

local HINTS = {
  { "⏎", "ask" },
  { "^j", "newline" },
  { "^c", "cancel" },
  { "^g", "actions" },
  { "Esc", "close" },
}

local STATES = {
  running = { " answering ", "IaraAskSpinner" },
  failed = { " failed ", "IaraAskError" },
  cancelled = { " cancelled ", "IaraAskMeta" },
}

local WIDE_HINTS = {
  { "⏎", "ask" },
  { "^g", "actions" },
  { "^l", "session" },
  { "Esc", "close" },
}
local SIDEBAR_WIDTH = 30

local ns = api.nvim_create_namespace("IaraAsk")
local input_ns = api.nvim_create_namespace("IaraAskInput")

---@class IaraAiPopup
---@field conversation IaraAiConversation
---@field title string Backend name for the title.
---@field location string File and line range.
---@field excerpt string[] Excerpt lines.
---@field filetype string
---@field source "pdf"|nil
---@field notices table[] Messages shown after the turns.
---@field expanded boolean Whole excerpt shown.
---@field buf integer Conversation buffer.
---@field input_buf integer Question buffer.
---@field win integer
---@field input_win integer
---@field closed boolean
---@field on_close fun()?

-- Rendering -------------------------------------------------------------

local function add(lines, marks, text, group)
  for _, line in ipairs(vim.split(text, "\n", { plain = true })) do
    table.insert(lines, line)
    if group then
      table.insert(marks, { #lines - 1, group })
    end
  end
end

local function excerpt_lines(popup, lines, marks)
  local shown = popup.excerpt
  local hidden = 0
  if not popup.expanded and #shown > M.EXCERPT_LINES + 2 then
    hidden = #shown - M.EXCERPT_LINES
    shown = vim.list_slice(shown, 1, M.EXCERPT_LINES)
  end
  local label = popup.source == "pdf" and "Selected PDF text" or "Selection"
  add(lines, marks, "▎ " .. label, "IaraAskSection")
  if popup.source == "pdf" then
    for _, line in ipairs(shown) do
      add(lines, marks, line, "IaraAskExcerpt")
    end
  else
    local fence = popup.filetype:match("^[%w_+-]+$") or ""
    lines[#lines + 1] = "```" .. fence
    vim.list_extend(lines, shown)
    lines[#lines + 1] = "```"
  end
  if hidden > 0 then
    local note = ("⋯ %d more lines  ·  o to expand"):format(hidden)
    add(lines, marks, note, "IaraAskMeta")
  end
end

local function turn_lines(turn, lines, marks)
  add(lines, marks, "")
  local label = turn.backend == "claude" and "Claude" or "Codex"
  add(lines, marks, "▎ " .. label, "IaraAskSection")
  add(lines, marks, "❯ " .. turn.question, "IaraAskQuestion")
  add(lines, marks, "")
  if turn.answer ~= "" then
    add(lines, marks, turn.answer)
  elseif turn.status == "running" then
    -- The line the streamed answer starts on.
    add(lines, marks, "")
  end
  if turn.error then
    add(lines, marks, "")
    add(lines, marks, "✗ " .. turn.error, "IaraAskError")
  elseif turn.status == "cancelled" then
    add(lines, marks, "")
    add(lines, marks, "Cancelled.", "IaraAskMeta")
  end
end

local function draw_marks(popup, marks)
  api.nvim_buf_clear_namespace(popup.buf, ns, 0, -1)
  for _, mark in ipairs(marks) do
    api.nvim_buf_set_extmark(popup.buf, ns, mark[1], 0, {
      line_hl_group = mark[2],
    })
  end
end

local function set_lines(popup, first, lines)
  vim.bo[popup.buf].modifiable = true
  api.nvim_buf_set_lines(popup.buf, first, -1, false, lines)
  vim.bo[popup.buf].modifiable = false
end

---Keep the newest text in view unless the conversation has focus.
local function follow(popup)
  if not popup.autoscroll or api.nvim_get_current_win() == popup.win then
    return
  end
  local last = api.nvim_buf_line_count(popup.buf)
  api.nvim_win_set_cursor(popup.win, { last, 0 })
end

---Draw the whole conversation from its state.
---@param popup IaraAiPopup
function M.render(popup)
  if popup.closed then
    return
  end
  local lines, marks = {}, {}
  excerpt_lines(popup, lines, marks)
  popup.turn_rows = {}
  for index, turn in ipairs(popup.conversation.turns) do
    popup.turn_rows[index] = #lines + 2
    turn_lines(turn, lines, marks)
  end
  for _, notice in ipairs(popup.notices) do
    add(lines, marks, "")
    add(lines, marks, notice[1], notice[2])
  end
  set_lines(popup, 0, lines)
  draw_marks(popup, marks)
  sidebar.render(popup)
  follow(popup)
end

---Append streamed `text` to the end of the conversation, which is the
---answer in flight; only the last line is rewritten.
---@param popup IaraAiPopup
---@param text string
function M.append(popup, text)
  if popup.closed then
    return
  end
  if #popup.notices > 0 then
    -- A notice follows the answer; draw both again in order.
    M.render(popup)
    return
  end
  local last = api.nvim_buf_line_count(popup.buf) - 1
  local tail = api.nvim_buf_get_lines(popup.buf, last, last + 1, true)[1]
  local lines = vim.split(tail .. text, "\n", { plain = true })
  set_lines(popup, last, lines)
  follow(popup)
end

-- Frame -----------------------------------------------------------------

local function even(value)
  return value - value % 2
end

---The optional sidebar shares the height of the conversation and input.
local function geometry(popup)
  local columns, rows = vim.o.columns, vim.o.lines
  local width = even(math.min(math.max(math.floor(columns * 0.6), 62), 94))
  width = math.min(width, columns - 4)
  local total = math.min(math.max(math.floor(rows * 0.54), 16), 30, rows - 4)
  local sidebar_width = columns >= 112 and rows >= 24 and SIDEBAR_WIDTH or 0
  if sidebar_width > 0 then
    width = math.min(width, columns - sidebar_width - 22)
  end
  local footprint = width + 2 + (sidebar_width > 0 and sidebar_width + 4 or 0)
  local anchor = popup.anchor
  local row = anchor and anchor.row or math.floor((rows - total) / 2) - 1
  local col = anchor and anchor.col or math.floor((columns - footprint) / 2)
  row = math.max(0, math.min(row, rows - vim.o.cmdheight - total))
  col = math.max(0, math.min(col, columns - footprint))
  local top_height = math.max(total - M.INPUT_HEIGHT - 3, 3)
  return {
    width = width,
    footprint = footprint,
    top = { row = row, col = col, height = top_height },
    input = { row = row + top_height + 2, col = col },
    side = sidebar_width > 0 and {
      row = row,
      col = col + width + 4,
      width = sidebar_width,
      height = total - 2,
    } or nil,
  }
end

---Title chunks: name and location on the left, state chip on the right.
local function title_chunks(popup, width)
  -- The popup holds focus while it is open: the accent title.
  local chunks = float.title("Ask " .. popup.title, true, width)
  local budget = width - api.nvim_strwidth("Ask " .. popup.title) - 6
  if popup.state then
    budget = budget - 14
  end
  local location = float.truncate(popup.location, budget)
  if location ~= "" then
    table.insert(chunks, { " " .. location .. " ", "IaraAskMeta" })
  end
  local state = STATES[popup.state or ""]
  if not state then
    return chunks
  end
  local text = state[1]
  if popup.state == "running" then
    text = " " .. SPINNER[popup.frame % #SPINNER + 1] .. text
  end
  local used = 0
  for _, chunk in ipairs(chunks) do
    used = used + api.nvim_strwidth(chunk[1])
  end
  local filler = width - used - api.nvim_strwidth(text) - 1
  if filler < 1 then
    return chunks
  end
  table.insert(chunks, float.rule(filler, true))
  table.insert(chunks, { text, state[2] })
  table.insert(chunks, float.rule(1, true))
  return chunks
end

local function draw_title(popup)
  if popup.closed or not api.nvim_win_is_valid(popup.win) then
    return
  end
  local width = api.nvim_win_get_width(popup.win)
  api.nvim_win_set_config(popup.win, {
    title = title_chunks(popup, width),
    title_pos = "left",
  })
end

local function apply_window(win, buf, focus, config)
  if win then
    api.nvim_win_set_config(win, config)
    return win
  end
  return api.nvim_open_win(buf, focus, config)
end

local function layout_windows(popup)
  local size = geometry(popup)
  popup.footprint = size.footprint
  local base = { relative = "editor", style = "minimal", width = size.width }
  local top = vim.tbl_extend("force", base, size.top, {
    border = float.border(ui.TOP, true),
    title = title_chunks(popup, size.width),
    title_pos = "left",
  })
  popup.win = apply_window(popup.win, popup.buf, false, top)
  local hints = size.side and WIDE_HINTS or HINTS
  local input = vim.tbl_extend("force", base, size.input, {
    height = M.INPUT_HEIGHT,
    border = float.border(ui.BOTTOM, true),
    footer = float.footer(hints, size.width),
    footer_pos = "center",
  })
  popup.input_win = apply_window(popup.input_win, popup.input_buf, true, input)
  local side = size.side
    and vim.tbl_extend("force", base, size.side, {
      border = float.border(ui.CHARS, false),
      hide = false,
      title = float.title("Session", true, size.side.width),
      title_pos = "left",
      footer = float.footer(
        { { "⏎", "open" }, { "e", "reuse" }, { "y", "copy" } },
        size.side.width
      ),
      footer_pos = "center",
    })
  sidebar.place(popup, side)
end

local function window_options(popup)
  local wo = vim.wo[popup.win]
  wo.wrap, wo.linebreak = true, true
  wo.statuscolumn = " "
  wo.conceallevel, wo.concealcursor = 2, "nc"
  wo.cursorline = false
  local input = vim.wo[popup.input_win]
  input.wrap = true
  -- The prompt glyph on the first line only; one cell of padding.
  input.statuscolumn = "%#IaraAskPrompt# %{v:lnum == 1 && v:virtnum == 0"
    .. " ? '❯' : ' '} %*"
end

local function draft(popup)
  local lines = api.nvim_buf_get_lines(popup.input_buf, 0, -1, false)
  return vim.trim(table.concat(lines, "\n"))
end

local function hint(popup)
  local buf = popup.input_buf
  api.nvim_buf_clear_namespace(buf, input_ns, 0, -1)
  if draft(popup) == "" then
    api.nvim_buf_set_extmark(buf, input_ns, 0, 0, {
      virt_text = { { "Ask about this selection…", "IaraAskMeta" } },
    })
  end
end

local function watch_draft(popup)
  hint(popup)
  api.nvim_create_autocmd({ "TextChanged", "TextChangedI" }, {
    buffer = popup.input_buf,
    callback = function()
      hint(popup)
    end,
  })
end

local function markdown(buf)
  if not pcall(vim.treesitter.start, buf, "markdown") then
    vim.bo[buf].syntax = "markdown"
  end
end

local function new_buffer(name)
  local buf = api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = "wipe"
  api.nvim_buf_set_name(buf, ("iara-ask://%d/%s"):format(buf, name))
  return buf
end

-- Spinner ---------------------------------------------------------------

local function stop_spinner(popup)
  if popup.timer then
    popup.timer:stop()
    popup.timer:close()
    popup.timer = nil
  end
end

---Show `state` in the title chip; "running" animates the spinner.
---@param popup IaraAiPopup
---@param state "running"|"done"|"failed"|"cancelled"|nil
function M.set_state(popup, state)
  popup.state = state
  stop_spinner(popup)
  if state == "running" and not popup.closed then
    popup.timer = vim.uv.new_timer()
    popup.timer:start(
      SPINNER_MS,
      SPINNER_MS,
      vim.schedule_wrap(function()
        popup.frame = popup.frame + 1
        draw_title(popup)
      end)
    )
  end
  draw_title(popup)
end

-- Actions ---------------------------------------------------------------

---Close the workspace, cancel the request, and run `on_close` once.
---@param popup IaraAiPopup
function M.close(popup)
  if popup.closed then
    return
  end
  popup.closed = true
  if popup.group then
    api.nvim_del_augroup_by_id(popup.group)
  end
  stop_spinner(popup)
  conversation.cancel(popup.conversation)
  sidebar.close(popup)
  for _, win in ipairs({ popup.input_win, popup.win }) do
    if win and api.nvim_win_is_valid(win) then
      api.nvim_win_close(win, true)
    end
  end
  if popup.on_close then
    popup.on_close()
  end
end

local function notice(popup, text, group)
  table.insert(popup.notices, { text, group })
  M.render(popup)
end

local function on_done(popup, turn)
  if popup.closed then
    return
  end
  M.set_state(popup, turn.status ~= "done" and turn.status or nil)
  M.render(popup)
end

---Send the question typed in the input window.
---@param popup IaraAiPopup
function M.submit(popup)
  local question = draft(popup)
  if popup.unavailable then
    notice(popup, "✗ " .. popup.unavailable, "IaraAskError")
    return
  end
  local turn, err = conversation.ask(popup.conversation, question, {
    on_text = function(_, text)
      M.append(popup, text)
    end,
    on_done = function(done)
      on_done(popup, done)
    end,
  })
  if not turn then
    notice(popup, "✗ " .. err.message, "IaraAskError")
    return
  end
  popup.notices = {}
  api.nvim_buf_set_lines(popup.input_buf, 0, -1, false, {})
  hint(popup)
  M.render(popup)
  M.set_state(popup, "running")
end

---The newest answer with text, or nil.
---@param popup IaraAiPopup
---@return string|nil
function M.answer(popup)
  local turns = popup.conversation.turns
  for index = #turns, 1, -1 do
    if turns[index].answer ~= "" then
      return turns[index].answer
    end
  end
  return nil
end

local function copy_text(text, label)
  local register = vim.fn.has("clipboard") == 1 and "+" or '"'
  vim.fn.setreg(register, text, "v")
  vim.notify(("Iara: %s copied to the %s register"):format(label, register))
end

local function copy(popup)
  local answer = M.answer(popup)
  if not answer then
    vim.notify("Iara: no answer to copy yet", vim.log.levels.WARN)
    return
  end
  copy_text(answer, "answer")
end

local function copy_transcript(popup)
  local parts = { "# Ask AI", popup.conversation.payload }
  for _, turn in ipairs(popup.conversation.turns) do
    parts[#parts + 1] = "## Question\n\n" .. turn.question
    local label = turn.backend == "claude" and "Claude" or "Codex"
    if turn.answer ~= "" then
      parts[#parts + 1] = "### " .. label .. "\n\n" .. turn.answer
    end
  end
  copy_text(table.concat(parts, "\n\n"), "conversation")
end

local function focus_input(popup)
  api.nvim_set_current_win(popup.input_win)
  vim.cmd.startinsert({ bang = true })
end

local function edit_draft(popup, text)
  if draft(popup) ~= "" then
    return vim.notify(
      "Iara: the question already has a draft.",
      vim.log.levels.INFO
    )
  end
  api.nvim_buf_set_lines(popup.input_buf, 0, -1, false, vim.split(text, "\n"))
  hint(popup)
  focus_input(popup)
end

local function recall(popup)
  local turns = popup.conversation.turns
  edit_draft(popup, turns[#turns].question)
end

local function show_row(popup, row)
  vim.cmd.stopinsert()
  api.nvim_set_current_win(popup.win)
  api.nvim_win_set_cursor(popup.win, { row, 0 })
  vim.cmd.normal({ args = { "zt" }, bang = true })
end

local function jump(popup, index)
  local row = popup.turn_rows[index]
  if row then
    show_row(popup, row)
  end
end

local function show_context(popup)
  popup.expanded = true
  M.render(popup)
  show_row(popup, 1)
end

local function copy_turn(popup, index)
  local answer = popup.conversation.turns[index].answer
  if answer == "" then
    return vim.notify("Iara: no answer to copy yet", vim.log.levels.WARN)
  end
  copy_text(answer, "answer")
end

local function toggle_follow(popup)
  popup.autoscroll = not popup.autoscroll
  sidebar.render(popup)
  follow(popup)
end

local function toggle_excerpt(popup)
  popup.expanded = not popup.expanded
  M.render(popup)
end

local function switch_backend(popup, requested)
  if conversation.busy(popup.conversation) then
    return vim.notify(
      "Iara: wait for the current answer or cancel it.",
      vim.log.levels.INFO
    )
  end
  local name, command, err = popup.resolve_backend(requested)
  if err then
    return vim.notify("Iara: " .. err, vim.log.levels.WARN)
  end
  popup.conversation.backend, popup.conversation.command = name, command
  popup.title = require("iara.extras.ai.backend").BACKENDS[name].title
  popup.unavailable = nil
  popup.notices = {}
  M.set_state(popup, nil)
  M.render(popup)
  focus_input(popup)
end

local function actions(popup)
  require("iara.extras.ai.actions").open(popup, {
    edit = edit_draft,
    recall = recall,
    answer = M.answer,
    copy = copy,
    transcript = copy_transcript,
    excerpt = toggle_excerpt,
    backend = switch_backend,
    follow = toggle_follow,
    session = sidebar.focus,
  })
end

local function setup_sidebar(popup)
  sidebar.setup(popup, {
    actions = actions,
    follow = toggle_follow,
    context = show_context,
    jump = jump,
    edit_turn = function(state, index)
      edit_draft(state, state.conversation.turns[index].question)
    end,
    copy_turn = copy_turn,
    transcript = copy_transcript,
    input = focus_input,
    close = M.close,
  })
end

local function toggle_window(popup)
  vim.cmd.stopinsert()
  local current = api.nvim_get_current_win()
  local target = current == popup.win and popup.input_win or popup.win
  api.nvim_set_current_win(target)
end

local function cancel_or_leave(popup)
  if not conversation.cancel(popup.conversation) then
    vim.cmd.stopinsert()
  end
end

local function dismiss(popup)
  if vim.fn.mode():find("^[vV\22]") then
    vim.cmd("normal! \27")
  end
  vim.cmd.stopinsert()
  M.close(popup)
end

local function map(buf, modes, lhs, fn, desc)
  vim.keymap.set(modes, lhs, fn, { buffer = buf, nowait = true, desc = desc })
end

local function shared_keys(popup, buf)
  local function bind(fn)
    return function()
      fn(popup)
    end
  end
  map(buf, "n", "q", bind(M.close), "Close the Ask AI popup")
  map(buf, { "n", "i", "x" }, "<Esc>", bind(dismiss), "Close the Ask AI popup")
  map(buf, "n", "y", bind(copy), "Copy the answer")
  map(buf, { "n", "i" }, "<C-c>", bind(cancel_or_leave), "Cancel the answer")
  map(buf, { "n", "i" }, "<C-g>", bind(actions), "Show Ask AI actions")
  map(buf, { "n", "i" }, "<C-l>", bind(sidebar.focus), "Show Ask AI session")
  map(buf, { "n", "i" }, "<Tab>", bind(toggle_window), "Switch popup window")
end

local function set_keys(popup)
  local input, buf = popup.input_buf, popup.buf
  shared_keys(popup, input)
  shared_keys(popup, buf)
  local function submit()
    M.submit(popup)
  end
  map(input, { "n", "i" }, "<CR>", submit, "Ask")
  -- Not recursive: these insert the line break `<CR>` would.
  map(input, "i", "<C-j>", "<CR>", "New line")
  map(input, "i", "<S-CR>", "<CR>", "New line")
  map(buf, "n", "i", function()
    focus_input(popup)
  end, "Edit the question")
  map(buf, "n", "o", function()
    toggle_excerpt(popup)
  end, "Show or collapse the excerpt")
end

local function watch_windows(popup)
  popup.group =
    api.nvim_create_augroup("IaraAsk" .. popup.buf, { clear = true })
  api.nvim_create_autocmd("WinClosed", {
    group = popup.group,
    pattern = { tostring(popup.win), tostring(popup.input_win) },
    callback = function()
      -- Closing a window from WinClosed is not allowed.
      vim.schedule(function()
        M.close(popup)
      end)
      return true
    end,
  })
  api.nvim_create_autocmd("VimResized", {
    group = popup.group,
    callback = function()
      if
        not popup.closed
        and api.nvim_win_is_valid(popup.input_win)
        and api.nvim_win_is_valid(popup.win)
      then
        layout_windows(popup)
      end
    end,
  })
end

---Open the popup for `fields` and focus the question in Insert mode.
---@param fields table `conversation`, `title`, `location`, `excerpt`,
---  `filetype`, `unavailable` (a message when no CLI can answer),
---  `on_close`.
---@return IaraAiPopup
function M.open(fields)
  local popup = vim.tbl_extend("force", fields, {
    notices = {},
    expanded = false,
    closed = false,
    frame = 0,
    autoscroll = true,
  })
  popup.buf = new_buffer("conversation")
  popup.input_buf = new_buffer("question")
  vim.bo[popup.buf].modifiable = false
  markdown(popup.buf)
  setup_sidebar(popup)
  layout_windows(popup)
  window_options(popup)
  watch_draft(popup)
  set_keys(popup)
  require("iara.extras.ai.drag").setup(popup, sidebar.click)
  watch_windows(popup)
  M.render(popup)
  if popup.unavailable then
    notice(popup, "✗ " .. popup.unavailable, "IaraAskError")
  end
  vim.cmd.startinsert()
  return popup
end

return M
