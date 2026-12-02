--- The `vim.ui.select` presenter (task V10, design 09 section 3.12).
---
--- A small centered float in Iara's shape: a straight frame in the
--- focus color (it holds the focus while open), the prompt as the title
--- on its top border, items are numbered, the row under the cursor has
--- the `▎` bar, and the footer lists the keys. `j`/`k` (and arrows,
--- `Ctrl-n`/`p`, `gg`/`G`) move, `Enter`/`o`/`l` or a digit `1`-`9`
--- choose, `q`, `Esc`, or `Ctrl-c` cancel, and leaving the window
--- cancels too. A cancel calls `on_choice(nil, nil)`; the callback runs
--- once, after the float closed. It needs no plugin, so it works in
--- safe mode; only lists above `FILTER_ABOVE` items open a Snacks
--- picker with fuzzy filtering (loaded then, never at startup), with
--- the picker modes of `iara.features.picker.modal`.
local M = {}

---Lists longer than this get a filtering picker when Snacks loads.
M.FILTER_ABOVE = 12
---Inside width bounds of the float, in columns.
M.MIN_WIDTH = 48
M.MAX_WIDTH = 80

---Fallback links of the groups drawn here.
M.HIGHLIGHTS = {
  IaraSelectKey = "Special",
  IaraSelectText = "NormalFloat",
}

local FOOTER = { { "⏎", "choose" }, { "1-9", "pick" }, { "q", "cancel" } }
local ATTACHED_FOOTER =
  { { "↑/↓", "move" }, { "⏎", "choose" }, { "Esc", "cancel" } }
local MOVES = {
  j = 1,
  k = -1,
  ["<Down>"] = 1,
  ["<Up>"] = -1,
  ["<C-n>"] = 1,
  ["<C-p>"] = -1,
}

---Title text of a prompt: trimmed, without a trailing colon.
---@param prompt string|nil
---@return string
function M.title(prompt)
  local text = vim.trim(prompt or "Select"):gsub("%s*:$", "")
  return text ~= "" and text or "Select"
end

---Display lines of `items`: ` 1  label`, numbers right-aligned.
---@param items any[]
---@param format_item fun(item: any): string
---@return string[] lines
function M.lines(items, format_item)
  local digits = #tostring(#items)
  local lines = {}
  for index, item in ipairs(items) do
    local label = tostring(format_item(item)):gsub("\n", " ")
    local number = ("%" .. digits .. "d"):format(index)
    lines[index] = (" %s  %s"):format(number, label)
  end
  return lines
end

