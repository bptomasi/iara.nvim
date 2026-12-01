--- Centered PDF table of contents sized like the file picker's results.
local api = vim.api
local float = require("iara.core.float")
local layout = require("iara.features.picker.layout")
local modal = require("iara.features.picker.modal")
local outline = require("iara.features.pdf.outline")
local ui = require("iara.core.ui")

local M = {}
local ns = api.nvim_create_namespace("iara.pdf.outline")
local normal_hints = {
  { "⏎", "jump" },
  { "i", "filter" },
  { "h/l", "fold" },
  { "j/k", "move" },
  { "q", "close" },
}
local insert_hints = { { "⏎", "jump" }, { "Esc", "normal" } }

local function place(win, buf, config, focus)
  if win then
    api.nvim_win_set_config(win, config)
    return win
  end
  config.style = "minimal"
  return api.nvim_open_win(buf, focus, config)
end

local function place_windows(state)
  local size = layout.results_size(state.wide)
  -- Center the panel's outer border along with its contents.
  size.row = math.max(0, math.floor((vim.o.lines - size.height - 2) / 2))
  size.col = math.max(0, math.floor((vim.o.columns - size.width - 2) / 2))
  size.relative, size.zindex = "editor", 60
  local width = size.width
  state.width = width
  state.win = place(
    state.win,
    state.buf,
    vim.tbl_extend("force", size, {
      row = size.row + 3,
      height = size.height - 2,
      border = ui.colored(ui.BOTTOM, layout.border_group(true)),
    }),
    false
  )
  local title = float.truncate("PDF contents", width - 3)
  state.input_win = place(
    state.input_win,
    state.input,
    vim.tbl_extend("force", size, {
      height = 1,
      border = ui.colored(ui.TOP, layout.border_group(true)),
      title = ui.left_title(
        layout.title_chunks(title, true),
        layout.border_group(true)
      ),
      title_pos = "left",
    }),
    true
  )
end

local function icon_for(state, id)
  if not state.entries[id].branch then
    return "◦", "IaraSearchDir"
  end
  local expanded = state.expanded[id] or state.matches
  -- Nerd Font's chevron-down and chevron-right share the same cell width.
  return expanded and "\u{f0140}" or "\u{f0142}", "Directory"
end

local function row_text(state, id)
  local entry = state.entries[id]
  local indent = " " .. ("  "):rep(math.min(entry.depth, 6))
  local icon, icon_hl = icon_for(state, id)
  local prefix = indent .. icon .. "  "
  local page = entry.page and (" %d "):format(entry.page) or ""
  local room = state.width - layout.BAR_WIDTH - #page - 1
  local title = float.truncate(entry.title, room - api.nvim_strwidth(prefix))
  local text = float.truncate(prefix, room) .. title
  return {
    text = text,
    icon_start = #indent,
    icon_end = #indent + #icon,
    icon_hl = icon_hl,
    start = #prefix,
    title = title,
    page = page,
  }
end

local function mark(buf, row, first, last, group)
  if first < last then
    api.nvim_buf_set_extmark(buf, ns, row - 1, first, {
      end_col = last,
      hl_group = group,
    })
  end
end

