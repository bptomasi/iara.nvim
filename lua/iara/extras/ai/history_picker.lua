--- Browse completed Ask AI answers and open them beside the source.
local history = require("iara.extras.ai.history")
local origin = require("iara.extras.ai.origin")
local layout = require("iara.features.picker.layout")
local modal = require("iara.features.picker.modal")

local M = {}
local api = vim.api

local HINTS = {
  normal = {
    { "j/k", "move" },
    { "i", "search" },
    { "⏎", "open answer" },
    { "go", "source" },
    { "*", "favorite" },
    { "b", "favorites" },
    { "p", "project" },
    { "/", "answer text" },
    { "d", "delete" },
  },
  insert = {
    { "Esc", "normal" },
    { "⏎", "open answer" },
    { "^f/^b", "scroll preview" },
  },
}

local function warn(err)
  vim.notify("Iara: " .. err, vim.log.levels.WARN)
end

local function metadata(entry)
  local backend = entry.backend == "claude" and "Claude" or "Codex"
  return ("%s  ·  %s"):format(backend, os.date("%Y-%m-%d %H:%M", entry.time))
end

local function document(entry, record)
  local lines = { "# Question", "", metadata(entry), entry.source, "" }
  vim.list_extend(lines, vim.split(record.question, "\n", { plain = true }))
  vim.list_extend(lines, { "", "## Answer", "" })
  local answer_row = #lines + 1
  vim.list_extend(lines, vim.split(record.answer, "\n", { plain = true }))
  return lines, answer_row, record.origin
end

