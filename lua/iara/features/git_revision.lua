--- Read committed content and compare it with an editor buffer.
local M = {}
local api = vim.api
local LIMIT = 4 * 1024 * 1024
local patch = require("iara.features.git_patch")

function M.read(cwd, args, done)
  local argv = {
    "git",
    "--no-pager",
    "--literal-pathspecs",
    "-c",
    "core.quotepath=false",
  }
  return require("iara.core.proc").spawn(vim.list_extend(argv, args), {
    cwd = cwd,
    timeout_ms = 10000,
    stdout = { max_bytes = LIMIT },
    on_complete = function(result)
      if result.status == "exited" and result.code == 0 then
        done(result.stdout or "")
        return
      end
      local detail = vim.trim(result.stderr or "")
      if detail == "" then
        detail = (result.error and result.error.message) or result.status
      end
      done(nil, detail)
    end,
  })
end

local function report(detail)
  vim.notify("Git: " .. detail, vim.log.levels.WARN)
end

function M.lines(text)
  text = text:gsub("\r\n", "\n"):gsub("\n$", "")
  return vim.split(text, "\n", { plain = true })
end

function M.preview_read(ctx, args, render)
  local buf = ctx.preview:scratch()
  local job = M.read(ctx.item.cwd, args, function(text, err)
    if not ctx.preview.win:valid() or ctx.buf ~= buf then
      return
    end
    if not text then
      return ctx.preview:notify(err, "warn")
    end
    render(text, buf)
  end)
  api.nvim_create_autocmd("BufWipeout", {
    buffer = buf,
    once = true,
    callback = function()
      job.cancel()
    end,
  })
end

local function win_title(win, title)
  vim.wo[win].winbar = " %#WinBar#" .. vim.fn.strtrans(title):gsub("%%", "%%%%")
end

local function fill_view(win, title, filetype, fill)
  local buf = api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = "wipe"
  fill(buf)
  vim.bo[buf].modified = false
  vim.bo[buf].modifiable = false
  vim.bo[buf].readonly = true
  vim.bo[buf].filetype = filetype
  api.nvim_win_set_buf(win, buf)
  win_title(win, title)
  vim.keymap.set("n", "q", function()
    if #api.nvim_list_tabpages() > 1 then
      vim.cmd.tabclose()
    else
      api.nvim_buf_delete(buf, {})
    end
  end, {
    buffer = buf,
    desc = "Close Git revision",
  })
  return buf
end

local function file_view(win, text, title, filetype)
  return fill_view(win, title, filetype, function(buf)
    api.nvim_buf_set_lines(buf, 0, -1, false, M.lines(text))
    vim.bo[buf].endofline = vim.endswith(text, "\n")
  end)
end

function M.open_snapshot(text, title, path, pos)
  vim.cmd.tabnew()
  local win = api.nvim_get_current_win()
  local filetype = vim.filetype.match({ filename = path }) or ""
  local buf = file_view(win, text, title, filetype)
  if pos[1] <= api.nvim_buf_line_count(buf) then
    api.nvim_win_set_cursor(win, pos)
    vim.cmd("normal! zz")
  end
end

function M.open_patch(diff, title)
  vim.cmd.tabnew()
  local win = api.nvim_get_current_win()
  fill_view(win, title, "diff", function(buf)
    patch.render(buf, diff)
  end)
  patch.use_colors(win)
  local wo = vim.wo[win]
  wo.number = false
  wo.relativenumber = false
  wo.wrap = true
  wo.linebreak = true
  wo.breakindent = true
end

local function reset_diff(side)
  if not api.nvim_win_is_valid(side.win) then
    return
  end
  api.nvim_win_call(side.win, vim.cmd.diffoff)
  api.nvim_win_set_hl_ns(side.win, side.colors)
  local wo = vim.wo[side.win]
  if api.nvim_win_get_buf(side.win) == side.buf then
    wo.winbar = side.winbar
  elseif wo.winbar == side.label then
    wo.winbar = ""
  end
end

local function check_comparison(sides, watchers)
  for _, side in ipairs(sides) do
    if
      not api.nvim_win_is_valid(side.win)
      or api.nvim_win_get_buf(side.win) ~= side.buf
    then
      for _, peer in ipairs(sides) do
        reset_diff(peer)
      end
      for _, id in ipairs(watchers) do
        pcall(api.nvim_del_autocmd, id)
      end
      return
    end
  end