---Float size for `lines` and a title: even inside width (UX4 rule)
---with height capped by the editor.
local function size(lines, title, min_width)
  local width = vim.api.nvim_strwidth(title) + 8
  for _, line in ipairs(lines) do
    width = math.max(width, vim.api.nvim_strwidth(line) + 3)
  end
  width = math.min(math.max(width, min_width), M.MAX_WIDTH)
  width = math.min(width - width % 2, vim.o.columns - 4)
  return width, math.max(math.min(#lines, vim.o.lines - 6), 1)
end

---Highlight the numbers of `lines` as keys and the labels as text.
local function decorate(buf, lines)
  local ns = vim.api.nvim_create_namespace("iara.select")
  for row, line in ipairs(lines) do
    local stop = line:find("%d ") or 1
    vim.api.nvim_buf_set_extmark(buf, ns, row - 1, 0, {
      end_col = stop,
      hl_group = "IaraSelectKey",
    })
    vim.api.nvim_buf_set_extmark(buf, ns, row - 1, stop, {
      end_col = #line,
      hl_group = "IaraSelectText",
    })
  end
end

---Keep the selection visible when invoked from another floating UI.
local function select_zindex()
  local layer = 50
  for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    local config = vim.api.nvim_win_get_config(win)
    if config.relative ~= "" and not config.hide then
      layer = math.max(layer, config.zindex + 1)
    end
  end
  return layer
end

local function window_origin(width, height, anchor)
  if anchor then
    return math.min(anchor.screenrow - 1, vim.o.lines - height - 3),
      math.min(anchor.screencol - 1, vim.o.columns - width - 2)
  end
  return math.floor((vim.o.lines - height) / 2) - 1,
    math.floor((vim.o.columns - width) / 2)
end

local function window_config(lines, title, opts)
  local float = require("iara.core.float")
  local ui = require("iara.core.ui")
  local modal = require("iara.features.picker.modal")
  local anchor = opts.anchor
  local width, height = size(lines, title, anchor and 20 or M.MIN_WIDTH)
  local row, col = window_origin(width, height, anchor)
  local config = {
    relative = "editor",
    width = width,
    height = height,
    row = math.max(0, row),
    col = math.max(0, col),
  }
  if opts.below then
    config = float.below(opts.below, math.min(#lines, 8))
  end
  local hints = opts.below and ATTACHED_FOOTER or FOOTER
  return vim.tbl_extend("force", config, {
    border = float.border(opts.below and ui.ATTACHED or ui.CHARS, true),
    title = float.title(title, true, config.width),
    title_pos = "left",
    footer = not anchor and modal.footer(hints, config.width) or nil,
    footer_pos = not anchor and "center" or nil,
  })
end

local function open_window(buf, lines, title, opts)
  local layout = require("iara.features.picker.layout")
  local config = window_config(lines, title, opts)
  config.style, config.zindex = "minimal", select_zindex()
  local win = vim.api.nvim_open_win(buf, true, config)
  if opts.wrap == false or opts.below then
    vim.wo[win].wrap = false
  end
  vim.wo[win].cursorline = true
  vim.wo[win].statuscolumn = layout.BAR
  vim.wo[win].winhighlight = "Normal:NormalFloat,CursorLine:"
    .. "IaraSearchSelection"
  return win
end

---@class IaraSelectState
---@field items any[]
---@field on_choice fun(item: any, index: integer|nil)
---@field win integer
---@field buf integer
---@field done boolean
---@field restore_cursor (fun())?

local function hide_menu_cursor(state)
  local group = "IaraSelectHiddenCursor"
  vim.api.nvim_set_hl(0, group, { reverse = true, blend = 100 })
  local original = vim.o.guicursor
  local hidden = "n:" .. group .. "/" .. group
  local style = original == "" and hidden or original .. "," .. hidden
  -- The terminal cursor is global. Keep the hidden style tied to the menu.
  vim.o.guicursor = style
  state.restore_cursor = function()
    if vim.o.guicursor == style then
      vim.o.guicursor = original
    end
  end
end

---Close the float and report `index` (nil cancels). Runs once.
---@param state IaraSelectState
---@param index integer|nil
local function finish(state, index)
  if state.done then
    return
  end
  state.done = true
  if state.restore_cursor then
    state.restore_cursor()
  end
  pcall(vim.api.nvim_win_close, state.win, true)
  pcall(vim.api.nvim_buf_delete, state.buf, { force = true })
  local item = index and state.items[index]
  state.on_choice(item, item ~= nil and index or nil)
end

local function move(state, delta)
  local count = #state.items
  local row = vim.api.nvim_win_get_cursor(state.win)[1]
  local steps = delta * vim.v.count1
  row = (row - 1 + steps) % count + 1
  vim.api.nvim_win_set_cursor(state.win, { row, 0 })
end

local function mouse_choice(state)
  local mouse = vim.fn.getmousepos()
  local row, col = unpack(vim.fn.win_screenpos(state.win))
  local y, x = mouse.screenrow - row, mouse.screencol - col
  local info = vim.fn.getwininfo(state.win)[1]
  if y >= 1 and y <= info.height and x >= 1 and x <= info.width then
    return info.topline + y - 1
  end
end

---Buffer-local keys of the float.
local function map_keys(state, anchor)
  local function map(lhs, fn)
    vim.keymap.set("n", lhs, fn, { buffer = state.buf, nowait = true })
  end
  local function choose_cursor()
    finish(state, vim.api.nvim_win_get_cursor(state.win)[1])
  end
  if anchor then
    map("<LeftMouse>", function()
      finish(state, mouse_choice(state))
    end)
    map("<RightMouse>", function()
      finish(state, nil)
    end)
  end
  for _, lhs in ipairs({ "<CR>", "o", "l" }) do
    map(lhs, choose_cursor)
  end
  for _, lhs in ipairs({ "q", "<Esc>", "<C-c>" }) do
    map(lhs, function()
      finish(state, nil)
    end)
  end
  for lhs, delta in pairs(MOVES) do
    map(lhs, function()
      move(state, delta)
    end)
  end
  for digit = 1, math.min(#state.items, 9) do
    map(tostring(digit), function()
      finish(state, digit)
    end)
  end
end

---Show `items` in the Iara float.
local function follow_parent(state, lines, title, opts)
  local api = vim.api
  local resize = api.nvim_create_autocmd("VimResized", {
    callback = function()
      vim.schedule(function()
        if
          api.nvim_win_is_valid(state.win) and api.nvim_win_is_valid(opts.below)
        then
          api.nvim_win_set_config(state.win, window_config(lines, title, opts))
        end
      end)
    end,
  })
  api.nvim_create_autocmd("BufWipeout", {
    buffer = state.buf,
    once = true,
    callback = function()
      api.nvim_del_autocmd(resize)
    end,
  })
end

local function open_float(items, opts, on_choice)
  local lines = M.lines(items, opts.format_item or tostring)
  local buf = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = false
  vim.bo[buf].bufhidden = "wipe"
  decorate(buf, lines)
  local state = { items = items, on_choice = on_choice, buf = buf }
  local title = M.title(opts.prompt)
  state.win = open_window(buf, lines, title, opts)
  if opts.initial then
    vim.api.nvim_win_set_cursor(state.win, { opts.initial, 0 })
  end
  if opts.below then
    follow_parent(state, lines, title, opts)
  end
  if vim.fn.mode():sub(1, 1) == "i" then
    vim.cmd.stopinsert()
  end
  hide_menu_cursor(state)
  map_keys(state, opts.anchor or opts.below)
  vim.api.nvim_create_autocmd("WinLeave", {
    buffer = buf,
    once = true,
    callback = function()
      finish(state, nil)
    end,
  })
  return state.win
end

---Snacks picker options for long lists: Iara's compact frame, the
---picker modes, and the selection bar.
local function snacks_options(count, title)
  local layout = require("iara.features.picker.layout")
  local modal = require("iara.features.picker.modal").new()
  local keys = require("iara.features.picker.modal").keys
  return {
    title = title,
    prompt = " ❯ ",
    focus = "list",
    layout = { layout = layout.compact(count, M.MIN_WIDTH) },
    actions = modal:actions(),
    win = {
      input = { keys = keys("input") },
      list = { keys = keys("list"), wo = layout.list_wo() },
    },
  },
    modal
end

---Long lists: Snacks' select with Iara's frame and modes, or nil when
---Snacks cannot be loaded.
local function open_snacks(items, opts, on_choice)
  local ok, snacks = pcall(require, "snacks")
  if not ok or type(snacks) ~= "table" or not snacks.picker then
    return nil
  end
  local title = M.title(opts.prompt)
  local picker_opts, modal = snacks_options(#items, title)
  if opts.wrap == false then
    picker_opts.win.list.wo.wrap = false
  end
  local select_opts = vim.tbl_extend("force", opts, { snacks = picker_opts })
  local picker = snacks.picker.select(items, select_opts, on_choice)
  modal:decorate(picker, {
    insert = { { "⏎", "choose" }, { "Esc", "normal" } },
    normal = require("iara.features.picker.modal").normal_hints(),
  })
  modal:attach(picker)
  return picker
end

---Define the fallback links without replacing a theme's groups.
function M.define_highlights()
  for name, link in pairs(M.HIGHLIGHTS) do
    vim.api.nvim_set_hl(0, name, { link = link, default = true })
  end
  require("iara.features.picker.layout").define_highlights()
  require("iara.features.picker.modal").define_highlights()
end

---`vim.ui.select` replacement (same arguments). Returns the float's
---window, the Snacks picker for long lists, or nil for an empty list
---(which is cancelled at once).
---@param items any[]
---@param opts table|nil `prompt`, `format_item`, `kind`, `anchor`, `wrap`,
---  `below` (parent float), `initial` (initial row in the float).
---@param on_choice fun(item: any, index: integer|nil)
---@return integer|table|nil
function M.select(items, opts, on_choice)
  vim.validate("on_choice", on_choice, "function")
  opts = opts or {}
  if #items == 0 then
    on_choice(nil, nil)
    return nil
  end
  M.define_highlights()
  if #items > M.FILTER_ABOVE and not (opts.anchor or opts.below) then
    local picker = open_snacks(items, opts, on_choice)
    if picker then
      return picker
    end
  end
  return open_float(items, opts, on_choice)
end

---Install the presenter as `vim.ui.select`. The module stays small at
---startup: the float and Snacks load on the first call.
function M.setup()
  vim.ui.select = M.select
end

return M