---Records are written once under unique IDs. Share an in-flight read and
---keep only the last selected record in memory.
local function read_entry(state, entry, done)
  local load = state.load
  if load and load.id == entry.id then
    if load.record then
      return done(load.record)
    end
    load.waiters[#load.waiters + 1] = done
    return
  end
  load = { id = entry.id, waiters = { done } }
  state.load = load
  history.read_async(entry.id, function(record, err)
    load.record = record
    if not record and state.load == load then
      state.load = nil
    end
    for _, callback in ipairs(load.waiters) do
      callback(record, err)
    end
    load.waiters = nil
  end)
end

local function editor_window()
  local current = api.nvim_get_current_win()
  if api.nvim_win_get_config(current).relative == "" then
    return current
  end
  return vim.iter(api.nvim_tabpage_list_wins(0)):find(function(win)
    return api.nvim_win_get_config(win).relative == ""
  end)
end

local function go_source(ref, target, answer_win)
  local ok, err = origin.open(ref, target, answer_win)
  if not ok then
    warn(err)
  end
end

local function open_answer(lines, row, ref)
  local target = editor_window()
  if not target then
    return warn("could not find an editor window for the saved answer")
  end
  local buf = api.nvim_create_buf(false, true)
  local direction = api.nvim_win_get_width(target) >= 110 and "right" or "below"
  local ok, win = pcall(api.nvim_open_win, buf, true, {
    split = direction,
    win = target,
  })
  if not ok then
    api.nvim_buf_delete(buf, { force = true })
    return warn("could not open the saved answer: " .. win)
  end
  api.nvim_buf_set_name(buf, ("iara-ask://%d/saved-answer.md"):format(buf))
  api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.b[buf].iara_ask_saved_answer = true
  local bo = vim.bo[buf]
  bo.bufhidden = "wipe"
  bo.filetype = "markdown"
  bo.modifiable = false
  vim.wo[win].wrap = true
  vim.wo[win].linebreak = true
  vim.keymap.set("n", "q", "<Cmd>close<CR>", {
    buffer = buf,
    desc = "Close the saved answer",
  })
  vim.keymap.set("n", "go", function()
    go_source(ref, target, win)
  end, { buffer = buf, desc = "Go to the source of the saved answer" })
  if origin.valid(ref) then
    vim.wo[win].winbar = "%#IaraSearchFooterKey# go %* Source"
  end
  api.nvim_win_set_cursor(win, { row, 0 })
  vim.cmd.normal({ args = { "zt" }, bang = true })
  return win
end

local function with_answer(picker, entry, state, action)
  if not entry then
    return
  end
  local token = {}
  state.action = token
  read_entry(state, entry, function(record, err)
    if state.action ~= token or picker and picker.closed then
      return
    end
    if not record then
      return warn(err)
    end
    action(record)
  end)
end

local function confirm(picker, entry, state, on_open)
  with_answer(picker, entry, state, function(record)
    local lines, row, ref = document(entry, record)
    if picker then
      picker:close()
    end
    vim.schedule(function()
      if open_answer(lines, row, ref) and on_open then
        on_open()
      end
    end)
  end)
end

local function open_source(picker, entry, state)
  with_answer(picker, entry, state, function(record)
    if not origin.valid(record.origin) then
      return warn("this answer has no saved source location")
    end
    picker:close()
    vim.schedule(function()
      go_source(record.origin, editor_window())
    end)
  end)
end

local function preview(ctx, state)
  ctx.preview:reset()
  ctx.preview:set_title("Saved answer")
  local entry = ctx.item
  local token = {}
  state.preview = token
  local function current()
    return state.preview == token
      and not ctx.picker.closed
      and ctx.preview.item == entry
      and ctx.preview.win:valid()
  end
  vim.defer_fn(function()
    if current() then
      read_entry(state, entry, function(record, err)
        if not current() then
          return
        end
        if not record then
          return ctx.preview:notify(err, "warn")
        end
        local lines =
          { "# " .. entry.title, "", metadata(entry), entry.source, "" }
        vim.list_extend(lines, vim.split(record.answer, "\n", { plain = true }))
        ctx.preview:set_lines(lines)
        ctx.preview:highlight({ ft = "markdown" })
      end)
    end
  end, 35)
end

local function format(entry)
  local star = entry.saved and " ★ " or "   "
  return {
    { star, "IaraSearchTitle" },
    { entry.title },
    { "  " .. vim.fs.basename(entry.source), "IaraSearchCrumb" },
  }
end

local function items(entries, favorites, project, matches)
  local result = {}
  for _, entry in ipairs(entries) do
    if
      (not project or entry.workspace == project)
      and (not favorites or entry.saved)
      and (not matches or matches[entry.id])
    then
      result[#result + 1] = {
        id = entry.id,
        title = entry.title,
        source = entry.source,
        backend = entry.backend,
        time = entry.time,
        saved = entry.saved,
        text = table.concat(
          { entry.title, entry.source, metadata(entry), entry.workspace or "" },
          " "
        ),
      }
    end
  end
  return result
end

local function set_favorite(picker, entry, state)
  if not entry then
    return
  end
  local saved = not entry.saved
  local ok, err = history.set_saved(entry.id, saved)
  if not ok then
    return warn(err)
  end
  for _, record in ipairs(state.entries) do
    if record.id == entry.id then
      record.saved = saved
      break
    end
  end
  picker:find()
end

local function delete_entry(picker, entry, state)
  if not entry then
    return
  end
  vim.ui.select({ "Keep answer", "Delete answer" }, {
    prompt = "Remove this question from local history?",
  }, function(choice)
    if choice ~= "Delete answer" then
      return
    end
    local ok, err = history.remove(entry.id)
    if not ok then
      return warn(err)
    end
    if state.load and state.load.id == entry.id then
      state.load = nil
    end
    state.preview, state.action = nil, nil
    state.entries = vim.tbl_filter(function(record)
      return record.id ~= entry.id
    end, state.entries)
    picker:find()
  end)
end

-- Keep only matching IDs. Stop reading as soon as a newer search takes over.
local function search_answers(picker, state, query)
  local matches, index = {}, 0
  local entries = state.entries
  state.scan = matches
  if query == "" then
    state.matches = nil
    return picker:find()
  end
  local needle = vim.fn.tolower(query)
  local function step()
    if picker.closed or state.scan ~= matches then
      return
    end
    index = index + 1
    local entry = entries[index]
    if not entry then
      state.matches = matches
      return picker:find()
    end
    history.read_async(entry.id, function(record)
      if record and vim.fn.tolower(record.answer):find(needle, 1, true) then
        matches[entry.id] = true
      end
      step()
    end)
  end
  step()
end

local function picker_actions(state, controls)
  local actions = controls:actions()
  actions.iara_answer_text = function(picker)
    vim.ui.input({ prompt = "Answer contains (empty clears): " }, function(text)
      if text and not picker.closed then
        search_answers(picker, state, vim.trim(text))
      end
    end)
  end
  actions.iara_answer_source = function(picker, entry)
    open_source(picker, entry, state)
  end
  actions.iara_save_answer = function(picker, entry)
    set_favorite(picker, entry, state)
  end
  actions.iara_saved_answers = function(picker)
    state.favorites = not state.favorites
    picker.title = state.favorites and "Favorite answers" or "Ask AI history"
    picker:find()
  end
  actions.iara_project_answers = function(picker)
    state.project_only = not state.project_only
    picker.title = state.project_only and "Project answers" or "Ask AI history"
    picker:find()
  end
  actions.iara_delete_answer = function(picker, entry)
    delete_entry(picker, entry, state)
  end
  return actions
end

local function picker_keys(window)
  local keys = modal.keys(window)
  keys["*"] = "iara_save_answer"
  keys.b = "iara_saved_answers"
  keys["/"] = "iara_answer_text"
  keys.p = "iara_project_answers"
  keys.d = "iara_delete_answer"
  keys.go = "iara_answer_source"
  for _, key in ipairs({ "s", "v", "<c-s>", "<c-v>", "<c-t>", "<c-q>" }) do
    keys[key] = false
  end
  return keys
end

local function open_picker(snacks, query, entries, on_open, project)
  modal.define_highlights()
  layout.define_highlights()
  local controls = modal.new()
  local state = { entries = entries, favorites = false }
  return snacks.picker.pick({
    title = "Ask AI history",
    pattern = query,
    finder = function()
      return items(
        state.entries,
        state.favorites,
        state.project_only and project,
        state.matches
      )
    end,
    format = format,
    preview = function(ctx)
      preview(ctx, state)
    end,
    confirm = function(picker, entry)
      confirm(picker, entry, state, on_open)
    end,
    actions = picker_actions(state, controls),
    prompt = " ❯ ",
    show_empty = true,
    focus = "list",
    layout = { layout = layout.layout() },
    win = {
      input = { keys = picker_keys("input") },
      list = { keys = picker_keys("list"), wo = layout.list_wo() },
      preview = { wo = { wrap = true, linebreak = true } },
    },
    on_show = function(picker)
      controls:attach(picker)
      controls:decorate(picker, HINTS)
    end,
  })
end

local function fallback(query, entries, on_open)
  local candidates = vim.tbl_filter(function(entry)
    return entry.text:lower():find(query:lower(), 1, true) ~= nil
  end, items(entries, false))
  if #candidates == 0 then
    return vim.notify("Iara: no saved questions match", vim.log.levels.INFO)
  end
  vim.ui.select(candidates, {
    prompt = "Ask AI history",
    format_item = function(entry)
      return entry.title .. " · " .. vim.fs.basename(entry.source)
    end,
  }, function(entry)
    confirm(nil, entry, {}, on_open)
  end)
end

local function show(query, entries, err, on_open, project)
  if err then
    return warn(err)
  end
  if #entries == 0 then
    return vim.notify("Iara: no saved questions yet", vim.log.levels.INFO)
  end
  local ok, snacks = pcall(require, "snacks")
  if ok and snacks.picker then
    return open_picker(snacks, query, entries, on_open, project)
  end
  fallback(query, entries, on_open)
end

local request = 0

---Browse history and call `on_open` after a saved answer receives focus.
function M.open(query, on_open, project)
  request = request + 1
  local generation = request
  local win, buf = api.nvim_get_current_win(), api.nvim_get_current_buf()
  history.list_async(vim.schedule_wrap(function(entries, err)
    if
      generation == request
      and win == api.nvim_get_current_win()
      and buf == api.nvim_get_current_buf()
    then
      show(query or "", entries, err, on_open, project or vim.fn.getcwd())
    end
  end))
end

return M