end

local function watch_comparison(sides)
  local watchers = {}
  local left, right = sides[1].win, sides[2].win
  local function check()
    check_comparison(sides, watchers)
  end
  watchers[1] = api.nvim_create_autocmd("WinClosed", {
    pattern = { tostring(left), tostring(right) },
    callback = vim.schedule_wrap(check),
  })
  watchers[2] = api.nvim_create_autocmd("BufWinEnter", {
    callback = function()
      local win = api.nvim_get_current_win()
      if win == left or win == right then
        vim.schedule(check)
      end
    end,
  })
end

local function compare_view(source, text, title, filetype)
  vim.cmd("tab split")
  local left = api.nvim_get_current_win()
  api.nvim_win_set_buf(left, source.buf)
  local left_title = vim.wo[left].winbar
  win_title(left, "Working copy · " .. vim.fs.basename(source.path))
  vim.cmd("vertical rightbelow new")
  local right = api.nvim_get_current_win()
  local buf = file_view(right, text, title, filetype)
  api.nvim_win_call(left, vim.cmd.diffthis)
  vim.cmd.diffthis()
  watch_comparison({
    {
      win = left,
      colors = patch.use_colors(left),
      buf = source.buf,
      winbar = left_title,
      label = vim.wo[left].winbar,
    },
    {
      win = right,
      colors = patch.use_colors(right),
      buf = buf,
      winbar = vim.wo[right].winbar,
      label = vim.wo[right].winbar,
    },
  })
end

function M.compare_file(source, item)
  local revision, path = item.commit, item.path or source.relative
  M.read(source.cwd, { "show", revision .. ":" .. path }, function(text, err)
    if not text then
      return report(err)
    end
    if text:find("\0", 1, true) then
      vim.notify("Git: this revision is a binary file", vim.log.levels.INFO)
      return
    end
    if api.nvim_buf_is_loaded(source.buf) then
      local title = item.short .. " · " .. path
      local filetype = vim.filetype.match({ filename = path })
        or source.filetype
      compare_view(source, text, title, filetype)
    end
  end)
end

local function map_line(changes, line, last)
  local offset = 0
  for _, hunk in ipairs(changes) do
    local old, removed, new, added = unpack(hunk)
    if line < new or (added == 0 and line == new) then
      break
    end
    if line < new + added then
      if removed == 0 then
        return last and old or old + 1
      end
      return last and old + removed - 1 or old
    end
    offset = offset + removed - added
  end
  return line + offset
end

local function buffer_text(buf)
  local text = table.concat(api.nvim_buf_get_lines(buf, 0, -1, false), "\n")
  return vim.bo[buf].endofline and (text .. "\n") or text
end

local function changes(from, to)
  return vim.text.diff(from, to, {
    result_type = "indices",
    algorithm = "histogram",
  })
end

function M.buffer_line(buf, baseline, line)
  if baseline and not baseline:find("\0", 1, true) then
    local edits = changes(buffer_text(buf), baseline:gsub("\r\n", "\n"))
    line = map_line(edits, line, false)
  end
  return math.max(1, math.min(line, api.nvim_buf_line_count(buf)))
end

function M.disk_text(path)
  local file = io.open(path, "rb")
  if not file then
    return
  end
  local text = file:read(LIMIT + 1) or ""
  file:close()
  if #text <= LIMIT then
    return text
  end
end

--- Translate editor lines to their corresponding range at HEAD.
function M.committed_range(source, first, last, ready)
  local tick = api.nvim_buf_get_changedtick(source.buf)
  M.read(source.cwd, { "show", "HEAD:" .. source.relative }, function(text, err)
    if
      not api.nvim_buf_is_loaded(source.buf)
      or api.nvim_buf_get_changedtick(source.buf) ~= tick
    then
      return
    end
    if not text then
      return report(err)
    end
    if text:find("\0", 1, true) then
      return report("line history requires a text file")
    end
    local edits = changes(text:gsub("\r\n", "\n"), buffer_text(source.buf))
    first, last = map_line(edits, first, false), map_line(edits, last, true)
    if first > last then
      vim.notify(
        "Git: these lines have no committed version",
        vim.log.levels.INFO
      )
    else
      ready(first, last)
    end
  end)
end

return M