local function decorate_row(state, row, id, item)
  if #item.text >= item.icon_end then
    mark(state.buf, row, item.icon_start, item.icon_end, item.icon_hl)
  end
  local entry = state.entries[id]
  local group = entry.branch and "IaraSearchGroupFile" or "IaraSearchFile"
  mark(state.buf, row, item.start, #item.text, group)
  local match = state.matches and state.matches[id]
  if match and entry.title:sub(1, match[2]) == item.title:sub(1, match[2]) then
    mark(
      state.buf,
      row,
      item.start + match[1],
      item.start + match[2],
      "IaraSearchMatch"
    )
  end
  if item.page ~= "" and #item.page < state.width - layout.BAR_WIDTH then
    local page_hl = id == state.active and "IaraSearchMatch"
      or "IaraSearchCount"
    api.nvim_buf_set_extmark(state.buf, ns, row - 1, 0, {
      virt_text = { { item.page, page_hl } },
      virt_text_pos = "right_align",
    })
  end
end

local function header_status(state)
  local singular = state.matches and "match" or "section"
  local plural = state.matches and "matches" or "sections"
  local count = ("%d %s "):format(
    state.count,
    state.count == 1 and singular or plural
  )
  local chunks = modal.with_mode({ { count, "IaraSearchCount" } }, state.normal)
  local available = state.width - api.nvim_strwidth(state.query) - 4
  if float.width(chunks) <= available then
    return chunks
  end
  return {}
end

local function draw_header(state)
  local width = state.width
  vim.wo[state.input_win].statuscolumn = modal.prompt_column(state.normal)
  local chunks = header_status(state)
  api.nvim_buf_clear_namespace(state.input, ns, 0, -1)
  api.nvim_buf_set_extmark(state.input, ns, 0, 0, {
    virt_text = chunks,
    virt_text_pos = "right_align",
  })
  if state.query == "" and state.normal then
    local room = width - float.width(chunks) - 5
    api.nvim_buf_set_extmark(state.input, ns, 0, 0, {
      virt_text = {
        { float.truncate("Filter sections…", room), "IaraSearchPlaceholder" },
      },
      virt_text_pos = "overlay",
    })
  end
  local hints = state.normal and normal_hints or insert_hints
  api.nvim_win_set_config(state.win, {
    footer = modal.footer(hints, width),
    footer_pos = "center",
  })
end

local function render(state, active)
  local lines, items, cursor = {}, {}, 1
  for row, id in ipairs(state.rows) do
    local item = row_text(state, id)
    lines[row], items[row] = item.text, item
    if id == active then
      cursor = row
    end
  end
  local empty = #lines == 0
  if empty then
    lines[1] = float.truncate(" No matching sections", state.width - 1)
  end
  vim.bo[state.buf].modifiable = true
  api.nvim_buf_set_lines(state.buf, 0, -1, false, lines)
  vim.bo[state.buf].modifiable = false
  api.nvim_buf_clear_namespace(state.buf, ns, 0, -1)
  for row, id in ipairs(state.rows) do
    decorate_row(state, row, id, items[row])
  end
  if empty then
    mark(state.buf, 1, 0, #lines[1], "IaraSearchPlaceholder")
  end
  vim.wo[state.win].cursorline = not empty
  api.nvim_win_set_cursor(state.win, { cursor, 0 })
  draw_header(state)
end

local function selected(state)
  return state.rows[api.nvim_win_get_cursor(state.win)[1]]
end

local function show_tree(state, active)
  state.rows = outline.visible(state.entries, state.expanded)
  state.matches, state.count = nil, #state.entries
  render(state, active)
end

local function query_text(state)
  local lines = api.nvim_buf_get_lines(state.input, 0, -1, false)
  local query = vim.trim(table.concat(lines, " "))
  if #lines > 1 then
    api.nvim_buf_set_lines(state.input, 0, -1, false, { query })
    api.nvim_win_set_cursor(state.input_win, { 1, #query })
  end
  return query
end

local function filter(state)
  local query = query_text(state)
  if state.query == query then
    return
  end
  state.query = query
  if query == "" then
    return show_tree(state, state.active)
  end
  state.rows, state.matches, state.count = outline.filter(state.entries, query)
  for _, id in ipairs(state.rows) do
    if state.matches[id] then
      return render(state, id)
    end
  end
  render(state)
end

local function fold(state, expand)
  local index = selected(state)
  if state.matches or not index then
    return
  end
  local entry = state.entries[index]
  if expand and state.expanded[index] then
    local child = state.entries[index + 1]
    if child and child.parent == index then
      render(state, index + 1)
    end
  elseif entry.branch and (expand or state.expanded[index]) then
    state.expanded[index] = expand or nil
    show_tree(state, index)
  elseif not expand and entry.parent then
    render(state, entry.parent)
  end
end

local function confirm(state, jump)
  local entry = state.entries[selected(state)]
  if entry and entry.page then
    state.close()
    jump(entry.page)
  elseif entry and entry.branch then
    fold(state, not state.expanded[selected(state)])
  end
end

local function move(state, keys)
  local count = vim.v.count
  local motion = count > 0 and count .. keys or keys
  api.nvim_win_call(state.win, function()
    vim.cmd.normal({ bang = true, args = { motion } })
  end)
end

local function bind_normal(state, buf, jump)
  local function map(keys, action)
    for _, key in ipairs(keys) do
      vim.keymap.set("n", key, action, { buffer = buf, nowait = true })
    end
  end
  map({ "q", "<Esc>", "<C-c>" }, state.close)
  map({ "i", "/" }, function()
    api.nvim_set_current_win(state.input_win)
    vim.cmd.startinsert({ bang = true })
  end)
  map({ "<Left>", "h" }, function()
    fold(state, false)
  end)
  map({ "<Right>", "l" }, function()
    fold(state, true)
  end)
  map({ "<Tab>" }, function()
    fold(state, not state.expanded[selected(state)])
  end)
  map({ "<CR>" }, function()
    confirm(state, jump)
  end)
  for key, motion in pairs({
    j = "j",
    k = "k",
    gg = "gg",
    G = "G",
    ["<Down>"] = "j",
    ["<Up>"] = "k",
    ["<C-n>"] = "j",
    ["<C-p>"] = "k",
  }) do
    map({ key }, function()
      move(state, motion)
    end)
  end
end

local function bind(state, jump)
  bind_normal(state, state.buf, jump)
  bind_normal(state, state.input, jump)
  vim.keymap.set("n", "<2-LeftMouse>", function()
    local mouse = vim.fn.getmousepos()
    if mouse.winid == state.win and state.rows[mouse.line] then
      api.nvim_win_set_cursor(state.win, { mouse.line, 0 })
      confirm(state, jump)
    end
  end, { buffer = state.buf, nowait = true })
  vim.keymap.set("i", "<CR>", function()
    filter(state)
    vim.cmd.stopinsert()
    confirm(state, jump)
  end, { buffer = state.input })
  vim.keymap.set("i", "<C-c>", function()
    vim.cmd.stopinsert()
    state.close()
  end, { buffer = state.input })
end

local function style(state)
  local options = vim.wo[state.win]
  options.cursorlineopt = "line"
  options.wrap = false
  options.fillchars = "eob: "
  options.statuscolumn = layout.BAR
  options.winhighlight = "Normal:NormalFloat,CursorLine:IaraSearchSelection"
  local input = vim.wo[state.input_win]
  input.wrap = false
  input.winhighlight = "Normal:NormalFloat"
  input.sidescrolloff = 0
  vim.bo[state.buf].bufhidden = "wipe"
  vim.bo[state.input].bufhidden = "wipe"
end

local function close(state)
  if state.closed then
    return
  end
  state.closed = true
  api.nvim_del_augroup_by_id(state.group)
  for _, win in ipairs({ state.win, state.input_win }) do
    if api.nvim_win_is_valid(win) then
      api.nvim_win_close(win, true)
    end
  end
end

local function watch_input(state)
  api.nvim_create_autocmd({ "TextChangedI", "TextChanged" }, {
    group = state.group,
    buffer = state.input,
    callback = function()
      filter(state)
    end,
  })
  api.nvim_create_autocmd({ "InsertEnter", "InsertLeave" }, {
    group = state.group,
    buffer = state.input,
    callback = function(args)
      state.normal = args.event == "InsertLeave"
      draw_header(state)
    end,
  })
end

local function watch_windows(state)
  api.nvim_create_autocmd("VimResized", {
    group = state.group,
    callback = function()
      if
        not (
          api.nvim_win_is_valid(state.origin)
          and api.nvim_win_is_valid(state.win)
          and api.nvim_win_is_valid(state.input_win)
        )
      then
        return state.close()
      end
      place_windows(state)
      render(state, selected(state))
    end,
  })
  for _, buf in ipairs({ state.buf, state.input }) do
    api.nvim_create_autocmd("BufLeave", {
      group = state.group,
      buffer = buf,
      callback = function()
        vim.schedule(function()
          local win = api.nvim_get_current_win()
          if win ~= state.win and win ~= state.input_win then
            state.close()
          end
        end)
      end,
    })
    api.nvim_create_autocmd("BufWipeout", {
      group = state.group,
      buffer = buf,
      callback = function()
        vim.schedule(state.close)
      end,
    })
  end
end

function M.open(origin, entries, page, jump)
  require("iara.features.search.view").define_highlights()
  local active = outline.current(entries, page)
  local state = {
    buf = api.nvim_create_buf(false, true),
    input = api.nvim_create_buf(false, true),
    origin = origin,
    wide = vim.o.columns >= layout.WIDE_COLUMNS,
    entries = entries,
    expanded = {},
    active = active,
    normal = true,
    query = "",
  }
  local parent = entries[active].parent
  while parent do
    state.expanded[parent] = true
    parent = entries[parent].parent
  end
  state.group = api.nvim_create_augroup("IaraPdfOutline" .. state.buf, {})
  state.close = function()
    close(state)
  end
  place_windows(state)
  style(state)
  show_tree(state, active)
  bind(state, jump)
  watch_input(state)
  watch_windows(state)
  return state
end

return M
