--- Prompt boundaries from Zsh. Keep metadata in the terminal buffer only.
local api = vim.api
local M = {}
local ns = api.nvim_create_namespace("iara.terminal.output")

local function row(buf, id)
  if id then
    local pos = api.nvim_buf_get_extmark_by_id(buf, ns, id, {})
    return pos[1]
  end
end

local function mark(buf, line, failed)
  local last = api.nvim_buf_line_count(buf) - 1
  return api.nvim_buf_set_extmark(buf, ns, math.min(line, last), 0, {
    right_gravity = false,
    sign_text = failed and "!" or nil,
    sign_hl_group = failed and "DiagnosticError" or nil,
  })
end

local function complete(buf, state, code, line)
  local elapsed = (vim.uv.hrtime() - state.start) / 1e9
  local first = row(buf, state.output)
  state.start = nil
  if state.last then
    for _, id in pairs(state.last) do
      api.nvim_buf_del_extmark(buf, ns, id)
    end
  end
  if first then
    state.last = { first = state.output, stop = mark(buf, line) }
    if code ~= 0 then
      state.last.highlight = api.nvim_buf_set_extmark(buf, ns, first, 0, {
        line_hl_group = "DiffDelete",
        priority = 50,
      })
    end
  end
  local summary = ("exit %d · %.1fs"):format(code, elapsed)
  vim.b[buf].iara_result = summary
  if elapsed >= 10 and #vim.fn.win_findbuf(buf) == 0 then
    vim.notify(
      "Terminal · " .. summary,
      code == 0 and vim.log.levels.INFO or vim.log.levels.WARN
    )
  end
  require("iara.features.terminal.header").refresh_buffer(buf)
end

local function signal(buf, state, event, line)
  if not api.nvim_buf_is_valid(buf) then
    return
  end
  if event == "start" then
    if state.start then
      api.nvim_buf_del_extmark(buf, ns, state.output)
    end
    state.start = vim.uv.hrtime()
    state.output = mark(buf, line)
  elseif event:match("^%d+$") then
    local code = tonumber(event)
    if state.start then
      complete(buf, state, code, line)
    end
    local prompts = state.prompts
    prompts[#prompts + 1] = mark(buf, line, code ~= 0)
    if #prompts > 200 then
      api.nvim_buf_del_extmark(buf, ns, table.remove(prompts, 1))
    end
  end
end

local function jump(buf, state, direction)
  local current = api.nvim_win_get_cursor(0)[1] - 1
  local target
  for _, id in ipairs(state.prompts) do
    local line = row(buf, id)
    if line and (line - current) * direction > 0 then
      target = line
      if direction > 0 then
        break
      end
    end
  end
  if target then
    api.nvim_win_set_cursor(0, { target + 1, 0 })
  end
end

local function copy(buf, state)
  local last = state.last
  local first = last and row(buf, last.first)
  local stop = last and row(buf, last.stop)
  if not first or not stop or first >= stop then
    return vim.notify("Iara: no completed output in scrollback")
  end
  local lines = api.nvim_buf_get_lines(buf, first, stop, false)
  vim.fn.setreg('"', lines, "V")
  if vim.fn.has("clipboard") == 1 then
    vim.fn.setreg("+", lines, "V")
  end
end

local function rename(buf)
  vim.ui.input({ prompt = "Terminal name (empty resets): " }, function(name)
    if name and api.nvim_buf_is_valid(buf) then
      name = vim.trim(vim.fn.strtrans(name))
      vim.b[buf].iara_name = name ~= "" and name or nil
      require("iara.features.terminal.header").refresh_buffer(buf)
      vim.cmd.redrawstatus()
    end
  end)
end

function M.directory(record)
  if record.job then
    local ok, pid = pcall(vim.fn.jobpid, record.job)
    if ok then
      local path = vim.uv.fs_readlink("/proc/" .. pid .. "/cwd")
      if path and vim.fn.isdirectory(path) == 1 then
        return path
      end
    end
  end
  return record.cwd
end

local function open_path(record)
  local path = vim.fn.expand("<cfile>")
  if path:sub(1, 1) ~= "/" then
    path = vim.fs.joinpath(M.directory(record), path)
  end
  if vim.fn.filereadable(path) ~= 1 then
    return vim.notify("Iara: file not found at " .. path)
  end
  vim.cmd.split({ args = { path }, magic = { file = false, bar = false } })
end

local function on_request(buf, state, data)
  local event = data.sequence:match("^\27%]1337;IaraCommand=(%w+)$")
  if event then
    local line = math.max(0, data.cursor[1] - 1)
    -- TermRequest precedes the PTY grid flush by one redraw cycle.
    vim.defer_fn(function()
      signal(buf, state, event, line)
    end, 30)
  end
end

function M.attach(record, user)
  local buf = record.bufnr
  local state = { prompts = {} }
  local function map(lhs, desc, action)
    if user["n " .. lhs] == nil then
      vim.keymap.set("n", lhs, action, { buffer = buf, desc = desc })
    end
  end
  map("<leader>tr", "Rename terminal", function()
    rename(buf)
  end)
  map("<leader>to", "Open path under cursor", function()
    open_path(record)
  end)
  map("<leader>t/", "Search terminal output", "/")
  if vim.fs.basename(record.argv[1]) ~= "zsh" then
    return
  end
  map("[p", "Previous prompt", function()
    jump(buf, state, -1)
  end)
  map("]p", "Next prompt", function()
    jump(buf, state, 1)
  end)
  map("<leader>ty", "Copy last command output", function()
    copy(buf, state)
  end)
  api.nvim_create_autocmd("TermRequest", {
    buffer = buf,
    callback = function(args)
      on_request(buf, state, args.data)
    end,
  })
end

return M
